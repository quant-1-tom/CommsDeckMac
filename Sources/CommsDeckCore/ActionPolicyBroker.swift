//
//  ActionPolicyBroker.swift
//  CommsDeckCore
//
//  The action policy broker (SEC-07). Before any action may run, the broker asks
//  both `PolicySchema.decide` (the agent's own grant) and `PolicyInheritance.decide`
//  (the scopes the agent actually inherited). Only when both allow, with the same
//  scope, does it hand back an `ActionExecutionPermit`. A deny, an unknown action, a
//  missing scope or a missing actor returns no permit.
//
//  Every decision, allow or deny, gets a unique decision ID and is appended to an
//  in-memory log so it can be audited. The log is not persisted here; a protected
//  audit stream is a separate task (SEC-13).
//
//  Enforcement: `run(actor:rawAction:grant:inheritance:_:)` is the gate. It runs the
//  action's closure only after it has issued a permit and verified that permit
//  against its own log; on any deny the closure is never called. `SubagentHub` runs
//  every sub-agent start, follow-up and close through this gate. Tool calls inside
//  the external CLIs are still constrained by their own sandbox configuration
//  (AgentSandbox, DevinTurn), not by this broker.
//
//  SEC-08: `run` also takes an optional `ActionApproval` bound to one exact action
//  (actor, action, diff fingerprint, destination, grant ID, expiry, human flag). A
//  mismatch, a revoked grant or an expired approval denies and the closure is not
//  called. Actions in `PolicyAction.humanApprovalRequired` deny without a matching
//  human approval. `decide`/`permit` stay policy-only; `run` is the enforcement point.
//  The owner's GitHub screen push (with its version bump), PR merge, branch delete and
//  fetch go through `run` via the `GitRepository` overloads at the end of this file, as
//  actor "owner" with a human approval of the `OwnerGitIntent` captured at the click.
//
//  SEC-09: `disable(_:reason:)` is a per-broker kill switch. A disabled action denies
//  with `.disabled` before any grant, inheritance or approval can allow it, and its
//  earlier permits stop verifying. The broker also enforces four content rules after
//  policy allows:
//    - path containment: when `run` is given a `workspace`, `file.write` and
//      `file.delete` deny unless the destination normalizes (`..` removed, symlinks
//      resolved) to a path inside it (`.pathOutsideWorkspace`);
//    - secret paths: `file.read`, `file.list`, `file.write` and `file.delete` deny
//      when the destination has a `.ssh` component or a private-key file name such as
//      `id_ed25519` (`.secretPath`);
//    - delegation depth: `agent.start` denies when the inheritance depth is already 1
//      or more; a depth-0 root may still start (`.depthLimit`);
//    - shell rate: `shell.run` is capped at `shellRunLimit` (default 25) allows per
//      actor on this broker; later calls deny (`.rateLimit`).
//  `network.search` is in `humanApprovalRequired`, so a search with no human approval
//  does not run.
//

import CryptoKit
import Foundation

/// Proof that one specific action was allowed for one actor. It can only be made by
/// the broker, and only on an allow.
public struct ActionExecutionPermit: Equatable, Sendable {
    /// The decision ID of the allow that issued this permit.
    public let decisionID: String
    public let actor: String
    public let action: PolicyAction
    public let scope: PolicyScope
    /// Always `.allowed`; recorded so the permit carries its own result.
    public let result: ActionBrokerResult
    /// The grant ID of the approval the gate matched, when one was given (SEC-08).
    public let approvalGrantID: String?

    fileprivate init(decisionID: String, actor: String, action: PolicyAction, scope: PolicyScope,
                     approvalGrantID: String? = nil) {
        self.decisionID = decisionID
        self.actor = actor
        self.action = action
        self.scope = scope
        self.result = .allowed
        self.approvalGrantID = approvalGrantID
    }
}

/// An approval bound to one exact action (SEC-08). The gate runs the action only when
/// every field matches what is about to run: same actor, same action, same diff
/// fingerprint, same destination, a grant ID that has not been revoked, an expiry still
/// in the future, and, for actions that need one, a human grant.
public struct ActionApproval: Equatable, Sendable {
    public let actor: String
    public let action: PolicyAction
    /// Fingerprint of the exact change approved (for example a SHA-256 of the diff).
    /// Nil approves only an action that carries no diff.
    public let diffFingerprint: String?
    /// The exact destination approved (path, remote/ref, URL). Nil approves only an
    /// action with no destination.
    public let destination: String?
    public let grantID: String
    public let expiresAt: Date
    /// True only when a person granted this approval, not a model.
    public let human: Bool

    public init(actor: String, action: PolicyAction, diffFingerprint: String?, destination: String?,
                grantID: String, expiresAt: Date, human: Bool) {
        self.actor = actor
        self.action = action
        self.diffFingerprint = diffFingerprint
        self.destination = destination
        self.grantID = grantID
        self.expiresAt = expiresAt
        self.human = human
    }
}

/// Why the gate refused an approval.
public enum ActionApprovalDenial: Equatable, Sendable {
    /// The action needs a human grant and none, or a non-human one, was given.
    case humanRequired(PolicyAction)
    /// The approval names another actor.
    case actorMismatch
    /// The approval names another action.
    case actionMismatch
    /// The diff about to run is not the diff that was approved.
    case diffMismatch
    /// The destination about to be used is not the one that was approved.
    case destinationMismatch
    /// The approval's grant ID was revoked.
    case revoked(String)
    /// The approval expired at or before the time of the run.
    case expired
    /// The grant ID was empty.
    case missingGrantID
}

extension PolicyAction {
    /// Destructive, irreversible or external actions: these run only under a matching
    /// human approval (SEC-08). `file.write`, `git.status`, messaging and delegation
    /// are deliberately not in this set.
    public static let humanApprovalRequired: Set<PolicyAction> = [
        .deleteFile, .gitPush, .gitMerge, .mergePullRequest,
        .gitDeleteBranch, .gitDeleteTag, .gitDeleteRemoteRef, .fetchURL, .webSearch,
    ]

    public var requiresHumanApproval: Bool { Self.humanApprovalRequired.contains(self) }
}

/// Why the broker denied.
public enum ActionBrokerDenial: Equatable, Sendable {
    /// The actor name was empty.
    case missingActor
    /// The schema check denied against the agent's own grant.
    case schema(PolicyDenial)
    /// The inheritance check denied against the agent's effective scopes.
    case inheritance(PolicyInheritanceDenial)
    /// Both checks allowed but named different scopes. Should be impossible; denied
    /// rather than guessed.
    case scopeMismatch(schema: PolicyScope, inheritance: PolicyScope)
    /// Policy allowed, but the approval bound to the action did not match (SEC-08).
    case approval(ActionApprovalDenial)
    /// The action was disabled on this broker (SEC-09 kill switch). Denies whatever
    /// the grant, inheritance or approval says.
    case disabled(PolicyAction)
    /// A file write or delete whose destination normalizes outside the workspace
    /// given to `run` (SEC-09). Carries the normalized destination.
    case pathOutsideWorkspace(String)
    /// A file action on a secret path: a `.ssh` component or a private-key file name
    /// (SEC-09). Carries the destination as given.
    case secretPath(String)
    /// `agent.start` by an agent that is itself already a child (SEC-09). Carries the
    /// inheritance depth of the agent that asked.
    case depthLimit(Int)
    /// The action passed its per-actor allow limit on this broker (SEC-09).
    case rateLimit(PolicyAction, limit: Int)
}

public enum ActionBrokerResult: Equatable, Sendable {
    case allowed
    case denied(ActionBrokerDenial)

    public var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }
}

/// One audited decision. Written for every allow and every deny.
public struct ActionBrokerDecision: Equatable, Sendable {
    public let decisionID: String
    public let actor: String
    /// The raw action name as asked for, so unknown actions are still auditable.
    public let rawAction: String
    /// The typed action, when the name was known.
    public let action: PolicyAction?
    /// The scope the action needs, when the action was known.
    public let scope: PolicyScope?
    public let result: ActionBrokerResult
    public let schemaDecision: PolicyDecision
    public let inheritanceDecision: PolicyInheritanceDecision
    public let decidedAt: Date
    /// The permit issued, only on an allow.
    public let permit: ActionExecutionPermit?
}

/// Decides actions and keeps an in-memory log of every decision.
public final class ActionPolicyBroker: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [ActionBrokerDecision] = []
    private var revokedGrantIDs: Set<String> = []
    /// SEC-11: where revocations are kept across restarts, when one is attached.
    private var revocationLedger: RevocationLedger?
    /// SEC-11: the attached ledger exists but could not be read, so every approval
    /// is refused as revoked (fail closed).
    private var revocationLedgerUnreadable = false
    private var disabledActions: [PolicyAction: String] = [:]
    /// Allowed `shell.run` decisions per actor on this broker (SEC-09 rate rule).
    private var shellRunAllows: [String: Int] = [:]
    private let makeID: () -> String
    private let now: () -> Date
    /// The most `shell.run` allows one actor may get from this broker.
    public let shellRunLimit: Int

    /// The default per-actor `shell.run` cap.
    public static let defaultShellRunLimit = 25

    public init(makeID: @escaping () -> String = { "dec-" + UUID().uuidString.lowercased() },
                now: @escaping () -> Date = Date.init,
                shellRunLimit: Int = ActionPolicyBroker.defaultShellRunLimit) {
        self.makeID = makeID
        self.now = now
        self.shellRunLimit = shellRunLimit
    }

    /// Decides `rawAction` for `actor`. `grant` is the actor's own policy grant (kept
    /// with its unknown names); `inheritance` is its effective scopes after
    /// inheritance. Returns the recorded decision; `permit` is non-nil only on allow.
    @discardableResult
    public func decide(actor: String,
                       rawAction: String,
                       grant: PolicyGrant,
                       inheritance: PolicyInheritanceResult) -> ActionBrokerDecision {
        record(actor: actor, rawAction: rawAction, grant: grant, inheritance: inheritance,
               approvalCheck: nil)
    }

    /// Policy decision plus, when `approvalCheck` is given, the SEC-08 approval check,
    /// logged as one decision. The approval check runs only after policy allowed.
    private func record(actor: String,
                        rawAction: String,
                        grant: PolicyGrant,
                        inheritance: PolicyInheritanceResult,
                        approvalCheck: ((PolicyAction, Date) -> ActionApprovalDenial?)?,
                        approvalGrantID: String? = nil,
                        destination: String? = nil,
                        workspace: URL? = nil) -> ActionBrokerDecision {
        let schema: PolicyDecision
        if let action = PolicyAction(rawValue: rawAction) {
            schema = PolicySchema.decide(action: action, grant: grant)
        } else {
            schema = .deny(.unknownAction(rawAction))
        }
        let inherited = PolicyInheritance.decide(rawAction: rawAction, in: inheritance)
        let action = PolicyAction(rawValue: rawAction)

        var result: ActionBrokerResult
        if actor.isEmpty {
            result = .denied(.missingActor)
        } else {
            switch (schema, inherited) {
            case (.deny(let denial), _):
                result = .denied(.schema(denial))
            case (_, .deny(let denial)):
                result = .denied(.inheritance(denial))
            case (.allow(let a), .allow(let b)) where a != b:
                result = .denied(.scopeMismatch(schema: a, inheritance: b))
            case (.allow, .allow):
                result = .allowed
            }
        }
        // SEC-09 content rules: they only narrow an allow.
        if result.isAllowed, let action,
           let refusal = Self.contentDenial(action: action, destination: destination,
                                            workspace: workspace, depth: inheritance.depth) {
            result = .denied(refusal)
        }

        lock.lock()
        defer { lock.unlock() }
        let decidedAt = now()
        // SEC-09: a disabled action denies first, under the lock, so a concurrent
        // disable cannot slip between check and permit.
        if let action, disabledActions[action] != nil {
            result = .denied(.disabled(action))
        }
        // Checked under the lock so a concurrent revoke cannot slip between check and permit.
        if result.isAllowed, let action, let approvalCheck,
           let refusal = approvalCheck(action, decidedAt) {
            result = .denied(.approval(refusal))
        }
        // SEC-09 rate rule, under the lock so concurrent calls cannot both take the last slot.
        if result.isAllowed, action == .runCommand {
            let used = shellRunAllows[actor, default: 0]
            if used >= shellRunLimit {
                result = .denied(.rateLimit(.runCommand, limit: shellRunLimit))
            } else {
                shellRunAllows[actor] = used + 1
            }
        }
        let id = uniqueID()
        var permit: ActionExecutionPermit?
        if result.isAllowed, let action, case .allow(let scope) = schema {
            permit = ActionExecutionPermit(decisionID: id, actor: actor, action: action, scope: scope,
                                           approvalGrantID: approvalGrantID)
        }
        let decision = ActionBrokerDecision(
            decisionID: id,
            actor: actor,
            rawAction: rawAction,
            action: action,
            scope: action?.requiredScope,
            result: permit == nil ? (result.isAllowed ? .denied(.missingActor) : result) : .allowed,
            schemaDecision: schema,
            inheritanceDecision: inherited,
            decidedAt: decidedAt,
            permit: permit)
        log.append(decision)
        return decision
    }

    /// Convenience: returns only the permit, or nil on any deny. The decision is
    /// still logged.
    public func permit(actor: String,
                       rawAction: String,
                       grant: PolicyGrant,
                       inheritance: PolicyInheritanceResult) -> ActionExecutionPermit? {
        decide(actor: actor, rawAction: rawAction, grant: grant, inheritance: inheritance).permit
    }

    /// The enforcement gate. Decides `rawAction` for `actor` and calls `action` only
    /// when the decision issued a permit that this broker verifies. On any deny (a
    /// missing scope, an unknown action, an inheritance deny, an empty actor) `action`
    /// is not called and the logged deny is returned.
    ///
    /// SEC-08: `approval` binds the run to one exact action. When given, it must name
    /// this actor and action, carry the same `diffFingerprint` and `destination` this
    /// run passes, hold a grant ID that has not been revoked, and not be expired at the
    /// broker's `now()`. Actions in `PolicyAction.humanApprovalRequired` deny without a
    /// matching approval whose `human` is true. Any refusal is logged as
    /// `.denied(.approval(...))` and `action` is not called. All three parameters are
    /// defaulted, so callers of other actions behave as before.
    ///
    /// SEC-09: `workspace`, when given, confines `file.write` and `file.delete` to it:
    /// a destination that normalizes outside it (or a missing destination) denies with
    /// `.pathOutsideWorkspace`. Nil keeps the old behaviour for existing callers.
    @discardableResult
    public func run<Value>(actor: String,
                           rawAction: String,
                           grant: PolicyGrant,
                           inheritance: PolicyInheritanceResult,
                           approval: ActionApproval? = nil,
                           diffFingerprint: String? = nil,
                           destination: String? = nil,
                           workspace: URL? = nil,
                           _ action: (ActionExecutionPermit) throws -> Value) rethrows -> ActionGateOutcome<Value> {
        // The check closure runs inside `record` with the lock held, so it reads the
        // revoked set directly.
        let decision = record(actor: actor, rawAction: rawAction, grant: grant, inheritance: inheritance,
                              approvalCheck: { typed, at in
                                  Self.approvalDenial(approval, actor: actor, action: typed,
                                                      diffFingerprint: diffFingerprint, destination: destination,
                                                      revoked: self.revokedGrantIDs, at: at,
                                                      allRevoked: self.revocationLedgerUnreadable)
                              },
                              approvalGrantID: approval?.grantID,
                              destination: destination,
                              workspace: workspace)
        guard let permit = decision.permit, let typed = decision.action,
              verify(permit, actor: actor, action: typed) else {
            return .denied(decision)
        }
        return .ran(try action(permit), permit)
    }

    /// Revokes an approval grant. Any later `run` carrying an approval with this grant
    /// ID is denied with `.approval(.revoked)`.
    ///
    /// SEC-11: with a ledger attached, the grant ID (never anything else) is also
    /// written to it at 0600, so a broker loaded from it after a restart still refuses
    /// it. The in-memory revocation stands even if that write fails.
    public func revoke(grantID: String) {
        lock.lock()
        defer { lock.unlock() }
        revokedGrantIDs.insert(grantID)
        try? revocationLedger?.record(id: grantID, state: "revoked", at: now())
    }

    /// SEC-11: attaches `ledger` and loads the grant IDs it holds as revoked. Later
    /// `revoke(grantID:)` calls are written to it. An unreadable ledger refuses every
    /// approval until it is fixed.
    public func attachRevocationLedger(_ ledger: RevocationLedger) {
        let contents = ledger.load()
        lock.lock()
        defer { lock.unlock() }
        revocationLedger = ledger
        switch contents {
        case .unreadable:
            revocationLedgerUnreadable = true
        case .entries(let states):
            revocationLedgerUnreadable = false
            revokedGrantIDs.formUnion(states.keys)
        }
    }

    /// SEC-09 kill switch: disables `action` on this broker only. Every later `decide`,
    /// `permit` or `run` of it denies with `.disabled`, and a permit issued for it
    /// before the disable no longer verifies. `reason` is kept for audit.
    public func disable(_ action: PolicyAction, reason: String) {
        lock.lock()
        defer { lock.unlock() }
        disabledActions[action] = reason
    }

    /// Re-enables an action disabled with `disable(_:reason:)`.
    public func enable(_ action: PolicyAction) {
        lock.lock()
        defer { lock.unlock() }
        disabledActions[action] = nil
    }

    /// True when `action` is disabled on this broker.
    public func isDisabled(_ action: PolicyAction) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return disabledActions[action] != nil
    }

    /// Every disabled action on this broker with the reason given.
    public var disabled: [PolicyAction: String] {
        lock.lock()
        defer { lock.unlock() }
        return disabledActions
    }

    /// True when `grantID` has been revoked on this broker.
    public func isRevoked(grantID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return revocationLedgerUnreadable || revokedGrantIDs.contains(grantID)
    }

    /// File names of private keys the secret-path rule refuses (SEC-09).
    public static let privateKeyFileNames: Set<String> = [
        "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "id_ecdsa_sk", "id_ed25519_sk",
    ]

    /// The file actions the secret-path rule applies to.
    static let secretPathActions: Set<PolicyAction> = [.readFile, .listDirectory, .writeFile, .deleteFile]

    /// The file actions the workspace rule applies to.
    static let workspaceBoundActions: Set<PolicyAction> = [.writeFile, .deleteFile]

    /// `path` with `..` and `.` removed and symlinks resolved. A missing leaf is
    /// resolved through its nearest existing ancestor, so a link to outside still counts.
    public static func normalizedPath(_ path: String) -> String {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var existing = url
        var tail: [String] = []
        let fm = FileManager.default
        while !fm.fileExists(atPath: existing.path), existing.path != "/" {
            tail.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath()
        for part in tail { resolved.appendPathComponent(part) }
        return resolved.standardizedFileURL.path
    }

    /// True when `path` normalizes to `workspace` or somewhere inside it.
    public static func isInside(_ path: String, workspace: URL) -> Bool {
        let root = normalizedPath(workspace.path)
        let target = normalizedPath(path)
        return target == root || target.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// True when `path`, as given or normalized, has a `.ssh` component or ends in a
    /// private-key file name.
    public static func isSecretPath(_ path: String) -> Bool {
        for candidate in [path, normalizedPath(path)] {
            let parts = candidate.split(separator: "/").map(String.init)
            if parts.contains(".ssh") { return true }
            if let last = parts.last, privateKeyFileNames.contains(last) { return true }
        }
        return false
    }

    /// The SEC-09 content rules, pure. Nil means they do not refuse.
    static func contentDenial(action: PolicyAction, destination: String?, workspace: URL?,
                              depth: Int) -> ActionBrokerDenial? {
        if action == .startSubagent, !PolicyInheritance.mayStartSubagent(atDepth: depth) { return .depthLimit(depth) }
        if secretPathActions.contains(action), let destination, isSecretPath(destination) {
            return .secretPath(destination)
        }
        if workspaceBoundActions.contains(action), let workspace {
            guard let destination, !destination.isEmpty else { return .pathOutsideWorkspace("") }
            if !isInside(destination, workspace: workspace) {
                return .pathOutsideWorkspace(normalizedPath(destination))
            }
        }
        return nil
    }

    /// The SEC-08 rule, pure. Nil means the run may proceed.
    static func approvalDenial(_ approval: ActionApproval?, actor: String, action: PolicyAction,
                               diffFingerprint: String?, destination: String?,
                               revoked: Set<String>, at: Date,
                               allRevoked: Bool = false) -> ActionApprovalDenial? {
        guard let approval else {
            return action.requiresHumanApproval ? .humanRequired(action) : nil
        }
        if action.requiresHumanApproval && !approval.human { return .humanRequired(action) }
        if approval.grantID.isEmpty { return .missingGrantID }
        if approval.actor != actor { return .actorMismatch }
        if approval.action != action { return .actionMismatch }
        if approval.diffFingerprint != diffFingerprint { return .diffMismatch }
        if approval.destination != destination { return .destinationMismatch }
        if allRevoked || revoked.contains(approval.grantID) { return .revoked(approval.grantID) }
        if at >= approval.expiresAt { return .expired }
        return nil
    }

    /// True only when `permit` was issued by this broker, matches its logged allow
    /// exactly, and is for `action` by `actor`.
    public func verify(_ permit: ActionExecutionPermit?, actor: String, action: PolicyAction) -> Bool {
        guard let permit, permit.actor == actor, permit.action == action else { return false }
        lock.lock()
        defer { lock.unlock() }
        if disabledActions[action] != nil { return false }
        return log.contains { $0.decisionID == permit.decisionID && $0.permit == permit }
    }

    /// A snapshot of every decision so far, in order.
    public var decisions: [ActionBrokerDecision] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    /// Looks up one decision by ID.
    public func decision(id: String) -> ActionBrokerDecision? {
        lock.lock()
        defer { lock.unlock() }
        return log.first { $0.decisionID == id }
    }

    /// Must be called with the lock held. A repeated ID from `makeID` is suffixed so
    /// every logged decision ID stays unique.
    private func uniqueID() -> String {
        let base = makeID()
        var id = base
        var n = 1
        while log.contains(where: { $0.decisionID == id }) {
            n += 1
            id = "\(base)-\(n)"
        }
        return id
    }
}

/// What the gate did with one action.
public enum ActionGateOutcome<Value> {
    /// The action ran under `permit` and returned `Value`.
    case ran(Value, ActionExecutionPermit)
    /// The action was denied and did not run.
    case denied(ActionBrokerDecision)

    public var didRun: Bool {
        if case .ran = self { return true }
        return false
    }
}

extension AgentToolPolicy {
    /// The policy scopes these switches grant, by exact name. `message.send` (the
    /// messaging scope) has no switch: every root seat holds it so it can reply, send,
    /// read its inbox and set or read seat status with every tool switch off. A child
    /// grant or inheritance result can still omit it, and then those actions deny.
    public var policyScopeNames: [String] {
        var scopes: [PolicyScope] = [.messaging]
        let on = effective
        if on.contains(.readFiles) { scopes.append(.fileRead) }
        if on.contains(.editFiles) { scopes.append(.fileWrite) }
        if on.contains(.runCommands) { scopes.append(.shell) }
        if on.contains(.useWeb) { scopes.append(.network) }
        if on.contains(.githubAccess) { scopes += [.gitRead, .gitWrite, .gitPush, .gitMerge, .gitDelete] }
        if on.contains(.remember) { scopes.append(.memory) }
        if on.contains(.subagents) { scopes.append(.delegation) }
        return scopes.map(\.rawValue)
    }

    /// This policy as a root grant and its effective scopes, for the broker.
    public var brokerGrant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult) {
        let names = policyScopeNames
        return (PolicyGrant(rawScopes: names),
                PolicyInheritance.root(granted: names, providerLimit: PolicyScope.allCases.map(\.rawValue)))
    }
}

/// Thrown by a gated executor when the broker denied its action, so the effect did
/// not run. Carries the logged deny.
public struct ActionGateDenied: Error, LocalizedError, Equatable {
    public let decision: ActionBrokerDecision

    public init(decision: ActionBrokerDecision) { self.decision = decision }

    public var errorDescription: String? {
        "Denied by action policy: \(decision.rawAction) for \(decision.actor) (decision \(decision.decisionID))."
    }
}

extension ActionPolicyBroker {
    /// The broker the in-app gates use by default: agent replies and addressed notes
    /// (`AgentReplyPoster`), the Pilot reply, the MCP tools, model-directed version and
    /// Tasks writes, and the briefing's `git status`.
    public static let shared = ActionPolicyBroker()

    /// The reply-only baseline: the messaging scope as a root grant, independent of the
    /// seat's switches. It is used for `message.reply` only (answering the note that
    /// started the turn). Addressed and MCP sends, inbox reads and status use the seat's
    /// own `AgentToolPolicy.brokerGrant` instead.
    public static var seatReplyGrant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult) {
        let names = [PolicyScope.messaging.rawValue]
        return (PolicyGrant(rawScopes: names),
                PolicyInheritance.root(granted: names, providerLimit: PolicyScope.allCases.map(\.rawValue)))
    }

    /// The seat's own grant, read from its saved Accounts switches under `root`.
    public static func seatGrant(root: URL, seat: String) -> (grant: PolicyGrant, inheritance: PolicyInheritanceResult) {
        AgentToolStore(root: root).load(seat: seat).brokerGrant
    }
}

extension VersionChangeStore {
    /// Saves a model-directed version tag as `file.write` on `grant`. On a deny nothing
    /// is written. The gate's value is whether the save itself succeeded.
    @discardableResult
    public func save(_ kind: VersionChange, actor: String,
                     grant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult),
                     broker: ActionPolicyBroker = .shared) -> ActionGateOutcome<Bool> {
        broker.run(actor: actor, rawAction: PolicyAction.writeFile.rawValue,
                   grant: grant.grant, inheritance: grant.inheritance) { _ in
            (try? save(kind)) != nil
        }
    }
}

extension CommsTaskStore {
    /// Applies a model-directed Tasks update as `file.write` on `grant`. On a deny the
    /// board is not read for writing and `transform` is not called.
    @discardableResult
    public func update(actor: String,
                       grant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult),
                       broker: ActionPolicyBroker = .shared,
                       _ transform: ([CommsTask]) -> [CommsTask]) throws -> ActionGateOutcome<[CommsTask]> {
        try broker.run(actor: actor, rawAction: PolicyAction.writeFile.rawValue,
                       grant: grant.grant, inheritance: grant.inheritance) { _ in
            try update(transform)
        }
    }
}

extension RepositoryContext {
    /// The briefing's repository context. Metadata is always read; the per-repository
    /// `git status` runs only under a `git.status` permit on `grant`. On a deny no git
    /// command runs and every entry's `git` is nil; the rest is returned unchanged.
    public static func load(root: URL, actor: String,
                            grant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult),
                            broker: ActionPolicyBroker = .shared,
                            readStatus: (String) -> GitStatusSummary? = { GitStatusSummary.read(folder: $0) }) -> [RepositoryContext] {
        let plain = load(root: root, readGitStatus: false)
        guard !plain.isEmpty else { return plain }
        let outcome = broker.run(actor: actor, rawAction: PolicyAction.gitStatus.rawValue,
                                 grant: grant.grant, inheritance: grant.inheritance) { _ in
            plain.map { entry -> RepositoryContext in
                var entry = entry
                entry.git = readStatus(entry.folder)
                return entry
            }
        }
        if case .ran(let withStatus, _) = outcome { return withStatus }
        return plain
    }
}

// MARK: - Owner Git actions (SEC-08)

/// One exact owner Git action, as the owner saw it at the click or as the repository
/// stands just before it runs. A push, a pull-request merge, a branch delete and a fetch
/// each run only when the live intent equals the one the owner approved: same action,
/// same diff fingerprint, same destination.
public struct OwnerGitIntent: Equatable, Sendable {
    /// The actor every owner click runs as. Never an agent seat.
    public static let actor = "owner"

    public let action: PolicyAction
    /// SHA-256 over the facts that define what changes (see the builders). Used only to
    /// bind an approval to the live action; it is not shown to the owner as the change.
    public let diffFingerprint: String
    /// Where the change lands: the repository folder plus remote and ref, or the PR.
    public let destination: String
    /// UX-03: the change in plain words, built in the same builder from the same facts the
    /// fingerprint hashes, so a keyboard or VoiceOver user can read what will happen.
    public let diff: String

    init(action: PolicyAction, facts: [String], destination: String, diff: String) {
        self.action = action
        self.diffFingerprint = Self.fingerprint([action.rawValue] + facts)
        self.destination = destination
        self.diff = diff
    }

    static func fingerprint(_ facts: [String]) -> String {
        let joined = facts.map { "\($0.utf8.count):\($0)" }.joined(separator: "\n")
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A push of `branch` at `headOID`, including the version bump: the current
    /// `VERSION`, the change kind and the version it becomes are part of the fingerprint.
    public static func push(root: URL, branch: String, headOID: String?, upstream: String?,
                            remoteURL: String?, version: String?, kind: VersionChange) -> OwnerGitIntent {
        let next = version.flatMap { kind.bumped($0) }
        let commit = headOID.map { "commit \($0)" } ?? "an unknown commit"
        let target = upstream.map { "upstream \($0)" } ?? "new upstream origin/\(branch) (none set yet)"
        let bump: String
        switch (version, next) {
        case let (old?, new?): bump = "Version \(old) becomes \(new) (\(kind.title.lowercased()))."
        case let (old?, nil): bump = "Version \(old) is not a three-part number, so it is not changed."
        default: bump = "No VERSION file, so no version change."
        }
        return OwnerGitIntent(
            action: .gitPush,
            facts: [branch, headOID ?? "", upstream ?? "", version ?? "", version == nil ? "" : kind.rawValue, next ?? ""],
            destination: "\(root.standardizedFileURL.path) -> \(remoteURL ?? "") \(upstream ?? "origin/\(branch)")",
            diff: "Push branch \(branch) at \(commit) to \(target). \(bump)")
    }

    /// A fetch from the repository's remotes. No diff; the fingerprint covers the remote set.
    public static func fetch(root: URL, remotes: [String], remoteURL: String?) -> OwnerGitIntent {
        let names = remotes.isEmpty ? "no remotes" : (remotes.count == 1 ? "remote " : "remotes ") + remotes.joined(separator: ", ")
        let url = (remoteURL?.isEmpty == false) ? " (\(remoteURL!))" : ""
        return OwnerGitIntent(action: .fetchURL, facts: remotes + ["|", remoteURL ?? ""],
                              destination: "\(root.standardizedFileURL.path) <- \(remoteURL ?? "")",
                              diff: "No patch: fetch only downloads from \(names)\(url). No branch or file in this folder is changed.")
    }

    /// A delete of local branch `name` whose tip is `tip`, forced or not.
    public static func deleteBranch(root: URL, name: String, tip: String?, force: Bool) -> OwnerGitIntent {
        let mode = force ? "Forced: unmerged commits are lost." : "Safe: refused if the branch is not merged."
        return OwnerGitIntent(action: .gitDeleteBranch, facts: [name, tip ?? "", force ? "force" : "safe"],
                              destination: "\(root.standardizedFileURL.path) refs/heads/\(name)",
                              diff: "Delete local branch \(name) at tip \(tip ?? "unknown"). \(mode)")
    }

    /// A merge of pull request `review` in `remote`, bound to its head commit and base.
    public static func mergePullRequest(_ review: PullRequestReview, in remote: GitHubRemote) -> OwnerGitIntent {
        let head = headOID(of: review)
        return OwnerGitIntent(action: .mergePullRequest,
                              facts: [String(review.id), head, review.request.headRef, review.request.baseRef],
                              destination: "github.com/\(remote.owner)/\(remote.name)#\(review.id) -> \(review.request.baseRef)",
                              diff: "Merge pull request #\(review.id): head \(review.request.headRef) at commit \(head.isEmpty ? "unknown" : head) into base \(review.request.baseRef).")
    }

    /// The review's head commit. It is kept private in `PullRequestReview`, so it is read
    /// by reflection rather than widening that type.
    static func headOID(of review: PullRequestReview) -> String {
        Mirror(reflecting: review).children.first { $0.label == "headOID" }?.value as? String ?? ""
    }

    /// The human approval for exactly this intent. Made only from an owner click.
    public func humanApproval(grantID: String = "owner-" + UUID().uuidString.lowercased(),
                              now: Date = Date(), lifetime: TimeInterval = 300) -> ActionApproval {
        ActionApproval(actor: Self.actor, action: action, diffFingerprint: diffFingerprint,
                       destination: destination, grantID: grantID,
                       expiresAt: now.addingTimeInterval(lifetime), human: true)
    }
}

extension ActionPolicyBroker {
    /// The owner's own Git grant: push, merge, delete and network. Used only by the
    /// owner's GitHub screen clicks; it is not a seat grant and no agent receives it.
    public static var ownerGitGrant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult) {
        let names = [PolicyScope.gitPush, .gitMerge, .gitDelete, .network].map(\.rawValue)
        return (PolicyGrant(rawScopes: names),
                PolicyInheritance.root(granted: names, providerLimit: PolicyScope.allCases.map(\.rawValue)))
    }
}

extension GitRepository {
    /// Runs `body` only if the broker matches `approval` against `live`. A refusal throws
    /// `ActionGateDenied` and `body` (the git command) is not called.
    func runOwnerApproved<T>(_ live: OwnerGitIntent, approval: ActionApproval,
                             broker: ActionPolicyBroker, _ body: () throws -> T) throws -> T {
        let owner = ActionPolicyBroker.ownerGitGrant
        let outcome = try broker.run(actor: OwnerGitIntent.actor, rawAction: live.action.rawValue,
                                     grant: owner.grant, inheritance: owner.inheritance,
                                     approval: approval, diffFingerprint: live.diffFingerprint,
                                     destination: live.destination) { _ in try body() }
        switch outcome {
        case .ran(let value, _): return value
        case .denied(let decision): throw ActionGateDenied(decision: decision)
        }
    }

    /// The push as the repository stands now, for comparison with the approved one.
    public func currentPushIntent(kind: VersionChange) throws -> OwnerGitIntent {
        let status = try status()
        return .push(root: root, branch: status.branch ?? "", headOID: status.headOID, upstream: status.upstream,
                     remoteURL: remoteURL(), version: VersionChange.version(in: root), kind: kind)
    }

    /// Bumps `VERSION` for `kind` and pushes `branch`, as one approved `git.push`. Returns
    /// the new version (nil without a `VERSION` file). On a refusal nothing is written.
    @discardableResult
    public func push(branch: String, hasUpstream: Bool, bumping kind: VersionChange,
                     approval: ActionApproval, broker: ActionPolicyBroker = .shared) throws -> String? {
        let live = try currentPushIntent(kind: kind)
        return try runOwnerApproved(live, approval: approval, broker: broker) {
            let version = try bumpVersion(kind)
            try push(branch: branch, hasUpstream: hasUpstream)
            return version
        }
    }

    /// The fetch as the repository stands now.
    public func currentFetchIntent() throws -> OwnerGitIntent {
        .fetch(root: root, remotes: try remotes(), remoteURL: remoteURL())
    }

    /// `fetch()` as one approved `network.fetch`.
    public func fetch(approval: ActionApproval, broker: ActionPolicyBroker = .shared) throws {
        let live = try currentFetchIntent()
        try runOwnerApproved(live, approval: approval, broker: broker) { try fetch() }
    }

    /// The delete of local branch `name` as it stands now.
    public func currentDeleteBranchIntent(_ name: String, force: Bool) throws -> OwnerGitIntent {
        let tip = try branches().first { !$0.isRemote && $0.name == name }?.shortHash
        return .deleteBranch(root: root, name: name, tip: tip, force: force)
    }

    /// `deleteBranch(_:force:)` as one approved `git.branch.delete`.
    public func deleteBranch(_ name: String, force: Bool, approval: ActionApproval,
                             broker: ActionPolicyBroker = .shared) throws {
        let live = try currentDeleteBranchIntent(name, force: force)
        try runOwnerApproved(live, approval: approval, broker: broker) { try deleteBranch(name, force: force) }
    }

    /// Pull request `number` as GitHub has it now.
    public func currentMergeIntent(_ number: Int, in remote: GitHubRemote) throws -> OwnerGitIntent {
        let json = try performGitHub(["pr", "view", String(number), "--json", PullRequestReview.jsonFields,
                                      "--repo", "github.com/\(remote.owner)/\(remote.name)"])
        guard let current = PullRequestReview.parseList("[\(json)]")?.first, current.id == number else {
            throw GitError("GitHub's data for pull request #\(number) could not be read.")
        }
        return .mergePullRequest(current, in: remote)
    }

    /// Merges `review` as one approved `github.pr.merge`.
    public func mergePullRequest(_ review: PullRequestReview, in remote: GitHubRemote,
                                 approval: ActionApproval, broker: ActionPolicyBroker = .shared) throws {
        let live = try currentMergeIntent(review.id, in: remote)
        try runOwnerApproved(live, approval: approval, broker: broker) {
            try performPullRequestAction(.merge, on: review, in: remote)
        }
    }
}

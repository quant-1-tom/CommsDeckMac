//
//  CredentialBroker.swift
//  CommsDeckCore
//
//  SEC-04 — Broker scoped credentials.
//
//  A worker process (an agent turn, a sub-agent) must never receive the owner's
//  GitHub token or keychain material. Everything a worker is given goes through
//  this broker:
//
//  * `scrubbed` removes the token variables and gh's keyring redirection from any
//    environment, so inherited owner credentials cannot leak into a worker.
//  * `CredentialGrant` is a short-lived, revocable credential with scopes. A
//    revoked, rotated or expired grant is refused before any environment is built.
//  * `workerEnvironment` builds the environment for one turn: scrubbed inherited
//    values, the policy's own values, and — only for a worker with GitHub access
//    whose own current grant is in the broker's store — the scoped token under
//    `GH_TOKEN`. The broker owns one store, `CredentialBroker.grants`, and reads
//    only that: not the caller's grant copy, and not any store a caller builds.
//    Because `gh` prefers `GH_TOKEN` over its stored keychain sign-in, a granted worker uses
//    the scoped token, not the owner's keychain.
//  * `redacted` and `foundSecrets` are the secret scan: prompts, logs and
//    environment snapshots are checked for raw token shapes before they are kept
//    or shown. Fixtures live in `CredentialBrokerChecks.swift`.
//
//  The turn runners still call `AgentToolPolicy.environment`; that function
//  scrubs through the broker and never adds a token, so `workerEnvironment` is the
//  one choke point for credentials (see `docs/adr/core-boundaries.md`, "enforced
//  in one place"). Wiring grants into the turn runners is a follow-up.
//

import Foundation

// MARK: - Grants

/// The lifecycle state of a credential grant. Only `active` grants may be used.
public enum CredentialGrantState: String, Codable, Sendable {
    case active
    case revoked
    case rotated
}

/// One brokered credential issued to one worker (a seat or sub-agent).
/// Short-lived by construction: the caller supplies the lifetime at issue time.
public struct CredentialGrant: Codable, Equatable, Identifiable, Sendable {

    /// Identifies the grant in denials and audit lines, never the token itself.
    public let id: String

    /// The worker the grant was issued to (a seat id, for example).
    public let subject: String

    /// What the credential may do, for example `["repo:read", "repo:write"]`.
    /// Enforcement of scopes happens at the provider; the broker refuses to hand
    /// a grant to a worker whose policy does not call for GitHub access at all.
    public let scopes: Set<String>

    /// The credential itself. Only ever placed in the worker's environment under
    /// `GH_TOKEN`; it must not appear in prompts, logs or stored snapshots.
    public let token: String

    public let issuedAt: Date
    public let expiresAt: Date?
    public var state: CredentialGrantState

    public init(
        id: String = UUID().uuidString,
        subject: String,
        scopes: Set<String>,
        token: String,
        issuedAt: Date,
        expiresAt: Date? = nil,
        state: CredentialGrantState = .active
    ) {
        self.id = id
        self.subject = subject
        self.scopes = scopes
        self.token = token
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.state = state
    }

    public func isExpired(now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}

/// The broker's grant store. Issues, revokes and rotates grants. Grants and their
/// tokens live in memory only; revocations and rotations (ids and states, never a
/// token) are also written to a 0600 `RevocationLedger` once one is attached
/// (SEC-11), so they survive a restart.
///
/// A reference type on purpose: there is one live store, `CredentialBroker.grants`,
/// and every holder of it sees the same records, so there is no stale copy to
/// fall back on. The broker never reads any other store, so a store built by a
/// caller (even one seeded with a grant that was later revoked or rotated) can
/// authorize nothing. All access goes through one lock.
public final class CredentialGrantStore: @unchecked Sendable {

    private let lock = NSLock()
    private var grants: [String: CredentialGrant] = [:]
    /// SEC-11: grant ids revoked or rotated in this run or an earlier one, read from
    /// and written to `ledger`. Checked before the in-memory record, so a grant
    /// retired before a restart stays refused after it.
    private var retired: [String: CredentialGrantState] = [:]
    /// True when the attached ledger exists but could not be read: every grant is
    /// then refused as revoked (fail closed).
    private var ledgerUnreadable = false
    private var ledger: RevocationLedger?

    /// Only the broker creates the store it trusts. A store made through
    /// `init(grants:)` is inert: no broker call accepts it.
    internal init() {}

    /// Builds a detached store holding `grants`. The broker never reads it.
    public init(grants: [CredentialGrant]) {
        for grant in grants { self.grants[grant.id] = grant }
    }

    public func grant(id: String) -> CredentialGrant? {
        lock.lock(); defer { lock.unlock() }
        return grants[id]
    }

    /// SEC-11: attaches the on-disk revocation ledger and loads it. Later revokes and
    /// rotations are written to it (ids and states only, never a token).
    func attach(_ ledger: RevocationLedger) {
        let contents = ledger.load()
        lock.lock(); defer { lock.unlock() }
        self.ledger = ledger
        switch contents {
        case .unreadable:
            ledgerUnreadable = true
        case .entries(let states):
            ledgerUnreadable = false
            for (id, raw) in states {
                if let state = CredentialGrantState(rawValue: raw), state != .active { retired[id] = state }
            }
        }
    }

    /// The retired state of `id` from this run or the ledger, or `.revoked` for every
    /// id when the ledger is unreadable. Nil means not retired.
    func retiredState(id: String) -> CredentialGrantState? {
        lock.lock(); defer { lock.unlock() }
        if ledgerUnreadable { return .revoked }
        return retired[id]
    }

    /// Must be called with the lock held. The in-memory refusal stands even if the
    /// write fails; the failure only means a restart would forget it.
    private func retireLocked(_ id: String, as state: CredentialGrantState, now: Date) {
        retired[id] = state
        try? ledger?.record(id: id, state: state.rawValue, at: now)
    }

    public var allGrants: [CredentialGrant] {
        lock.lock(); defer { lock.unlock() }
        return grants.values.sorted { $0.issuedAt < $1.issuedAt }
    }

    /// Issues a new active grant and returns it.
    @discardableResult
    public func issue(
        subject: String,
        scopes: Set<String>,
        token: String,
        now: Date,
        lifetime: TimeInterval? = 3600
    ) -> CredentialGrant {
        lock.lock(); defer { lock.unlock() }
        return issueLocked(subject: subject, scopes: scopes, token: token, now: now, lifetime: lifetime)
    }

    /// Marks a grant revoked. The grant id stays, so a later use is refused with
    /// `CredentialBrokerError.revoked`, which names the id and not the token.
    @discardableResult
    public func revoke(id: String) -> CredentialGrant? {
        lock.lock(); defer { lock.unlock() }
        guard var grant = grants[id], grant.state == .active else { return nil }
        grant.state = .revoked
        grants[id] = grant
        retireLocked(id, as: .revoked, now: Date())
        return grant
    }

    /// Rotates a grant: the old one can no longer be used, and a new one is issued
    /// to the same subject with the same scopes. Any worker still holding the old
    /// token fails its next environment build. Retire and reissue happen under
    /// one lock, so no reader sees both grants active.
    public func rotate(
        id: String,
        token: String,
        now: Date,
        lifetime: TimeInterval? = 3600
    ) -> CredentialGrant? {
        lock.lock(); defer { lock.unlock() }
        guard let old = grants[id], old.state == .active, !old.isExpired(now: now) else { return nil }
        var retired = old
        retired.state = .rotated
        grants[id] = retired
        retireLocked(id, as: .rotated, now: now)
        return issueLocked(subject: old.subject, scopes: old.scopes, token: token, now: now, lifetime: lifetime)
    }

    private func issueLocked(
        subject: String,
        scopes: Set<String>,
        token: String,
        now: Date,
        lifetime: TimeInterval?
    ) -> CredentialGrant {
        let grant = CredentialGrant(
            subject: subject,
            scopes: scopes,
            token: token,
            issuedAt: now,
            expiresAt: lifetime.map { now.addingTimeInterval($0) }
        )
        grants[grant.id] = grant
        return grant
    }
}

// MARK: - Broker

public enum CredentialBrokerError: Error, Equatable, LocalizedError, Sendable {
    /// The grant was explicitly revoked.
    case revoked(grantID: String)
    /// The grant was replaced by a newer one.
    case rotated(grantID: String)
    /// The grant's lifetime ran out.
    case expired(grantID: String)
    /// A grant was handed to a worker whose policy has no GitHub access.
    case notPermitted(grantID: String)
    /// The grant was issued to a different worker than the one asking for it.
    case wrongSubject(grantID: String)
    /// The store has no such grant, or the presented copy does not match its record.
    case unknownGrant(grantID: String)

    public var errorDescription: String? {
        switch self {
        case .wrongSubject(let id):
            return "Grant \(id) was issued to a different agent and cannot be used here."
        case .unknownGrant(let id):
            return "Grant \(id) is not one the app issued. Ask for a new one."
        case .revoked(let id):
            return "The GitHub credential for this run was revoked (grant \(id)). Ask for a new one."
        case .rotated(let id):
            return "The GitHub credential for this run was replaced (grant \(id)). Ask for a new one."
        case .expired(let id):
            return "The GitHub credential for this run expired (grant \(id)). Ask for a new one."
        case .notPermitted(let id):
            return "Grant \(id) does not apply to this agent: GitHub access is off."
        }
    }
}

public enum CredentialBroker: Sendable {

    // MARK: The one grant store

    /// The only store the broker authorizes from. Issue, revoke and rotate go
    /// through it (directly or through the helpers below); `validate` and
    /// `workerEnvironment` take no store argument, so a caller cannot hand the
    /// broker a copied or seeded store of its own.
    public static let grants = CredentialGrantStore()

    /// SEC-11: attaches the on-disk revocation ledger to `grants`. Called once at
    /// launch through `LocalStateProtection.attachRevocationLedgers(root:)`.
    public static func attachLedger(_ ledger: RevocationLedger) {
        grants.attach(ledger)
    }

    /// Issues a grant in the broker's store.
    @discardableResult
    public static func issue(
        subject: String,
        scopes: Set<String>,
        token: String,
        now: Date = Date(),
        lifetime: TimeInterval? = 3600
    ) -> CredentialGrant {
        grants.issue(subject: subject, scopes: scopes, token: token, now: now, lifetime: lifetime)
    }

    /// Revokes a grant in the broker's store.
    @discardableResult
    public static func revoke(id: String) -> CredentialGrant? {
        grants.revoke(id: id)
    }

    /// Rotates a grant in the broker's store and returns its replacement.
    public static func rotate(
        id: String,
        token: String,
        now: Date = Date(),
        lifetime: TimeInterval? = 3600
    ) -> CredentialGrant? {
        grants.rotate(id: id, token: token, now: now, lifetime: lifetime)
    }

    // MARK: What is stripped

    /// Environment variables that would hand a worker the owner's GitHub tokens.
    /// The list is shared with `GitRunner`, so the app's own git runs and worker
    /// runs cannot drift apart.
    public static let tokenEnvironmentKeys: Set<String> = [
        "GH_TOKEN", "GITHUB_TOKEN",
        "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN",
    ]

    /// Environment variables that would redirect `gh` away from its own configuration
    /// at credentials of the owner's choosing. `gh` keeps its stored sign-ins in
    /// `hosts.yml` under its config folder, or in the macOS keychain under `gh:…`;
    /// the sandbox denies keychain reads, and the redirection variable is stripped
    /// here, so neither path reaches a worker through the environment.
    public static let keyringEnvironmentKeys: Set<String> = [
        "GH_CONFIG_DIR",
    ]

    /// Removes every token variable and keyring redirection from `environment`,
    /// whatever else it holds. Innocent variables pass through unchanged.
    public static func scrubbed(_ environment: [String: String]) -> [String: String] {
        let forbidden = tokenEnvironmentKeys.union(keyringEnvironmentKeys)
        return environment.filter { !forbidden.contains($0.key) }
    }

    // MARK: Grant validation

    /// Refuses a grant that may not be used and returns the store's own record of
    /// it. Called before any environment is built.
    ///
    /// The caller's copy is only used for its id and token: state, subject and
    /// expiry all come from the broker's own store, `grants`. A copy taken before
    /// a revoke or rotate still reads `.active`, but the store's record does not,
    /// so the stale copy is refused. A copy whose token differs from the record is
    /// treated as unknown. There is no store parameter: no other store is read.
    public static func validate(
        _ grant: CredentialGrant,
        worker: String,
        for policy: AgentToolPolicy,
        now: Date = Date()
    ) throws -> CredentialGrant {
        // SEC-11: a grant retired in this run or before a restart (from the ledger)
        // is refused first, whatever record or copy is presented.
        switch grants.retiredState(id: grant.id) {
        case .revoked: throw CredentialBrokerError.revoked(grantID: grant.id)
        case .rotated: throw CredentialBrokerError.rotated(grantID: grant.id)
        case .active, nil: break
        }
        guard let record = grants.grant(id: grant.id), record.token == grant.token else {
            throw CredentialBrokerError.unknownGrant(grantID: grant.id)
        }
        guard record.subject == worker else {
            throw CredentialBrokerError.wrongSubject(grantID: record.id)
        }
        switch record.state {
        case .revoked: throw CredentialBrokerError.revoked(grantID: record.id)
        case .rotated: throw CredentialBrokerError.rotated(grantID: record.id)
        case .active: break
        }
        if record.isExpired(now: now) { throw CredentialBrokerError.expired(grantID: record.id) }
        if !policy.grantsGitHub {
            throw CredentialBrokerError.notPermitted(grantID: record.id)
        }
        return record
    }

    // MARK: Worker environments

    /// The environment for one worker turn: the policy's values on top of the
    /// inherited ones, with the owner's token variables and gh keyring redirection
    /// stripped, and — only when `worker` holds a current grant in the broker's
    /// own store and the policy grants GitHub access — that grant's scoped token
    /// under `GH_TOKEN`.
    ///
    /// This is the only path that adds a token. An unknown grant, a grant issued
    /// to another worker, or a revoked, rotated, expired or inapplicable grant
    /// throws before anything is returned, even when the caller still holds an
    /// older `.active` copy, because the store's record is what gets checked.
    public static func workerEnvironment(
        for policy: AgentToolPolicy,
        worker: String,
        grant: CredentialGrant? = nil,
        inherited: [String: String] = [:],
        gitHubBin: String? = nil,
        now: Date = Date()
    ) throws -> [String: String] {
        // Validation happens first: nothing below runs for a dead or foreign grant.
        let record = try grant.map { try validate($0, worker: worker, for: policy, now: now) }
        var values = scrubbed(inherited)
        for (key, value) in policy.environment(gitHubBin: gitHubBin) { values[key] = value }
        if let record {
            values["GH_TOKEN"] = record.token
        }
        return values
    }

    /// A worker environment as `KEY=value` lines, sorted by key, safe to keep or
    /// show: token and keyring variables are replaced by `[redacted]` and every
    /// other value goes through the secret scan.
    public static func redactedSnapshot(of environment: [String: String]) -> String {
        let sensitive = tokenEnvironmentKeys.union(keyringEnvironmentKeys)
        return environment.sorted { $0.key < $1.key }.map { entry in
            sensitive.contains(entry.key) ? "\(entry.key)=[redacted]" : redacted("\(entry.key)=\(entry.value)")
        }.joined(separator: "\n")
    }

    // MARK: Secret scan

    /// Raw-credential shapes the scan looks for. Fixtures in
    /// `CredentialBrokerChecks.swift` use look-alike values, never real ones.
    private static let secretRules: [(name: String, pattern: String)] = [
        ("github-classic-token", #"\bgh[pousr]_[A-Za-z0-9]{16,}\b"#),
        ("github-fine-grained-token", #"\bgithub_pat_[A-Za-z0-9_]{22,}\b"#),
        ("url-credentials", #"://[^/\s:@]+:[^/\s@]+@"#),
        ("slack-token", #"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"#),
        ("aws-access-key", #"\bAKIA[0-9A-Z]{16}\b"#),
        ("api-key", #"\bsk-[A-Za-z0-9_-]{20,}\b"#),
        ("gh-keychain-service", #"\bgh:[A-Za-z0-9._-]{3,}\b"#),
        ("token-assignment", #"\b(?:GH_TOKEN|GITHUB_TOKEN|GH_ENTERPRISE_TOKEN|GITHUB_ENTERPRISE_TOKEN)\s*=\s*(?!\[redacted\])\S+"#),
    ]

    private static var compiledRules: [(name: String, regex: NSRegularExpression)] {
        secretRules.compactMap { rule in
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
            return (rule.name, regex)
        }
    }

    /// The kinds of raw credential `text` contains, by rule name. Empty means clean.
    public static func foundSecrets(in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return compiledRules
            .filter { $0.regex.firstMatch(in: text, range: range) != nil }
            .map(\.name)
    }

    /// `text` with every raw credential replaced by `[redacted]`. Used on prompts,
    /// log lines and environment snapshots before they are kept or shown.
    public static func redacted(_ text: String) -> String {
        var result = text
        for rule in compiledRules {
            result = rule.regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: "[redacted]"
            )
        }
        return result
    }
}

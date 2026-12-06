//
//  PolicySchema.swift
//  CommsDeckCore
//
//  The granular, default-deny permission schema (SEC-05). Every action an agent can
//  take names exactly one typed scope, and an action is allowed only when that scope
//  is granted by name. A missing scope, an unknown scope, an unknown action, a
//  wildcard, a differently-cased name or a document of an unknown version all deny.
//
//  This file only defines the schema and its fixtures. It is not wired into
//  enforcement yet; the action policy broker (SEC-07) is expected to call
//  `PolicySchema.decide(action:grant:)` before running any action.
//

import Foundation

/// One typed permission scope. The raw value is the exact, case-sensitive name a
/// policy document uses. There is no wildcard scope.
public enum PolicyScope: String, CaseIterable, Codable, Hashable, Sendable {
    /// Read files.
    case fileRead = "file.read"
    /// Create, edit or delete files.
    case fileWrite = "file.write"
    /// Run shell commands.
    case shell = "shell.exec"
    /// Reach the network.
    case network = "network.access"
    /// Read Git state: status, log, diff, branches.
    case gitRead = "git.read"
    /// Change the local repository: stage, commit, create a branch.
    case gitWrite = "git.write"
    /// Push to a remote.
    case gitPush = "git.push"
    /// Merge a branch or pull request.
    case gitMerge = "git.merge"
    /// Delete a branch, tag or remote ref.
    case gitDelete = "git.delete"
    /// Send messages to people or other agents.
    case messaging = "message.send"
    /// Read or write remembered facts across conversations.
    case memory = "memory.access"
    /// Start, follow up or close sub-agents.
    case delegation = "agent.delegate"
}

/// Every action the schema knows. Each one requires exactly one scope.
public enum PolicyAction: String, CaseIterable, Codable, Hashable, Sendable {
    case readFile = "file.read"
    case listDirectory = "file.list"
    case writeFile = "file.write"
    case deleteFile = "file.delete"
    case runCommand = "shell.run"
    case fetchURL = "network.fetch"
    case webSearch = "network.search"
    case gitStatus = "git.status"
    case gitLog = "git.log"
    case gitDiff = "git.diff"
    case gitStage = "git.stage"
    case gitCommit = "git.commit"
    case gitCreateBranch = "git.branch.create"
    case gitPush = "git.push"
    case gitMerge = "git.merge"
    case mergePullRequest = "github.pr.merge"
    case gitDeleteBranch = "git.branch.delete"
    case gitDeleteTag = "git.tag.delete"
    case gitDeleteRemoteRef = "git.remote.delete"
    case sendMessage = "message.send"
    case replyToNote = "message.reply"
    /// Take this seat's waiting notes (MCP `read_messages`).
    case readMessages = "message.read"
    /// Read seat availability, status and queue depth (MCP `team_status`).
    case readSeatStatus = "seat.status.read"
    /// Publish this seat's presence and status text (MCP `set_status`).
    case writeSeatStatus = "seat.status.write"
    case recallMemory = "memory.read"
    case saveMemory = "memory.write"
    case forgetMemory = "memory.delete"
    case startSubagent = "agent.start"
    case followUpSubagent = "agent.followup"
    case closeSubagent = "agent.close"

    /// The single scope this action needs.
    public var requiredScope: PolicyScope {
        switch self {
        case .readFile, .listDirectory: return .fileRead
        case .writeFile, .deleteFile: return .fileWrite
        case .runCommand: return .shell
        case .fetchURL, .webSearch: return .network
        case .gitStatus, .gitLog, .gitDiff: return .gitRead
        case .gitStage, .gitCommit, .gitCreateBranch: return .gitWrite
        case .gitPush: return .gitPush
        case .gitMerge, .mergePullRequest: return .gitMerge
        case .gitDeleteBranch, .gitDeleteTag, .gitDeleteRemoteRef: return .gitDelete
        case .sendMessage, .replyToNote, .readMessages, .readSeatStatus, .writeSeatStatus: return .messaging
        case .recallMemory, .saveMemory, .forgetMemory: return .memory
        case .startSubagent, .followUpSubagent, .closeSubagent: return .delegation
        }
    }
}

/// A set of granted scopes parsed from raw names. Names that are not an exact
/// `PolicyScope` raw value are kept in `unknown` and grant nothing.
public struct PolicyGrant: Equatable, Sendable {
    /// The scopes this grant allows.
    public let scopes: Set<PolicyScope>
    /// Raw names that matched no scope. They never allow anything.
    public let unknown: [String]

    /// Grants exactly `scopes`.
    public init(scopes: Set<PolicyScope>) {
        self.scopes = scopes
        self.unknown = []
    }

    /// Parses raw scope names exactly: no trimming, no case folding, no wildcards.
    public init(rawScopes: [String]) {
        var known = Set<PolicyScope>()
        var unknown: [String] = []
        for raw in rawScopes {
            if let scope = PolicyScope(rawValue: raw) {
                known.insert(scope)
            } else {
                unknown.append(raw)
            }
        }
        self.scopes = known
        self.unknown = unknown
    }

    /// The default: nothing granted.
    public static let none = PolicyGrant(scopes: [])
}

/// A versioned policy document as stored on disk. Only `currentVersion` is accepted;
/// any other version grants nothing.
public struct PolicyDocument: Codable, Equatable, Sendable {
    /// The only schema version this build understands.
    public static let currentVersion = 1

    public var version: Int
    public var scopes: [String]

    public init(version: Int = PolicyDocument.currentVersion, scopes: [String]) {
        self.version = version
        self.scopes = scopes
    }

    /// The grant this document gives. An unknown version gives `PolicyGrant.none`.
    public var grant: PolicyGrant {
        guard version == PolicyDocument.currentVersion else { return .none }
        return PolicyGrant(rawScopes: scopes)
    }
}

/// Why an action was denied.
public enum PolicyDenial: Equatable, Sendable {
    /// The action name is not a `PolicyAction`.
    case unknownAction(String)
    /// The required scope was not granted.
    case missingScope(PolicyScope)
    /// The required scope was not granted and the grant held only names the schema
    /// does not know; those were ignored.
    case unknownScope(required: PolicyScope, unknown: [String])
}

/// The outcome of one policy decision.
public enum PolicyDecision: Equatable, Sendable {
    case allow(PolicyScope)
    case deny(PolicyDenial)

    public var isAllowed: Bool {
        if case .allow = self { return true }
        return false
    }
}

/// The schema's decision function and fixtures.
public enum PolicySchema {
    /// Decides a typed action against a grant. Allows only when the action's
    /// required scope is in the grant; everything else denies.
    public static func decide(action: PolicyAction, grant: PolicyGrant) -> PolicyDecision {
        let required = action.requiredScope
        if grant.scopes.contains(required) {
            return .allow(required)
        }
        if !grant.unknown.isEmpty {
            return .deny(.unknownScope(required: required, unknown: grant.unknown))
        }
        return .deny(.missingScope(required))
    }

    /// Decides a raw action name against raw scope names. An unknown action denies
    /// before the grant is looked at.
    public static func decide(rawAction: String, rawScopes: [String]) -> PolicyDecision {
        guard let action = PolicyAction(rawValue: rawAction) else {
            return .deny(.unknownAction(rawAction))
        }
        return decide(action: action, grant: PolicyGrant(rawScopes: rawScopes))
    }

    /// The actions that need `scope`.
    public static func actions(requiring scope: PolicyScope) -> [PolicyAction] {
        PolicyAction.allCases.filter { $0.requiredScope == scope }
    }

    /// Every fixture: for each action, one allow (only its scope granted) and one
    /// deny (every other scope granted, its own missing), plus the shared denials.
    public static var fixtures: [PolicyFixture] {
        actionFixtures + edgeFixtures
    }

    /// One allow and one deny fixture per action.
    public static var actionFixtures: [PolicyFixture] {
        PolicyAction.allCases.flatMap { action -> [PolicyFixture] in
            let scope = action.requiredScope
            let others = PolicyScope.allCases.filter { $0 != scope }.map(\.rawValue)
            return [
                PolicyFixture(
                    name: "\(action.rawValue) allowed with \(scope.rawValue)",
                    action: action.rawValue,
                    scopes: [scope.rawValue],
                    expected: .allow(scope)),
                PolicyFixture(
                    name: "\(action.rawValue) denied without \(scope.rawValue)",
                    action: action.rawValue,
                    scopes: others,
                    expected: .deny(.missingScope(scope))),
            ]
        }
    }

    /// Unknown scope, unknown action, empty grant, wildcard and near-miss names.
    /// Each scope gets an unknown-scope fixture through its first action.
    public static var edgeFixtures: [PolicyFixture] {
        var list: [PolicyFixture] = []
        for scope in PolicyScope.allCases {
            guard let action = actions(requiring: scope).first else { continue }
            let unknownName = scope.rawValue + ".all"
            list.append(PolicyFixture(
                name: "\(action.rawValue) denied with only unknown scope \(unknownName)",
                action: action.rawValue,
                scopes: [unknownName],
                expected: .deny(.unknownScope(required: scope, unknown: [unknownName]))))
            list.append(PolicyFixture(
                name: "\(action.rawValue) denied with no scopes",
                action: action.rawValue,
                scopes: [],
                expected: .deny(.missingScope(scope))))
            let upper = scope.rawValue.uppercased()
            list.append(PolicyFixture(
                name: "\(action.rawValue) denied with differently-cased \(upper)",
                action: action.rawValue,
                scopes: [upper],
                expected: .deny(.unknownScope(required: scope, unknown: [upper]))))
        }
        list.append(PolicyFixture(
            name: "wildcard scope grants nothing",
            action: PolicyAction.gitPush.rawValue,
            scopes: ["*"],
            expected: .deny(.unknownScope(required: .gitPush, unknown: ["*"]))))
        list.append(PolicyFixture(
            name: "git.force-push is not a scope",
            action: PolicyAction.gitPush.rawValue,
            scopes: ["git.force-push"],
            expected: .deny(.unknownScope(required: .gitPush, unknown: ["git.force-push"]))))
        list.append(PolicyFixture(
            name: "padded scope name grants nothing",
            action: PolicyAction.runCommand.rawValue,
            scopes: [" shell.exec"],
            expected: .deny(.unknownScope(required: .shell, unknown: [" shell.exec"]))))
        list.append(PolicyFixture(
            name: "unknown action denied even with every scope",
            action: "git.force-push",
            scopes: PolicyScope.allCases.map(\.rawValue),
            expected: .deny(.unknownAction("git.force-push"))))
        list.append(PolicyFixture(
            name: "empty action name denied",
            action: "",
            scopes: PolicyScope.allCases.map(\.rawValue),
            expected: .deny(.unknownAction(""))))
        return list
    }
}

/// One worked example: a raw action and raw scopes, and the decision they must give.
public struct PolicyFixture: Equatable, Sendable {
    public let name: String
    public let action: String
    public let scopes: [String]
    public let expected: PolicyDecision

    public init(name: String, action: String, scopes: [String], expected: PolicyDecision) {
        self.name = name
        self.action = action
        self.scopes = scopes
        self.expected = expected
    }

    /// What the schema decides for this fixture.
    public var actual: PolicyDecision {
        PolicySchema.decide(rawAction: action, rawScopes: scopes)
    }
}

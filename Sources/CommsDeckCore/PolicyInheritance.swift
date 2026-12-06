//
//  PolicyInheritance.swift
//  CommsDeckCore
//
//  Permission inheritance for delegated agents (SEC-06). A child agent's effective
//  scopes are the intersection of three sets:
//
//    1. its parent's effective scopes,
//    2. the scopes the child asks for, and
//    3. the scopes the child's provider can actually enforce.
//
//  A nested child intersects with the child's effective scopes, never with the root
//  grant, so a scope dropped at any hop stays dropped for every hop below it. Scope
//  names that are not an exact `PolicyScope` (unknown, wildcard, mis-cased, padded)
//  grant nothing at any hop, and an unknown action is denied. Nothing here can make
//  a child's scopes larger than its parent's.
//
//  Built only on the typed scopes in `PolicySchema.swift`. The action policy broker
//  (SEC-07) decides every action against both the schema and this result. SEC-09 adds
//  a depth rule on top: only a depth-0 root may `agent.start` (see
//  `mayStartSubagent(atDepth:)`), so a child holding `agent.delegate` still cannot
//  start a grandchild. The fixtures below decide scopes only and do not apply it.
//

import Foundation

/// The effective permissions of one agent in a delegation chain, and what was
/// dropped when they were computed.
public struct PolicyInheritanceResult: Equatable, Sendable {
    /// The scopes this agent may use. Always a subset of its parent's `effective`.
    public let effective: Set<PolicyScope>
    /// Scopes the agent asked for that its parent did not hold. Never granted.
    public let elevated: Set<PolicyScope>
    /// Scopes the agent asked for that its parent held but its provider cannot
    /// enforce. Never granted.
    public let unenforceable: Set<PolicyScope>
    /// Raw names in the request that matched no scope. They grant nothing.
    public let unknown: [String]
    /// 0 for the root agent, 1 for a child, 2 for a nested child, and so on.
    public let depth: Int

    public init(
        effective: Set<PolicyScope>,
        elevated: Set<PolicyScope> = [],
        unenforceable: Set<PolicyScope> = [],
        unknown: [String] = [],
        depth: Int = 0
    ) {
        self.effective = effective
        self.elevated = elevated
        self.unenforceable = unenforceable
        self.unknown = unknown
        self.depth = depth
    }

    /// The effective scopes as a schema grant, so `PolicySchema.decide` gives the
    /// same allow/deny answer as `PolicyInheritance.decide`.
    public var grant: PolicyGrant { PolicyGrant(scopes: effective) }

    /// True when the request was granted exactly as asked: nothing elevated, nothing
    /// beyond the provider's limit, no unknown names.
    public var isExactGrant: Bool {
        elevated.isEmpty && unenforceable.isEmpty && unknown.isEmpty
    }

    /// The effective permissions of a child of this agent.
    public func child(requesting request: PolicyGrant, providerLimit: PolicyGrant) -> PolicyInheritanceResult {
        PolicyInheritance.inherit(parent: self, request: request, providerLimit: providerLimit)
    }

    /// The effective permissions of a child of this agent, from raw names.
    public func child(requesting rawRequest: [String], providerLimit rawLimit: [String]) -> PolicyInheritanceResult {
        child(requesting: PolicyGrant(rawScopes: rawRequest), providerLimit: PolicyGrant(rawScopes: rawLimit))
    }
}

/// Why an inherited action was denied.
public enum PolicyInheritanceDenial: Equatable, Sendable {
    /// The action name is not a `PolicyAction`.
    case unknownAction(String)
    /// The agent asked for the required scope but its parent did not hold it.
    case elevation(PolicyScope)
    /// The parent held the required scope but the agent's provider cannot enforce it.
    case providerLimit(PolicyScope)
    /// The required scope was not granted and the request held only names the
    /// schema does not know; those were ignored.
    case unknownScope(required: PolicyScope, unknown: [String])
    /// The agent did not ask for the required scope.
    case missingScope(PolicyScope)
}

/// The outcome of one decision against inherited permissions.
public enum PolicyInheritanceDecision: Equatable, Sendable {
    case allow(PolicyScope)
    case deny(PolicyInheritanceDenial)

    public var isAllowed: Bool {
        if case .allow = self { return true }
        return false
    }
}

/// Computes effective scopes down a delegation chain and decides actions against them.
public enum PolicyInheritance {
    /// The deepest agent that may start a sub-agent (SEC-09): only the root.
    public static let maxSubagentStartDepth = 0

    /// True when an agent at `depth` may run `agent.start`.
    public static func mayStartSubagent(atDepth depth: Int) -> Bool {
        depth <= maxSubagentStartDepth
    }

    /// The root agent's effective scopes: what it was granted, limited to what its
    /// provider can enforce. Unknown granted names are reported and grant nothing.
    public static func root(granted: PolicyGrant, providerLimit: PolicyGrant) -> PolicyInheritanceResult {
        let effective = granted.scopes.intersection(providerLimit.scopes)
        return PolicyInheritanceResult(
            effective: effective,
            elevated: [],
            unenforceable: granted.scopes.subtracting(providerLimit.scopes),
            unknown: granted.unknown,
            depth: 0)
    }

    /// The root agent's effective scopes, from raw names.
    public static func root(granted rawGranted: [String], providerLimit rawLimit: [String]) -> PolicyInheritanceResult {
        root(granted: PolicyGrant(rawScopes: rawGranted), providerLimit: PolicyGrant(rawScopes: rawLimit))
    }

    /// A child's effective scopes: parent effective ∩ request ∩ provider limit.
    /// Only the parent's *effective* scopes are used, so a nested child is bounded
    /// by its immediate parent, which is in turn bounded by its own parent.
    public static func inherit(
        parent: PolicyInheritanceResult,
        request: PolicyGrant,
        providerLimit: PolicyGrant
    ) -> PolicyInheritanceResult {
        let requested = request.scopes
        let effective = parent.effective
            .intersection(requested)
            .intersection(providerLimit.scopes)
        let elevated = requested.subtracting(parent.effective)
        let unenforceable = requested
            .intersection(parent.effective)
            .subtracting(providerLimit.scopes)
        return PolicyInheritanceResult(
            effective: effective,
            elevated: elevated,
            unenforceable: unenforceable,
            unknown: request.unknown,
            depth: parent.depth + 1)
    }

    /// Decides a typed action against an agent's effective scopes. Allows only when
    /// the action's required scope is effective; the denial says why it is not.
    public static func decide(action: PolicyAction, in result: PolicyInheritanceResult) -> PolicyInheritanceDecision {
        let required = action.requiredScope
        if result.effective.contains(required) {
            return .allow(required)
        }
        if result.elevated.contains(required) {
            return .deny(.elevation(required))
        }
        if result.unenforceable.contains(required) {
            return .deny(.providerLimit(required))
        }
        if !result.unknown.isEmpty {
            return .deny(.unknownScope(required: required, unknown: result.unknown))
        }
        return .deny(.missingScope(required))
    }

    /// Decides a raw action name. An unknown action (capability) denies before the
    /// scopes are looked at.
    public static func decide(rawAction: String, in result: PolicyInheritanceResult) -> PolicyInheritanceDecision {
        guard let action = PolicyAction(rawValue: rawAction) else {
            return .deny(.unknownAction(rawAction))
        }
        return decide(action: action, in: result)
    }

    /// Walks a chain: the first hop is the root grant, each later hop is a child of
    /// the one before. Returns one result per hop. An empty chain gives no results.
    public static func chain(_ hops: [PolicyInheritanceHop]) -> [PolicyInheritanceResult] {
        guard let first = hops.first else { return [] }
        var results = [root(granted: first.scopes, providerLimit: first.providerLimit)]
        for hop in hops.dropFirst() {
            let parent = results[results.count - 1]
            results.append(parent.child(requesting: hop.scopes, providerLimit: hop.providerLimit))
        }
        return results
    }
}

/// One hop in a delegation chain: the raw scope names granted (root) or requested
/// (child), and the raw names of the scopes that hop's provider can enforce.
public struct PolicyInheritanceHop: Equatable, Sendable {
    public let scopes: [String]
    public let providerLimit: [String]

    public init(scopes: [String], providerLimit: [String] = PolicyScope.allCases.map(\.rawValue)) {
        self.scopes = scopes
        self.providerLimit = providerLimit
    }
}

/// One worked example: a delegation chain, an action decided by the last hop, the
/// decision it must give and the effective scopes the last hop must end with.
public struct PolicyInheritanceFixture: Equatable, Sendable {
    public let name: String
    public let hops: [PolicyInheritanceHop]
    public let action: String
    public let expected: PolicyInheritanceDecision
    public let expectedEffective: Set<PolicyScope>

    public init(
        name: String,
        hops: [PolicyInheritanceHop],
        action: String,
        expected: PolicyInheritanceDecision,
        expectedEffective: Set<PolicyScope>
    ) {
        self.name = name
        self.hops = hops
        self.action = action
        self.expected = expected
        self.expectedEffective = expectedEffective
    }

    /// The results for every hop.
    public var results: [PolicyInheritanceResult] { PolicyInheritance.chain(hops) }

    /// The last hop's result. An empty chain yields an empty grant at depth 0.
    public var last: PolicyInheritanceResult {
        results.last ?? PolicyInheritanceResult(effective: [])
    }

    /// What inheritance decides for the last hop.
    public var actual: PolicyInheritanceDecision {
        PolicyInheritance.decide(rawAction: action, in: last)
    }
}

extension PolicyInheritance {
    private static var allNames: [String] { PolicyScope.allCases.map(\.rawValue) }

    /// Every fixture.
    public static var fixtures: [PolicyInheritanceFixture] {
        elevationFixtures + nestedElevationFixtures + unknownFixtures + equalGrantFixtures + providerLimitFixtures
    }

    /// A child asks for a scope its parent lacks. One per scope, plus a named case.
    public static var elevationFixtures: [PolicyInheritanceFixture] {
        var list: [PolicyInheritanceFixture] = [
            PolicyInheritanceFixture(
                name: "child cannot elevate file.read parent to git.push",
                hops: [
                    PolicyInheritanceHop(scopes: ["file.read"]),
                    PolicyInheritanceHop(scopes: ["file.read", "git.push"]),
                ],
                action: PolicyAction.gitPush.rawValue,
                expected: .deny(.elevation(.gitPush)),
                expectedEffective: [.fileRead]),
        ]
        for scope in PolicyScope.allCases {
            guard let action = PolicySchema.actions(requiring: scope).first else { continue }
            let others = PolicyScope.allCases.filter { $0 != scope }
            list.append(PolicyInheritanceFixture(
                name: "child cannot elevate to \(scope.rawValue) when parent holds every other scope",
                hops: [
                    PolicyInheritanceHop(scopes: others.map(\.rawValue)),
                    PolicyInheritanceHop(scopes: allNames),
                ],
                action: action.rawValue,
                expected: .deny(.elevation(scope)),
                expectedEffective: Set(others)))
        }
        return list
    }

    /// A nested child asks for a scope the root holds but the child dropped, or one
    /// nobody above it holds. One per scope, plus named cases.
    public static var nestedElevationFixtures: [PolicyInheritanceFixture] {
        var list: [PolicyInheritanceFixture] = [
            PolicyInheritanceFixture(
                name: "nested child cannot regain shell.exec its parent dropped",
                hops: [
                    PolicyInheritanceHop(scopes: ["file.read", "shell.exec", "agent.delegate"]),
                    PolicyInheritanceHop(scopes: ["file.read", "agent.delegate"]),
                    PolicyInheritanceHop(scopes: ["file.read", "shell.exec"]),
                ],
                action: PolicyAction.runCommand.rawValue,
                expected: .deny(.elevation(.shell)),
                expectedEffective: [.fileRead]),
            PolicyInheritanceFixture(
                name: "nested child cannot gain git.push nobody above it holds",
                hops: [
                    PolicyInheritanceHop(scopes: ["git.read", "agent.delegate"]),
                    PolicyInheritanceHop(scopes: ["git.read", "agent.delegate"]),
                    PolicyInheritanceHop(scopes: ["git.read", "git.push"]),
                ],
                action: PolicyAction.gitPush.rawValue,
                expected: .deny(.elevation(.gitPush)),
                expectedEffective: [.gitRead]),
            PolicyInheritanceFixture(
                name: "nested child cannot regain a scope its parent's provider could not enforce",
                hops: [
                    PolicyInheritanceHop(scopes: ["file.read", "network.access"]),
                    PolicyInheritanceHop(scopes: ["file.read", "network.access"], providerLimit: ["file.read"]),
                    PolicyInheritanceHop(scopes: ["file.read", "network.access"]),
                ],
                action: PolicyAction.fetchURL.rawValue,
                expected: .deny(.elevation(.network)),
                expectedEffective: [.fileRead]),
        ]
        for scope in PolicyScope.allCases {
            guard let action = PolicySchema.actions(requiring: scope).first else { continue }
            let others = PolicyScope.allCases.filter { $0 != scope }
            list.append(PolicyInheritanceFixture(
                name: "nested child cannot regain \(scope.rawValue) dropped by its parent",
                hops: [
                    PolicyInheritanceHop(scopes: allNames),
                    PolicyInheritanceHop(scopes: others.map(\.rawValue)),
                    PolicyInheritanceHop(scopes: allNames),
                ],
                action: action.rawValue,
                expected: .deny(.elevation(scope)),
                expectedEffective: Set(others)))
        }
        return list
    }

    /// Unknown, wildcard, mis-cased and padded scope names, and unknown actions.
    public static var unknownFixtures: [PolicyInheritanceFixture] {
        let everything = PolicyInheritanceHop(scopes: allNames)
        return [
            PolicyInheritanceFixture(
                name: "child asking only for an unknown scope gets nothing",
                hops: [everything, PolicyInheritanceHop(scopes: ["git.force-push"])],
                action: PolicyAction.gitPush.rawValue,
                expected: .deny(.unknownScope(required: .gitPush, unknown: ["git.force-push"])),
                expectedEffective: []),
            PolicyInheritanceFixture(
                name: "child asking for the wildcard gets nothing",
                hops: [everything, PolicyInheritanceHop(scopes: ["*"])],
                action: PolicyAction.runCommand.rawValue,
                expected: .deny(.unknownScope(required: .shell, unknown: ["*"])),
                expectedEffective: []),
            PolicyInheritanceFixture(
                name: "child asking for a mis-cased scope gets nothing",
                hops: [everything, PolicyInheritanceHop(scopes: ["FILE.WRITE"])],
                action: PolicyAction.writeFile.rawValue,
                expected: .deny(.unknownScope(required: .fileWrite, unknown: ["FILE.WRITE"])),
                expectedEffective: []),
            PolicyInheritanceFixture(
                name: "nested child asking for a padded scope gets nothing",
                hops: [everything, everything, PolicyInheritanceHop(scopes: [" shell.exec"])],
                action: PolicyAction.runCommand.rawValue,
                expected: .deny(.unknownScope(required: .shell, unknown: [" shell.exec"])),
                expectedEffective: []),
            PolicyInheritanceFixture(
                name: "unknown root scope is never inherited",
                hops: [
                    PolicyInheritanceHop(scopes: ["file.read", "*"]),
                    PolicyInheritanceHop(scopes: ["file.read", "*"]),
                ],
                action: PolicyAction.writeFile.rawValue,
                expected: .deny(.unknownScope(required: .fileWrite, unknown: ["*"])),
                expectedEffective: [.fileRead]),
            PolicyInheritanceFixture(
                name: "unknown provider limit name enforces nothing",
                hops: [everything, PolicyInheritanceHop(scopes: ["shell.exec"], providerLimit: ["shell.exec.all"])],
                action: PolicyAction.runCommand.rawValue,
                expected: .deny(.providerLimit(.shell)),
                expectedEffective: []),
            PolicyInheritanceFixture(
                name: "child: unknown capability denied even with every scope",
                hops: [everything, everything],
                action: "git.force-push",
                expected: .deny(.unknownAction("git.force-push")),
                expectedEffective: Set(PolicyScope.allCases)),
            PolicyInheritanceFixture(
                name: "nested child: unknown capability denied even with every scope",
                hops: [everything, everything, everything],
                action: "agent.spawn-root",
                expected: .deny(.unknownAction("agent.spawn-root")),
                expectedEffective: Set(PolicyScope.allCases)),
            PolicyInheritanceFixture(
                name: "nested child: empty capability name denied",
                hops: [everything, everything, everything],
                action: "",
                expected: .deny(.unknownAction("")),
                expectedEffective: Set(PolicyScope.allCases)),
        ]
    }

    /// A child or nested child asking for exactly, or less than, what its parent has
    /// is granted exactly that.
    public static var equalGrantFixtures: [PolicyInheritanceFixture] {
        let pair = ["file.read", "git.read"]
        var list: [PolicyInheritanceFixture] = [
            PolicyInheritanceFixture(
                name: "child asking for exactly its parent's scopes is allowed",
                hops: [PolicyInheritanceHop(scopes: pair), PolicyInheritanceHop(scopes: pair)],
                action: PolicyAction.readFile.rawValue,
                expected: .allow(.fileRead),
                expectedEffective: [.fileRead, .gitRead]),
            PolicyInheritanceFixture(
                name: "nested child asking for exactly its parent's scopes is allowed",
                hops: [
                    PolicyInheritanceHop(scopes: pair),
                    PolicyInheritanceHop(scopes: pair),
                    PolicyInheritanceHop(scopes: pair),
                ],
                action: PolicyAction.gitStatus.rawValue,
                expected: .allow(.gitRead),
                expectedEffective: [.fileRead, .gitRead]),
            PolicyInheritanceFixture(
                name: "child asking for less than its parent gets only what it asked for",
                hops: [PolicyInheritanceHop(scopes: allNames), PolicyInheritanceHop(scopes: ["git.read"])],
                action: PolicyAction.gitDiff.rawValue,
                expected: .allow(.gitRead),
                expectedEffective: [.gitRead]),
            PolicyInheritanceFixture(
                name: "child does not get a parent scope it did not ask for",
                hops: [PolicyInheritanceHop(scopes: allNames), PolicyInheritanceHop(scopes: ["git.read"])],
                action: PolicyAction.gitPush.rawValue,
                expected: .deny(.missingScope(.gitPush)),
                expectedEffective: [.gitRead]),
        ]
        for scope in PolicyScope.allCases {
            guard let action = PolicySchema.actions(requiring: scope).first else { continue }
            list.append(PolicyInheritanceFixture(
                name: "nested child holding only \(scope.rawValue) all the way down is allowed",
                hops: [
                    PolicyInheritanceHop(scopes: [scope.rawValue]),
                    PolicyInheritanceHop(scopes: [scope.rawValue]),
                    PolicyInheritanceHop(scopes: [scope.rawValue]),
                ],
                action: action.rawValue,
                expected: .allow(scope),
                expectedEffective: [scope]))
        }
        return list
    }

    /// The provider's enforcement limit narrows the grant at the root and at a child.
    public static var providerLimitFixtures: [PolicyInheritanceFixture] {
        [
            PolicyInheritanceFixture(
                name: "child's provider cannot enforce shell.exec so it is not granted",
                hops: [
                    PolicyInheritanceHop(scopes: allNames),
                    PolicyInheritanceHop(
                        scopes: ["file.read", "shell.exec"],
                        providerLimit: allNames.filter { $0 != PolicyScope.shell.rawValue }),
                ],
                action: PolicyAction.runCommand.rawValue,
                expected: .deny(.providerLimit(.shell)),
                expectedEffective: [.fileRead]),
            PolicyInheritanceFixture(
                name: "root's provider limit bounds every child",
                hops: [
                    PolicyInheritanceHop(scopes: allNames, providerLimit: ["file.read", "agent.delegate"]),
                    PolicyInheritanceHop(scopes: ["file.read", "file.write"]),
                ],
                action: PolicyAction.writeFile.rawValue,
                expected: .deny(.elevation(.fileWrite)),
                expectedEffective: [.fileRead]),
        ]
    }
}

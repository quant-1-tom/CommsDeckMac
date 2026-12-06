//
//  PolicyInheritanceChecks.swift
//  CommsDeckSelfTest
//
//  Worked examples for permission inheritance (SEC-06). A child and a nested child
//  can never hold a scope their parent does not; unknown scopes and unknown actions
//  deny; asking for exactly the parent's scopes is allowed. Pure code: no files, no
//  network, no model calls.
//
//  Not yet listed in main.swift; add `policyInheritanceChecks` there to run them.
//

import CommsDeckCore
import Foundation

/// Scope sets used for the exhaustive subset checks: empty, everything, each single
/// scope and each scope's complement.
private let inheritanceSampleSets: [Set<PolicyScope>] = {
    let all = Set(PolicyScope.allCases)
    var sets: [Set<PolicyScope>] = [[], all]
    for scope in PolicyScope.allCases {
        sets.append([scope])
        sets.append(all.subtracting([scope]))
    }
    return sets
}()

private func inheritanceNames(_ scopes: Set<PolicyScope>) -> [String] {
    scopes.map(\.rawValue).sorted()
}

let policyInheritanceChecks: [Check] = [
    Check(name: "policy inheritance: every fixture gives its expected decision and effective scopes") {
        let fixtures = PolicyInheritance.fixtures
        try expect(!fixtures.isEmpty, "inheritance has fixtures")
        for fixture in fixtures {
            try expectEqual(fixture.actual, fixture.expected, "fixture \"\(fixture.name)\"")
            try expectEqual(fixture.last.effective, fixture.expectedEffective,
                            "fixture \"\(fixture.name)\" effective scopes")
        }
    },

    Check(name: "policy inheritance: fixture names are unique") {
        let fixtureNames = PolicyInheritance.fixtures.map(\.name)
        try expectEqual(Set(fixtureNames).count, fixtureNames.count, "fixture names are unique")
    },

    Check(name: "policy inheritance: fixtures cover elevation, nested elevation, unknown and equal grant") {
        let fixtures = PolicyInheritance.fixtures
        func isElevation(_ decision: PolicyInheritanceDecision) -> Bool {
            if case .deny(.elevation) = decision { return true }
            return false
        }
        func isUnknownScope(_ decision: PolicyInheritanceDecision) -> Bool {
            if case .deny(.unknownScope) = decision { return true }
            return false
        }
        func isUnknownAction(_ decision: PolicyInheritanceDecision) -> Bool {
            if case .deny(.unknownAction) = decision { return true }
            return false
        }
        for scope in PolicyScope.allCases {
            let mine = fixtures.filter { $0.expected == .deny(.elevation(scope)) }
            try expect(mine.contains { $0.hops.count == 2 }, "\(scope.rawValue) has a child elevation fixture")
            try expect(mine.contains { $0.hops.count == 3 }, "\(scope.rawValue) has a nested elevation fixture")
            try expect(fixtures.contains { $0.expected == .allow(scope) && $0.hops.count >= 3 },
                       "\(scope.rawValue) has a nested allow fixture")
        }
        try expect(fixtures.contains { isElevation($0.expected) && $0.hops.count == 2 }, "child elevation covered")
        try expect(fixtures.contains { isElevation($0.expected) && $0.hops.count == 3 }, "nested elevation covered")
        try expect(fixtures.contains { isUnknownScope($0.expected) && $0.hops.count == 2 }, "child unknown scope covered")
        try expect(fixtures.contains { isUnknownScope($0.expected) && $0.hops.count == 3 }, "nested unknown scope covered")
        try expect(fixtures.contains { isUnknownAction($0.expected) && $0.hops.count == 2 }, "child unknown action covered")
        try expect(fixtures.contains { isUnknownAction($0.expected) && $0.hops.count == 3 }, "nested unknown action covered")
        func isEqualGrantAllowed(_ fixture: PolicyInheritanceFixture) -> Bool {
            guard fixture.expected.isAllowed, fixture.last.isExactGrant, fixture.hops.count >= 2 else { return false }
            let child: [String] = fixture.hops[fixture.hops.count - 1].scopes
            let parent: [String] = fixture.hops[fixture.hops.count - 2].scopes
            return child == parent
        }
        try expect(fixtures.contains(where: isEqualGrantAllowed), "an equal grant is allowed")
    },

    Check(name: "policy inheritance: a child's effective scopes are exactly parent ∩ request ∩ provider limit") {
        for parentScopes in inheritanceSampleSets {
            let parent = PolicyInheritance.root(granted: inheritanceNames(parentScopes), providerLimit: inheritanceNames(Set(PolicyScope.allCases)))
            for request in inheritanceSampleSets {
                for limit in inheritanceSampleSets {
                    let child = parent.child(requesting: inheritanceNames(request), providerLimit: inheritanceNames(limit))
                    let expected = parentScopes.intersection(request).intersection(limit)
                    try expectEqual(child.effective, expected, "parent \(inheritanceNames(parentScopes)) request \(inheritanceNames(request)) limit \(inheritanceNames(limit))")
                    try expect(child.effective.isSubset(of: parent.effective), "child never exceeds parent")
                    try expectEqual(child.elevated, request.subtracting(parentScopes), "elevated scopes are reported")
                    try expectEqual(child.depth, 1, "child depth")
                }
            }
        }
    },

    Check(name: "policy inheritance: a nested child never exceeds its parent or the root") {
        let all = inheritanceNames(Set(PolicyScope.allCases))
        for rootScopes in inheritanceSampleSets {
            let root = PolicyInheritance.root(granted: inheritanceNames(rootScopes), providerLimit: all)
            for childRequest in inheritanceSampleSets {
                let child = root.child(requesting: inheritanceNames(childRequest), providerLimit: all)
                for nestedRequest in inheritanceSampleSets {
                    let nested = child.child(requesting: inheritanceNames(nestedRequest), providerLimit: all)
                    try expect(nested.effective.isSubset(of: child.effective), "nested ⊆ child")
                    try expect(nested.effective.isSubset(of: root.effective), "nested ⊆ root")
                    try expectEqual(nested.effective, child.effective.intersection(nestedRequest),
                                    "nested intersects with the child's effective scopes")
                    try expectEqual(nested.depth, 2, "nested depth")
                    for action in PolicyAction.allCases where !child.effective.contains(action.requiredScope) {
                        try expect(!PolicyInheritance.decide(action: action, in: nested).isAllowed,
                                   "\(action.rawValue) denied to nested child when its parent lacks it")
                    }
                }
            }
        }
    },

    Check(name: "policy inheritance: decisions agree with the schema on the effective grant") {
        for fixture in PolicyInheritance.fixtures {
            for result in fixture.results {
                for action in PolicyAction.allCases {
                    try expectEqual(PolicyInheritance.decide(action: action, in: result).isAllowed,
                                    PolicySchema.decide(action: action, grant: result.grant).isAllowed,
                                    "\(fixture.name) depth \(result.depth) \(action.rawValue)")
                }
            }
        }
    },

    Check(name: "policy inheritance: unknown scopes grant nothing at any depth") {
        let unknownNames = ["*", "git.force-push", "FILE.READ", " shell.exec", "shell.exec ", "network.access.all", ""]
        let all = inheritanceNames(Set(PolicyScope.allCases))
        let root = PolicyInheritance.root(granted: all, providerLimit: all)
        let child = root.child(requesting: unknownNames, providerLimit: all)
        try expectEqual(child.effective, [], "child asking only for unknown names gets nothing")
        try expectEqual(child.unknown, unknownNames, "unknown names are reported")
        let nested = child.child(requesting: all + unknownNames, providerLimit: all)
        try expectEqual(nested.effective, [], "nested child of an empty child gets nothing")
        let limited = root.child(requesting: all, providerLimit: unknownNames)
        try expectEqual(limited.effective, [], "a provider limit of unknown names enforces nothing")
        let unknownRoot = PolicyInheritance.root(granted: unknownNames, providerLimit: all)
        try expectEqual(unknownRoot.effective, [], "a root of unknown names holds nothing")
    },

    Check(name: "policy inheritance: unknown actions deny at every depth") {
        let all = inheritanceNames(Set(PolicyScope.allCases))
        let root = PolicyInheritance.root(granted: all, providerLimit: all)
        let child = root.child(requesting: all, providerLimit: all)
        let nested = child.child(requesting: all, providerLimit: all)
        for result in [root, child, nested] {
            for raw in ["git.force-push", "", "*", "FILE.READ", "shell.run ", "agent.spawn-root"] {
                try expectEqual(PolicyInheritance.decide(rawAction: raw, in: result), .deny(.unknownAction(raw)),
                                "depth \(result.depth) action \"\(raw)\"")
            }
        }
    },

    Check(name: "policy inheritance: an equal grant passes through unchanged") {
        let all = inheritanceNames(Set(PolicyScope.allCases))
        for scopes in inheritanceSampleSets {
            let root = PolicyInheritance.root(granted: inheritanceNames(scopes), providerLimit: all)
            let child = root.child(requesting: inheritanceNames(scopes), providerLimit: all)
            let nested = child.child(requesting: inheritanceNames(scopes), providerLimit: all)
            try expectEqual(child.effective, scopes, "child equal grant \(inheritanceNames(scopes))")
            try expectEqual(nested.effective, scopes, "nested equal grant \(inheritanceNames(scopes))")
            try expect(child.isExactGrant && nested.isExactGrant, "equal grant is exact")
        }
    },

    Check(name: "policy inheritance: an empty chain grants nothing") {
        try expectEqual(PolicyInheritance.chain([]), [], "no hops, no results")
    },
]

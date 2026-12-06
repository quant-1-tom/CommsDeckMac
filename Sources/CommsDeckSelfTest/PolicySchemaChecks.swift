//
//  PolicySchemaChecks.swift
//  CommsDeckSelfTest
//
//  Worked examples for the default-deny policy schema (SEC-05). Every fixture must
//  give its expected decision, every action and every scope must have an allow and a
//  deny fixture, and missing, unknown, wildcard or mis-cased scopes must deny.
//  Pure code: no files, no network, no model calls.
//

import CommsDeckCore
import Foundation

let policySchemaChecks: [Check] = [
    Check(name: "policy schema: every fixture gives its expected decision") {
        let fixtures = PolicySchema.fixtures
        try expect(!fixtures.isEmpty, "the schema has fixtures")
        for fixture in fixtures {
            try expectEqual(fixture.actual, fixture.expected, "fixture \"\(fixture.name)\"")
        }
    },

    Check(name: "policy schema: every action has an allow fixture and a deny fixture") {
        let fixtures = PolicySchema.fixtures
        for action in PolicyAction.allCases {
            let mine = fixtures.filter { $0.action == action.rawValue }
            try expect(mine.contains { $0.expected.isAllowed }, "\(action.rawValue) has an allow fixture")
            try expect(mine.contains { !$0.expected.isAllowed }, "\(action.rawValue) has a deny fixture")
        }
    },

    Check(name: "policy schema: every scope has allow, missing, unknown and empty fixtures") {
        let fixtures = PolicySchema.fixtures
        for scope in PolicyScope.allCases {
            let names = Set(PolicySchema.actions(requiring: scope).map(\.rawValue))
            try expect(!names.isEmpty, "\(scope.rawValue) is needed by at least one action")
            let mine = fixtures.filter { names.contains($0.action) }
            try expect(mine.contains { $0.expected == .allow(scope) }, "\(scope.rawValue) has an allow fixture")
            try expect(mine.contains { $0.expected == .deny(.missingScope(scope)) && !$0.scopes.isEmpty },
                       "\(scope.rawValue) has a missing-scope deny fixture with other scopes granted")
            try expect(mine.contains { $0.expected == .deny(.missingScope(scope)) && $0.scopes.isEmpty },
                       "\(scope.rawValue) has an empty-grant deny fixture")
            try expect(mine.contains {
                if case .deny(.unknownScope(let required, _)) = $0.expected { return required == scope }
                return false
            }, "\(scope.rawValue) has an unknown-scope deny fixture")
        }
    },

    Check(name: "policy schema: the required scope is the only one that allows an action") {
        for action in PolicyAction.allCases {
            for scope in PolicyScope.allCases {
                let decision = PolicySchema.decide(action: action, grant: PolicyGrant(scopes: [scope]))
                try expectEqual(decision.isAllowed, scope == action.requiredScope,
                                "\(action.rawValue) under only \(scope.rawValue)")
            }
        }
    },

    Check(name: "policy schema: nothing granted denies every action") {
        for action in PolicyAction.allCases {
            try expectEqual(PolicySchema.decide(action: action, grant: .none),
                            .deny(.missingScope(action.requiredScope)), "\(action.rawValue) with no grant")
        }
    },

    Check(name: "policy schema: unknown scope names grant nothing and are reported") {
        let grant = PolicyGrant(rawScopes: ["*", "git.force-push", "FILE.READ", "file.read ", "file.read"])
        try expectEqual(grant.scopes, [.fileRead], "only the exact name is known")
        try expectEqual(grant.unknown, ["*", "git.force-push", "FILE.READ", "file.read "], "the rest are unknown")
        try expectEqual(PolicySchema.decide(action: .readFile, grant: grant), .allow(.fileRead),
                        "a known scope still allows next to unknown names")
        try expectEqual(PolicySchema.decide(action: .gitPush, grant: grant),
                        .deny(.unknownScope(required: .gitPush, unknown: grant.unknown)),
                        "unknown names do not stand in for git.push")
    },

    Check(name: "policy schema: unknown actions deny even with every scope") {
        let all = PolicyScope.allCases.map(\.rawValue)
        for raw in ["git.force-push", "", "*", "FILE.READ", "shell.run "] {
            try expectEqual(PolicySchema.decide(rawAction: raw, rawScopes: all), .deny(.unknownAction(raw)),
                            "action \"\(raw)\"")
        }
    },

    Check(name: "policy schema: a document of another version grants nothing") {
        let all = PolicyScope.allCases.map(\.rawValue)
        let current = PolicyDocument(scopes: all)
        try expectEqual(current.grant.scopes, Set(PolicyScope.allCases), "current version grants its scopes")
        for version in [0, PolicyDocument.currentVersion + 1, -1] {
            let other = PolicyDocument(version: version, scopes: all)
            try expectEqual(other.grant, PolicyGrant.none, "version \(version) grants nothing")
        }
        let data = try JSONEncoder().encode(current)
        try expectEqual(try JSONDecoder().decode(PolicyDocument.self, from: data), current, "documents round-trip")
    },

    Check(name: "policy schema: scope and action names are unique and exact") {
        let scopeNames = PolicyScope.allCases.map(\.rawValue)
        try expectEqual(Set(scopeNames).count, scopeNames.count, "scope names are unique")
        let actionNames = PolicyAction.allCases.map(\.rawValue)
        try expectEqual(Set(actionNames).count, actionNames.count, "action names are unique")
        for name in scopeNames + actionNames {
            try expect(name == name.lowercased() && !name.contains("*") && !name.contains(" "),
                       "\"\(name)\" is lowercase with no wildcard or space")
        }
    },
]

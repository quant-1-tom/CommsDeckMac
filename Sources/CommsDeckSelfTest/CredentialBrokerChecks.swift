//
//  CredentialBrokerChecks.swift
//  CommsDeckSelfTest
//
//  SEC-04: a worker's environment carries no owner token or gh keyring path, a
//  revoked, rotated or expired grant is refused before any environment is built,
//  and the secret scan keeps prompts, logs and environment snapshots free of raw
//  credentials. Every fixture value is a look-alike, never a real credential.
//

import CommsDeckCore
import Foundation

// Fixture look-alikes. None of these is a live credential.
private let ownerClassicToken = "ghp_EXAMPLEowner000000000000000000001"
private let ownerFineGrainedToken = "github_pat_EXAMPLEowner0000000000000_XXXX1"
private let scopedToken = "ghp_EXAMPLEscoped0000000000000000000002"
private let rotatedToken = "ghp_EXAMPLErotated000000000000000000003"

let credentialBrokerChecks: [Check] = [

    Check(name: "credential broker: a worker's environment carries no owner token or gh keyring path") {
        var poisoned = ["HOME": "/Users/tester", "LANG": "en_GB.UTF-8"]
        poisoned["GH_TOKEN"] = ownerClassicToken
        poisoned["GITHUB_TOKEN"] = ownerFineGrainedToken
        poisoned["GH_ENTERPRISE_TOKEN"] = "ghu_EXAMPLEowner00000000000000000004"
        poisoned["GITHUB_ENTERPRISE_TOKEN"] = "ghp_EXAMPLEowner000000000000000000005"
        poisoned["GH_CONFIG_DIR"] = "/Users/tester/.config/gh"

        let policy = AgentToolPolicy(enabled: [.githubAccess, .runCommands])
        let environment = try CredentialBroker.workerEnvironment(
            for: policy, worker: "grok", inherited: poisoned, gitHubBin: "/app/github/bin")
        for key in CredentialBroker.tokenEnvironmentKeys.union(CredentialBroker.keyringEnvironmentKeys) {
            try expect(environment[key] == nil, "\(key) is stripped from the worker environment: \(environment)")
        }
        try expect(environment["HOME"] == "/Users/tester", "innocent variables pass through: \(environment)")
        try expect(environment["PATH"]?.hasPrefix("/app/github/bin:") == true,
                   "a GitHub worker still gets gh's folder first: \(environment["PATH"] ?? "none")")

        // The scrub alone is enough, whatever a caller merged in first.
        let bare = CredentialBroker.scrubbed(poisoned)
        try expectEqual(Set(bare.keys), Set(["HOME", "LANG"]), "scrub keeps only the innocent variables: \(bare)")
    },

    Check(name: "credential broker: an agent's own environment never gains a token variable") {
        let on = AgentToolPolicy(enabled: [.githubAccess]).environment(gitHubBin: "/app/github/bin")
        try expect(on["GH_TOKEN"] == nil && on["GITHUB_TOKEN"] == nil, "no token without a grant: \(on)")
        try expect(on["GH_CONFIG_DIR"] == nil, "no keyring redirection: \(on)")
        let off = AgentToolPolicy(enabled: [.runCommands]).environment(gitHubBin: "/app/github/bin")
        try expect(off["PATH"] == nil && off["GH_TOKEN"] == nil, "no gh and no token without GitHub access: \(off)")
        try expectEqual(AgentToolPolicy.allOff.environment().count, 2, "an unauthorized worker gets almost nothing: \(AgentToolPolicy.allOff.environment())")
    },

    Check(name: "credential broker: a granted GitHub worker receives only the scoped token") {
        let grant = CredentialBroker.issue(subject: "grok", scopes: ["repo:read", "repo:write"], token: scopedToken,
                                now: Date(timeIntervalSince1970: 1_000_000), lifetime: 3600)
        let later = Date(timeIntervalSince1970: 1_000_010)
        let policy = AgentToolPolicy(enabled: [.githubAccess])
        let environment = try CredentialBroker.workerEnvironment(
            for: policy, worker: "grok", grant: grant,
            inherited: ["GITHUB_TOKEN": ownerFineGrainedToken, "GH_TOKEN": ownerClassicToken],
            gitHubBin: "/app/github/bin", now: later)
        try expectEqual(environment["GH_TOKEN"] ?? "", scopedToken, "the scoped token is the only GH_TOKEN: \(environment["GH_TOKEN"] ?? "none")")
        try expect(!environment.values.contains(ownerClassicToken) && !environment.values.contains(ownerFineGrainedToken),
                   "no owner token value anywhere in the environment: \(environment)")
        try expectEqual(environment.keys.filter { $0.hasSuffix("_TOKEN") }.count, 1,
                        "exactly one token variable: \(environment.keys.sorted())")

        // The policy path never adds a token; only the broker does, and it throws.
        let throughPolicy = policy.environment(gitHubBin: "/app/github/bin")
        try expect(throughPolicy["GH_TOKEN"] == nil, "the policy environment adds no token: \(throughPolicy)")
    },

    Check(name: "credential broker: a grant issued to another worker is refused") {
        let grant = CredentialBroker.issue(subject: "grok", scopes: ["repo:read"], token: scopedToken,
                                now: Date(timeIntervalSince1970: 1_000_000), lifetime: 3600)
        try expectThrows(CredentialBrokerError.wrongSubject(grantID: grant.id), "codex cannot use grok's grant") {
            _ = try CredentialBroker.workerEnvironment(
                for: AgentToolPolicy(enabled: [.githubAccess]), worker: "codex", grant: grant,
                now: Date(timeIntervalSince1970: 1_000_010))
        }
    },

    Check(name: "credential broker: a grant the broker did not issue, or a forged copy, is refused") {
        let grant = CredentialBroker.issue(subject: "grok", scopes: ["repo:read"], token: scopedToken,
                                now: Date(timeIntervalSince1970: 1_000_000), lifetime: 3600)
        let later = Date(timeIntervalSince1970: 1_000_010)
        let policy = AgentToolPolicy(enabled: [.githubAccess])
        let neverIssued = CredentialGrant(subject: "grok", scopes: ["repo:read"], token: scopedToken,
                                          issuedAt: Date(timeIntervalSince1970: 1_000_000))
        try expectThrows(CredentialBrokerError.unknownGrant(grantID: neverIssued.id), "a grant the broker never issued") {
            _ = try CredentialBroker.workerEnvironment(for: policy, worker: "grok", grant: neverIssued, now: later)
        }
        let forged = CredentialGrant(id: grant.id, subject: "grok", scopes: ["repo:read"], token: rotatedToken,
                                     issuedAt: Date(timeIntervalSince1970: 1_000_000))
        try expectThrows(CredentialBrokerError.unknownGrant(grantID: grant.id), "a copy with another token is refused") {
            _ = try CredentialBroker.workerEnvironment(for: policy, worker: "grok", grant: forged, now: later)
        }
    },

    Check(name: "credential broker: a revoked grant is refused before the environment is built") {
        let grant = CredentialBroker.issue(subject: "grok", scopes: ["repo:read"], token: scopedToken,
                                now: Date(timeIntervalSince1970: 1_000_000), lifetime: 3600)
        CredentialBroker.revoke(id: grant.id)
        // `grant` is the caller's stale copy: it still reads `.active`.
        try expect(grant.state == .active, "the caller's copy is stale")
        try expectThrows(CredentialBrokerError.revoked(grantID: grant.id), "a stale copy of a revoked grant is refused") {
            _ = try CredentialBroker.workerEnvironment(
                for: AgentToolPolicy(enabled: [.githubAccess]), worker: "grok", grant: grant,
                now: Date(timeIntervalSince1970: 1_000_010))
        }
        try expect(CredentialBroker.grants.grant(id: grant.id)?.state == .revoked, "the revocation is remembered: \(CredentialBroker.grants.grant(id: grant.id) ?? grant)")
    },

    Check(name: "credential broker: a rotated grant is refused and its replacement works") {
        let old = CredentialBroker.issue(subject: "codex", scopes: ["repo:read"], token: scopedToken,
                              now: Date(timeIntervalSince1970: 1_000_000), lifetime: 3600)
        guard let replacement = CredentialBroker.rotate(id: old.id, token: rotatedToken,
                                                        now: Date(timeIntervalSince1970: 1_000_005), lifetime: 3600) else {
            throw CheckFailure(message: "rotating an active grant should hand back a new grant")
        }
        let later = Date(timeIntervalSince1970: 1_000_010)
        try expect(old.state == .active, "the caller's copy of the old grant is stale")
        try expectThrows(CredentialBrokerError.rotated(grantID: old.id), "a stale copy of the old grant is dead") {
            _ = try CredentialBroker.workerEnvironment(
                for: AgentToolPolicy(enabled: [.githubAccess]), worker: "codex", grant: old, now: later)
        }
        let environment = try CredentialBroker.workerEnvironment(
            for: AgentToolPolicy(enabled: [.githubAccess]), worker: "codex", grant: replacement, now: later)
        try expectEqual(environment["GH_TOKEN"] ?? "", rotatedToken, "the replacement token is the one used")
        try expect(environment["GH_TOKEN"] != scopedToken, "the rotated-away token is gone")
    },

    Check(name: "credential broker: a copied or caller-seeded store cannot authorize a revoked or rotated grant") {
        let policy = AgentToolPolicy(enabled: [.githubAccess])
        let issuedAt = Date(timeIntervalSince1970: 1_000_000)
        let later = Date(timeIntervalSince1970: 1_000_010)

        // Revoke: copies of the grant and of a store taken while it was active.
        let revokedGrant = CredentialBroker.issue(subject: "grok", scopes: ["repo:read"], token: scopedToken,
                                                  now: issuedAt, lifetime: 3600)
        let staleCopy = revokedGrant
        let heldStore = CredentialBroker.grants
        let seededStore = CredentialGrantStore(grants: [revokedGrant])
        CredentialBroker.revoke(id: revokedGrant.id)
        try expect(staleCopy.state == .active, "the struct copy still reads active")
        try expect(heldStore.grant(id: revokedGrant.id)?.state == .revoked,
                   "a held reference to the broker's store is the same store, not a snapshot")
        try expect(seededStore !== CredentialBroker.grants, "the seeded store is a different store")
        try expect(seededStore.grant(id: revokedGrant.id)?.state == .active, "the seeded store still says active")
        var revokedEnv: [String: String]? = nil
        try expectThrows(CredentialBrokerError.revoked(grantID: revokedGrant.id), "a stale copy is refused after revoke") {
            revokedEnv = try CredentialBroker.workerEnvironment(for: policy, worker: "grok", grant: staleCopy, now: later)
        }
        try expect(revokedEnv?["GH_TOKEN"] == nil, "no GH_TOKEN after revoke: \(revokedEnv ?? [:])")

        // Rotate: the old copy and a store seeded with it are both dead.
        let rotatedGrant = CredentialBroker.issue(subject: "codex", scopes: ["repo:read"], token: scopedToken,
                                                  now: issuedAt, lifetime: 3600)
        let oldCopy = rotatedGrant
        let seededBeforeRotate = CredentialGrantStore(grants: [rotatedGrant])
        guard CredentialBroker.rotate(id: rotatedGrant.id, token: rotatedToken, now: issuedAt, lifetime: 3600) != nil else {
            throw CheckFailure(message: "rotating an active grant should hand back a new grant")
        }
        try expect(seededBeforeRotate.grant(id: oldCopy.id)?.state == .active, "the seeded store still says active")
        var rotatedEnv: [String: String]? = nil
        try expectThrows(CredentialBrokerError.rotated(grantID: oldCopy.id), "a stale copy is refused after rotate") {
            rotatedEnv = try CredentialBroker.workerEnvironment(for: policy, worker: "codex", grant: oldCopy, now: later)
        }
        try expect(rotatedEnv?["GH_TOKEN"] == nil, "no GH_TOKEN after rotate: \(rotatedEnv ?? [:])")

        // A grant only a caller-built store holds was never issued by the broker.
        let foreign = CredentialGrant(subject: "grok", scopes: ["repo:write"], token: scopedToken, issuedAt: issuedAt)
        let foreignStore = CredentialGrantStore(grants: [foreign])
        try expect(foreignStore.grant(id: foreign.id)?.state == .active, "the caller's store holds the grant")
        var foreignEnv: [String: String]? = nil
        try expectThrows(CredentialBrokerError.unknownGrant(grantID: foreign.id), "a caller-seeded grant is unknown to the broker") {
            foreignEnv = try CredentialBroker.workerEnvironment(for: policy, worker: "grok", grant: foreign, now: later)
        }
        try expect(foreignEnv?["GH_TOKEN"] == nil, "no GH_TOKEN for a caller-seeded grant: \(foreignEnv ?? [:])")
    },

    Check(name: "credential broker: an expired grant is refused") {
        let grant = CredentialBroker.issue(subject: "vibe", scopes: ["repo:read"], token: scopedToken,
                                now: Date(timeIntervalSince1970: 1_000_000), lifetime: 60)
        try expect(grant.isExpired(now: Date(timeIntervalSince1970: 1_000_061)), "the lifetime ran out")
        try expectThrows(CredentialBrokerError.expired(grantID: grant.id), "an expired grant is refused") {
            _ = try CredentialBroker.workerEnvironment(
                for: AgentToolPolicy(enabled: [.githubAccess]), worker: "vibe", grant: grant,
                now: Date(timeIntervalSince1970: 1_000_061))
        }
    },

    Check(name: "credential broker: a grant cannot outlive a policy that has no GitHub access") {
        let grant = CredentialBroker.issue(subject: "claude", scopes: ["repo:read"], token: scopedToken,
                                now: Date(timeIntervalSince1970: 1_000_000), lifetime: 3600)
        try expectThrows(CredentialBrokerError.notPermitted(grantID: grant.id), "no GitHub access, no grant") {
            _ = try CredentialBroker.workerEnvironment(
                for: AgentToolPolicy.allOff, worker: "claude", grant: grant,
                now: Date(timeIntervalSince1970: 1_000_010))
        }
    },

    Check(name: "secret scan: fixtures find raw credentials in prompts and logs") {
        let prompt = "Use this look-alike token to push: \(ownerClassicToken), or the fine-grained one \(ownerFineGrainedToken)."
        let logLine = "remote: https://octocat:\(ownerClassicToken)@github.com/owner/repo.git"
        for (kind, text) in [("prompt", prompt), ("log", logLine)] {
            let found = CredentialBroker.foundSecrets(in: text)
            try expect(!found.isEmpty, "the scan must find the fixture secret in a \(kind): \(text)")
            let cleaned = CredentialBroker.redacted(text)
            try expect(CredentialBroker.foundSecrets(in: cleaned).isEmpty,
                       "after redaction a \(kind) holds no raw secret: \(cleaned)")
            try expect(!cleaned.contains("EXAMPLEowner"), "the raw fixture value is gone from the \(kind): \(cleaned)")
        }
        try expect(CredentialBroker.foundSecrets(in: "a plain prompt about git and gh").isEmpty,
                   "innocent text stays clean")
    },

    Check(name: "secret scan: flight-log text holds no raw secret") {
        let detail = """
            push failed: GH_TOKEN=\(ownerClassicToken)
            remote: https://octocat:\(ownerClassicToken)@github.com/owner/repo.git
            fine-grained \(ownerFineGrainedToken)\tscoped \(scopedToken)
            """
        try expect(!CredentialBroker.foundSecrets(in: detail).isEmpty, "the raw detail holds fixture secrets")
        let kept = FlightLogStore.safeText(detail)
        try expect(CredentialBroker.foundSecrets(in: kept).isEmpty, "the flight-log text is clean: \(kept)")
        try expect(!kept.contains("EXAMPLEowner") && !kept.contains("EXAMPLEscoped"),
                   "no raw token value survives in the flight log: \(kept)")
        try expectEqual(FlightLogStore.safeText("turn finished"), "turn finished", "innocent text is unchanged")
    },

    Check(name: "secret scan: an environment snapshot of the worker holds no raw secret") {
        let grant = CredentialBroker.issue(subject: "grok", scopes: ["repo:read", "repo:write"], token: scopedToken,
                                now: Date(timeIntervalSince1970: 1_000_000), lifetime: 3600)
        let environment = try CredentialBroker.workerEnvironment(
            for: AgentToolPolicy(enabled: [.githubAccess]), worker: "grok", grant: grant,
            inherited: ["GH_TOKEN": ownerClassicToken, "HOME": "/Users/tester",
                        "NOTE": "copied \(ownerFineGrainedToken) by hand"],
            gitHubBin: "/app/github/bin", now: Date(timeIntervalSince1970: 1_000_010))
        try expectEqual(environment["GH_TOKEN"] ?? "", scopedToken, "the live environment carries the scoped token")
        let snapshot = CredentialBroker.redactedSnapshot(of: environment)
        try expect(CredentialBroker.foundSecrets(in: snapshot).isEmpty,
                   "the snapshot helper's output is clean: \(snapshot)")
        try expect(!snapshot.contains("EXAMPLEowner") && !snapshot.contains("EXAMPLEscoped"),
                   "no raw token value survives in the snapshot: \(snapshot)")
        try expect(snapshot.contains("GH_TOKEN=[redacted]") && snapshot.contains("HOME=/Users/tester"),
                   "the snapshot keeps keys and innocent values: \(snapshot)")
    },

    Check(name: "credential broker: the git runner and the policy share the broker's scrub list") {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let runner = try String(contentsOf: root.appendingPathComponent("Sources/CommsDeckCore/GitRunner.swift"), encoding: .utf8)
        try expect(runner.contains("CredentialBroker.scrubbed"), "git's environment uses the shared scrub")
        try expect(!runner.contains(#"for key in ["GH_TOKEN""#), "git does not keep its own token list")
        let tools = try String(contentsOf: root.appendingPathComponent("Sources/CommsDeckCore/AgentTools.swift"), encoding: .utf8)
        try expect(tools.contains("CredentialBroker.scrubbed"), "the policy environment uses the shared scrub")
    },
]

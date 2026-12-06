//
//  LocalStateChecks.swift
//  CommsDeckSelfTest
//
//  SEC-11: a worker id that is not the live grant's subject gets no token and its
//  worker environment is refused (these checks call `CredentialBroker.workerEnvironment`
//  directly; production turn runners do not call it yet, see X21 / SEC-04);
//  revocations and rotations (credential grants) and revoked approval grant IDs
//  (action broker) are written without tokens at 0600 and still refuse after a real
//  restart; a token passed as a grant id is never written; an unreadable ledger fails
//  closed; the app's logs are owner-only, and an older 0644 log or trace is tightened
//  when it is only read. The restart check runs this binary twice with `--local-state-probe`,
//  so the second process starts with empty memory and only the ledgers on disk.
//  Every token here is a look-alike fixture, never a real credential.
//

import CommsDeckCore
import Foundation

private let probeToken = "ghp_EXAMPLElocalstate00000000000000006"
private let probeRotatedToken = "ghp_EXAMPLElocalstate00000000000000007"
private let probeControlToken = "ghp_EXAMPLElocalstate00000000000000008"
private let probeSubject = "grok"

private func localStateTempRoot() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-sec11-\(UUID().uuidString)", isDirectory: true)
}

/// The gated action used in these checks: a push that needs a human approval.
private func pushApproval(grantID: String, now: Date) -> ActionApproval {
    ActionApproval(actor: OwnerGitIntent.actor, action: .gitPush, diffFingerprint: "fp-sec11",
                   destination: "repo -> origin/main", grantID: grantID,
                   expiresAt: now.addingTimeInterval(600), human: true)
}

/// Runs the push through `broker` with `approval`. Returns whether the closure ran.
private func runPush(_ broker: ActionPolicyBroker, approval: ActionApproval) -> Bool {
    let owner = ActionPolicyBroker.ownerGitGrant
    var ran = false
    broker.run(actor: OwnerGitIntent.actor, rawAction: PolicyAction.gitPush.rawValue,
               grant: owner.grant, inheritance: owner.inheritance, approval: approval,
               diffFingerprint: "fp-sec11", destination: "repo -> origin/main") { _ in ran = true }
    return ran
}

/// Builds the worker environment. Returns the token handed over (if any), whether
/// the environment was built (`started`), and the refusal error. No process launches.
private func startWorker(_ grant: CredentialGrant, worker: String)
    -> (token: String?, started: Bool, error: CredentialBrokerError?) {
    let policy = AgentToolPolicy(enabled: [.githubAccess])
    do {
        let environment = try CredentialBroker.workerEnvironment(for: policy, worker: worker, grant: grant)
        return (environment["GH_TOKEN"], true, nil)
    } catch let error as CredentialBrokerError {
        return (nil, false, error)
    } catch {
        return (nil, false, nil)
    }
}

// MARK: - Restart probe (runs in a child process)

private struct ProbeGrants: Codable {
    let revoked: CredentialGrant
    let rotated: CredentialGrant
}

private struct ProbeOutcome: Codable {
    var revokedToken: String?
    var revokedStarted = false
    var revokedError = ""
    var rotatedToken: String?
    var rotatedStarted = false
    var rotatedError = ""
    var wrongWorkerToken: String?
    var wrongWorkerStarted = false
    var wrongWorkerError = ""
    var controlTokenGiven = false
    var revokedApprovalRan = false
    var revokedApprovalDenial = ""
    var controlApprovalRan = false
}

/// `--local-state-probe issue <dir>`: issue two grants, revoke one, rotate the other,
/// revoke approval `approval-revoked`, and save the caller's copies (as a worker would
/// hold them) to `<dir>/grants.json`.
/// `--local-state-probe reload <dir>`: a fresh process loads only the ledgers and tries
/// every copy, a wrong worker and the revoked approval; writes `<dir>/outcome.json`.
func runLocalStateProbe(_ arguments: [String]) -> Int32 {
    guard arguments.count >= 2 else { return 2 }
    let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
    LocalStateProtection.attachRevocationLedgers(root: folder)
    let broker = ActionPolicyBroker()
    broker.attachRevocationLedger(.approvals(root: folder))
    let grantsFile = folder.appendingPathComponent("grants.json")
    let now = Date()

    switch arguments[0] {
    case "issue":
        let revoked = CredentialBroker.issue(subject: probeSubject, scopes: ["repo:read"], token: probeToken, now: now)
        let rotated = CredentialBroker.issue(subject: probeSubject, scopes: ["repo:read"], token: probeRotatedToken, now: now)
        // Before the restart both copies are live: prove it, then retire them.
        guard startWorker(revoked, worker: probeSubject).token == probeToken,
              startWorker(rotated, worker: probeSubject).token == probeRotatedToken else { return 3 }
        CredentialBroker.revoke(id: revoked.id)
        guard CredentialBroker.rotate(id: rotated.id, token: probeControlToken, now: now) != nil else { return 4 }
        broker.revoke(grantID: "approval-revoked")
        guard let data = try? JSONEncoder().encode(ProbeGrants(revoked: revoked, rotated: rotated)),
              (try? LocalStateProtection.writePrivate(data, to: grantsFile)) != nil else { return 5 }
        return 0

    case "reload":
        guard let data = try? Data(contentsOf: grantsFile),
              let copies = try? JSONDecoder().decode(ProbeGrants.self, from: data) else { return 6 }
        var outcome = ProbeOutcome()
        let revoked = startWorker(copies.revoked, worker: probeSubject)
        outcome.revokedToken = revoked.token
        outcome.revokedStarted = revoked.started
        outcome.revokedError = revoked.error.map { "\($0)" } ?? ""
        let rotated = startWorker(copies.rotated, worker: probeSubject)
        outcome.rotatedToken = rotated.token
        outcome.rotatedStarted = rotated.started
        outcome.rotatedError = rotated.error.map { "\($0)" } ?? ""
        // A live grant in this process, asked for by another worker with a forged copy.
        let live = CredentialBroker.issue(subject: probeSubject, scopes: ["repo:read"], token: probeControlToken, now: now)
        let forged = CredentialGrant(id: live.id, subject: "codex", scopes: live.scopes, token: live.token,
                                     issuedAt: live.issuedAt, expiresAt: live.expiresAt)
        let wrong = startWorker(forged, worker: "codex")
        outcome.wrongWorkerToken = wrong.token
        outcome.wrongWorkerStarted = wrong.started
        outcome.wrongWorkerError = wrong.error.map { "\($0)" } ?? ""
        // Control: the same live grant for its own subject does get its token.
        outcome.controlTokenGiven = startWorker(live, worker: probeSubject).token == probeControlToken
        outcome.revokedApprovalRan = runPush(broker, approval: pushApproval(grantID: "approval-revoked", now: now))
        if let last = broker.decisions.last, case .denied(let denial) = last.result {
            outcome.revokedApprovalDenial = "\(denial)"
        }
        outcome.controlApprovalRan = runPush(broker, approval: pushApproval(grantID: "approval-control", now: now))
        guard let encoded = try? JSONEncoder().encode(outcome),
              (try? LocalStateProtection.writePrivate(encoded, to: folder.appendingPathComponent("outcome.json"))) != nil
        else { return 7 }
        return 0

    default:
        return 2
    }
}

private func runProbe(_ mode: String, folder: URL) throws {
    guard let binary = Bundle.main.executableURL else { throw CheckFailure(message: "no executable path") }
    let process = Process()
    process.executableURL = binary
    process.arguments = ["--local-state-probe", mode, folder.path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    try expectEqual(process.terminationStatus, 0, "probe \(mode) exited cleanly")
}

// MARK: - Checks

let localStateChecks: [Check] = [

    Check(name: "SEC-11 denial: a wrong worker and a revocation reloaded after restart get no token and a refused worker environment") {
        let root = localStateTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try LocalStateProtection.ensureFolder(root)

        try runProbe("issue", folder: root)
        // Between the two processes only the ledgers (and the worker's copies) exist.
        for ledger in [RevocationLedger.credentials(root: root), .approvals(root: root)] {
            try expectEqual(LocalStateProtection.mode(of: ledger.file), 0o600, "\(ledger.file.lastPathComponent) is 0600")
            let text = try String(contentsOf: ledger.file, encoding: .utf8)
            try expect(CredentialBroker.foundSecrets(in: text).isEmpty && !text.contains("EXAMPLElocalstate"),
                       "\(ledger.file.lastPathComponent) holds no token: \(text)")
        }

        try runProbe("reload", folder: root)
        let data = try Data(contentsOf: root.appendingPathComponent("outcome.json"))
        let outcome = try JSONDecoder().decode(ProbeOutcome.self, from: data)
        try expect(outcome.revokedToken == nil && !outcome.revokedStarted,
                   "the revoked grant's copy gets no token after restart and its worker environment is refused")
        try expect(outcome.revokedError.hasPrefix("revoked"), "refused as revoked from the ledger: \(outcome.revokedError)")
        try expect(outcome.rotatedToken == nil && !outcome.rotatedStarted,
                   "the rotated grant's copy gets no token after restart and its worker environment is refused")
        try expect(outcome.rotatedError.hasPrefix("rotated"), "refused as rotated from the ledger: \(outcome.rotatedError)")
        try expect(outcome.wrongWorkerToken == nil && !outcome.wrongWorkerStarted,
                   "a worker that is not the live grant's subject gets no token, even with a forged copy")
        try expect(outcome.wrongWorkerError.hasPrefix("wrongSubject"), "refused as wrong subject: \(outcome.wrongWorkerError)")
        try expect(outcome.controlTokenGiven, "control: the grant's own subject still gets its token")
        try expectEqual(outcome.revokedApprovalRan, false, "the reloaded revoked approval does not run the push")
        try expect(outcome.revokedApprovalDenial.contains("revoked"), "denied as revoked: \(outcome.revokedApprovalDenial)")
        try expectEqual(outcome.controlApprovalRan, true, "control: an unrevoked approval still runs")
    },

    Check(name: "SEC-11: the wrong worker for a live grant in this process gets no token and its worker environment is refused") {
        let grant = CredentialBroker.issue(subject: "grok", scopes: ["repo:read"], token: probeControlToken)
        defer { CredentialBroker.revoke(id: grant.id) }
        let other = startWorker(grant, worker: "codex")
        try expect(other.token == nil && !other.started, "codex gets nothing from grok's grant")
        try expectEqual(other.error, .wrongSubject(grantID: grant.id), "wrong subject")
        let forged = CredentialGrant(id: grant.id, subject: "codex", scopes: grant.scopes, token: grant.token,
                                     issuedAt: grant.issuedAt, expiresAt: grant.expiresAt)
        let forgedRun = startWorker(forged, worker: "codex")
        try expect(forgedRun.token == nil && !forgedRun.started, "a copy that rewrites the subject is still refused")
        try expectEqual(forgedRun.error, .wrongSubject(grantID: grant.id), "the store's subject wins")
        try expectEqual(startWorker(grant, worker: "grok").token, probeControlToken, "control: the subject gets it")
    },

    Check(name: "SEC-11: an approval broker loaded from the ledger refuses a revoked grant ID; an unreadable ledger fails closed") {
        let root = localStateTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = RevocationLedger.approvals(root: root)
        let now = Date()
        let before = ActionPolicyBroker()
        before.attachRevocationLedger(ledger)
        before.revoke(grantID: "grant-old")
        try expectEqual(LocalStateProtection.mode(of: ledger.file), 0o600, "ledger is 0600")

        let after = ActionPolicyBroker()
        after.attachRevocationLedger(ledger)
        try expect(after.isRevoked(grantID: "grant-old"), "reloaded broker knows the revocation")
        try expectEqual(runPush(after, approval: pushApproval(grantID: "grant-old", now: now)), false, "revoked push not run")
        try expectEqual(after.decisions.last?.result, .denied(.approval(.revoked("grant-old"))), "logged as revoked")
        try expectEqual(runPush(after, approval: pushApproval(grantID: "grant-new", now: now)), true, "control runs")

        try Data("not json".utf8).write(to: ledger.file)
        let broken = ActionPolicyBroker()
        broken.attachRevocationLedger(ledger)
        try expectEqual(runPush(broken, approval: pushApproval(grantID: "grant-new", now: now)), false,
                        "an unreadable ledger refuses every approval")
        try expectEqual(ledger.load(), .unreadable, "reported unreadable")
        broken.revoke(grantID: "grant-x")
        try expectEqual(try String(contentsOf: ledger.file, encoding: .utf8), "not json", "an unreadable ledger is never overwritten")
    },

    Check(name: "SEC-11: logs and traces are owner-only and an older 0644 log is tightened") {
        try withTemporaryMailbox { mailbox in
            let log = mailbox.root.appendingPathComponent("log", isDirectory: true)
            try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o755])
            let messages = log.appendingPathComponent("messages.jsonl")
            FileManager.default.createFile(atPath: messages.path, contents: nil, attributes: [.posixPermissions: 0o644])
            _ = try mailbox.send(from: "owner", to: "grok", text: "hello")
            try expectEqual(LocalStateProtection.mode(of: messages), 0o600, "messages.jsonl tightened to 0600")
            try expectEqual(LocalStateProtection.mode(of: log.appendingPathComponent("events.jsonl")), 0o600, "events.jsonl 0600")
            try expectEqual(LocalStateProtection.mode(of: log), 0o700, "log folder 0700")

            let traces = TurnTraceStore(root: mailbox.root)
            try traces.save(GrokTurnTrace(reasoning: "plan", seconds: 1), noteID: "1-1")
            try expectEqual(LocalStateProtection.mode(of: traces.folder.appendingPathComponent("1-1.json")), 0o600,
                            "reasoning trace 0600")
            try expectEqual(traces.load(noteID: "1-1")?.reasoning, "plan", "trace still reads back")
            let file = mailbox.root.appendingPathComponent("probe/private.json")
            try LocalStateProtection.writePrivate(Data("{}".utf8), to: file)
            try expectEqual(LocalStateProtection.mode(of: file), 0o600, "private write is 0600")
            try expectEqual(LocalStateProtection.mode(of: file.deletingLastPathComponent()), 0o700, "new folder 0700")
        }
    },

    Check(name: "SEC-11: a token passed as a grant id is revoked in memory but never written to a ledger") {
        let root = localStateTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let tokenID = "ghp_EXAMPLElocalstate00000000000000009"
        try expect(!CredentialBroker.foundSecrets(in: tokenID).isEmpty, "fixture is token-shaped")

        // Direct call: refused with no file created.
        let direct = RevocationLedger.credentials(root: root)
        var refused = false
        do { try direct.record(id: tokenID, state: "revoked") } catch is RevocationLedger.CredentialInID { refused = true }
        try expect(refused, "record refuses a token-shaped id")
        try expect(!FileManager.default.fileExists(atPath: direct.file.path), "no ledger file written for it")

        // Through the approval broker (try? caller): an ordinary id first, then the token.
        let ledger = RevocationLedger.approvals(root: root)
        let broker = ActionPolicyBroker()
        broker.attachRevocationLedger(ledger)
        broker.revoke(grantID: "grant-plain")
        let before = try Data(contentsOf: ledger.file)
        broker.revoke(grantID: tokenID)
        try expect(broker.isRevoked(grantID: tokenID), "the in-memory revocation stands")
        try expectEqual(runPush(broker, approval: pushApproval(grantID: tokenID, now: Date())), false,
                        "the token-id approval is refused in this run")
        let after = try Data(contentsOf: ledger.file)
        try expectEqual(after, before, "ledger file unchanged by the refused write")
        let text = String(decoding: after, as: UTF8.self)
        try expect(!text.contains("EXAMPLElocalstate") && CredentialBroker.foundSecrets(in: text).isEmpty,
                   "ledger holds no token: \(text)")
        try expect(text.contains("grant-plain"), "control: the ordinary id is written")
        try expectEqual(LocalStateProtection.mode(of: ledger.file), 0o600, "ledger 0600")
    },

    Check(name: "SEC-11: reading an older 0644 log, flight log or trace tightens it and its folder without writing") {
        try withTemporaryMailbox { mailbox in
            let fm = FileManager.default
            let log = mailbox.root.appendingPathComponent("log", isDirectory: true)
            let reasoning = mailbox.root.appendingPathComponent("reasoning", isDirectory: true)
            for folder in [log, reasoning] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o755])
                _ = chmod(folder.path, 0o755)
            }
            let note = Note(id: "1-1", from: "owner", to: "grok", time: "2026-01-01T00:00:00",
                            machine: "test", quiet: false, isPrivate: false, text: "legacy")
            var line = try JSONEncoder().encode(note); line.append(0x0A)
            let messages = log.appendingPathComponent("messages.jsonl")
            let flight = log.appendingPathComponent("flight-log.json")
            let trace = reasoning.appendingPathComponent("1-1.json")
            let seeds: [(URL, Data)] = [
                (messages, line),
                (flight, Data("[]".utf8)),
                (trace, try JSONEncoder().encode(GrokTurnTrace(reasoning: "old", seconds: 1))),
            ]
            for (url, data) in seeds {
                fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o644])
                _ = chmod(url.path, 0o644)
                try expectEqual(LocalStateProtection.mode(of: url), 0o644, "\(url.lastPathComponent) seeded 0644")
            }

            try expectEqual(mailbox.timeline().map(\.text), ["legacy"], "messages log reads back")
            _ = FlightLogStore(root: mailbox.root).entries()
            try expectEqual(TurnTraceStore(root: mailbox.root).load(noteID: "1-1")?.reasoning, "old", "trace reads back")

            for (url, data) in seeds {
                try expectEqual(LocalStateProtection.mode(of: url), 0o600, "\(url.lastPathComponent) tightened to 0600 on read")
                try expectEqual(try Data(contentsOf: url), data, "\(url.lastPathComponent) content unchanged (no append)")
            }
            try expectEqual(LocalStateProtection.mode(of: log), 0o700, "log folder tightened to 0700 on read")
            try expectEqual(LocalStateProtection.mode(of: reasoning), 0o700, "reasoning folder tightened to 0700 on read")
            try expect(!fm.fileExists(atPath: log.appendingPathComponent("events.jsonl").path),
                       "no other log was created by reading")
        }
    },
]

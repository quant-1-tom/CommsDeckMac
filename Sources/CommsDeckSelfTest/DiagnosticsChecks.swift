//
//  DiagnosticsChecks.swift
//  CommsDeckSelfTest
//
//  OPS-02 — diagnostics and safe mode: a safe-mode start launches no worker, stale jobs
//  are reconciled once, project data and sign-ins are unchanged, the health snapshot is
//  redacted and read-only, and credential clear and log export run only when called.
//

import CommsDeckCore
import CryptoKit
import Darwin
import Foundation

private func diagTemp(_ label: String) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-diag-\(label)-\(UUID().uuidString)", isDirectory: true)
}

private func diagPut(_ text: String, _ relative: String, in root: URL) throws {
    let url = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

/// Path → kind, mode, mtime and content hash for everything under `folder`, never following links.
private func diagFingerprint(_ folder: URL) -> [String: String] {
    var result: [String: String] = [:]
    guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return result }
    while let rel = walker.nextObject() as? String {
        let path = folder.path + "/" + rel
        var info = Darwin.stat()
        guard lstat(path, &info) == 0 else { continue }
        let kind = info.st_mode & S_IFMT
        var line = "kind=\(kind) mode=\(info.st_mode & 0o777) mtime=\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        if kind == S_IFREG, let data = FileManager.default.contents(atPath: path) {
            line += " sha=" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        result[rel] = line
    }
    return result
}

/// A seat dispatcher that only counts the turns it is asked to run.
private final class CountingDispatcher: SeatTurnDispatcher, @unchecked Sendable {
    let seatID: String
    let mailbox: Mailbox
    private let lock = NSLock()
    private var turns = 0
    var turnCount: Int { lock.withLock { turns } }

    init(seat: String, mailbox: Mailbox) {
        self.seatID = seat
        self.mailbox = mailbox
    }

    func hasWork() -> Bool { mailbox.pendingCount(for: seatID) > 0 }
    func currentBriefing() -> String { "" }
    func processInbox(onProgress: ((GrokTurnProgress) -> Void)?) -> DispatchOutcome {
        lock.withLock { turns += 1 }
        return .replied(recipient: Seats.owner)
    }
}

/// An agent CLI that only counts sign-outs.
private final class SignOutCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func record(_ name: String) { lock.withLock { names.append(name) } }
    var calls: [String] { lock.withLock { names } }
}

private struct FakeCLI: AgentCLI {
    let home: URL
    let installed: Bool
    let succeeds: Bool
    let counter: SignOutCounter
    var executableURL: URL { home.appendingPathComponent("bin/fake") }
    var isInstalled: Bool { installed }
    func makeProcess(arguments: [String], extraEnvironment: [String: String]) -> Process { Process() }
    func authStatus() -> GrokAuthStatus { .signedOut }
    func signOut() -> Bool {
        counter.record(home.lastPathComponent)
        return succeeds
    }
}

/// A launch's leftovers: a seat left active with a note waiting, a sub-agent left
/// working, a task board, a sign-in folder, and a project folder outside the app folder.
private struct StaleLaunch {
    let root: URL
    let project: URL
    let mailbox: Mailbox
    let subagentID = "1700000000000-1"

    init() throws {
        root = diagTemp("root")
        project = diagTemp("project")
        mailbox = Mailbox(root: root)
        try mailbox.updateSeatState(for: "grok", presence: .active, statusText: .some("Working"))
        try mailbox.send(from: Seats.owner, to: "grok", text: "Please review the build.")
        try CommsTaskStore(root: root).save([
            CommsTask(id: "t1", title: "Ship", detail: "", holder: "grok", status: .doing, updated: "2026-12-06T00:00:00Z")
        ])
        let now = Date().timeIntervalSince1970
        let agent = Subagent(id: subagentID, parent: SubagentStore.pilotQueue, target: "codex", name: "Audit",
                             status: .working, sessionID: nil, replyTo: Seats.owner, hops: 0,
                             currentTask: "Review", token: "run-token", created: now, started: now, path: "Audit")
        let open = root.appendingPathComponent("subagents/open", isDirectory: true)
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: true)
        try JSONEncoder().encode(agent).write(to: open.appendingPathComponent("\(subagentID).json"))
        try diagPut("{\"token\":\"signed-in\"}", "grok/auth.json", in: root)
        try diagPut("let answer = 42\n", "Sources/main.swift", in: project)
        try diagPut("# Project\n", "README.md", in: project)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: project)
    }

    var dispatchers: [CountingDispatcher] {
        ["grok", "codex"].map { CountingDispatcher(seat: $0, mailbox: mailbox) }
    }

    /// What a launch runs before any worker: reconcile, then the turn rule the app uses.
    func start(gate: WorkerGate, dispatchers: [CountingDispatcher]) -> (StaleJobReport, [String]) {
        let report = StaleJobReconciler.reconcile(mailbox: mailbox)
        let ran = gate.runWaitingTurns(dispatchers, signedIn: ["grok", "codex"])
        return (report, ran)
    }
}

let diagnosticsChecks: [Check] = [

    Check(name: "safe mode: the launch flag or the setting turns it on, and neither leaves it off") {
        let suite = "commsdeck-selftest-\(UUID().uuidString)"
        let defaults = try expectNotNilDiag(UserDefaults(suiteName: suite), "test defaults")
        defer { defaults.removePersistentDomain(forName: suite) }
        try expect(!SafeMode.isRequested(arguments: ["CommsDeck"], defaults: defaults), "off by default")
        try expect(SafeMode.isRequested(arguments: ["CommsDeck", SafeMode.launchFlag], defaults: defaults), "launch flag")
        try expect(!SafeMode.isRequested(arguments: [SafeMode.launchFlag], defaults: defaults),
                   "the executable path is not read as a flag")
        defaults.set(true, forKey: SafeMode.settingKey)
        try expect(SafeMode.isRequested(arguments: ["CommsDeck"], defaults: defaults), "setting")
        try expect(WorkerGate.forLaunch(arguments: ["CommsDeck"], defaults: defaults).safeMode, "gate follows the setting")
    },

    Check(name: "safe mode: the gate refuses every worker kind; a normal launch allows each") {
        let safe = WorkerGate(safeMode: true)
        let normal = WorkerGate(safeMode: false)
        for kind in WorkerGate.Kind.allCases {
            try expect(!safe.allows(kind), "safe mode refuses \(kind.rawValue)")
            try expect(normal.allows(kind), "normal launch allows \(kind.rawValue)")
        }
        try expect(!safe.mayStartTurn(isSignedIn: true), "a signed-in seat reads as signed out in safe mode")
        try expect(normal.mayStartTurn(isSignedIn: true), "a signed-in seat may start normally")
        try expect(!normal.mayStartTurn(isSignedIn: false), "a signed-out seat never starts")
    },

    Check(name: "safe mode: a start with stale jobs and waiting notes launches no worker; project data and sign-ins unchanged") {
        let launch = try StaleLaunch()
        defer { launch.cleanUp() }
        let tasksFile = launch.root.appendingPathComponent("config/tasks.json")
        let projectBefore = diagFingerprint(launch.project)
        let signInBefore = diagFingerprint(launch.root.appendingPathComponent("grok"))
        let tasksBefore = try Data(contentsOf: tasksFile)
        let timelineBefore = launch.mailbox.timeline().map(\.id)

        let dispatchers = launch.dispatchers
        let (report, ran) = launch.start(gate: WorkerGate(safeMode: true), dispatchers: dispatchers)

        try expectEqual(ran, [], "no seat turn ran")
        try expectEqual(dispatchers.map(\.turnCount), [0, 0], "no dispatcher was asked for a turn")
        try expectEqual(launch.mailbox.pendingCount(for: "grok"), 1, "the waiting note stays queued")
        try expectEqual(report.interruptedSubagents, [launch.subagentID], "the working sub-agent was reconciled")
        try expectEqual(report.idledSeats, ["grok"], "the active seat was reconciled")
        try expect(SubagentStore(root: launch.root).all().allSatisfy { $0.status != .working }, "nothing is left working")
        try expectEqual(launch.mailbox.seatState(for: "grok").presence, .idle, "seat is idle")
        try expectEqual(diagFingerprint(launch.project), projectBefore, "project folder unchanged")
        try expectEqual(diagFingerprint(launch.root.appendingPathComponent("grok")), signInBefore, "sign-in folder unchanged")
        try expectEqual(try Data(contentsOf: tasksFile), tasksBefore, "task board unchanged")
        try expectEqual(launch.mailbox.timeline().map(\.id), timelineBefore, "messages unchanged")

        // Control: the same start without safe mode does run the waiting turn, so the
        // check above would see a launch if one happened.
        let control = try StaleLaunch()
        defer { control.cleanUp() }
        let controlDispatchers = control.dispatchers
        let (_, controlRan) = control.start(gate: WorkerGate(safeMode: false), dispatchers: controlDispatchers)
        try expectEqual(controlRan, ["grok"], "a normal start answers the waiting note")
        try expectEqual(controlDispatchers.map(\.turnCount), [1, 0], "only the seat with work ran")
    },

    Check(name: "stale jobs: reconcile is idempotent and finds nothing on a clean start") {
        let launch = try StaleLaunch()
        defer { launch.cleanUp() }
        try expectEqual(StaleJobReconciler.find(mailbox: launch.mailbox).total, 2, "two stale jobs found before")
        try expectEqual(StaleJobReconciler.reconcile(mailbox: launch.mailbox).total, 2, "both reconciled")
        let after = diagFingerprint(launch.root)
        try expectEqual(StaleJobReconciler.reconcile(mailbox: launch.mailbox), StaleJobReport(), "second run reconciles nothing")
        try expectEqual(diagFingerprint(launch.root), after, "second run writes nothing")
        try expectEqual(launch.mailbox.seatState(for: "grok").statusText, StaleJobReconciler.interruptedStatus, "seat says why")
    },

    Check(name: "health: snapshot reports state, redacts secrets and writes nothing") {
        let launch = try StaleLaunch()
        defer { launch.cleanUp() }
        let token = "ghp_" + String(repeating: "A1b2", count: 6)
        try launch.mailbox.updateSeatState(for: "grok", statusText: .some("token \(token) for owner@example.com in /Users/someone/x"))
        let grants = CredentialGrantStore(grants: [])
        grants.issue(subject: "grok", scopes: ["repo:read"], token: "gho_" + String(repeating: "Z9", count: 12), now: Date())
        let before = diagFingerprint(launch.root)
        let snapshot = HealthSnapshot.capture(mailbox: launch.mailbox, appVersion: "Version 0.20.0", safeMode: true, grants: grants)
        let text = snapshot.rendered(home: launch.root.path)
        try expectEqual(diagFingerprint(launch.root), before, "capture wrote nothing")
        try expect(!text.contains(token), "token removed")
        try expect(!text.contains("owner@example.com"), "e-mail removed")
        try expect(!text.contains("/Users/someone"), "other user's home removed")
        try expect(!text.contains(launch.root.path), "app folder shown relative to home")
        try expect(!text.contains("gho_"), "grant token never appears")
        try expect(text.contains("[redacted]") && text.contains("[email]"), "redaction markers present")
        try expectEqual(snapshot.safeMode, true, "safe mode reported")
        try expectEqual(snapshot.staleJobs.interruptedSubagents, [launch.subagentID], "stale sub-agent reported")
        try expectEqual(snapshot.staleJobs.idledSeats, ["grok"], "stale seat reported")
        try expectEqual(snapshot.seats.first?.pending, 1, "pending note counted")
        try expectEqual(snapshot.tasks["doing"], 1, "task counted")
        try expectEqual(snapshot.signInFolders["grok"], "present", "sign-in folder presence")
        try expectEqual(snapshot.signInFolders["codex"], "absent", "absent sign-in folder")
        try expectEqual(snapshot.activeCredentialGrants, 1, "active grant counted, not shown")
    },

    Check(name: "redaction: token, header, key and e-mail shapes are removed; plain text is kept") {
        let samples = [
            "GH_TOKEN=abc123def456",
            "Authorization: Bearer abcdefghijklmnopqrstuvwx",
            "password=hunter22",
            "\"api_key\": \"k-1234567890\"",
            "xai-" + String(repeating: "q", count: 24),
            "sk-" + String(repeating: "x", count: 24),
            "github_pat_" + String(repeating: "B", count: 24),
            "eyJhbGciOiJIUzI1.eyJzdWIiOiIxMjM0.c2lnbmF0dXJlMTIz",
            "mail owner@example.org",
        ]
        for sample in samples {
            try expect(Diagnostics.containsSecrets(sample), "found: \(sample.prefix(12))")
            let clean = Diagnostics.redact(sample, home: "/nonexistent-home")
            try expect(!Diagnostics.containsSecrets(clean), "clean after redaction: \(clean)")
        }
        let plain = "Seat grok idle, 3 notes waiting, build 0.20.0."
        try expectEqual(Diagnostics.redact(plain, home: "/nonexistent-home"), plain, "plain text unchanged")
    },

    Check(name: "credential clear: runs only when called, revokes grants and signs each installed CLI out") {
        let launch = try StaleLaunch()
        defer { launch.cleanUp() }
        let counter = SignOutCounter()
        let clis: [any AgentCLI] = [
            FakeCLI(home: launch.root.appendingPathComponent("grok"), installed: true, succeeds: true, counter: counter),
            FakeCLI(home: launch.root.appendingPathComponent("codex"), installed: true, succeeds: false, counter: counter),
            FakeCLI(home: launch.root.appendingPathComponent("devin"), installed: false, succeeds: true, counter: counter),
        ]
        let grants = CredentialGrantStore(grants: [])
        let grant = grants.issue(subject: "grok", scopes: ["repo:read"], token: "gho_" + String(repeating: "Y8", count: 12), now: Date())

        // A safe-mode start (reconcile + gated turns + health) never clears credentials.
        _ = launch.start(gate: WorkerGate(safeMode: true), dispatchers: launch.dispatchers)
        _ = HealthSnapshot.capture(mailbox: launch.mailbox, appVersion: "x", safeMode: true, grants: grants)
        try expectEqual(counter.calls, [], "no sign-out before the explicit call")
        try expectEqual(grants.grant(id: grant.id)?.state, .active, "grant still active before the explicit call")
        try expect(FileManager.default.fileExists(atPath: launch.root.appendingPathComponent("grok/auth.json").path),
                   "sign-in file kept by safe mode")

        let report = CredentialClear.run(clis: clis, grants: grants)
        try expectEqual(report.revokedGrants, [grant.id], "grant revoked")
        try expectEqual(grants.grant(id: grant.id)?.state, .revoked, "grant state is revoked")
        try expectEqual(report.signedOut, ["grok"], "installed CLI signed out")
        try expectEqual(report.failed, ["codex"], "failed sign-out reported")
        try expectEqual(report.notInstalled, ["devin"], "missing CLI skipped")
        try expectEqual(counter.calls, ["grok", "codex"], "signOut called once per installed CLI")
    },

    Check(name: "log export: allowlisted logs only, redacted, private files, refuses unsafe destinations, app folder unchanged") {
        let launch = try StaleLaunch()
        defer { launch.cleanUp() }
        let token = "ghp_" + String(repeating: "C3d4", count: 6)
        try diagPut("[{\"task\":\"push with \(token)\"}]", "log/flight-log.json", in: launch.root)
        try diagPut("{\"pilot\":\"grok\",\"by\":\"owner@example.com\"}\n", "log/pilot.jsonl", in: launch.root)
        try diagPut("{\"text\":\"PRIVATE MESSAGE BODY\"}\n", "log/messages.jsonl", in: launch.root)
        let destination = diagTemp("export")
        defer { try? FileManager.default.removeItem(at: destination) }
        let health = HealthSnapshot.capture(mailbox: launch.mailbox, appVersion: "x", safeMode: true)
        let before = diagFingerprint(launch.root)

        let report = try LogExport.run(mailbox: launch.mailbox, to: destination, health: health, home: launch.root.path)
        try expectEqual(diagFingerprint(launch.root), before, "export wrote nothing in the app folder")
        let written = try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted()
        try expectEqual(written, ["health.json", "log-events.jsonl", "log-flight-log.json", "log-pilot.jsonl"], "only allowlisted files")
        try expectEqual(report.skipped, [], "every allowlisted log was present")
        var all = ""
        for name in written {
            let url = destination.appendingPathComponent(name)
            all += String(decoding: try Data(contentsOf: url), as: UTF8.self)
            try expectEqual(LocalStateProtection.mode(of: url), 0o600, "\(name) is 0600")
        }
        try expectEqual(LocalStateProtection.mode(of: destination), 0o700, "export folder is 0700")
        try expect(!all.contains(token) && !all.contains("owner@example.com"), "secrets redacted")
        try expect(!all.contains("PRIVATE MESSAGE BODY") && !all.contains("Please review the build."), "message bodies never exported")

        try expectThrows(LogExportError.destinationNotEmpty(Diagnostics.redact(destination.path, home: launch.root.path)),
                         "a used destination is refused") {
            try LogExport.run(mailbox: launch.mailbox, to: destination, health: health, home: launch.root.path)
        }
        try expectThrows(LogExportError.destinationInsideAppFolder, "the app folder is refused") {
            try LogExport.run(mailbox: launch.mailbox, to: launch.root.appendingPathComponent("export"), health: health)
        }
    },
]

private func expectNotNilDiag<T>(_ value: T?, _ message: String, file: String = #fileID, line: Int = #line) throws -> T {
    guard let value else { throw CheckFailure(message: "\(message): was nil (\(file):\(line))") }
    return value
}

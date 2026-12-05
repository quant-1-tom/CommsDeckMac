//
//  StandingStateChecks.swift
//  CommsDeckSelfTest
//
//  The state the app supplies in the pilot's status block: git status per repository,
//  account usage, the self-check cache, the compact handover, and the orbital step log.
//

import CommsDeckCore
import Foundation

private func standingFolder() -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-standing-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@discardableResult
private func runGit(_ arguments: [String], in folder: URL) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", folder.path] + arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    var environment = ProcessInfo.processInfo.environment
    environment["GIT_AUTHOR_NAME"] = "Check"
    environment["GIT_AUTHOR_EMAIL"] = "check@example.invalid"
    environment["GIT_COMMITTER_NAME"] = "Check"
    environment["GIT_COMMITTER_EMAIL"] = "check@example.invalid"
    process.environment = environment
    guard (try? process.run()) != nil else { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
}

private let samplePorcelain = """
    # branch.oid 0123456789abcdef0123456789abcdef01234567
    # branch.head main
    # branch.upstream origin/main
    # branch.ab +2 -1
    1 .M N... 100644 100644 100644 aaaa bbbb Sources/A.swift
    1 M. N... 100644 100644 100644 aaaa bbbb Sources/with space.swift
    2 R. N... 100644 100644 100644 aaaa bbbb R100 New.swift\tOld.swift
    u UU N... 100644 100644 100644 100644 aaaa bbbb cccc Conflict.swift
    ? notes.txt
    ? .commsdeck-notes/
    ? "odd\\tname"
    """

private func pilotNote(_ index: Int) -> Note {
    Note(id: "\(index)", from: index.isMultiple(of: 2) ? "claude" : Seats.owner,
         to: index.isMultiple(of: 2) ? Seats.owner : Seats.pilot, via: Seats.pilot,
         time: "2026-12-04 01:00:\(String(format: "%02d", index))", machine: "Mac", quiet: false,
         isPrivate: false, text: "Message \(index)")
}

let standingStateChecks: [Check] = [
    Check(name: "standing state: porcelain v2 gives branch, uncommitted files and ahead/behind") {
        let summary = try GitStatusSummary.parse(samplePorcelain).unwrap("parsed")
        try expectEqual(summary.branch, "main", "branch")
        try expectEqual(summary.shortCommit, "0123456", "short commit")
        try expectEqual(summary.upstream, "origin/main", "upstream")
        try expectEqual(summary.ahead, 2, "ahead")
        try expectEqual(summary.behind, 1, "behind")
        try expectEqual(summary.changed, 4, "modified, staged, renamed and conflicted")
        try expectEqual(summary.untracked, 2, "untracked, with .commsdeck-notes/ left out")
        try expectEqual(summary.statusText,
                        "git: branch main, at 0123456, 6 uncommitted files (2 untracked), 2 ahead, 1 behind origin/main",
                        "status line")
    },

    Check(name: "standing state: clean, detached, first-commit and unreadable git status") {
        let clean = try GitStatusSummary.parse("# branch.oid abcdef1234\n# branch.head (detached)\n? .commsdeck-notes/x.md\n").unwrap("parsed")
        try expect(clean.isClean, "only scratch notes means clean")
        try expectEqual(clean.statusText, "git: branch detached, at abcdef1, clean, no upstream", "detached line")
        let initial = try GitStatusSummary.parse("# branch.oid (initial)\n# branch.head main\n# branch.upstream origin/main\n# branch.ab +0 -0\n").unwrap("parsed")
        try expect(initial.commit == nil && initial.statusText.hasSuffix("clean, up to date with origin/main"), "first commit")
        try expect(GitStatusSummary.parse("") == nil, "no headers is not a status")
        try expect(GitStatusSummary.parse("fatal: not a git repository") == nil, "error text is not a status")
    },

    Check(name: "standing state: git status reads a real repository and fails silently") {
        let folder = standingFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try expect(GitStatusSummary.read(folder: folder.path) == nil, "not a repository")
        try expectEqual(runGit(["init", "-q", "-b", "trunk"], in: folder), 0, "git init")
        try "a".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try expectEqual(runGit(["add", "a.txt"], in: folder), 0, "git add")
        try expectEqual(runGit(["commit", "-q", "-m", "first"], in: folder), 0, "git commit")
        try "b".write(to: folder.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        let status = try GitStatusSummary.read(folder: folder.path).unwrap("read")
        try expectEqual(status.branch, "trunk", "branch")
        try expectEqual(status.untracked, 1, "one untracked file")
        try expect(status.commit?.count == 40, "commit hash")

        let slow = folder.appendingPathComponent("slow-git")
        try "#!/bin/sh\nsleep 5\n".write(to: slow, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slow.path)
        let started = Date()
        try expect(GitStatusSummary.read(folder: folder.path, git: slow, timeout: 0.3) == nil, "timeout gives nothing")
        try expect(Date().timeIntervalSince(started) < 4, "timeout is honoured")
        let failing = folder.appendingPathComponent("failing-git")
        try "#!/bin/sh\necho nope >&2\nexit 128\n".write(to: failing, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failing.path)
        try expect(GitStatusSummary.read(folder: folder.path, git: failing) == nil, "failure gives nothing")
    },

    Check(name: "standing state: self-check results are reused only for the same commit on a clean tree") {
        let clean = GitStatusSummary(commit: "c6f5bd7aaaa", branch: "main")
        var dirty = clean
        dirty.changed = 1
        var moved = clean
        moved.commit = "1234567bbbb"
        let passed = SelfCheckRecord(commit: "c6f5bd7aaaa", clean: true, passed: 300, failed: 0)
        try expect(passed.covers(clean), "same commit, clean")
        try expect(!passed.covers(dirty), "tree changed since")
        try expect(!passed.covers(moved), "new commit")
        try expect(!passed.covers(nil), "unknown state")
        try expect(!SelfCheckRecord(commit: "c6f5bd7aaaa", clean: false, passed: 300, failed: 0).covers(clean), "dirty run")
        try expect(!SelfCheckRecord(commit: "c6f5bd7aaaa", clean: true, passed: 299, failed: 1).covers(clean), "failed run")
        try expectEqual(SelfCheckRecord.statusText(passed, current: clean),
                        "self-checks passed at c6f5bd7 (300 checks); no need to rerun until the code changes", "passed line")
        try expect(SelfCheckRecord.statusText(passed, current: dirty)?.contains("rerun them to confirm") == true, "stale line")
        try expect(SelfCheckRecord.statusText(nil, current: clean) == nil, "no record, no line")

        let folder = standingFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = SelfCheckCache(folder: folder)
        try expect(cache.load() == nil, "empty cache")
        try cache.save(passed)
        try expectEqual(cache.load(), passed, "round trip")
        try expect(cache.file.path.hasSuffix(".build/commsdeck-selfcheck.json"), "kept in ignored .build")
    },

    Check(name: "standing state: repository lines carry the git state and self-check result") {
        let git = GitStatusSummary(commit: "c6f5bd7aaaa", branch: "main", upstream: "origin/main")
        let repository = RepositoryContext(
            name: "CommsDeckMac", folder: "/x", gitHubAddress: nil, branch: "main", isOpen: true, git: git,
            selfCheck: SelfCheckRecord(commit: "c6f5bd7aaaa", clean: true, passed: 300, failed: 0))
        let lines = RepositoryContext.statusLines([repository], showFolders: false)
        try expect(lines.contains("  git: branch main, at c6f5bd7, clean, up to date with origin/main."), "git line")
        try expect(lines.contains { $0.contains("self-checks passed at c6f5bd7") }, "self-check line")
        let plain = RepositoryContext.statusLines(
            [RepositoryContext(name: "local", folder: "/x", gitHubAddress: nil, branch: "main", isOpen: false)],
            showFolders: false)
        try expect(!plain.contains { $0.contains("git:") || $0.contains("self-checks") }, "nothing when unknown")
    },

    Check(name: "standing state: account usage is saved and shown in the pilot status block") {
        try withTemporaryMailbox { mailbox in
            let store = AccountUsageStore(root: mailbox.root)
            try expect(store.load().isEmpty, "nothing read yet")
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let usage = [
                AccountUsage(seat: "grok", state: .signedOut, fetched: now),
                AccountUsage(seat: "claude", state: .ok, plan: "Max", windows: [
                    UsageWindow(label: "5 hours", usedPercent: 42.4, resetsAt: now.addingTimeInterval(3_600)),
                    UsageWindow(label: "Weekly", usedPercent: 10, resetsAt: nil),
                ], fetched: now.addingTimeInterval(-7_300)),
            ]
            try store.save(usage)
            let loaded = store.load()
            try expectEqual(loaded.map(\.seat), ["claude", "grok"], "round trip, sorted")
            let lines = AccountUsageStore.statusLines(loaded, now: now)
            try expect(lines.first == "Account usage (as the app last read it):", "header")
            try expect(lines.contains { $0.hasPrefix("- Claude (Max): 5 hours 42% used, resets ") && $0.contains("; Weekly 10% used (read 2h ago).") },
                       "percent used and reset time: \(lines)")
            try expect(lines.contains("- Grok: signed out."), "signed out")
            try expect(AccountUsageStore.statusLines([]).isEmpty, "no lines before the first read")

            var briefing = AgentBriefing(seat: "claude", otherAgents: [], policy: .allOff, workspacePath: "/w")
            briefing.accountUsage = loaded
            let status = briefing.pilotStatusBlock(tree: [], budget: OrbitBudget(), now: now.timeIntervalSince1970)
            try expect(status.contains("- Claude (Max): 5 hours 42% used"), "pilot status shows usage")
            try expect(AppReset.removedItems.contains(AccountUsageStore.path), "start over clears it")
        }
    },

    Check(name: "standing state: handover is compact and points to the full log") {
        let event = try JSONDecoder().decode(PilotEvent.self, from: Data("""
            {"kind":"swapped","from":"codex","to":"claude","epoch":3,"time":200,"reason":"owner",
             "adoptedOrbitals":0,"adoptedSuborbitals":0}
            """.utf8))
        let timeline = (1...20).map(pilotNote)
        try expectEqual(AgentBriefing.pilotHistoryCount(timeline), 20, "every pilot note counted")
        let earlier = AgentBriefing.pilotHistory(timeline, limit: AgentBriefing.handoverHistoryLimit)
        try expectEqual(earlier.map(\.id), ["15", "16", "17", "18", "19", "20"], "last six only")
        let tasks = [CommsTask(id: "t", title: "Open", detail: "", holder: "", status: .doing, updated: ""),
                     CommsTask(id: "d", title: "Done", detail: "", holder: "", status: .done, updated: "")]
        var briefing = AgentBriefing(seat: "claude", otherAgents: [], policy: .allOff, workspacePath: "/w")
        briefing.tasks = tasks
        let prompt = briefing.pilotTurnPrompt(notes: [], earlier: earlier, results: [], tree: [],
                                              budget: OrbitBudget(), handover: event, historyTotal: 20)
        try expect(prompt.contains("State at handover: 1 open task on the board; 0 orbitals and 0 suborbitals adopted, 0 working; 0 results waiting."),
                   "state summary")
        try expect(prompt.contains("only the last 6 of 20 messages") && prompt.contains("The full log is kept in the app"),
                   "pointer to the full log")
        try expect(prompt.contains("Latest Pilot conversation (the last 6 messages), oldest first:"), "latest header")
        try expect(prompt.contains("Message 20") && !prompt.contains("Message 14\n"), "older messages left out")
        try expect(prompt.contains("Current Tasks board:\n- Doing · \"Open\""), "Tasks board stays in the status block")
        let ordinary = briefing.pilotTurnPrompt(notes: [], earlier: earlier, results: [], tree: [],
                                                budget: OrbitBudget(), handover: nil, historyTotal: 20)
        try expect(ordinary.contains("Earlier Pilot conversation, oldest first:") && !ordinary.contains("State at handover"),
                   "ordinary turns unchanged")
    },

    Check(name: "standing state: orbitals are asked to keep a step log when they can edit files") {
        var policy = AgentToolPolicy.allOff
        policy.set(AgentCapability.editFiles, to: true)
        let editing = AgentBriefing(seat: "claude", otherAgents: [], policy: policy, workspacePath: "/w")
            .orbitalRules(canLaunch: false, kinds: [], budget: OrbitBudget())
        try expect(editing.contains("append one line saying what you did or found to `.commsdeck-notes/<your name>.md`"),
                   "step log rule")
        try expect(editing.contains("Never stage or commit it."), "never committed")
        let readOnly = AgentBriefing(seat: "claude", otherAgents: [], policy: .allOff, workspacePath: "/w")
            .orbitalRules(canLaunch: false, kinds: [], budget: OrbitBudget())
        try expect(!readOnly.contains(".commsdeck-notes"), "no rule without file editing")
    },
]

private extension Optional {
    func unwrap(_ what: String, file: String = #fileID, line: Int = #line) throws -> Wrapped {
        guard let value = self else { throw CheckFailure(message: "\(what): got nil (\(file):\(line))") }
        return value
    }
}

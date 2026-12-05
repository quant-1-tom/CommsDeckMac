import CommsDeckCore
import Foundation

let orbitalMemoryChecks: [Check] = [
    Check(name: "memory notes: parse timestamps, task IDs and source line numbers") {
        let markdown = "# Audit\r\n\r\n- [2026-01-15T13:45:00Z] [task: build-check] Edited status.\r\n2. Ran checks.\r\n"
        let lines = OrbitalNoteLine.parse(markdown)
        try expectEqual(lines.map(\.number), [3, 4], "retain CRLF source line numbers")
        try expectEqual(lines.map(\.text), ["Edited status.", "Ran checks."], "remove step prefixes")
        try expectEqual(lines.first?.timestamp, ISO8601DateFormatter().date(from: "2026-01-15T13:45:00Z"), "explicit time")
        try expectEqual(lines.first?.taskID, "build-check", "explicit task ID")
        try expect(lines.last?.timestamp == nil && lines.last?.taskID == nil, "plain notes lack metadata")
    },

    Check(name: "memory notes: skip headings and fenced examples and preserve literal bracket text") {
        let markdown = "# Log\n~~~\n- fenced prose\n~~~\n- [task: invalid/id] Keep this.\nPlain step.\n"
        let lines = OrbitalNoteLine.parse(markdown)
        try expectEqual(lines.map(\.number), [5, 6], "ignore fenced content")
        try expectEqual(lines.map(\.text), ["[task: invalid/id] Keep this.", "Plain step."], "keep invalid metadata literal")
        try expect(lines.allSatisfy { $0.taskID == nil }, "no invalid IDs")
    },

    Check(name: "memory notes: red only after ending without a result word") {
        func run(ended: TimeInterval? = nil, closed: Bool = false, report: ResultWord? = nil,
                 succeeded: Bool? = nil) -> OrbitalMemoryRun {
            OrbitalMemoryRun(path: "Audit", seat: "codex", started: 1, ended: ended,
                             closed: closed, report: report, taskID: nil, succeeded: succeeded)
        }
        try expect(!run().endedWithoutReport, "a working brief has not ended")
        try expect(run(ended: 2).endedWithoutReport, "a dead brief without a result is flagged")
        try expect(run(closed: true).endedWithoutReport, "a closed brief without a result is flagged")
        for report in ResultWord.allCases {
            try expect(!run(ended: 2, closed: true, report: report).endedWithoutReport, "\(report) counts as a report")
        }
        try expect(!run(ended: 2, closed: true, succeeded: true).endedWithoutReport,
                   "a completed turn without a verdict displays as Completed")
        try expect(run(ended: 2, closed: true, succeeded: false).endedWithoutReport,
                   "a failed run without a word stays flagged")
    },

    Check(name: "memory notes: load repository steps newest first and read shared memory separately") {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("commsdeck-memory-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let notes = repo.appendingPathComponent(AgentBriefing.orbitalNotesFolder)
        let shared = root.appendingPathComponent("config/claude/projects/example/memory", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        RepositoryStore(root: root).save(RepositoryList(paths: [repo.path]))
        try CommsTaskStore(root: root).save([
            CommsTask(id: "build-check", title: "Verify build", detail: "", holder: Seats.pilot, status: .doing, updated: "")
        ])
        try "- [2026-01-15T13:45:00Z] Older step.\n- [2026-01-15T13:46:00Z] [task: build-check] Newer step."
            .write(to: notes.appendingPathComponent("Audit.md"), atomically: true, encoding: .utf8)
        try "Shared context.".write(to: shared.appendingPathComponent("MEMORY.md"), atomically: true, encoding: .utf8)
        let snapshot = MemorySnapshot.load(root: root)
        try expectEqual(snapshot.steps.map(\.step.text), ["Newer step.", "Older step."], "newest first")
        try expectEqual(snapshot.steps.first?.taskID, "build-check", "task ID resolved from board")
        try expectEqual(snapshot.shared.map { $0.file.lastPathComponent }, ["MEMORY.md"], "shared files listed separately")
        try expectEqual(snapshot.shared.first?.read(), "Shared context.", "read full shared file")
    },
]

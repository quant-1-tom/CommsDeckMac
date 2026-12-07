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

    Check(name: "memory cards: provenance from loaded notes, Unknown for unstored fields, search over note text") {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("commsdeck-memory-cards-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let notes = repo.appendingPathComponent(AgentBriefing.orbitalNotesFolder)
        let shared = root.appendingPathComponent("config/claude/projects/example/memory", isDirectory: true)
        let closed = root.appendingPathComponent("subagents/closed-memory", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        RepositoryStore(root: root).save(RepositoryList(paths: [repo.path]))
        try CommsTaskStore(root: root).save([
            CommsTask(id: "build-check", title: "Verify build", detail: "", holder: Seats.pilot, status: .doing, updated: "")
        ])
        let run = OrbitalMemoryRun(path: "Audit", seat: "codex", started: 0, ended: 2, closed: true, report: nil, taskID: nil)
        try JSONEncoder().encode([run]).write(to: closed.appendingPathComponent("audit.json"))
        let audit = notes.appendingPathComponent("Audit.md")
        let open = notes.appendingPathComponent("Open.md")
        try "- [2026-01-15T13:45:00Z] Older step.\n- [2026-01-15T13:46:00Z] [task: build-check] Newer step.\n"
            .write(to: audit, atomically: true, encoding: .utf8)
        try "- [2026-01-15T13:40:00Z] Plain open step.\n"
            .write(to: open, atomically: true, encoding: .utf8)
        try "Shared context.".write(to: shared.appendingPathComponent("MEMORY.md"), atomically: true, encoding: .utf8)

        let snapshot = MemorySnapshot.load(root: root)
        let steps = snapshot.stepCards
        let sharedCards = snapshot.sharedCards
        try expectEqual(steps.map(\.note), snapshot.steps.map(\.step.text), "step cards are the loaded notes")
        try expectEqual(steps.map(\.note), ["Newer step.", "Older step.", "Plain open step."], "newest note first")
        try expectEqual(sharedCards.map(\.sourceFile), snapshot.shared.map(\.file.path), "shared cards are the loaded files")

        let newer = steps[0]
        let older = steps[1]
        let plain = steps[2]
        let memory = sharedCards[0]
        let iso = ISO8601DateFormatter()
        try expectEqual(newer.orbital, "Audit", "orbital from the closed run")
        try expectEqual(newer.task, "Verify build (build-check)", "task title and id")
        try expectEqual(newer.taskID, "build-check", "task id for the filter")
        try expectEqual(newer.timestamp, iso.date(from: "2026-01-15T13:46:00Z"), "step timestamp")
        try expect(newer.timestampIsStepTime, "explicit step time")
        try expectEqual(URL(fileURLWithPath: newer.sourceFile).resolvingSymlinksInPath().path,
                        audit.resolvingSymlinksInPath().path, "source file")
        try expectEqual(newer.sourceLine, 2, "source line")
        try expectEqual(newer.sourceLineLabel, "2", "line label")
        try expect(newer.closed && newer.endedWithoutReport, "closed run without a result stays flagged")
        try expectEqual(older.task, MemoryCard.unknown, "a note with no task")
        try expectEqual(older.sourceLine, 1, "older source line")
        try expectEqual(plain.orbital, "Open", "orbital from the note file when no run matches")
        try expect(!plain.closed && !plain.endedWithoutReport, "an open note is not a closed run")
        try expectEqual(plain.timestamp, iso.date(from: "2026-01-15T13:40:00Z"), "open step timestamp")

        try expectEqual(memory.orbital, MemoryCard.unknown, "shared file has no orbital")
        try expectEqual(memory.task, MemoryCard.unknown, "shared file has no task")
        try expectEqual(memory.note, "Shared context.", "shared card text is the loaded file")
        try expectEqual(memory.sourceFile, snapshot.shared[0].file.path, "shared source file")
        try expect(memory.sourceLine == nil, "a whole file has no line")
        try expectEqual(memory.sourceLineLabel, MemoryCard.unknown, "missing line is Unknown")
        try expect(memory.timestamp != nil && !memory.timestampIsStepTime, "shared time is the file modification time")
        for card in steps + sharedCards {
            try expectEqual(card.confidence, MemoryCard.unknown, "confidence is not stored")
            try expectEqual(card.type, MemoryCard.unknown, "type is not stored")
            try expectEqual(card.revision, MemoryCard.unknown, "revision is not stored")
        }

        let hidden = MemoryCardQuery(text: "Newer")
        try expectEqual(snapshot.stepCards(matching: hidden).map(\.note), [], "closed notes stay hidden")
        let shown = MemoryCardQuery(text: "  Newer  ", showClosed: true)
        try expectEqual(snapshot.stepCards(matching: shown).map(\.note), ["Newer step."], "search uses the note text")
        let anyCase = MemoryCardQuery(text: "STEP", showClosed: true)
        try expectEqual(snapshot.stepCards(matching: anyCase).map(\.note),
                        ["Newer step.", "Older step.", "Plain open step."], "search ignores case")
        try expectEqual(snapshot.sharedCards(matching: anyCase).map(\.note), [], "step words do not match a shared file")
        try expectEqual(snapshot.stepCards(matching: MemoryCardQuery(text: "Audit", showClosed: true)).map(\.note), [],
                        "search does not match the orbital name")
        try expectEqual(snapshot.sharedCards(matching: MemoryCardQuery(text: "MEMORY")).map(\.note), [],
                        "search does not match the file name")
        try expectEqual(snapshot.sharedCards(matching: MemoryCardQuery(text: "CONTEXT", orbital: "Audit")).map(\.note),
                        ["Shared context."], "shared search ignores the orbital filter")
        let auditOnly = MemoryCardQuery(orbital: "Audit", showClosed: true)
        try expectEqual(snapshot.stepCards(matching: auditOnly).map(\.note), ["Newer step.", "Older step."], "orbital filter")
        let taskOnly = MemoryCardQuery(taskID: "build-check", showClosed: true)
        try expectEqual(snapshot.stepCards(matching: taskOnly).map(\.note), ["Newer step."], "task filter")
        try expectEqual(snapshot.stepCards(matching: MemoryCardQuery(orbital: "Open")).map(\.note), ["Plain open step."],
                        "open orbital stays without showing closed runs")
        try expectEqual(snapshot.sharedCards(matching: MemoryCardQuery(taskID: "build-check")).map(\.note),
                        ["Shared context."], "task filter does not drop shared files")
    },

    Check(name: "memory activity: green levels scale to the busiest day") {
        try expectEqual(MemoryActivityGrid.level(count: 0, maximum: 5), 0, "empty day")
        try expectEqual(MemoryActivityGrid.level(count: 1, maximum: 0), 0, "no maximum")
        try expectEqual(MemoryActivityGrid.level(count: 1, maximum: 1), 4, "only day is darkest")
        try expectEqual((1...8).map { MemoryActivityGrid.level(count: $0, maximum: 8) }, [1, 1, 2, 2, 3, 3, 4, 4], "quarters")
        try expectEqual(MemoryActivityGrid.level(count: 1, maximum: 100), 1, "any note is at least level 1")
        try expectEqual(MemoryActivityGrid.level(count: 9, maximum: 8), 4, "capped at 4")
    },

    Check(name: "memory activity: bucket filtered notes into Sunday weeks with counts and red days") {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("commsdeck-memory-grid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let notes = repo.appendingPathComponent(AgentBriefing.orbitalNotesFolder)
        let closed = root.appendingPathComponent("subagents/closed-memory", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        RepositoryStore(root: root).save(RepositoryList(paths: [repo.path]))
        // Audit ran from 2026-12-02 and ended without a word; Open has no run.
        let run = OrbitalMemoryRun(path: "Audit", seat: "codex", started: 1_796_169_600, ended: 1_796_200_000,
                                   closed: false, report: nil, taskID: nil)
        try JSONEncoder().encode([run]).write(to: closed.appendingPathComponent("audit.json"))
        // 2026-11-29 is a Sunday, 2026-12-05 a Saturday.
        try "- [2026-11-29T00:30:00Z] Sunday open.\n- [2026-11-29T23:30:00Z] Late Sunday open.\n- [2026-12-01T12:00:00Z] Tuesday open.\n"
            .write(to: notes.appendingPathComponent("Open.md"), atomically: true, encoding: .utf8)
        try "- [2026-12-02T10:00:00Z] Wednesday audit.\n- [2026-12-05T10:00:00Z] Saturday audit.\n"
            .write(to: notes.appendingPathComponent("Audit.md"), atomically: true, encoding: .utf8)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try expectNotNilMemory(TimeZone(identifier: "UTC"), "UTC")
        utc.firstWeekday = 2  // the grid must still start weeks on Sunday
        let iso = ISO8601DateFormatter()
        let now = try expectNotNilMemory(iso.date(from: "2026-12-07T09:00:00Z"), "now")  // a Monday
        let snapshot = MemorySnapshot.load(root: root)
        let grid = MemoryActivityGrid(cards: snapshot.stepCards(matching: MemoryCardQuery()), calendar: utc, now: now)

        try expectEqual(grid.weeks.count, 2, "oldest note week through this week")
        try expect(grid.weeks.allSatisfy { $0.count == 7 }, "seven days per week")
        try expectEqual(grid.weeks[0].first?.date, iso.date(from: "2026-11-29T00:00:00Z"), "weeks start on Sunday")
        try expectEqual(grid.weeks[1].first?.date, iso.date(from: "2026-12-06T00:00:00Z"), "second week starts on Sunday")
        try expectEqual(grid.weeks[0].map(\.count), [2, 0, 1, 1, 0, 0, 1], "per-day counts")
        try expectEqual(grid.weeks[0].map(\.level), [4, 0, 2, 2, 0, 0, 2], "levels from the busiest day")
        try expectEqual(grid.weeks[0][0].cards.map(\.note), ["Late Sunday open.", "Sunday open."], "day keeps newest first")
        try expectEqual(grid.weeks[0].map(\.endedWithoutReport), [false, false, false, true, false, false, true], "red days")
        try expectEqual(grid.weeks[1].map(\.inRange), [true, true, false, false, false, false, false], "future days are blank")
        try expectEqual(grid.maximum, 2, "maximum")
        try expectEqual(grid.activeDays.count, 4, "active days")
        try expect(grid.undated.isEmpty, "every note has a date")

        let formatter = MemoryActivityDay.dateFormatter(calendar: utc)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        try expectEqual(grid.weeks[0][0].summary(using: formatter), "2 notes on Nov 29, 2026", "help text")
        try expectEqual(grid.weeks[0][2].summary(using: formatter), "1 note on Dec 1, 2026", "singular help text")

        let auditOnly = MemoryActivityGrid(cards: snapshot.stepCards(matching: MemoryCardQuery(orbital: "Audit")),
                                           calendar: utc, now: now)
        try expectEqual(auditOnly.days.map(\.count).reduce(0, +), 2, "filters are the graph's input")
        try expectEqual(auditOnly.weeks[0].map(\.level), [0, 0, 0, 4, 0, 0, 4], "levels follow the filtered notes")
        let searched = MemoryActivityGrid(cards: snapshot.stepCards(matching: MemoryCardQuery(text: "tuesday")),
                                          calendar: utc, now: now)
        try expectEqual(searched.activeDays.map(\.date), [iso.date(from: "2026-12-01T00:00:00Z")].compactMap { $0 }, "search")
        let wide = MemoryActivityGrid(cards: [], calendar: utc, now: now, minimumWeeks: 20)
        try expectEqual(wide.weeks.count, 20, "empty graph keeps the minimum width")
        try expect(wide.days.allSatisfy { $0.level == 0 && !$0.endedWithoutReport }, "empty graph is all level 0")
    },
]

private func expectNotNilMemory<T>(_ value: T?, _ message: String, file: String = #fileID, line: Int = #line) throws -> T {
    try expect(value != nil, message, file: file, line: line)
    return value!
}

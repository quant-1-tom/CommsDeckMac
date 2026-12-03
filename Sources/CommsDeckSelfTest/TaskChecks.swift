import CommsDeckCore
import Foundation

let taskChecks: [Check] = [
    Check(name: "tasks: a new item is a to-do with one holder, and a blank title is refused") {
        let added = CommsTaskBoard.adding(
            title: "  Land the patch  ", detail: "staged", holder: "Claude",
            id: "t1", updated: "2026-12-03 16:09:00", to: []
        )
        try expectEqual(added?.count, 1, "one task")
        try expectEqual(added?.first?.title, "Land the patch", "title trimmed")
        try expectEqual(added?.first?.holder, "claude", "one holder, stored as a seat id")
        try expectEqual(added?.first?.status, .todo, "starts as to do")
        try expect(CommsTaskBoard.adding(title: "  ", detail: "", holder: "owner", id: "x", updated: "", to: []) == nil,
                   "blank title is refused")
    },

    Check(name: "tasks: handing a task to someone else replaces the holder") {
        let original = [CommsTask(id: "t1", title: "Patch", detail: "", holder: "claude", status: .doing, updated: "a")]
        let handed = CommsTaskBoard.assigning("owner", to: "t1", in: original, updated: "b")
        try expectEqual(handed.first?.holder, "owner", "the new holder replaces the old one")
        try expectEqual(handed.first?.updated, "b", "the handoff is stamped")
        let moved = CommsTaskBoard.setting(.done, of: "t1", in: handed, updated: "c")
        try expectEqual(moved.first?.status, .done, "status moves")
        try expectEqual(moved.first?.holder, "owner", "the holder stays")
    },

    Check(name: "tasks: the board is saved, read back, and a damaged file is kept and never overwritten") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-tasks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CommsTaskStore(root: root)
        try expectEqual(try store.read().count, 0, "missing file is an empty board")
        let tasks = [CommsTask(id: "t1", title: "Patch", detail: "notes", holder: "grok", status: .todo, updated: "t")]
        try store.save(tasks)
        try expectEqual(try store.read(), tasks, "round trip")
        try "not json".write(to: store.fileURL, atomically: true, encoding: .utf8)
        try expectEqual(store.load().count, 0, "read-only load shows nothing for a damaged file")
        var copy: URL?
        do {
            _ = try store.read()
            throw CheckFailure(message: "a damaged file must be an error, not an empty board")
        } catch CommsTaskStoreError.unreadable(let kept) {
            copy = kept
        }
        try expect(copy.map { (try? String(contentsOf: $0, encoding: .utf8)) == "not json" } == true, "the damaged file is copied first")
        try expectEqual(try String(contentsOf: store.fileURL, encoding: .utf8), "not json", "the original is left alone")
        let aside = try store.setAside()
        try expect(aside.map { FileManager.default.fileExists(atPath: $0.path) } == true, "set aside, not deleted")
        try expectEqual(try store.read().count, 0, "a new board starts empty")
    },

    Check(name: "tasks: a new agent holder is notified, the owner and unchanged holders are not") {
        let task = CommsTask(id: "t1", title: "Fix the board", detail: "See review", holder: "claude", status: .todo, updated: "t")
        try expect(CommsTaskBoard.shouldNotify(task, previousHolder: "owner", assignedBy: "owner"), "handed to an agent")
        try expect(!CommsTaskBoard.shouldNotify(task, previousHolder: "claude", assignedBy: "owner"), "same holder")
        var mine = task; mine.holder = "owner"
        try expect(!CommsTaskBoard.shouldNotify(mine, previousHolder: "claude", assignedBy: "owner"), "handed back to the owner")
        var done = task; done.status = .done
        try expect(!CommsTaskBoard.shouldNotify(done, previousHolder: "owner", assignedBy: "owner"), "done tasks do not wake anyone")
        let note = CommsTaskBoard.assignmentNote(for: task)
        try expect(note.contains("Fix the board") && note.contains("See review"), "the note carries title and detail")

        try withTemporaryMailbox { mailbox in
            _ = try mailbox.send(from: Seats.owner, to: task.holder, text: note)
            try expectEqual(mailbox.pending(for: "claude").first?.quiet, false, "the note wakes the agent")
        }
    },

    Check(name: "tasks: each agent's status block lists only its own open tasks") {
        let board = [
            CommsTask(id: "1", title: "Mine to do", detail: "details", holder: "claude", status: .todo, updated: "t"),
            CommsTask(id: "2", title: "Mine done", detail: "", holder: "claude", status: .done, updated: "t"),
            CommsTask(id: "3", title: "Grok's", detail: "", holder: "grok", status: .doing, updated: "t"),
        ]
        let open = CommsTaskBoard.openTasks(for: "claude", in: board)
        try expectEqual(open.map(\.id), ["1"], "open and held by this seat")
        let status = AgentBriefing(seat: "claude", otherAgents: [], policy: .allOff, workspacePath: "/tmp", tasks: open).statusBlock()
        try expect(status.contains("[To do] Mine to do \u{2014} details"), "task listed with its detail")
        try expect(!status.contains("Grok's") && !status.contains("Mine done"), "other seats and done tasks left out")
        let none = AgentBriefing(seat: "claude", otherAgents: [], policy: .allOff, workspacePath: "/tmp").statusBlock()
        try expect(!none.contains("Tasks board"), "no task section when nothing is held")
    },
]

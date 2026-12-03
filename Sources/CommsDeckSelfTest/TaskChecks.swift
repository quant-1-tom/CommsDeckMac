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

    Check(name: "tasks: the board is saved, read back, and a damaged file is an empty board") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-tasks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CommsTaskStore(root: root)
        try expectEqual(store.load().count, 0, "missing file")
        let tasks = [CommsTask(id: "t1", title: "Patch", detail: "notes", holder: "grok", status: .todo, updated: "t")]
        try store.save(tasks)
        try expectEqual(store.load(), tasks, "round trip")
        try "not json".write(to: store.fileURL, atomically: true, encoding: .utf8)
        try expectEqual(store.load().count, 0, "damaged file does not invent tasks")
    },
]

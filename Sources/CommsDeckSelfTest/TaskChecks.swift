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

    Check(name: "tasks: owner completion moves a task to Completed and keeps its outcome") {
        let todo = CommsTask(id: "t1", title: "Patch", detail: "notes", holder: "claude", status: .todo, updated: "a")
        var doing = CommsTask(id: "t2", title: "Review", detail: "notes", holder: "owner", status: .doing, updated: "a")
        doing.outcome = "Verified"
        let tasks = CommsTaskBoard.setting(.done, of: todo.id, in: [todo, doing], updated: "b")
        var completedTodo = todo
        completedTodo.status = .done
        completedTodo.updated = "b"
        try expectEqual(tasks, [completedTodo, doing], "only the selected task moves")

        let completed = CommsTaskBoard.setting(.done, of: doing.id, in: tasks, updated: "c")
        var completedDoing = doing
        completedDoing.status = .done
        completedDoing.updated = "c"
        try expectEqual(completed, [completedTodo, completedDoing], "completion keeps a recorded outcome")
    },

    Check(name: "tasks: deletion removes the selected ID and preserves other tasks") {
        let active = CommsTask(id: "t1", title: "Patch", detail: "", holder: "claude", status: .todo, updated: "a")
        let done = CommsTask(id: "t2", title: "Patch", detail: "", holder: "owner", status: .done, updated: "b")
        let other = CommsTask(id: "t3", title: "Review", detail: "", holder: "owner", status: .doing, updated: "c")
        let remaining = CommsTaskBoard.removing(done.id, from: [active, done, other])
        try expectEqual(remaining, [active, other], "only the selected ID is deleted")
        try expectEqual(CommsTaskBoard.removing(done.id, from: remaining), remaining,
                        "an already deleted task leaves the board unchanged")
        try expectEqual(CommsTaskBoard.removing(active.id, from: remaining), [other], "active tasks can also be deleted")
    },

    Check(name: "tasks: PASSED and verdict-free results update the assignment and keep it open") {
        var passing = CommsTask(id: "t1", title: "Patch", detail: "", holder: "claude", status: .doing, updated: "a")
        passing.blockers = "Earlier blocker"
        let tasks = [passing]
        let passed = CommsTaskBoard.applyingResult(.passed, succeeded: true, final: true, to: "t1",
                                                   in: tasks, updated: "b", outcome: "Build is green.")
        try expectEqual(passed.first?.status, .doing, "PASSED keeps the parent task open")
        try expectEqual(passed.first?.outcome, "Build is green.", "the outcome is recorded on the assignment")
        try expectEqual(passed.first?.updated, "b", "the update is stamped")
        // A completed turn without a verdict updates the assignment the same way.
        let wordless = CommsTaskBoard.applyingResult(nil, succeeded: true, final: true, to: "t1",
                                                     in: tasks, updated: "b", outcome: "Done quietly.")
        try expectEqual(wordless.first?.status, .doing, "a wordless success keeps the parent task open")
        try expectEqual(wordless.first?.outcome, "Done quietly.", "the outcome is recorded on the assignment")
        // Existing edits are kept: a recorded outcome and the earlier blocker survive.
        try expectEqual(passed.first?.blockers, "Earlier blocker", "existing blockers are not cleared")
        var preset = CommsTask(id: "t2", title: "Patch", detail: "", holder: "claude", status: .doing, updated: "a")
        preset.outcome = "Owner wrote this"
        let kept = CommsTaskBoard.applyingResult(.passed, succeeded: true, final: true, to: "t2",
                                                 in: [preset], updated: "b", outcome: "Overwrite attempt")
        try expectEqual(kept, [preset], "a duplicate result leaves the assignment untouched")
        let todo = CommsTask(id: "t3", title: "Patch", detail: "", holder: "claude", status: .todo, updated: "a")
        let staged = CommsTaskBoard.applyingResult(.passed, succeeded: true, final: true, to: "t3",
                                                   in: [todo], updated: "b", outcome: "Early report.")
        try expectEqual(staged.first?.status, .todo, "results never move the stage")
        try expectEqual(staged.first?.outcome, "Early report.", "the outcome still lands")
    },

    Check(name: "tasks: failures record blockers, cancelled and non-final results change nothing") {
        let doing = CommsTask(id: "t1", title: "Patch", detail: "", holder: "claude", status: .doing, updated: "a")
        for word in [ResultWord.failed, .timeout] {
            let blocked = CommsTaskBoard.applyingResult(word, succeeded: false, final: true, to: "t1",
                                                        in: [doing], updated: "b", blockers: "Build broke.")
            try expectEqual(blocked.first?.status, .doing, "\(word.rawValue) keeps the stage")
            try expectEqual(blocked.first?.blockers, "Build broke.", "\(word.rawValue) records the blocker")
            try expectEqual(blocked.first?.outcome, nil, "\(word.rawValue) writes no outcome")
        }
        var noted = CommsTask(id: "t1", title: "Patch", detail: "", holder: "claude", status: .doing, updated: "a")
        noted.blockers = "Owner noted."
        let kept = CommsTaskBoard.applyingResult(.failed, succeeded: false, final: true, to: "t1",
                                                 in: [noted], updated: "b", blockers: "New blocker.")
        try expectEqual(kept.first?.blockers, "Owner noted.", "an existing blocker is not overwritten")
        try expectEqual(kept.first?.status, .doing, "the stage is kept")
        let fresh = CommsTaskBoard.applyingResult(.failed, succeeded: false, final: true, to: "t1",
                                                  in: [doing], updated: "b", blockers: "New blocker.")
        try expectEqual(fresh.first?.blockers, "New blocker.", "a missing blocker is recorded")
        let cancelled = CommsTaskBoard.applyingResult(.cancelled, succeeded: false, final: true, to: "t1",
                                                      in: [doing], updated: "b", blockers: "Cancelled.")
        try expectEqual(cancelled, [doing], "CANCELLED never moves the board")
        let interim = CommsTaskBoard.applyingResult(.passed, succeeded: true, final: false, to: "t1",
                                                    in: [doing], updated: "b", outcome: "Interim.")
        try expectEqual(interim, [doing], "a non-final result never moves the board")
        let unknown = CommsTaskBoard.applyingResult(.passed, succeeded: true, final: true, to: "other",
                                                    in: [doing], updated: "b", outcome: "No link.")
        try expectEqual(unknown, [doing], "a result without a task link changes nothing")
        var completed = CommsTask(id: "t1", title: "Patch", detail: "", holder: "claude", status: .done, updated: "a")
        completed.outcome = "Already reported"
        let repeated = CommsTaskBoard.applyingResult(.passed, succeeded: true, final: true, to: "t1",
                                                     in: [completed], updated: "b", outcome: "Repeat event.")
        try expectEqual(repeated, [completed], "a repeated PASSED event leaves a completed task alone")
    },

    Check(name: "tasks: an orbital launch starts a linked To do task without completing it") {
        let todo = CommsTask(id: "t1", title: "Patch", detail: "", holder: "claude", status: .todo, updated: "a")
        var doing = CommsTask(id: "t2", title: "Review", detail: "", holder: "grok", status: .doing, updated: "a")
        doing.blockers = "Kept"
        var done = CommsTask(id: "t3", title: "Ship", detail: "", holder: "owner", status: .done, updated: "a")
        done.outcome = "Already landed"
        let tasks = [todo, doing, done]

        let started = CommsTaskBoard.starting(todo.id, in: tasks, updated: "b")
        try expectEqual(started[0].status, .doing, "the linked To do task moves to Doing")
        try expectEqual(started[0].updated, "b", "the launch is stamped")
        try expectEqual(started[0].holder, "claude", "the holder stays")
        try expectEqual(started[1], doing, "a task already Doing is untouched")
        try expectEqual(started[2], done, "a Completed task is untouched")
        try expectEqual(started[1].blockers, "Kept", "other fields survive")

        try expectEqual(CommsTaskBoard.starting(todo.id, in: started, updated: "c"), started,
                        "a launch never completes a task: Doing and beyond stay")
        try expectEqual(CommsTaskBoard.starting(done.id, in: tasks, updated: "c"), tasks,
                        "a launch on a Completed task changes nothing")
        try expectEqual(CommsTaskBoard.starting("missing", in: tasks, updated: "c"), tasks,
                        "a launch without a link changes nothing")
        try expectEqual(CommsTaskBoard.starting("", in: tasks, updated: "c"), tasks,
                        "an empty link changes nothing")
    },
]

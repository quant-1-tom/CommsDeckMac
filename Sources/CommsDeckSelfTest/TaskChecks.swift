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

    Check(name: "tasks: the Build brief carries the ID, title, and every filled field") {
        var task = CommsTask(
            id: "ui-04", title: "Make the Tasks panel easy to scan", detail: "  Remove the dropdowns.  ",
            holder: "codex", status: .doing, updated: "a"
        )
        task.allocations = ["UI-04/codex: restyle the task rows", "UI-04/TasksUI: wire delivery"]
        task.blockers = "None"
        task.nextStep = "Verify offline delivery"
        let brief = CommsTaskBoard.brief(task)
        for expected in [
            "Task ID: ui-04",
            "Title: Make the Tasks panel easy to scan",
            "Stage: Doing",
            "Holder: Codex",
            "Remove the dropdowns.",
            "- UI-04/codex: restyle the task rows",
            "- UI-04/TasksUI: wire delivery",
            "Blockers: None",
            "Next step: Verify offline delivery",
        ] {
            try expect(brief.contains(expected), "brief contains “\(expected)”")
        }
        // A minimal task omits the empty sections, and a completed one reports its outcome.
        let minimal = CommsTaskBoard.brief(
            CommsTask(id: "t9", title: "Patch", detail: "", holder: "owner", status: .todo, updated: "a")
        )
        try expect(!minimal.contains("Allocations:"), "a task without allocations lists none")
        try expect(!minimal.contains("Blockers:"), "a task without blockers lists none")
        try expect(!minimal.contains("Outcome:"), "an open task lists no outcome")
        var done = CommsTask(id: "t10", title: "Patch", detail: "", holder: "owner", status: .done, updated: "a")
        done.outcome = "Landed in main."
        let doneBrief = CommsTaskBoard.brief(done)
        try expect(doneBrief.contains("Stage: Completed"), "a completed task says so")
        try expect(doneBrief.contains("Outcome: Landed in main."), "the outcome rides along")
    },

    Check(name: "tasks: Build queues exactly one pilot note per send through the owner route") {
        let task = CommsTask(
            id: "ui-04", title: "Make the Tasks panel easy to scan", detail: "Send the brief.",
            holder: "codex", status: .todo, updated: "a"
        )
        try withTemporaryMailbox { mailbox in
            // One Build click maps to one send on the owner → pilot note route.
            try mailbox.send(from: Seats.owner, to: Seats.pilot, text: CommsTaskBoard.brief(task))
            let pending = mailbox.pending(for: Seats.pilot)
            try expectEqual(pending.count, 1, "one click queues exactly one pilot note")
            try expectEqual(pending.first?.from, Seats.owner, "the owner sends the brief")
            try expect(pending.first?.text.contains("Task ID: ui-04") ?? false,
                       "the queued note carries the task ID")
            try expect(pending.first?.text.contains("Send the brief.") ?? false,
                       "the queued note carries the brief")
            // A second click queues its own note; nothing is deduplicated away.
            try mailbox.send(from: Seats.owner, to: Seats.pilot, text: CommsTaskBoard.brief(task))
            try expectEqual(mailbox.pending(for: Seats.pilot).count, 2, "each click queues its own note")
        }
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

    Check(name: "tasks: an old tasks.json without dependsOn still loads, and links round-trip") {
        let old = #"[{"id":"t1","title":"Patch","detail":"","holder":"claude","status":"todo","updated":"a"}]"#
        let decoded = try JSONDecoder().decode([CommsTask].self, from: Data(old.utf8))
        try expectEqual(decoded.count, 1, "the old board loads")
        try expectEqual(decoded.first?.dependsOn, nil, "no links on an old task")
        var linked = CommsTask(id: "t2", title: "Ship", detail: "", holder: "owner", status: .todo, updated: "a")
        linked.dependsOn = ["t1"]
        let roundTrip = try JSONDecoder().decode([CommsTask].self, from: JSONEncoder().encode(decoded + [linked]))
        try expectEqual(roundTrip.last?.dependsOn, ["t1"], "links survive a save")
    },

    Check(name: "tasks: filters narrow the board without changing any task ID") {
        var a = CommsTask(id: "UI-05", title: "Filters", detail: "search box", holder: "claude", status: .todo, updated: "a")
        a.dependsOn = ["UI-04"]
        let b = CommsTask(id: "UI-04", title: "Rows", detail: "", holder: "grok", status: .done, updated: "a")
        let c = CommsTask(id: "SEC-03", title: "Shell", detail: "Search the egress", holder: "claude", status: .doing, updated: "a")
        let tasks = [a, b, c]
        let filters = [
            CommsTaskFilter(), CommsTaskFilter(query: "search"), CommsTaskFilter(query: "ui-0"),
            CommsTaskFilter(holder: "Claude"), CommsTaskFilter(status: .done),
            CommsTaskFilter(query: "s", holder: "claude", status: .doing), CommsTaskFilter(query: "nothing"),
        ]
        for filter in filters {
            let shown = CommsTaskBoard.filtering(tasks, filter: filter)
            // Every shown task must be the stored task with the same ID, unchanged, in board order.
            for task in shown {
                try expectEqual(tasks.first { $0.id == task.id }, task, "filter keeps \(task.id) and its fields")
            }
            try expectEqual(shown.map(\.id), tasks.map(\.id).filter { id in shown.contains { $0.id == id } },
                            "filter keeps board order")
        }
        try expectEqual(CommsTaskBoard.filtering(tasks, filter: CommsTaskFilter(query: "search")).map(\.id),
                        ["UI-05", "SEC-03"], "search matches notes case-insensitively")
        try expectEqual(CommsTaskBoard.filtering(tasks, filter: CommsTaskFilter(query: "ui-0")).map(\.id),
                        ["UI-05", "UI-04"], "search matches IDs")
        try expectEqual(CommsTaskBoard.filtering(tasks, filter: CommsTaskFilter(holder: "Claude")).map(\.id),
                        ["UI-05", "SEC-03"], "holder filter")
        try expectEqual(CommsTaskBoard.filtering(tasks, filter: CommsTaskFilter(status: .done)).map(\.id),
                        ["UI-04"], "status filter")
        try expectEqual(CommsTaskBoard.filtering(tasks, filter: CommsTaskFilter(query: "s", holder: "claude", status: .doing)).map(\.id),
                        ["SEC-03"], "filters combine")
        // Acting on a filtered row reaches the original task ID.
        let shown = CommsTaskBoard.filtering(tasks, filter: CommsTaskFilter(holder: "grok"))
        let handed = CommsTaskBoard.assigning("owner", to: try expectNotNilTask(shown.first?.id, "a grok row"), in: tasks, updated: "b")
        try expectEqual(handed.map(\.id), tasks.map(\.id), "acting on a filtered row keeps every ID")
        try expectEqual(handed[1].holder, "owner", "the filtered row's original task changed")
    },

    Check(name: "tasks: dependency links refuse cycles, self links, and unknown IDs") {
        let tasks = ["a", "b", "c"].map { CommsTask(id: $0, title: $0, detail: "", holder: "owner", status: .todo, updated: "x") }
        let linked = try expectNotNilTask(CommsTaskBoard.settingDependencies(["a", " a ", ""], of: "b", in: tasks, updated: "y"), "b → a")
        try expectEqual(linked[1].dependsOn, ["a"], "IDs are trimmed and de-duplicated")
        let chain = try expectNotNilTask(CommsTaskBoard.settingDependencies(["b"], of: "c", in: linked, updated: "y"), "c → b")
        try expect(!CommsTaskBoard.hasDependencyCycle(in: chain), "a chain is not a cycle")
        try expect(CommsTaskBoard.settingDependencies(["c"], of: "a", in: chain, updated: "z") == nil, "a → c closes a cycle")
        try expect(CommsTaskBoard.settingDependencies(["a"], of: "a", in: tasks, updated: "z") == nil, "self link refused")
        try expect(CommsTaskBoard.settingDependencies(["ghost"], of: "a", in: tasks, updated: "z") == nil, "unknown ID refused")
        try expect(CommsTaskBoard.settingDependencies(["a"], of: "ghost", in: tasks, updated: "z") == nil, "unknown task refused")
        let cleared = try expectNotNilTask(CommsTaskBoard.settingDependencies([], of: "b", in: linked, updated: "y"), "clear")
        try expectEqual(cleared[1].dependsOn, nil, "an empty list clears the links")
    },

    Check(name: "tasks: a task with an open prerequisite cannot dispatch by Build or Hyperdrive") {
        let pre = CommsTask(id: "pre", title: "Pre", detail: "", holder: "owner", status: .doing, updated: "a")
        var after = CommsTask(id: "after", title: "After", detail: "", holder: "owner", status: .todo, updated: "a")
        after.dependsOn = ["pre"]
        var orphan = CommsTask(id: "orphan", title: "Orphan", detail: "", holder: "owner", status: .todo, updated: "a")
        orphan.dependsOn = ["deleted"]
        let free = CommsTask(id: "free", title: "Free", detail: "", holder: "owner", status: .todo, updated: "a")
        let tasks = [pre, after, orphan, free]
        try expect(!CommsTaskBoard.canDispatch(after, in: tasks), "Build is refused while the prerequisite is Doing")
        try expectEqual(CommsTaskBoard.openPrerequisites(of: after, in: tasks), ["pre"], "the open prerequisite is named")
        try expect(!CommsTaskBoard.canDispatch(orphan, in: tasks), "a missing prerequisite counts as open")
        try expectEqual(TaskScheduler.nextBatch(in: tasks, sent: []).map(\.id), ["free"], "Hyperdrive skips blocked tasks")
        var state = TaskSchedulerState(idleSince: Date(timeIntervalSince1970: 0))
        let decision = TaskScheduler.decide(
            TaskSchedulerInputs(isEnabled: true, isPilotInTurn: false, hasQueuedPilotMessage: false,
                                isCrewWorking: false, now: Date(timeIntervalSince1970: 60)),
            tasks: [pre, after], state: &state)
        try expectEqual(decision, .nothingToSend, "Hyperdrive sends nothing when every To do is blocked")
        try expect(CommsTaskBoard.brief(after).contains("Depends on: pre"), "the brief names its prerequisites")
        let completed = CommsTaskBoard.setting(.done, of: "pre", in: tasks, updated: "b")
        try expect(CommsTaskBoard.canDispatch(after, in: completed), "Completing the prerequisite unblocks dispatch")
        try expectEqual(TaskScheduler.nextBatch(in: completed, sent: []).map(\.id), ["after", "free"], "Hyperdrive offers it then")
    },

    Check(name: "tasks: a PASSED result does not complete a prerequisite or unblock its dependents") {
        let pre = CommsTask(id: "pre", title: "Pre", detail: "", holder: "claude", status: .doing, updated: "a")
        var after = CommsTask(id: "after", title: "After", detail: "", holder: "owner", status: .todo, updated: "a")
        after.dependsOn = ["pre"]
        let result = CommsTaskBoard.applyingResult(.passed, succeeded: true, final: true, to: "pre",
                                                   in: [pre, after], updated: "b", outcome: "Green.")
        try expectEqual(result[0].status, .doing, "PASSED leaves the stage unchanged")
        try expect(!CommsTaskBoard.canDispatch(result[1], in: result), "the dependent stays blocked")
    },

    Check(name: "tasks: bulk assign lists the IDs and holder, and applies only after review") {
        let tasks = ["t1", "t2", "t3"].map { CommsTask(id: $0, title: $0, detail: "", holder: "claude", status: .todo, updated: "a") }
        let review = try expectNotNilTask(
            CommsTaskBoard.reviewingBulkAssign(["t3", "ghost", "t1", "t3"], to: " Grok ", in: tasks), "a review")
        try expectEqual(review.taskIDs, ["t3", "t1"], "only board IDs, once each")
        try expectEqual(review.holder, "grok", "the new holder is a seat id")
        try expect(!review.isConfirmed, "a new review is not confirmed")
        try expect(review.summary.contains("- t3") && review.summary.contains("- t1"), "the review shows every selected ID")
        try expect(review.summary.contains("Grok"), "the review shows the new holder")
        try expectEqual(CommsTaskBoard.applyingBulkAssign(nil, in: tasks, updated: "b"), tasks, "no review does nothing")
        try expectEqual(CommsTaskBoard.applyingBulkAssign(review, in: tasks, updated: "b"), tasks,
                        "an unconfirmed review does nothing")
        let applied = CommsTaskBoard.applyingBulkAssign(review.confirmed(), in: tasks, updated: "b")
        try expectEqual(applied.map(\.holder), ["grok", "claude", "grok"], "only reviewed IDs change holder")
        try expectEqual(applied.map(\.id), tasks.map(\.id), "IDs and order are kept")
        try expectEqual(applied.map(\.status), tasks.map(\.status), "bulk assign never moves the stage")
        try expect(CommsTaskBoard.reviewingBulkAssign([], to: "grok", in: tasks) == nil, "an empty selection has no review")
        try expect(CommsTaskBoard.reviewingBulkAssign(["t1"], to: "  ", in: tasks) == nil, "a blank holder has no review")
    },
]

private func expectNotNilTask<T>(_ value: T?, _ message: String, file: String = #fileID, line: Int = #line) throws -> T {
    guard let value else { throw CheckFailure(message: "\(message): was nil (\(file):\(line))") }
    return value
}

//
//  SchedulerChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the Tasks panel's Hyperdrive: idle detection, batch size,
//  picking the next tasks, the one-message-per-idle-period and only-first-sent
//  rules, the batch message text, and the off state. All offline fakes — the
//  scheduler's decision is pure, so no mailbox, window, or provider is touched.
//

import CommsDeckCore
import Foundation

private func task(_ id: String, _ title: String, _ status: TaskStage) -> CommsTask {
    CommsTask(id: id, title: title, detail: "", holder: "owner", status: status, updated: "t")
}

private func inputs(
    enabled: Bool = true, inTurn: Bool = false, queued: Bool = false, crewWorking: Bool = false,
    secondsAfter: TimeInterval = 0, since: Date? = nil
) -> (TaskSchedulerInputs, TaskSchedulerState) {
    let start = Date(timeIntervalSince1970: 1_000)
    var state = TaskSchedulerState()
    state.idleSince = since
    return (TaskSchedulerInputs(
        isEnabled: enabled, isPilotInTurn: inTurn, hasQueuedPilotMessage: queued,
        isCrewWorking: crewWorking, now: start.addingTimeInterval(secondsAfter)
    ), state)
}

let schedulerChecks: [Check] = [
    Check(name: "hyperdrive: a busy deck is not idle, in any of the three busy ways") {
        let tasks = [task("t1", "Patch", .todo)]
        let cases: [(String, TaskSchedulerInputs)] = [
            ("pilot in a turn", TaskSchedulerInputs(isEnabled: true, isPilotInTurn: true, hasQueuedPilotMessage: false, isCrewWorking: false, now: Date(timeIntervalSince1970: 1_000))),
            ("queued message", TaskSchedulerInputs(isEnabled: true, isPilotInTurn: false, hasQueuedPilotMessage: true, isCrewWorking: false, now: Date(timeIntervalSince1970: 1_000))),
            ("crew working", TaskSchedulerInputs(isEnabled: true, isPilotInTurn: false, hasQueuedPilotMessage: false, isCrewWorking: true, now: Date(timeIntervalSince1970: 1_000))),
        ]
        for (label, busyInput) in cases {
            var busyState = TaskSchedulerState()
            try expectEqual(TaskScheduler.decide(busyInput, tasks: tasks, state: &busyState), .busy,
                            "\(label) keeps the deck busy")
            try expectEqual(busyState.idleSince, nil as Date?, "\(label) clears the idle clock")
        }
    },

    Check(name: "hyperdrive: idle must hold about five seconds before a batch is sent") {
        let tasks = [task("t1", "Patch", .todo)]
        var (input, state) = inputs()
        // First idle tick starts the clock without sending.
        try expectEqual(TaskScheduler.decide(input, tasks: tasks, state: &state), .waitingForIdle,
                        "a fresh idle stretch waits")
        try expect(state.idleSince != nil, "the idle clock started")
        // 4.9 seconds in: still holding.
        input.now = input.now.addingTimeInterval(4.9)
        try expectEqual(TaskScheduler.decide(input, tasks: tasks, state: &state), .waitingForIdle,
                        "just under the hold keeps waiting")
        // 5 seconds: ready to send.
        input.now = input.now.addingTimeInterval(0.1)
        try expectEqual(TaskScheduler.decide(input, tasks: tasks, state: &state), .send(taskIDs: ["t1"]),
                        "the hold elapsed offers the batch")
    },

    Check(name: "hyperdrive: a batch is capped at three To do tasks in board order") {
        let board = [
            task("a", "Doing work", .doing),
            task("b", "First", .todo),
            task("c", "Second", .todo),
            task("d", "Third", .todo),
            task("e", "Fourth", .todo),
            task("f", "Fifth", .todo),
            task("g", "Completed", .done),
        ]
        try expectEqual(TaskScheduler.nextBatch(in: board, sent: []).map { $0.id }, ["b", "c", "d"],
                        "at most three, first in board order, Doing and Done skipped")
        try expectEqual(TaskScheduler.nextBatch(in: [], sent: []).count, 0, "an empty board offers nothing")
        // The decision carries the same capped batch.
        var (input, state) = inputs()
        _ = TaskScheduler.decide(input, tasks: board, state: &state)
        input.now = input.now.addingTimeInterval(6)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state),
                        .send(taskIDs: ["b", "c", "d"]), "the decision offers the capped batch")
    },

    Check(name: "hyperdrive: sent tasks are skipped, and only the batch's first task is marked sent") {
        let board = [
            task("b", "First", .todo),
            task("c", "Second", .todo),
            task("d", "Third", .todo),
            task("e", "Fourth", .todo),
        ]
        try expectEqual(TaskScheduler.nextBatch(in: board, sent: ["b", "c"]).map { $0.id }, ["d", "e"],
                        "already-sent tasks are skipped")
        // Committing a batch marks only its first task: the offered rest stay eligible.
        var state = TaskSchedulerState(sentTaskIDs: ["b"])
        TaskScheduler.commitSent("c", state: &state)
        try expectEqual(state.sentTaskIDs, ["b", "c"], "only the committed task is marked sent")
        try expectEqual(TaskScheduler.nextBatch(in: board, sent: state.sentTaskIDs).map { $0.id },
                        ["d", "e"], "the offered second and third tasks are still eligible")
    },

    Check(name: "hyperdrive: one message per idle period, then the next batch after a busy stretch") {
        let board = [task("b", "First", .todo), task("c", "Second", .todo), task("d", "Third", .todo)]
        var (input, state) = inputs()
        _ = TaskScheduler.decide(input, tasks: board, state: &state)
        input.now = input.now.addingTimeInterval(6)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state),
                        .send(taskIDs: ["b", "c", "d"]), "the first batch goes out once idle")

        // The message was queued: commit its first task. Still the same idle stretch, so no second message.
        TaskScheduler.commitSent("b", state: &state)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .holding,
                        "one message per idle period")

        // The pilot takes the note but does no work: still no second message. Quiet
        // again restarts the idle hold first.
        input.hasQueuedPilotMessage = true
        _ = TaskScheduler.decide(input, tasks: board, state: &state)
        input.hasQueuedPilotMessage = false
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .waitingForIdle,
                        "quiet again restarts the idle hold")
        input.now = input.now.addingTimeInterval(30)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .holding,
                        "quietly idle again does not re-arm the send")

        // The pilot is busy in a turn, then the deck goes idle again: the next batch may go.
        input.isPilotInTurn = true
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .busy,
                        "a pilot turn ends the idle period")
        input.isPilotInTurn = false
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .waitingForIdle,
                        "a new idle stretch starts a fresh hold")
        input.now = input.now.addingTimeInterval(6)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state),
                        .send(taskIDs: ["c", "d"]), "the offered rest lead the next batch")
        TaskScheduler.commitSent("c", state: &state)
        input.now = input.now.addingTimeInterval(30)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .holding,
                        "still one message per idle period, even with one left")
        input.isPilotInTurn = true
        _ = TaskScheduler.decide(input, tasks: board, state: &state)
        input.isPilotInTurn = false
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .waitingForIdle,
                        "a fresh hold after the busy stretch")
        input.now = input.now.addingTimeInterval(30)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state),
                        .send(taskIDs: ["d"]), "the last unsent task is offered")
        TaskScheduler.commitSent("d", state: &state)
        input.now = input.now.addingTimeInterval(60)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .holding,
                        "still one message per idle period")
        // After one more busy stretch, every To do has been sent.
        input.isPilotInTurn = true
        _ = TaskScheduler.decide(input, tasks: board, state: &state)
        input.isPilotInTurn = false
        input.now = input.now.addingTimeInterval(90)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .waitingForIdle,
                        "the fresh hold runs again")
        input.now = input.now.addingTimeInterval(90)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .nothingToSend,
                        "every To do sent: nothing to send")
    },

    Check(name: "hyperdrive: the batch message has the header, each brief, and the closing instruction") {
        let batch = [
            task("b", "First", .todo),
            task("c", "Second", .todo),
        ]
        var first = batch[0]
        first.detail = "does the work"
        let message = TaskScheduler.batchBrief([first] + Array(batch.dropFirst()))
        try expect(message.hasPrefix("Hyperdrive batch\n"), "the message opens with the header")
        try expect(message.contains("Task ID: b"), "the first task's full brief is in the message")
        try expect(message.contains("does the work"), "the first task's detail is in the message")
        try expect(message.contains("Task ID: c"), "every offered task's brief is in the message")
        try expect(message.hasSuffix("Start the first task. Start the others in parallel only if they won't touch the same files as any task already started; leave the rest in To do."),
                   "the message ends with the start-and-parallelize instruction")
        try expectEqual(TaskScheduler.batchBrief([]), "Hyperdrive batch\n\nStart the first task. Start the others in parallel only if they won't touch the same files as any task already started; leave the rest in To do.",
                        "an empty batch is never built, but the text still holds together")
    },

    Check(name: "hyperdrive: the off state sends nothing, even idle with tasks waiting") {
        let board = [task("b", "First", .todo), task("c", "Second", .todo)]
        var (input, state) = inputs(enabled: false)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .off,
                        "off decides nothing")
        try expect(state.sentTaskIDs.isEmpty, "off never marks a task sent")
        // Held over from a previous on period: still nothing goes out while off.
        state.sentTaskIDs = []
        state.idleSince = Date(timeIntervalSince1970: 0)
        input.now = Date(timeIntervalSince1970: 100_000)
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .off,
                        "long idle while off still sends nothing")
        // And a send decision cannot exist while off, whatever the inputs.
        input.isEnabled = false
        input.now = Date(timeIntervalSince1970: 100_001)
        try expect(TaskScheduler.decide(input, tasks: board, state: &state) != .send(taskIDs: ["b"]),
                   "off never produces a send decision")
        // Turning on from off starts a fresh hold instead of firing immediately.
        input.isEnabled = true
        try expectEqual(TaskScheduler.decide(input, tasks: board, state: &state), .waitingForIdle,
                        "turning on waits for a fresh idle hold")
    },

    Check(name: "hyperdrive: the sent set persists through a state round trip") {
        var state = TaskSchedulerState()
        TaskScheduler.commitSent("b", state: &state)
        TaskScheduler.commitSent("c", state: &state)
        // Persisted the way the app stores it: a sorted string array in settings.
        let stored = Array(state.sentTaskIDs).sorted()
        var reloaded = TaskSchedulerState()
        reloaded.sentTaskIDs = Set(stored)
        let board = [task("b", "First", .todo), task("c", "Second", .todo), task("d", "Third", .todo)]
        try expectEqual(TaskScheduler.nextBatch(in: board, sent: reloaded.sentTaskIDs).map { $0.id },
                        ["d"], "a restarted Hyperdrive does not resend")
    },
]

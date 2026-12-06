//
//  TaskScheduler.swift
//  CommsDeckCore
//
//  The Tasks panel's Scheduler: when it is on, the deck sends the next To do
//  task's brief to the pilot through the same route as the Build button, but
//  only once the deck has been idle for a while. The decision is pure so it can
//  be self-checked offline; the app supplies the live idle signals.
//
//  Idle means: the pilot is not in a turn, has no queued message, and no
//  orbital or suborbital is working. Idle must hold about five seconds before
//  anything is sent, and at most one message goes out per idle period — a
//  Hyperdrive batch offering up to three To do tasks. After a send the
//  scheduler waits until the pilot (or the crew) has actually been busy again
//  before it considers another batch, and only the batch's first task is
//  marked sent, so the offered rest stay eligible for later batches.
//

import Foundation

/// What the scheduler wants the app to do on one tick.
public enum TaskSchedulerDecision: Equatable, Sendable {
    /// The toggle is off: nothing is ever sent.
    case off
    /// The deck is busy (working, or a note is waiting for the pilot).
    case busy
    /// Idle, but the idle hold has not elapsed yet.
    case waitingForIdle
    /// Idle long enough: offer these tasks (at most `maxBatchSize`) in one message.
    case send(taskIDs: [String])
    /// Already sent one batch in this idle period; waiting for the pilot to get busy again.
    case holding
    /// Idle long enough, but every To do task has already been sent.
    case nothingToSend
}

/// The live signals the app feeds the scheduler on each tick.
public struct TaskSchedulerInputs: Equatable, Sendable {
    public var isEnabled: Bool
    /// The active pilot is currently answering a note.
    public var isPilotInTurn: Bool
    /// A note is waiting unread in the pilot's inbox.
    public var hasQueuedPilotMessage: Bool
    /// Any orbital or suborbital is working.
    public var isCrewWorking: Bool
    public var now: Date

    public init(isEnabled: Bool, isPilotInTurn: Bool, hasQueuedPilotMessage: Bool, isCrewWorking: Bool, now: Date) {
        self.isEnabled = isEnabled
        self.isPilotInTurn = isPilotInTurn
        self.hasQueuedPilotMessage = hasQueuedPilotMessage
        self.isCrewWorking = isCrewWorking
        self.now = now
    }
}

/// The scheduler's carried-over state. `sentTaskIDs` is persisted across
/// restarts by the app; the idle clock and the one-per-period flag are not.
public struct TaskSchedulerState: Equatable, Sendable {
    /// Task IDs whose brief has already been delivered; never sent again.
    public var sentTaskIDs: Set<String>
    /// When the current idle stretch began, or `nil` while the deck is busy.
    public var idleSince: Date?
    /// True from a send until the pilot or crew has been busy again.
    public var sentThisIdlePeriod: Bool

    public init(sentTaskIDs: Set<String> = [], idleSince: Date? = nil, sentThisIdlePeriod: Bool = false) {
        self.sentTaskIDs = sentTaskIDs
        self.idleSince = idleSince
        self.sentThisIdlePeriod = sentThisIdlePeriod
    }
}

/// The scheduler's rules, kept free of UI and live state so they can be checked.
public enum TaskScheduler {

    /// How long idle must hold before a batch is sent.
    public static let idleHold: TimeInterval = 5

    /// At most this many To do tasks are offered in one idle period's message.
    public static let maxBatchSize = 3

    /// The next batch to offer: the first tasks in board order that are still a
    /// To do, whose brief has not been sent yet, capped at `maxBatchSize`.
    /// Doing and Completed tasks are skipped, as are tasks the scheduler has
    /// already sent, and so is any task with a prerequisite not yet Completed.
    public static func nextBatch(in tasks: [CommsTask], sent: Set<String>) -> [CommsTask] {
        Array(tasks.filter {
            $0.status == .todo && !sent.contains($0.id) && CommsTaskBoard.canDispatch($0, in: tasks)
        }.prefix(maxBatchSize))
    }

    /// Builds the one Hyperdrive message for a batch: a header, then each
    /// task's full Build brief, then the instruction that tells the pilot to
    /// start the first task and only parallelize non-overlapping ones.
    public static func batchBrief(_ batch: [CommsTask]) -> String {
        var lines = ["Hyperdrive batch"]
        for task in batch {
            lines += ["", CommsTaskBoard.brief(task)]
        }
        lines += ["", "Start the first task. Start the others in parallel only if they won't touch the same files as any task already started; leave the rest in To do."]
        return lines.joined(separator: "\n")
    }

    /// Decides what one tick should do and updates the carried-over state.
    /// It never marks a task as sent itself: the app calls `commitSent` only
    /// after the brief was actually queued, so a failed send is retried later.
    public static func decide(
        _ inputs: TaskSchedulerInputs, tasks: [CommsTask], state: inout TaskSchedulerState
    ) -> TaskSchedulerDecision {
        guard inputs.isEnabled else {
            state.idleSince = nil
            state.sentThisIdlePeriod = false
            return .off
        }
        // Real work: a pilot turn or any crew member working. This ends the idle
        // period, so one task at most goes out between two busy stretches.
        if inputs.isPilotInTurn || inputs.isCrewWorking {
            state.idleSince = nil
            state.sentThisIdlePeriod = false
            return .busy
        }
        // A note waiting for the pilot also means the deck is not idle, but it is
        // not work: it must not re-arm the one-per-period rule on its own.
        guard !inputs.hasQueuedPilotMessage else {
            state.idleSince = nil
            return .busy
        }
        if state.idleSince == nil { state.idleSince = inputs.now }
        guard let idleSince = state.idleSince,
              inputs.now.timeIntervalSince(idleSince) >= idleHold else {
            return .waitingForIdle
        }
        if state.sentThisIdlePeriod { return .holding }
        let batch = nextBatch(in: tasks, sent: state.sentTaskIDs)
        guard !batch.isEmpty else {
            return .nothingToSend
        }
        return .send(taskIDs: batch.map { $0.id })
    }

    /// Records that a batch's first task was delivered, so this batch is never
    /// sent again. Only the first task is marked: the offered rest stay
    /// eligible for a later batch.
    public static func commitSent(_ taskID: String, state: inout TaskSchedulerState) {
        state.sentTaskIDs.insert(taskID)
        state.sentThisIdlePeriod = true
    }
}

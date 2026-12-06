//
//  DeliveryReceipt.swift
//  CommsDeckCore
//
//  Durable delivery state transitions and live wait-reason diagnostics.
//
//  Slide 05 ("Know where each note went") & Slide 08 ("Persist the note and
//  recipient before delivery. Record state transitions so the UI can explain
//  every wait") motivate separating:
//    1. Historical transitions (`DeliveryEvent`: queued -> delivered) stored in
//       `log/events.jsonl`.
//    2. Live wait explanations (`WaitReason`) derived from the note flags,
//       adapter capability, and current `SeatState`.
//

import Foundation

/// Lifecycle stage of a note for one specific recipient.
public enum DeliveryStage: String, Codable, Equatable, Sendable {
    /// Persisted to the recipient's inbox and waiting to be taken.
    case queued

    /// Atomically moved from `inbox/<seat>` to `delivered/<seat>`.
    case delivered
}

/// Specific reason a queued note is still waiting to be delivered.
public enum WaitReason: String, Codable, Equatable, Sendable {
    /// Sent with `quiet: true` so the recipient is intentionally not woken.
    case quietFYI = "quiet_fyi"

    /// Delivery held because there is unsent text in the seat's window.
    case unsentDraft = "unsent_draft"

    /// Seat is mid-turn (`presence == .active`); note waits for turn completion hook.
    case seatBusy = "seat_busy"

    /// Seat only supports pull-based MCP (`read_messages`) with no push wakeup.
    case pullOnlySeat = "pull_only_seat"

    /// Seat is currently offline (`presence == .away`).
    case seatOffline = "seat_offline"

    /// Seat has exhausted its usage quota (`presence == .spent`).
    case seatSpent = "seat_spent"

    /// Seat is idle and note is ready in its inbox for immediate pickup.
    case readyInInbox = "ready_in_inbox"

    /// The shared pilot inbox is waiting for a pilot to be chosen.
    case noPilot = "no_pilot"

    /// Concise badge title for compact timeline pills.
    public var shortLabel: String {
        switch self {
        case .quietFYI:
            return "Quiet FYI"
        case .unsentDraft:
            return "Held for draft"
        case .seatBusy:
            return "Seat busy"
        case .pullOnlySeat:
            return "Awaiting poll"
        case .seatOffline:
            return "Seat offline"
        case .seatSpent:
            return "Usage spent"
        case .readyInInbox:
            return "In inbox"
        case .noPilot:
            return "No pilot"
        }
    }

    /// Whether the short label adds anything to the stored `Queued` stage word.
    /// `readyInInbox` only restates that the note is queued, so it is left off pills.
    public var addsDetail: Bool { self != .readyInInbox }

    /// Clear explanation shown in the right-hand Delivery Inspector.
    public var explanation: String {
        switch self {
        case .quietFYI:
            return "Marked quiet — waits for the recipient's next read without waking."
        case .unsentDraft:
            return "Held — unsent draft detected in the seat's window."
        case .seatBusy:
            return "Queued behind a running turn; delivers when the turn finishes."
        case .pullOnlySeat:
            return "Pull-only MCP seat — waiting for the agent to call read_messages."
        case .seatOffline:
            return "Seat is currently offline; note stays safely queued on disk."
        case .seatSpent:
            return "Seat has reached its usage limit; consider handing the task off."
        case .readyInInbox:
            return "Saved in the recipient\u{2019}s inbox on this Mac; it is delivered when the recipient next picks up."
        case .noPilot:
            return "Waiting for the owner to choose a pilot."
        }
    }

    /// Determines why a note is waiting for `seat` given the note's `quiet` flag and `SeatState`.
    public static func evaluate(for seat: String, quiet: Bool, state: SeatState) -> WaitReason {
        if quiet {
            return .quietFYI
        }
        if state.hasUnsentDraft {
            return .unsentDraft
        }
        let descriptor = Seats.descriptor(for: seat)
        if descriptor.deliveryMode == .pullOnlyMCP {
            return .pullOnlySeat
        }
        switch state.presence {
        case .active:
            return .seatBusy
        case .away:
            return .seatOffline
        case .spent:
            return .seatSpent
        case .idle:
            return .readyInInbox
        }
    }
}

/// An immutable state transition recorded in `log/events.jsonl`.
public struct DeliveryEvent: Codable, Equatable, Identifiable, Sendable {

    /// Unique identifier for SwiftUI list diffing (`<noteID>-<recipient>-<stage>`).
    public let id: String

    /// Identifier of the `Note` this transition belongs to.
    public let noteID: String

    /// Canonical recipient seat identifier (e.g. `"claude"`).
    public let recipient: String

    /// Stage reached at `time` (`.queued` or `.delivered`).
    public let stage: DeliveryStage

    /// Snapshot of the wait reason when `stage == .queued`, or `nil` once `.delivered`.
    public let waitReason: WaitReason?

    /// The concrete seat or migration process that took the note.
    public let takenBy: String?

    /// Local timestamp (`yyyy-MM-dd HH:mm:ss`) when this transition occurred.
    public let time: String

    public init(
        noteID: String,
        recipient: String,
        stage: DeliveryStage,
        waitReason: WaitReason? = nil,
        time: String,
        takenBy: String? = nil
    ) {
        self.id = "\(noteID)-\(recipient)-\(stage.rawValue)"
        self.noteID = noteID
        self.recipient = recipient
        self.stage = stage
        self.waitReason = waitReason
        self.time = time
        self.takenBy = takenBy
    }

    /// Compact `HH:mm:ss` clock string extracted from `time` for inspector timelines.
    public var clockTime: String {
        guard time.count >= 19 else { return time }
        let start = time.index(time.startIndex, offsetBy: 11)
        let end = time.index(time.startIndex, offsetBy: 19)
        return String(time[start..<end])
    }
}

/// Complete delivery status for one recipient of a specific `Note`.
public struct RecipientReceipt: Equatable, Identifiable, Sendable {

    /// Recipient seat identifier (unique within a single `NoteDeliveryReport`).
    public var id: String { recipient }

    /// Canonical recipient seat identifier.
    public let recipient: String

    /// Current stage (`.queued` while still in `inbox/`, `.delivered` once taken).
    public let stage: DeliveryStage

    /// Live wait reason if `stage == .queued`, incorporating current `SeatState`; `nil` if delivered.
    public let activeWaitReason: WaitReason?

    /// Timestamp when the note entered the recipient's inbox.
    public let queuedAt: String

    /// Timestamp when the recipient took the note, if delivered.
    public let deliveredAt: String?

    /// Ordered state transition events (`queued`, followed by `delivered` when complete).
    public let events: [DeliveryEvent]

    /// The seat that took this note from the shared inbox.
    public var takenBy: String? {
        events.first(where: { $0.stage == .delivered })?.takenBy
    }

    /// The recipient and, for pilot delivery, the seat that took the note.
    public var recipientDisplayName: String {
        let name = Seats.descriptor(for: recipient).displayName
        guard recipient == Seats.pilot, let takenBy else { return name }
        return "\(name) (\(Seats.descriptor(for: takenBy).displayName))"
    }

    public init(
        recipient: String,
        stage: DeliveryStage,
        activeWaitReason: WaitReason?,
        queuedAt: String,
        deliveredAt: String?,
        events: [DeliveryEvent]
    ) {
        self.recipient = recipient
        self.stage = stage
        self.activeWaitReason = activeWaitReason
        self.queuedAt = queuedAt
        self.deliveredAt = deliveredAt
        self.events = events
    }
}

/// Aggregated delivery report across all recipients of one `Note`.
public struct NoteDeliveryReport: Equatable, Sendable {

    /// The note being inspected.
    public let note: Note

    /// Ordered per-recipient receipts matching `note.recipientSeats`.
    public let recipients: [RecipientReceipt]

    public init(note: Note, recipients: [RecipientReceipt]) {
        self.note = note
        self.recipients = recipients
    }

    /// Number of recipients who have taken this note.
    public var deliveredCount: Int {
        recipients.filter { $0.stage == .delivered }.count
    }

    /// Number of recipients for whom this note is still queued in `inbox/`.
    public var waitingCount: Int {
        recipients.count - deliveredCount
    }

    /// True once every addressed recipient has taken the note.
    public var isFullyDelivered: Bool {
        !recipients.isEmpty && waitingCount == 0
    }
}

// MARK: - Status vocabulary (UX-02)

/// The one set of words the app shows (and VoiceOver reads) for a note, wait,
/// or reply. Every value is derived from a stored event — a `DeliveryEvent`
/// stage, a stored `TurnStep.outcome`, or a send result — and is never stored
/// itself, so the label cannot disagree with the record it describes.
public enum DeliveryStatus: String, CaseIterable, Equatable, Sendable {
    case queued
    case delivered
    case running
    case resultReceived = "result_received"
    case verified
    case failed

    /// The visible word, also read by VoiceOver.
    public var label: String {
        switch self {
        case .queued: return "Queued"
        case .delivered: return "Delivered"
        case .running: return "Running"
        case .resultReceived: return "Result received"
        case .verified: return "Verified"
        case .failed: return "Failed"
        }
    }

    /// SF Symbol shown beside the word; each status has its own shape, not only a colour.
    public var symbolName: String {
        switch self {
        case .queued: return "tray.full.fill"
        case .delivered: return "checkmark.circle.fill"
        case .running: return "arrow.triangle.2.circlepath"
        case .resultReceived: return "arrow.down.circle.fill"
        case .verified: return "checkmark.seal.fill"
        case .failed: return "exclamationmark.octagon.fill"
        }
    }

    /// The stored delivery stage, in the same word.
    public init(stage: DeliveryStage) {
        switch stage {
        case .queued: self = .queued
        case .delivered: self = .delivered
        }
    }

    /// The status a stored tool-step outcome already means, or `nil` when the
    /// output never said (an unknown outcome is not shown as running or done).
    public init?(stepOutcome: String?) {
        switch stepOutcome?.lowercased() {
        case "pending", "in_progress", "running": self = .running
        case "completed": self = .resultReceived
        case "verified", "passed": self = .verified
        case "failed": self = .failed
        default: return nil
        }
    }

    /// `HH:mm` (or `HH:mm:ss`) from a stored `yyyy-MM-dd HH:mm:ss` time; the input unchanged if it is shorter.
    public static func clock(_ time: String, seconds: Bool = false) -> String {
        let endOffset = seconds ? 19 : 16
        guard time.count >= endOffset else { return time }
        let start = time.index(time.startIndex, offsetBy: 11)
        let end = time.index(time.startIndex, offsetBy: endOffset)
        return String(time[start..<end])
    }

    /// The next step the owner can take after a failed send. Always non-empty.
    public static func nextStep(afterFailure message: String) -> String {
        let lowered = message.lowercased()
        if lowered.contains("no active pilot") || lowered.contains("choose a pilot") {
            return "Choose a pilot in the sidebar, then press Build again."
        }
        if lowered.contains("permission") || lowered.contains("not permitted") || lowered.contains("read-only") {
            return "Check that Comms Deck can write to its data folder, then press Build again."
        }
        return "Press Build to send it again. If it fails again, open the Flight Log to see the stored error."
    }

    /// UX-02: the next step after a reply step stored as failed. Names the
    /// stored detail and points at the Flight Log; pressing Build does not
    /// re-run one step. Always non-empty, even with no stored detail.
    public static func nextStep(afterStepFailure detail: String?) -> String {
        let trimmed = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return "Open the Flight Log to see what this step recorded; no error detail was stored."
        }
        return "Open the Flight Log to see the stored error for this step: \(trimmed)"
    }
}

/// A status word with the stored time it came from, ready for a pill, a row, and VoiceOver.
public struct DeliveryStatusLine: Equatable, Sendable {
    public let status: DeliveryStatus

    /// Stored `yyyy-MM-dd HH:mm:ss` time of the event behind `status`, when one exists.
    public let time: String?

    /// Recipient count, for example `"1/2"`, when a note has several recipients.
    public let count: String?

    /// Extra stored context, for example a wait reason or a failure message.
    public let detail: String?

    /// What the owner can do next; set for every `.failed` line.
    public let nextStep: String?

    public init(status: DeliveryStatus, time: String? = nil, count: String? = nil, detail: String? = nil, nextStep: String? = nil) {
        self.status = status
        self.time = time
        self.count = count
        self.detail = detail
        self.nextStep = status == .failed ? (nextStep ?? DeliveryStatus.nextStep(afterFailure: detail ?? "")) : nextStep
    }

    /// Short visible text: `Queued 10:28 · Seat busy`, `Delivered 2/2 10:29`.
    public func text(seconds: Bool = false) -> String {
        var head = status.label
        if let count { head += " \(count)" }
        if let time { head += " \(DeliveryStatus.clock(time, seconds: seconds))" }
        if let detail, status != .failed { head += " \u{00B7} \(detail)" }
        return head
    }

    /// VoiceOver text: the same words as `text`, plus the failure detail and next step.
    public func accessibilityText(seconds: Bool = false) -> String {
        var parts = [text(seconds: seconds)]
        if status == .failed, let detail, !detail.isEmpty { parts.append(detail) }
        if let nextStep { parts.append("Next step: \(nextStep)") }
        return parts.joined(separator: ". ")
    }

    /// UX-02: a reply step's stored outcome as a line, or `nil` when the outcome
    /// was not recorded. A failed step gets a step-specific next step.
    public static func step(outcome: String?, detail: String?) -> DeliveryStatusLine? {
        guard let status = DeliveryStatus(stepOutcome: outcome) else { return nil }
        guard status == .failed else { return DeliveryStatusLine(status: status, detail: detail) }
        return DeliveryStatusLine(status: .failed, detail: detail,
                                  nextStep: DeliveryStatus.nextStep(afterStepFailure: detail))
    }

    /// Visible `Next step: …` text for a reply step row; `nil` unless the step failed.
    public static func stepNextStepText(outcome: String?, detail: String?) -> String? {
        step(outcome: outcome, detail: detail)?.nextStep.map { "Next step: \($0)" }
    }

    /// VoiceOver label for a reply step row: label, word, stored detail, and for
    /// a failed step the same `Next step: …` the row shows.
    public static func stepRowAccessibilityLabel(label: String, outcome: String?, detail: String?) -> String {
        let word = DeliveryStatus(stepOutcome: outcome)?.label ?? "Not recorded"
        return [label, word, detail, stepNextStepText(outcome: outcome, detail: detail)]
            .compactMap { $0 }.joined(separator: ". ")
    }
}

extension DeliveryEvent {
    /// This stored transition in the shared vocabulary.
    public var statusLine: DeliveryStatusLine {
        DeliveryStatusLine(status: DeliveryStatus(stage: stage), time: time)
    }
}

extension RecipientReceipt {
    /// The stored stage for this recipient, with its time and any live wait reason.
    public var statusLine: DeliveryStatusLine {
        switch stage {
        case .delivered:
            return DeliveryStatusLine(status: .delivered, time: deliveredAt ?? events.last(where: { $0.stage == .delivered })?.time)
        case .queued:
            let reason = activeWaitReason.flatMap { $0.addsDetail ? $0.shortLabel : nil }
            return DeliveryStatusLine(status: .queued, time: queuedAt, detail: reason)
        }
    }
}

extension NoteDeliveryReport {
    /// One status for the whole note, derived only from the stored receipts.
    /// Fully delivered notes show the latest delivery time; otherwise the
    /// first queued recipient's queue time and wait reason.
    public var statusLine: DeliveryStatusLine {
        let total = recipients.count
        let count = total > 1 ? "\(isFullyDelivered ? deliveredCount : waitingCount)/\(total)" : nil
        if isFullyDelivered {
            let latest = recipients.compactMap { $0.statusLine.time }.max()
            return DeliveryStatusLine(status: .delivered, time: latest, count: count)
        }
        guard let waiting = recipients.first(where: { $0.stage == .queued }) else {
            return DeliveryStatusLine(status: .queued, time: note.time, count: count)
        }
        let line = waiting.statusLine
        return DeliveryStatusLine(status: .queued, time: line.time, count: count, detail: total > 1 ? nil : line.detail)
    }
}

extension CommsTaskBoard {
    /// True when `note` is an owner-to-pilot Build or Hyperdrive brief that carries `taskID`.
    /// Lets a task row read its status from the stored note instead of keeping its own copy.
    public static func isBrief(_ note: Note, forTaskID taskID: String) -> Bool {
        guard note.from == Seats.owner, note.recipientSeats.contains(Seats.pilot) else { return false }
        let marker = "Task ID: \(taskID)"
        return note.text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == marker }
    }
}

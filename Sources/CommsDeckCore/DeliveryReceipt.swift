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
            return "Queued"
        case .noPilot:
            return "No pilot"
        }
    }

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
            return "Persisted in local inbox and ready for immediate delivery."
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

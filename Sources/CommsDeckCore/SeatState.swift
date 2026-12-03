//
//  SeatState.swift
//  CommsDeckCore
//
//  Observable operational state for each seat on disk (`seats/<seat>.json`).
//
//  Slide 02 ("Visibility") & Slide 05 ("See why a note is waiting") require the
//  deck to distinguish an active/busy turn, an idle ready seat, an unsent draft
//  in the terminal composer, an offline/away seat, and an out-of-usage ("spent") seat.
//

import Foundation

/// Operational availability of a seat.
public enum SeatPresence: String, Codable, CaseIterable, Equatable, Sendable {
    /// Currently executing a turn or working on a task.
    case active

    /// Connected and ready to receive a note immediately.
    case idle

    /// Terminal window or app is not running / has not checked in yet.
    case away

    /// Plan or token quota is exhausted until reset.
    case spent

    /// Short human-readable label displayed in sidebars and inspectors.
    public var label: String {
        switch self {
        case .active:
            return "Active"
        case .idle:
            return "Idle"
        case .away:
            return "Away"
        case .spent:
            return "Spent"
        }
    }
}

/// Persisted snapshot of one seat's status in `<root>/seats/<seat>.json`.
public struct SeatState: Codable, Equatable, Sendable {

    /// Canonical lowercase seat identifier.
    public let seat: String

    /// Current availability state.
    public var presence: SeatPresence

    /// Optional short description of what the agent is doing (set via MCP `set_status`).
    public var statusText: String?

    /// True when the terminal adapter detects unsent text in the seat's input line,
    /// preventing wake paste from clobbering the user's or agent's draft.
    public var hasUnsentDraft: Bool

    /// Local timestamp (`yyyy-MM-dd HH:mm:ss`) when this record was last updated.
    public var updatedAt: String

    /// Unix epoch seconds when this seat last interacted with the relay.
    public var lastSeenEpoch: Double

    public init(
        seat: String,
        presence: SeatPresence = .idle,
        statusText: String? = nil,
        hasUnsentDraft: Bool = false,
        updatedAt: String,
        lastSeenEpoch: Double
    ) {
        self.seat = seat
        self.presence = presence
        self.statusText = statusText
        self.hasUnsentDraft = hasUnsentDraft
        self.updatedAt = updatedAt
        self.lastSeenEpoch = lastSeenEpoch
    }

    /// Default state for a seat that has not written a `seats/<seat>.json` file yet.
    ///
    /// Primary pilot seats default to `.idle` once connected; pull-only seats default
    /// to `.idle` (polling) so the Delivery Inspector can surface their pull-only nature.
    public static func initial(for seat: String) -> SeatState {
        SeatState(
            seat: seat,
            presence: .idle,
            statusText: nil,
            hasUnsentDraft: false,
            updatedAt: "",
            lastSeenEpoch: 0
        )
    }
}

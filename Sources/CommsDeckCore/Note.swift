//
//  Note.swift
//  CommsDeckCore
//
//  The record of one note sent from one seat to others.
//

import Foundation

/// A note passed between seats (agents, or the owner).
///
/// Each note is persisted to the chronological log (`log/messages.jsonl`) before
/// delivery ("Queue first") and written as one JSON file per recipient into
/// `inbox/<seat>/<id>.json`. The JSON keys match the original comms-deck schema.
public struct Note: Codable, Equatable, Identifiable, Sendable {

    /// The record type. Always `"message"` for a note.
    public let kind: String

    /// A unique, time-sortable id: `<nanoseconds>-<pid>`.
    /// Sorting lexicographically by id sorts chronologically by send time.
    public let id: String

    /// The seat that sent the note (for example `"owner"` or `"codex"`).
    public let from: String

    /// The resolved recipient seat ids joined with `+` (for example `"codex+claude"`).
    public let to: String

    /// The local send time, formatted `yyyy-MM-dd HH:mm:ss`.
    public let time: String

    /// The host name of the Mac that originated the note.
    public let machine: String

    /// A quiet note is an FYI: it does not wake the recipient and waits for their next read.
    public let quiet: Bool

    /// A private/local-only note is excluded from any future external Flight Log export.
    public let isPrivate: Bool

    /// The trimmed message body.
    public let text: String

    /// Maps Swift property names to on-disk JSON keys.
    enum CodingKeys: String, CodingKey {
        case kind, id, from, to, time, machine, quiet, text
        case isPrivate = "private"
    }

    /// Creates a note from explicit fields. Production callers normally use `Mailbox.send`,
    /// which generates the monotonic `id` and local `time` stamp automatically.
    public init(
        kind: String = "message",
        id: String,
        from: String,
        to: String,
        time: String,
        machine: String,
        quiet: Bool,
        isPrivate: Bool,
        text: String
    ) {
        self.kind = kind
        self.id = id
        self.from = from
        self.to = to
        self.time = time
        self.machine = machine
        self.quiet = quiet
        self.isPrivate = isPrivate
        self.text = text
    }

    /// The individual recipient seat identifiers unpacked from `to`, preserving order.
    public var recipientSeats: [String] {
        to.split(separator: "+").map(String.init)
    }

    /// Compact `HH:mm` clock string extracted from `time` (`yyyy-MM-dd HH:mm:ss`) for timeline rows.
    public var shortClockTime: String {
        // Format is "yyyy-MM-dd HH:mm:ss" (19 characters); indices 11..<16 hold "HH:mm".
        guard time.count >= 16 else { return time }
        let start = time.index(time.startIndex, offsetBy: 11)
        let end = time.index(time.startIndex, offsetBy: 16)
        return String(time[start..<end])
    }
}

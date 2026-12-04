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

    /// The role through which the note was sent.
    public let via: String?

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

    /// How many agent-to-agent handoffs led here. A note from the owner is 0.
    /// The ask is 1 and the answer is 2; anything further waits quietly so two agents cannot loop.
    public let hops: Int

    /// Files attached to the note. The files themselves are in `AttachmentStore`.
    public let attachments: [NoteAttachment]

    /// Maps Swift property names to on-disk JSON keys.
    enum CodingKeys: String, CodingKey {
        case kind, id, from, to, time, machine, quiet, text, hops, attachments, via
        case isPrivate = "private"
    }

    /// Creates a note from explicit fields. Production callers normally use `Mailbox.send`,
    /// which generates the monotonic `id` and local `time` stamp automatically.
    public init(
        kind: String = "message",
        id: String,
        from: String,
        to: String,
        via: String? = nil,
        time: String,
        machine: String,
        quiet: Bool,
        isPrivate: Bool,
        text: String,
        hops: Int = 0,
        attachments: [NoteAttachment] = []
    ) {
        self.kind = kind
        self.id = id
        self.from = from
        self.to = to
        self.via = via
        self.time = time
        self.machine = machine
        self.quiet = quiet
        self.isPrivate = isPrivate
        self.text = text
        self.hops = hops
        self.attachments = attachments
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "message"
        id = try container.decode(String.self, forKey: .id)
        from = try container.decode(String.self, forKey: .from)
        to = try container.decode(String.self, forKey: .to)
        via = try container.decodeIfPresent(String.self, forKey: .via)
        time = try container.decode(String.self, forKey: .time)
        machine = try container.decode(String.self, forKey: .machine)
        quiet = try container.decodeIfPresent(Bool.self, forKey: .quiet) ?? false
        isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        text = try container.decode(String.self, forKey: .text)
        hops = try container.decodeIfPresent(Int.self, forKey: .hops) ?? 0
        attachments = try container.decodeIfPresent([NoteAttachment].self, forKey: .attachments) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(from, forKey: .from)
        try container.encode(to, forKey: .to)
        try container.encodeIfPresent(via, forKey: .via)
        try container.encode(time, forKey: .time)
        try container.encode(machine, forKey: .machine)
        try container.encode(quiet, forKey: .quiet)
        try container.encode(isPrivate, forKey: .isPrivate)
        try container.encode(text, forKey: .text)
        if hops != 0 {
            try container.encode(hops, forKey: .hops)
        }
        if !attachments.isEmpty {
            try container.encode(attachments, forKey: .attachments)
        }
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

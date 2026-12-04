//
//  Mailbox.swift
//  CommsDeckCore
//
//  The local relay and mailbox: durable notes, atomic inbox queues, delivery
//  state transitions, and observable seat state on disk.
//
//  Directory layout under `root` (`~/Library/Application Support/CommsDeck` by default):
//
//      log/messages.jsonl           append-only chronological record of every sent note
//      log/events.jsonl             append-only per-recipient transitions (queued -> delivered)
//      inbox/<seat>/<id>.json       notes currently waiting for <seat>
//      delivered/<seat>/<id>.json   notes atomically taken by <seat>
//      seats/<seat>.json            latest observable presence, status text, and draft flag
//
//  Design invariants (Slide 08 — "System Design"):
//    1. Queue first: `send` persists the note and its `queued` transition events
//       locally before any wake or delivery step.
//    2. Exactly-once take: `take` uses POSIX `rename(2)` from `inbox/` to `delivered/`,
//       so concurrent readers can never both claim the same inbox copy.
//    3. Stateless handle: `Mailbox` holds no mutable in-memory cache, allowing the
//       macOS UI and multiple stdio MCP child processes to share the same folder safely.
//

import Darwin
import Foundation

/// User-facing validation errors reported by `Mailbox`.
public enum MailboxError: Error, LocalizedError, Equatable {
    /// The note text was empty after trimming whitespace and newlines.
    case emptyNote
    /// The sender seat name was empty.
    case unknownSender
    /// The `to` expression resolved to zero recipients.
    case noRecipients
    /// A token in the `to` expression did not match any known seat.
    case unknownSeat(String)

    public var errorDescription: String? {
        switch self {
        case .emptyNote:
            return "The note is empty."
        case .unknownSender:
            return "The sender name is empty."
        case .noRecipients:
            return "No recipients were given. Try a seat name, several seats, or all."
        case .unknownSeat(let name):
            return "Unknown seat '\(name)'. Seats are: \(Seats.known.joined(separator: ", ")), all."
        }
    }
}

/// File-backed local relay shared by the macOS app and stdio MCP servers.
public final class Mailbox {

    /// Monotonic counter within this process so two notes sent within the same
    /// millisecond or clock tick still sort strictly in send order.
    private static let sequenceLock = NSLock()
    private static var sequenceCounter: UInt64 = 0

    /// Root directory containing `log/`, `inbox/`, `delivered/`, and `seats/`.
    public let root: URL

    /// File manager used for directory creation and enumeration.
    private let fileManager: FileManager

    /// Creates a mailbox handle rooted at `root`. Subdirectories are created lazily on write.
    public init(root: URL, fileManager: FileManager = .default) {
        self.root = root
        self.fileManager = fileManager
    }

    /// Default storage location: `~/Library/Application Support/CommsDeck`,
    /// overridable via `COMMS_DECK_HOME` for isolated testing or pilot sandboxes.
    public static func defaultRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["COMMS_DECK_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("CommsDeck", isDirectory: true)
    }

    // MARK: - Sending ("Queue First")

    /// Persists a note to the chronological log, writes one inbox file per recipient,
    /// and records `.queued` delivery events explaining any initial wait condition.
    ///
    /// - Parameters:
    ///   - sender: Sending seat identifier (e.g. `"owner"` or `"codex"`).
    ///   - recipients: Recipient expression (e.g. `"codex, claude"`, `"all"`, `"all -grok"`).
    ///   - via: The role that sent or received the note, if any.
    ///   - rawText: Message body; leading and trailing whitespace is trimmed.
    ///   - quiet: When `true`, marks the note as a non-waking FYI.
    ///   - isPrivate: When `true`, marks the note local-only / private.
    ///   - attachments: Files to attach. They are copied into `AttachmentStore` first, so a
    ///     note with attachments may have empty text.
    ///   - now: Timestamp override for deterministic testing.
    /// - Returns: The persisted `Note`.
    @discardableResult
    public func send(
        from sender: String,
        to recipients: String,
        via: String? = nil,
        text rawText: String,
        quiet: Bool = false,
        isPrivate: Bool = false,
        hops: Int = 0,
        attachments files: [URL] = [],
        now: Date = Date()
    ) throws -> Note {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !files.isEmpty else { throw MailboxError.emptyNote }
        try AttachmentStore.validate(files, fileManager: fileManager)

        let normalizedSender = sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedSender.isEmpty else { throw MailboxError.unknownSender }

        let targets = try Recipients.resolve(recipients, sender: normalizedSender)
        let timeString = Mailbox.timestamp(for: now)
        let noteID = Mailbox.makeID(now: now)
        let attached = try AttachmentStore(root: root, fileManager: fileManager).save(files, noteID: noteID)

        let note = Note(
            id: noteID,
            from: normalizedSender,
            to: targets.joined(separator: "+"),
            via: via ?? (normalizedSender == Seats.owner && targets == [Seats.pilot] ? Seats.pilot : nil),
            time: timeString,
            machine: ProcessInfo.processInfo.hostName,
            quiet: quiet,
            isPrivate: isPrivate,
            text: text,
            hops: hops,
            attachments: attached
        )

        // 1. Queue first: write each recipient's atomic inbox file.
        for seat in targets {
            try write(note, toInboxOf: seat)
        }

        // 2. Append the canonical note record to the chronological message log.
        try JsonLinesStore.append(note, to: messagesLogFile, fileManager: fileManager)

        // 3. Record a `.queued` state transition per recipient with its initial wait reason.
        let pilotSeat = targets.contains(Seats.pilot) ? PilotStore(root: root).currentSeat() : nil
        for seat in targets {
            let reason = waitReason(for: seat, quiet: quiet, pilotSeat: pilotSeat)
            let event = DeliveryEvent(
                noteID: note.id,
                recipient: seat,
                stage: .queued,
                waitReason: reason,
                time: timeString
            )
            try JsonLinesStore.append(event, to: eventsLogFile, fileManager: fileManager)
        }

        return note
    }

    // MARK: - Reading & Taking

    /// Returns the number of notes currently waiting in `seat`'s inbox without consuming them.
    public func pendingCount(for seat: String) -> Int {
        inboxFiles(for: seat).count
    }

    /// Returns the notes waiting in `seat`'s inbox, oldest first, without consuming them.
    public func pending(for seat: String) -> [Note] {
        inboxFiles(for: seat).compactMap { readNote(at: $0) }
    }

    /// Atomically takes every waiting note from `seat`'s inbox, moves it to `delivered/<seat>`,
    /// and appends a `.delivered` transition event for each taken note.
    ///
    /// The pilot inbox keeps private notes. The include filter can leave other notes queued.
    public func take(
        for seat: String,
        takenBy: String? = nil,
        now: Date = Date(),
        where include: (Note) -> Bool = { _ in true }
    ) throws -> [Note] {
        let notes = try moveToDelivered(for: seat, takenBy: takenBy, now: now, where: include)
        if seat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != Seats.pilot {
            touchSeatSeen(seat, now: now)
        }
        return notes
    }

    /// Archives legacy inbox notes without checking the seat in.
    func archiveLegacyNotes(for seat: String, where include: (Note) -> Bool) throws {
        _ = try moveToDelivered(for: seat, takenBy: "migration", now: Date(), where: include)
    }

    private func moveToDelivered(
        for seat: String,
        takenBy: String?,
        now: Date,
        where include: (Note) -> Bool
    ) throws -> [Note] {
        let normalizedSeat = seat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let done = deliveredFolder(for: normalizedSeat)
        let timeString = Mailbox.timestamp(for: now)
        var taken: [Note] = []

        for file in inboxFiles(for: normalizedSeat) {
            guard let note = readNote(at: file),
                  normalizedSeat != Seats.pilot || !note.isPrivate,
                  include(note) else { continue }
            try fileManager.createDirectory(at: done, withIntermediateDirectories: true)
            let target = done.appendingPathComponent(file.lastPathComponent)

            // `rename(2)` is atomic on APFS/POSIX: if two processes race, only one succeeds.
            guard Darwin.rename(file.path, target.path) == 0 else {
                if errno == ENOENT { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            taken.append(note)
            let deliveredEvent = DeliveryEvent(
                noteID: note.id,
                recipient: normalizedSeat,
                stage: .delivered,
                time: timeString,
                takenBy: takenBy
            )
            try? JsonLinesStore.append(deliveredEvent, to: eventsLogFile, fileManager: fileManager)
        }

        return taken
    }

    // MARK: - Chronological Timeline & Delivery Reports

    /// Returns all notes in chronological order (oldest first) for the Comms feed.
    ///
    /// Reads `log/messages.jsonl` as the primary source of truth and merges any
    /// pre-existing `inbox/` or `delivered/` JSON files that predate the log.
    public func timeline() -> [Note] {
        var byID: [String: Note] = [:]
        var orderedIDs: [String] = []

        for note in JsonLinesStore.readAll(Note.self, from: messagesLogFile) {
            if byID[note.id] == nil {
                orderedIDs.append(note.id)
            }
            byID[note.id] = note
        }

        // Discover any notes written before `messages.jsonl` existed.
        for seat in Seats.known {
            for file in inboxFiles(for: seat) + deliveredFiles(for: seat) {
                if let note = readNote(at: file), byID[note.id] == nil {
                    byID[note.id] = note
                    orderedIDs.append(note.id)
                }
            }
        }

        return orderedIDs
            .sorted()
            .compactMap { byID[$0] }
    }

    /// Builds a complete `NoteDeliveryReport` for a single note, combining recorded
    /// `DeliveryEvent` transitions with live inbox presence and seat availability.
    public func deliveryReport(for note: Note) -> NoteDeliveryReport {
        let allEvents = JsonLinesStore.readAll(DeliveryEvent.self, from: eventsLogFile)
            .filter { $0.noteID == note.id }
        let pilotSeat = PilotStore(root: root).currentSeat()
        return buildReport(for: note, noteEvents: allEvents, pilotSeat: pilotSeat)
    }

    /// Efficiently builds delivery reports for a batch of notes using a single pass over `events.jsonl`.
    public func deliveryReports(for notes: [Note]) -> [String: NoteDeliveryReport] {
        guard !notes.isEmpty else { return [:] }
        let allEvents = JsonLinesStore.readAll(DeliveryEvent.self, from: eventsLogFile)
        let eventsByNote = Dictionary(grouping: allEvents, by: \.noteID)

        // Cache seat states and waiting note IDs per seat so we don't hit disk repeatedly.
        var statesBySeat: [String: SeatState] = [:]
        var waitingIDsBySeat: [String: Set<String>] = [:]
        let pilotSeat = PilotStore(root: root).currentSeat()
        for seat in Seats.known {
            statesBySeat[seat] = seatState(for: seat)
            let ids = inboxFiles(for: seat).map { $0.deletingPathExtension().lastPathComponent }
            waitingIDsBySeat[seat] = Set(ids)
        }

        if let pilotSeat, statesBySeat[pilotSeat] == nil {
            statesBySeat[pilotSeat] = seatState(for: pilotSeat)
        }

        var reports: [String: NoteDeliveryReport] = [:]
        for note in notes {
            let noteEvents = eventsByNote[note.id] ?? []
            reports[note.id] = buildReport(
                for: note,
                noteEvents: noteEvents,
                pilotSeat: pilotSeat,
                cachedStates: statesBySeat,
                cachedWaitingIDs: waitingIDsBySeat
            )
        }
        return reports
    }

    // MARK: - Deleting a Note

    /// Removes one note from this Mac's history: its line in the message log, its delivery
    /// records, and any copy still waiting in an inbox or already taken from one. Returns
    /// whether anything was removed. An id that is not a note id is refused.
    ///
    /// This cannot reach into an agent's own memory: an agent that already read the note
    /// keeps what it remembers.
    @discardableResult
    public func deleteNote(id: String) throws -> Bool {
        guard TurnTraceStore.isSafeNoteID(id) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let decoder = JSONDecoder()
        var removed = try JsonLinesStore.removeLines(from: messagesLogFile, fileManager: fileManager) { line in
            (try? decoder.decode(Note.self, from: line))?.id == id
        }
        try JsonLinesStore.removeLines(from: eventsLogFile, fileManager: fileManager) { line in
            (try? decoder.decode(DeliveryEvent.self, from: line))?.noteID == id
        }
        for base in ["inbox", "delivered"] {
            let folders = (try? fileManager.contentsOfDirectory(
                at: root.appendingPathComponent(base, isDirectory: true),
                includingPropertiesForKeys: nil
            )) ?? []
            for folder in folders {
                let file = folder.appendingPathComponent("\(id).json")
                if fileManager.fileExists(atPath: file.path) {
                    try fileManager.removeItem(at: file)
                    removed += 1
                }
            }
        }
        if try AttachmentStore(root: root, fileManager: fileManager).remove(noteID: id) {
            removed += 1
        }
        return removed > 0
    }

    // MARK: - Seat State Management

    /// Reads the current `SeatState` for `seat`, or returns `SeatState.initial(for:)` if none is saved yet.
    public func seatState(for seat: String) -> SeatState {
        let normalized = seat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let file = seatStateFile(for: normalized)
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(SeatState.self, from: data) else {
            return SeatState.initial(for: normalized)
        }
        return decoded
    }

    /// Updates and atomically persists observable state for `seat`.
    ///
    /// Pass `nil` for optional parameters (`presence`, `hasUnsentDraft`) to preserve their existing values.
    @discardableResult
    public func updateSeatState(
        for seat: String,
        presence: SeatPresence? = nil,
        statusText: String?? = nil,
        hasUnsentDraft: Bool? = nil,
        now: Date = Date()
    ) throws -> SeatState {
        let normalized = seat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var state = seatState(for: normalized)
        if let presence {
            state.presence = presence
        }
        if let statusText {
            let trimmed = statusText?.trimmingCharacters(in: .whitespacesAndNewlines)
            state.statusText = (trimmed?.isEmpty == false) ? trimmed : nil
        }
        if let hasUnsentDraft {
            state.hasUnsentDraft = hasUnsentDraft
        }
        state.updatedAt = Mailbox.timestamp(for: now)
        state.lastSeenEpoch = now.timeIntervalSince1970

        let folder = seatsFolder
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: seatStateFile(for: normalized), options: .atomic)
        return state
    }

    // MARK: - Configured Seats

    /// Seats that have been set up on this Mac, in display order.
    ///
    /// A seat is *configured* once a state record (`seats/<seat>.json`) exists for it.
    /// That happens when an agent checks in over MCP (`set_status`, `read_messages`),
    /// or when the app finishes connecting it (for example, a successful Grok sign-in).
    /// Seats in the built-in catalog that have no record are simply not set up yet, so
    /// the UI leaves them out. The owner and pilot role are excluded.
    public func configuredSeatIDs() -> [String] {
        let files = (try? fileManager.contentsOfDirectory(at: seatsFolder, includingPropertiesForKeys: nil)) ?? []
        let ids = files
            .filter { $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { $0 != Seats.owner && $0 != Seats.pilot }
        return Seats.displayOrder(ids)
    }

    /// Whether `seat` has been set up (see `configuredSeatIDs()`).
    public func isConfigured(_ seat: String) -> Bool {
        let normalized = seat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized != Seats.pilot else { return false }
        return fileManager.fileExists(atPath: seatStateFile(for: normalized).path)
    }

    /// Forgets a seat's state record, returning it to "not set up".
    ///
    /// Notes already queued for the seat stay in its inbox. Returns `true` if a record was removed.
    @discardableResult
    public func removeSeatState(for seat: String) throws -> Bool {
        let normalized = seat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let file = seatStateFile(for: normalized)
        guard fileManager.fileExists(atPath: file.path) else { return false }
        try fileManager.removeItem(at: file)
        return true
    }

    // MARK: - Internal Helpers

    private var messagesLogFile: URL {
        root.appendingPathComponent("log", isDirectory: true)
            .appendingPathComponent("messages.jsonl")
    }

    private var eventsLogFile: URL {
        root.appendingPathComponent("log", isDirectory: true)
            .appendingPathComponent("events.jsonl")
    }

    private var seatsFolder: URL {
        root.appendingPathComponent("seats", isDirectory: true)
    }

    private func seatStateFile(for seat: String) -> URL {
        seatsFolder.appendingPathComponent("\(seat).json")
    }

    private func inboxFolder(for seat: String) -> URL {
        root.appendingPathComponent("inbox", isDirectory: true)
            .appendingPathComponent(seat, isDirectory: true)
    }

    private func deliveredFolder(for seat: String) -> URL {
        root.appendingPathComponent("delivered", isDirectory: true)
            .appendingPathComponent(seat, isDirectory: true)
    }

    private func inboxFiles(for seat: String) -> [URL] {
        sortedJSONFiles(in: inboxFolder(for: seat))
    }

    private func deliveredFiles(for seat: String) -> [URL] {
        sortedJSONFiles(in: deliveredFolder(for: seat))
    }

    private func sortedJSONFiles(in folder: URL) -> [URL] {
        guard let files = try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return files
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func write(_ note: Note, toInboxOf seat: String) throws {
        let folder = inboxFolder(for: seat)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(note)

        let destination = folder.appendingPathComponent("\(note.id).json")
        try data.write(to: destination, options: .atomic)
    }

    private func readNote(at file: URL) -> Note? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Note.self, from: data)
    }

    private func touchSeatSeen(_ seat: String, now: Date) {
        let existing = seatState(for: seat)
        // Preserve explicit away/spent states unless the seat was previously away and just polled.
        let nextPresence: SeatPresence = (existing.presence == .away) ? .idle : existing.presence
        _ = try? updateSeatState(for: seat, presence: nextPresence, now: now)
    }

    private func waitReason(
        for recipient: String,
        quiet: Bool,
        pilotSeat: String?,
        cachedStates: [String: SeatState]? = nil
    ) -> WaitReason {
        let seat: String
        if recipient == Seats.pilot {
            guard let pilotSeat else { return .noPilot }
            seat = pilotSeat
        } else {
            seat = recipient
        }
        let state = cachedStates?[seat] ?? seatState(for: seat)
        return WaitReason.evaluate(for: seat, quiet: quiet, state: state)
    }

    private func buildReport(
        for note: Note,
        noteEvents: [DeliveryEvent],
        pilotSeat: String?,
        cachedStates: [String: SeatState]? = nil,
        cachedWaitingIDs: [String: Set<String>]? = nil
    ) -> NoteDeliveryReport {
        let eventsByRecipient = Dictionary(grouping: noteEvents, by: \.recipient)

        let receipts: [RecipientReceipt] = note.recipientSeats.map { recipient in
            let isStillInInbox: Bool = {
                if let waitingSet = cachedWaitingIDs?[recipient] {
                    return waitingSet.contains(note.id)
                }
                let inboxFile = inboxFolder(for: recipient).appendingPathComponent("\(note.id).json")
                return fileManager.fileExists(atPath: inboxFile.path)
            }()

            var events = eventsByRecipient[recipient] ?? []
            if events.isEmpty {
                // Synthesize a queued event for legacy notes created before `events.jsonl`.
                let initialReason = waitReason(for: recipient, quiet: note.quiet, pilotSeat: pilotSeat, cachedStates: cachedStates)
                events.append(
                    DeliveryEvent(
                        noteID: note.id,
                        recipient: recipient,
                        stage: .queued,
                        waitReason: initialReason,
                        time: note.time
                    )
                )
            }

            let queuedAt = events.first(where: { $0.stage == .queued })?.time ?? note.time
            let deliveredEvent = events.first(where: { $0.stage == .delivered })

            if !isStillInInbox {
                let deliveredAt = deliveredEvent?.time ?? note.time
                if deliveredEvent == nil {
                    events.append(
                        DeliveryEvent(
                            noteID: note.id,
                            recipient: recipient,
                            stage: .delivered,
                            waitReason: nil,
                            time: deliveredAt
                        )
                    )
                }
                return RecipientReceipt(
                    recipient: recipient,
                    stage: .delivered,
                    activeWaitReason: nil,
                    queuedAt: queuedAt,
                    deliveredAt: deliveredAt,
                    events: events
                )
            } else {
                let liveReason = waitReason(for: recipient, quiet: note.quiet, pilotSeat: pilotSeat, cachedStates: cachedStates)
                return RecipientReceipt(
                    recipient: recipient,
                    stage: .queued,
                    activeWaitReason: liveReason,
                    queuedAt: queuedAt,
                    deliveredAt: nil,
                    events: events
                )
            }
        }

        return NoteDeliveryReport(note: note, recipients: receipts)
    }

    /// Generates a monotonic, lexicographically time-sortable note identifier:
    /// `<zero-padded-nanoseconds>-<pid>-<seq>`.
    static func makeID(now: Date) -> String {
        let nanoseconds = UInt64(max(0, now.timeIntervalSince1970) * 1_000_000_000)
        sequenceLock.lock()
        sequenceCounter += 1
        let seq = sequenceCounter
        sequenceLock.unlock()
        let paddedNano = String(format: "%020llu", nanoseconds)
        let paddedSeq = String(format: "%04llu", seq)
        return "\(paddedNano)-\(ProcessInfo.processInfo.processIdentifier)-\(paddedSeq)"
    }

    /// Formats `date` in local time as `yyyy-MM-dd HH:mm:ss`.
    public static func timestamp(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}

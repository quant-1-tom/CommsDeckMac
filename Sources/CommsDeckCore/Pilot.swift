import Foundation

/// The pilot role and its pending handover.
public struct PilotState: Codable, Equatable, Sendable {
    public var seat: String?
    public var epoch: Int
    public var since: TimeInterval?
    public var lastSeat: String?
    public var handoverPendingFor: String?

    public init(
        seat: String? = nil,
        epoch: Int = 0,
        since: TimeInterval? = nil,
        lastSeat: String? = nil,
        handoverPendingFor: String? = nil
    ) {
        self.seat = seat
        self.epoch = epoch
        self.since = since
        self.lastSeat = lastSeat
        self.handoverPendingFor = handoverPendingFor
    }
}

public enum PilotEventKind: String, Codable, Sendable {
    case chosen, swapped, cleared
}

public struct PilotEvent: Codable, Equatable, Sendable {
    public let kind: PilotEventKind
    public let from: String?
    public let to: String?
    public let epoch: Int
    public let time: TimeInterval
    public let reason: String?
    public let adoptedOrbitals: Int
    public let adoptedSuborbitals: Int
}

/// Selects from configured, authenticated seats in a stable preference order.
public enum PilotElection {
    public static func select(current: String?, readySeats: [String], usage: [String: AccountUsage]) -> String? {
        // A temporary usage read failure is not evidence that the incumbent ran out.
        if let current, readySeats.contains(current), canServe(usage[current]) {
            return current
        }

        var bestSeat: String?
        var bestRemaining = -Double.infinity
        for seat in readySeats where canServe(usage[seat]) {
            // Unknown quota ranks behind any known positive headroom.
            let remaining = remainingPercent(usage[seat]) ?? 0
            if remaining > bestRemaining {
                bestSeat = seat
                bestRemaining = remaining
            }
        }
        return bestSeat
    }

    private static func canServe(_ usage: AccountUsage?) -> Bool {
        guard usage?.state != .signedOut, usage?.state != .notInstalled else { return false }
        return remainingPercent(usage) != 0
    }

    private static func remainingPercent(_ usage: AccountUsage?) -> Double? {
        guard let usage, usage.state == .ok else { return nil }
        return usage.windows.filter { $0.usedPercent.isFinite }.map(\.remainingPercent).min()
    }
}

/// Saves pilot state in config/pilot.json and records changes in log/pilot.jsonl.
public struct PilotStore: Sendable {
    private static let lock = NSLock()
    private let root: URL

    public init(root: URL) {
        self.root = root
    }

    public func load() -> PilotState {
        Self.lock.withLock { readState() }
    }

    /// Applies Pilot-only work while the role and epoch are still current.
    func whileCurrent(seat: String, epoch: Int, perform: () throws -> Void) rethrows -> Bool {
        try Self.lock.withLock {
            let state = readState()
            guard state.seat == seat, state.epoch == epoch else { return false }
            try perform()
            return true
        }
    }

    public func currentSeat() -> String? {
        load().seat
    }

    /// Chooses a seat and queues its handover. Choosing the current seat leaves it in place.
    @discardableResult
    public func choose(_ seat: String, reason: String, tree: SubagentTreeCounts) -> PilotEvent {
        Self.lock.withLock {
            let previous = readState()
            if previous.seat == seat {
                return readEvents().last(where: { $0.epoch == previous.epoch && $0.to == seat })
                    ?? PilotEvent(kind: .chosen, from: nil, to: seat, epoch: previous.epoch,
                                  time: previous.since ?? 0, reason: nil,
                                  adoptedOrbitals: 0, adoptedSuborbitals: 0)
            }

            let event = PilotEvent(kind: previous.seat == nil ? .chosen : .swapped,
                                   from: previous.seat, to: seat, epoch: previous.epoch + 1,
                                   time: Date().timeIntervalSince1970, reason: reason,
                                   adoptedOrbitals: tree.orbitals, adoptedSuborbitals: tree.suborbitals)
            let state = PilotState(seat: seat, epoch: event.epoch, since: event.time, lastSeat: seat,
                                   handoverPendingFor: seat)
            if save(state) { append(event) }
            return event
        }
    }

    /// Clears the pilot and remembers its seat for the picker.
    @discardableResult
    public func clear(reason: String) -> PilotEvent? {
        Self.lock.withLock {
            let previous = readState()
            guard let seat = previous.seat else { return nil }
            let event = PilotEvent(kind: .cleared, from: seat, to: nil, epoch: previous.epoch + 1,
                                   time: Date().timeIntervalSince1970, reason: reason,
                                   adoptedOrbitals: 0, adoptedSuborbitals: 0)
            guard save(PilotState(epoch: event.epoch, lastSeat: previous.lastSeat ?? seat)) else { return nil }
            append(event)
            return event
        }
    }

    /// Returns true once for the current pilot after it is chosen.
    public func consumeHandover(for seat: String) -> Bool {
        Self.lock.withLock {
            var state = readState()
            guard state.seat == seat, state.handoverPendingFor == seat else { return false }
            state.handoverPendingFor = nil
            return save(state)
        }
    }

    public func events() -> [PilotEvent] {
        Self.lock.withLock { readEvents() }
    }

    public func resetOnLaunch() {
        clear(reason: "app started")
    }

    private var stateFile: URL { root.appendingPathComponent("config/pilot.json") }
    private var eventsFile: URL { root.appendingPathComponent("log/pilot.jsonl") }

    private func readState() -> PilotState {
        guard let data = try? Data(contentsOf: stateFile),
              let state = try? JSONDecoder().decode(PilotState.self, from: data) else { return PilotState() }
        return state
    }

    private func readEvents() -> [PilotEvent] {
        JsonLinesStore.readAll(PilotEvent.self, from: eventsFile)
    }

    private func save(_ state: PilotState) -> Bool {
        do {
            try FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
            return true
        } catch {
            NSLog("Could not save pilot state: %@", error.localizedDescription)
            return false
        }
    }

    private func append(_ event: PilotEvent) {
        do {
            try JsonLinesStore.append(event, to: eventsFile)
        } catch {
            NSLog("Could not record pilot event: %@", error.localizedDescription)
        }
    }
}

/// Moves legacy mailbox traffic and resolves owner notes that were left behind.
public enum PilotMigration {
    static let markerPath = "config/pilot-migration-v1"
    private static let lock = NSLock()

    /// Archives waiting agent notes once. Owner notes stay queued for the owner's decision.
    public static func run(root: URL) throws {
        try lock.withLock {
            let marker = root.appendingPathComponent(markerPath)
            let files = FileManager.default
            guard !files.fileExists(atPath: marker.path) else { return }
            let mailbox = Mailbox(root: root)
            for seat in legacySeats(mailbox: mailbox) {
                try mailbox.archiveLegacyNotes(for: seat) { $0.from != Seats.owner && !$0.isPrivate }
            }
            try files.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: marker, options: .atomic)
        }
    }

    public static func strandedOwnerNotes(mailbox: Mailbox) -> [Note] {
        var seen = Set<String>()
        return legacySeats(mailbox: mailbox)
            .flatMap { mailbox.pending(for: $0) }
            .filter { $0.from == Seats.owner && !$0.isPrivate && seen.insert($0.id).inserted }
            .sorted { $0.id < $1.id }
    }

    /// Sends one quoting note to the pilot and archives the originals.
    @discardableResult
    public static func forward(_ notes: [Note], mailbox: Mailbox) throws -> Note? {
        try lock.withLock {
            let notes = pendingSelection(notes, mailbox: mailbox)
            guard !notes.isEmpty else { return nil }
            let store = AttachmentStore(root: mailbox.root)
            let files = try notes.flatMap { note in
                try note.attachments.map { attachment in
                    guard let file = store.file(attachment, noteID: note.id) else {
                        throw CocoaError(.fileReadInvalidFileName)
                    }
                    return file
                }
            }
            let quotes = notes.map { note in
                let body = note.text.components(separatedBy: .newlines).map { "> \($0)" }.joined(separator: "\n")
                return "To \(note.to) on \(note.time)\n\(body)"
            }
            let forwarded = try mailbox.send(from: Seats.owner, to: Seats.pilot, via: Seats.pilot,
                                             text: quotes.joined(separator: "\n\n"), attachments: files)
            try archiveCopies(of: notes, mailbox: mailbox)
            return forwarded
        }
    }

    public static func archive(_ notes: [Note], mailbox: Mailbox) throws {
        try lock.withLock {
            try archiveCopies(of: pendingSelection(notes, mailbox: mailbox), mailbox: mailbox)
        }
    }

    private static func legacySeats(mailbox: Mailbox) -> [String] {
        Seats.displayOrder(Seats.agents + mailbox.configuredSeatIDs()).filter(AgentToolStore.isSafeSeatID)
    }

    private static func pendingSelection(_ notes: [Note], mailbox: Mailbox) -> [Note] {
        let ids = Set(notes.map(\.id))
        return strandedOwnerNotes(mailbox: mailbox).filter { ids.contains($0.id) }
    }

    private static func archiveCopies(of notes: [Note], mailbox: Mailbox) throws {
        guard !notes.isEmpty else { return }
        let ids = Set(notes.map(\.id))
        for seat in legacySeats(mailbox: mailbox) {
            try mailbox.archiveLegacyNotes(for: seat) { $0.from == Seats.owner && !$0.isPrivate && ids.contains($0.id) }
        }
    }
}

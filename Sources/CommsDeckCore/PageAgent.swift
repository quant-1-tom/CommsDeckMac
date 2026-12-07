//
//  PageAgent.swift
//  CommsDeckCore
//
//  Page orbitals: one lasting orbital of the pilot per source page (Browser, Social Media,
//  Research Mode), shown
//  in that page's right-hand column. Each has its own seat, thread and memory. Notes go through
//  the existing `Mailbox`; the orbital record goes through `SubagentStore`. Nothing here starts
//  an agent turn or a CLI.
//

import Foundation

/// A source page that has its own lasting orbital.
public enum PageSource: String, CaseIterable, Identifiable, Sendable {
    case browser
    case socialMedia = "social-media"
    /// Appended last so the Browser and Social Media rings keep their places.
    case research

    public var id: String { rawValue }

    /// The page and column title.
    public var title: String {
        switch self {
        case .browser: return "Browser"
        case .socialMedia: return "Social Media"
        case .research: return "Research Mode"
        }
    }

    /// The orbital's crew name. Crew names are one word, so Social Media is `SocialMedia`.
    public var orbitalName: String {
        switch self {
        case .browser: return "Browser"
        case .socialMedia: return "SocialMedia"
        case .research: return "Research"
        }
    }

    /// The `via` on every note this source's column sends. It keeps the threads apart.
    public var via: String { "page:\(rawValue)" }

    /// Where the owner's seat choice is remembered.
    public var seatDefaultsKey: String { "pageAgent.seat.\(rawValue)" }

    /// What the pilot may start a note with to address this source.
    public var addressNames: [String] {
        switch self {
        case .browser: return ["browser"]
        case .socialMedia: return ["social media", "socialmedia", "social"]
        case .research: return ["research mode", "research"]
        }
    }

    /// The source whose note a `via` value marks, if any.
    public static func marked(by via: String?) -> PageSource? {
        allCases.first { $0.via == via }
    }

    /// The source a standing page orbital belongs to: a pinned orbital of the pilot named for a
    /// source. Ordinary orbitals, suborbitals and seat crew return nil.
    public static func standing(_ agent: Subagent) -> PageSource? {
        guard agent.parent == SubagentStore.pilotQueue, agent.pinned else { return nil }
        return allCases.first { $0.orbitalName.lowercased() == agent.name.lowercased() }
    }

    /// The stable position of a source among page sources, for ring order.
    public var order: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }
}

/// One line on a source's thread: a note through the mailbox, or a task or result of the
/// orbital itself through the crew.
public struct PageThreadItem: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A mailbox note; the app looks up its delivery report by `id`.
        case note
        /// Work the pilot gave the orbital through the crew.
        case task
        /// The orbital's answer to that work.
        case result(succeeded: Bool)
    }

    public let id: String
    public let kind: Kind
    public let from: String
    public let to: String
    public let text: String
    public let time: TimeInterval

    public init(id: String, kind: Kind, from: String, to: String, text: String, time: TimeInterval) {
        self.id = id
        self.kind = kind
        self.from = from
        self.to = to
        self.text = text
        self.time = time
    }
}

/// A page orbital's memory, for the Memory page.
public struct PageOrbitalMemory: Equatable, Identifiable, Sendable {
    public let source: PageSource
    /// The open orbital, or nil before it has a seat.
    public let orbital: Subagent?
    /// Its step-note files (`.commsdeck-notes/<name>.md`) in the loaded repositories and its folder.
    public let documents: [MemoryDocument]
    public var id: String { source.rawValue }
}

public enum PageAgent {

    // MARK: Seat

    /// The seat for a page orbital. The owner's choice wins while it is still ready. Otherwise
    /// `PilotElection` picks among the ready seats that are not the active pilot, and only
    /// falls back to the pilot's seat when no other seat can serve.
    public static func seat(chosen: String?, readySeats: [String], activePilot: String?,
                            usage: [String: AccountUsage]) -> String? {
        if let chosen, readySeats.contains(chosen) { return chosen }
        let others = readySeats.filter { $0 != activePilot }
        return PilotElection.select(current: nil, readySeats: others, usage: usage)
            ?? PilotElection.select(current: nil, readySeats: readySeats, usage: usage)
    }

    // MARK: Orbital

    /// Creates the source's lasting orbital if it is missing, through the crew store. It is
    /// created idle and pinned: no turn starts, and leaving the page never removes it.
    @discardableResult
    public static func ensureOrbital(_ source: PageSource, seat: String, pilotSeat: String?,
                                     store: SubagentStore) -> Subagent? {
        store.ensureStandingOrbital(name: source.orbitalName, target: seat, pilotSeat: pilotSeat)
    }

    /// The source's open orbital.
    public static func orbital(_ source: PageSource, store: SubagentStore) -> Subagent? {
        store.find(parent: SubagentStore.pilotQueue, name: source.orbitalName)
    }

    // MARK: Notes

    /// The text of a column note: it names the source and tells the reader how to answer.
    public static func noteText(_ text: String, source: PageSource) -> String {
        "[\(source.title)] \(text.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
            + "(Reply starting with “\(source.title):” to answer on the \(source.title) thread.)"
    }

    /// The text of a note a column forwards to the pilot, labelled with the source name.
    public static func pilotNoteText(_ text: String, source: PageSource, seat: String?) -> String {
        let name = seat.map { Seats.descriptor(for: $0).displayName } ?? "no seat"
        return "From the \(source.title) orbital (\(name)): "
            + text.trimmingCharacters(in: .whitespacesAndNewlines)
            + "\n\n(Reply starting with “\(source.title):” to answer on the \(source.title) thread.)"
    }

    /// Whether an agent's note is addressed to `source`: it starts with the source's name,
    /// as `Browser:`, `@Browser`, or `Social Media,`.
    public static func isAddressed(_ text: String, to source: PageSource) -> Bool {
        let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for name in source.addressNames {
            for prefix in ["@" + name, name] where lowered.hasPrefix(prefix) {
                let rest = lowered.dropFirst(prefix.count)
                guard let next = rest.first else { return prefix.hasPrefix("@") }
                if next == ":" || next == "," || next == "—" { return true }
                if prefix.hasPrefix("@"), next.isWhitespace { return true }
            }
        }
        return false
    }

    /// The source a note belongs to: one its column sent, or an agent's note addressed to it.
    public static func source(of note: Note) -> PageSource? {
        if let marked = PageSource.marked(by: note.via) { return marked }
        guard note.from != Seats.owner else { return nil }
        return PageSource.allCases.first { isAddressed(note.text, to: $0) }
    }

    /// Whether Mission Control's feed shows a note. A source's own thread stays in its column;
    /// a note a column sends to the pilot, and every other note, stays in the feed.
    public static func showsInMissionControl(_ note: Note) -> Bool {
        guard source(of: note) != nil else { return true }
        return note.via.flatMap(PageSource.marked(by:)) != nil
            && note.to.split(separator: "+").contains(Substring(Seats.pilot))
    }

    /// The source's mailbox notes, oldest first.
    public static func notes(_ timeline: [Note], for source: PageSource) -> [Note] {
        timeline.filter { self.source(of: $0) == source }
    }

    /// The source's whole thread, oldest first: its mailbox notes, plus the work the pilot gave
    /// its orbital through the crew and the orbital's answers.
    public static func thread(_ timeline: [Note], for source: PageSource, orbital: Subagent?,
                              exchanges: [SubagentExchange]) -> [PageThreadItem] {
        var items = notes(timeline, for: source).map { note in
            PageThreadItem(id: note.id, kind: .note, from: note.from, to: note.to, text: note.text,
                           time: noteTime(note))
        }
        if let orbital {
            let pilot = orbital.requestedBy
            for (index, exchange) in exchanges.enumerated() {
                let started = exchange.started ?? exchange.time
                items.append(PageThreadItem(id: "\(orbital.id)-task-\(index)", kind: .task, from: pilot,
                                            to: orbital.name, text: exchange.task, time: started))
                items.append(PageThreadItem(id: "\(orbital.id)-result-\(index)",
                                            kind: .result(succeeded: exchange.succeeded),
                                            from: orbital.target, to: pilot, text: exchange.result, time: exchange.time))
            }
            if orbital.status == .working, let task = orbital.currentTask {
                items.append(PageThreadItem(id: "\(orbital.id)-current", kind: .task, from: orbital.requestedBy,
                                            to: orbital.name, text: task, time: orbital.started ?? orbital.created))
            }
        }
        return items.enumerated().sorted { lhs, rhs in
            lhs.element.time == rhs.element.time ? lhs.offset < rhs.offset : lhs.element.time < rhs.element.time
        }.map(\.element)
    }

    /// A note's send time from its time-sortable id (`<nanoseconds>-<pid>-<seq>`).
    static func noteTime(_ note: Note) -> TimeInterval {
        guard let head = note.id.split(separator: "-").first, let nanos = Double(head) else { return 0 }
        return nanos / 1_000_000_000
    }

    /// Queues a column note to the source orbital's seat through the existing inbox.
    @discardableResult
    public static func send(_ text: String, source: PageSource, to seat: String, mailbox: Mailbox) throws -> Note {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MailboxError.emptyNote }
        return try mailbox.send(from: Seats.owner, to: seat, via: source.via, text: noteText(text, source: source))
    }

    /// Queues the column's text to the pilot inbox, labelled with the source name.
    @discardableResult
    public static func sendToPilot(_ text: String, source: PageSource, seat: String?, mailbox: Mailbox) throws -> Note {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MailboxError.emptyNote }
        return try mailbox.send(from: Seats.owner, to: Seats.pilot, via: source.via,
                                text: pilotNoteText(text, source: source, seat: seat))
    }

    // MARK: Crew task

    /// Elects a worker from ready seats other than the standing orbital's seat.
    public static func workerSeat(standingSeat: String, readySeats: [String],
                                  usage: [String: AccountUsage]) -> String? {
        PilotElection.select(current: nil, readySeats: readySeats.filter { $0 != standingSeat }, usage: usage)
    }

    /// Gives a column draft to the standing orbital as one pilot crew command.
    public static func crewMessage(_ text: String, source: PageSource, workerSeat: String? = nil) throws -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw MailboxError.emptyNote }
        let inner = Subagents.extract(from: body)
        guard inner.commands.isEmpty, inner.problems.isEmpty else { throw PageCrewError.nestedTag }
        let standingTag = "[[subagent: \(source.orbitalName)]]"
        guard source != .socialMedia else { return [standingTag, body].joined(separator: "\n") }
        guard let workerSeat else { throw PageCrewError.noWorkerSeat(source) }
        var lines = [
            standingTag,
            "Coordinate this task by starting one worker suborbital. End your first reply with the tag below without the fence, followed by the owner's task text after the Owner task label.",
            "```",
            "[[subagent: \(workerSeat) as \(source.orbitalName)Work]]",
            "```",
            "The worker returns text only. It must not touch the web view, post, or call the network.",
            "When you are woken with the worker's result, relay its text and finish with your result word. Put [[close: \(source.orbitalName)Work]] on its own line after the result word so the next column task can start a fresh worker.",
        ]
        if source == .browser { lines.append(browserActionHint) }
        lines += ["", "Owner task", body]
        return lines.joined(separator: "\n")
    }

    /// Why a column draft could not go to the standing orbital.
    public enum PageCrewError: Error, LocalizedError, Equatable {
        /// The draft has its own `[[subagent:]]` or `[[close:]]` line, which would act as the pilot.
        case nestedTag
        case noWorkerSeat(PageSource)
        public var errorDescription: String? {
            switch self {
            case .nestedTag:
                return "Remove the [[subagent:]] or [[close:]] line from the note, or put it inside a ``` block."
            case .noWorkerSeat(let source):
                return "No other ready seat is available for the \(source.title) worker."
            }
        }
    }

    /// Tells the Browser orbital how its answer can move the owner's page.
    public static let browserActionHint = "To move the owner's Browser page, make the line before your result word "
        + "one web address, or one of: back, forward, reload. You cannot drive the page yourself."

    /// What the Browser orbital's answer asks the app to do with the page the owner already has.
    public enum BrowserAction: Equatable, Sendable {
        case load(URL)
        case back
        case forward
        case reload
    }

    /// Reads the last meaningful line of a Browser orbital's answer (skipping the result word
    /// and Comms Deck notices). A web address with a dotted host or `localhost` loads it;
    /// `back`, `forward`, `reload` match the page's buttons. Anything else moves nothing.
    public static func browserAction(from result: String) -> BrowserAction? {
        guard let line = answerLines(result).last else { return nil }
        let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "`<>*\"' .!"))
        switch trimmed.lowercased() {
        case "back", "go back": return .back
        case "forward", "go forward": return .forward
        case "reload", "refresh": return .reload
        default: break
        }
        guard let url = BrowserAddress.url(from: trimmed), let host = url.host?.lowercased(),
              host.contains(".") || host == "localhost" else { return nil }
        return .load(url)
    }

    /// An orbital's answer without its result word line and Comms Deck notices, for landing as text.
    public static func answerText(_ result: String) -> String {
        answerLines(result).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func answerLines(_ result: String) -> [String] {
        var lines = result.components(separatedBy: .newlines)
        while let last = lines.last {
            let text = last.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || (text.hasPrefix("[Comms Deck:") && text.hasSuffix("]"))
                || ResultWord(rawValue: text.trimmingCharacters(in: CharacterSet.letters.inverted)) != nil {
                lines.removeLast()
            } else {
                break
            }
        }
        return lines
    }

    // MARK: Memory

    /// Each source's orbital and its step-note files, for the Memory page.
    public static func memory(root: URL) -> [PageOrbitalMemory] {
        let store = SubagentStore(root: root)
        let repositories = RepositoryStore(root: root).load().paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        return PageSource.allCases.map { source in
            let orbital = orbital(source, store: store)
            let name = OrbitalMemoryRun.notesName(for: orbital?.path ?? source.orbitalName) + ".md"
            let folders = repositories + [orbital.map { store.workFolder(id: $0.id) }].compactMap { $0 }
            let documents = folders.compactMap { folder in
                MemoryDocument(file: folder.appendingPathComponent(AgentBriefing.orbitalNotesFolder)
                    .appendingPathComponent(name))
            }
            return PageOrbitalMemory(source: source, orbital: orbital, documents: documents)
        }
    }
}

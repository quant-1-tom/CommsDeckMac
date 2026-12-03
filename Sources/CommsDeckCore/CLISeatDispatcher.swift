//
//  CLISeatDispatcher.swift
//  CommsDeckCore
//
//  One inbox loop shared by seats whose CLI answers a prompt and exits (Vibe, Devin).
//  Each seat supplies a `SeatTurnEngine` that knows its CLI's arguments and output.
//  The loop is the same as Claude's: take the notes, brief the agent, run one turn,
//  continue the saved conversation when there is one, and post the reply.
//

import Foundation

/// What one turn of a seat's CLI returned.
public struct SeatTurnReply: Equatable, Sendable {
    public var text: String?
    /// Saved so the next note continues the same conversation.
    public var sessionID: String?
    /// True when the CLI rejected the saved conversation, so the caller starts a new one.
    public var mentionsSession: Bool
    public var timedOut: Bool
    /// A short reason from the CLI, shown when the turn failed.
    public var failureReason: String?

    public init(text: String?, sessionID: String?, mentionsSession: Bool, timedOut: Bool, failureReason: String? = nil) {
        self.text = text
        self.sessionID = sessionID
        self.mentionsSession = mentionsSession
        self.timedOut = timedOut
        self.failureReason = failureReason
    }
}

/// The seat-specific part of a turn.
public protocol SeatTurnEngine: Sendable {
    /// The seat id, for example `vibe`.
    var seatID: String { get }

    /// Product name used in failure notes, for example `Mistral Vibe`.
    var productName: String { get }

    /// The switches this CLI can honour.
    var supportedCapabilities: Set<AgentCapability> { get }

    /// Runs one turn. `rules` are the fixed briefing, `prompt` the status block and notes.
    func runTurn(rules: String, prompt: String, policy: AgentToolPolicy, sessionID: String?,
                 workspace: URL, timeout: TimeInterval) -> SeatTurnReply
}

/// The conversation a seat's CLI returned, saved in `config/sessions/<seat>.json`.
public struct SeatSessionStore: Sendable {
    public let root: URL
    public let seat: String

    public init(root: URL, seat: String) {
        self.root = root
        self.seat = seat
    }

    private struct Record: Codable {
        var sessionID: String
    }

    private var file: URL {
        root.appendingPathComponent("config/sessions/\(seat).json")
    }

    /// Letters, digits, `-` and `_` only, so a saved id can never become a CLI flag or a path.
    public static func isSafe(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128, !id.hasPrefix("-") else { return false }
        return id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" }
    }

    public func load() -> String? {
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              Self.isSafe(record.sessionID) else {
            return nil
        }
        return record.sessionID
    }

    public func save(sessionID: String) throws {
        guard Self.isSafe(sessionID) else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Record(sessionID: sessionID)).write(to: file, options: .atomic)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: file)
    }
}

/// Answers one seat's inbox through its `SeatTurnEngine`.
public final class CLISeatDispatcher: SeatTurnDispatcher, @unchecked Sendable {
    public var seatID: String { engine.seatID }
    private let mailbox: Mailbox
    private let engine: any SeatTurnEngine
    private let tools: AgentToolStore
    private let sessions: SeatSessionStore
    private let lock = NSLock()

    public init(mailbox: Mailbox, engine: any SeatTurnEngine) {
        self.mailbox = mailbox
        self.engine = engine
        self.tools = AgentToolStore(root: mailbox.root)
        self.sessions = SeatSessionStore(root: mailbox.root, seat: engine.seatID)
    }

    /// The seat's own folder. Its CLI always starts here.
    public var workspace: URL {
        mailbox.root.appendingPathComponent("agents/\(engine.seatID)/workspace", isDirectory: true)
    }

    public func hasWork() -> Bool {
        mailbox.pending(for: seatID).contains { !$0.isPrivate && !$0.quiet }
    }

    public func currentBriefing() -> String {
        let briefing = makeBriefing()
        return briefing.rules() + "\n\n" + briefing.statusBlock()
    }

    func makeBriefing() -> AgentBriefing {
        AgentBriefing(
            seat: seatID,
            otherAgents: mailbox.configuredSeatIDs().filter { $0 != seatID },
            policy: tools.load(seat: seatID),
            workspacePath: workspace.path,
            repositories: RepositoryContext.load(root: mailbox.root),
            nextVersionChange: VersionChangeStore(root: mailbox.root).load(),
            tasks: CommsTaskBoard.openTasks(for: seatID, in: CommsTaskStore(root: mailbox.root).load()),
            supportedCapabilities: engine.supportedCapabilities,
            limitsWorkspace: false
        )
    }

    @discardableResult
    public func processInbox(onProgress: ((GrokTurnProgress) -> Void)? = nil) -> DispatchOutcome {
        guard lock.try() else { return .busy }
        defer { lock.unlock() }

        let waiting = mailbox.pending(for: seatID)
        let heldPrivate = waiting.filter(\.isPrivate).count
        guard waiting.contains(where: { !$0.isPrivate && !$0.quiet }) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }
        let displayName = Seats.descriptor(for: seatID).displayName
        let notes: [Note]
        do {
            notes = try mailbox.take(for: seatID, where: { !$0.isPrivate })
        } catch {
            return .failed("Could not take notes from \(displayName)\u{2019}s inbox.")
        }
        guard let target = AgentBriefing.replyTarget(for: notes, excluding: seatID) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }

        let senderName = Seats.descriptor(for: target).displayName
        _ = try? mailbox.updateSeatState(for: seatID, presence: .active, statusText: .some("Answering \(senderName)"))
        let briefing = makeBriefing()
        let saved = sessions.load()
        let earlier = AgentBriefing.earlierNotes(in: mailbox.timeline(), seat: seatID, excluding: Set(notes.map(\.id)))
        let timeout = ReplyTimeLimit.seconds(root: mailbox.root)
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])

        func turn(sessionID: String?, earlier: [Note]) -> SeatTurnReply {
            engine.runTurn(rules: briefing.rules(), prompt: briefing.turnPrompt(notes: notes, earlier: earlier),
                           policy: briefing.policy, sessionID: sessionID, workspace: workspace, timeout: timeout)
        }
        var outcome = turn(sessionID: saved, earlier: saved == nil ? earlier : [])
        if outcome.text == nil, outcome.mentionsSession, saved != nil {
            sessions.clear()
            outcome = turn(sessionID: nil, earlier: earlier)
        }
        guard let reply = outcome.text else {
            let reason = outcome.timedOut
                ? "The reply timed out."
                : "\(engine.productName) did not return an answer. Check the \(displayName) account in Accounts."
                    + (outcome.failureReason.map { " (\($0))" } ?? "")
            _ = try? mailbox.send(
                from: seatID, to: target, text: "[Comms Deck] Your note reached \(displayName). " + reason,
                quiet: target != Seats.owner
            )
            _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(reason)
        }

        if let sessionID = outcome.sessionID { try? sessions.save(sessionID: sessionID) }
        let extracted = VersionChange.extractTag(from: reply)
        if let suggested = extracted.change { try? VersionChangeStore(root: mailbox.root).save(suggested) }
        let plan = AgentNotes.plan(
            text: extracted.text,
            sender: seatID,
            replyTarget: target,
            incomingHops: AgentNotes.incomingHops(in: notes, excluding: seatID)
        ).truncated(to: CodexDispatcher.maxReplyCharacters)
        do {
            _ = try AgentReplyPoster.post(plan, from: seatID, replyTarget: target, mailbox: mailbox)
        } catch {
            _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Could not post the reply"))
            return .failed("\(displayName) answered, but the reply could not be posted.")
        }
        _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Ready for notes"))
        return .replied(recipient: target)
    }
}

/// Shared helpers for finding and starting a seat's CLI.
enum SeatCLISupport {

    /// The first executable named `name` in the usual install folders, then on PATH.
    static func locate(_ name: String, extra: [URL] = []) -> URL {
        let user = FileManager.default.homeDirectoryForCurrentUser
        let standard = extra + [
            user.appendingPathComponent(".local/bin/\(name)"),
            URL(fileURLWithPath: "/opt/homebrew/bin/\(name)"),
            URL(fileURLWithPath: "/usr/local/bin/\(name)"),
        ]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = standard + path.split(separator: ":").filter { $0.hasPrefix("/") }.map {
            URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent(name)
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) } ?? standard[0]
    }

    /// A process with a small inherited environment and the usual bin folders on PATH.
    static func process(executable: URL, arguments: [String], extraEnvironment: [String: String],
                        workingDirectory: URL) -> Process {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        process.currentDirectoryURL = workingDirectory
        let inheritedKeys: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "PATH", "SHELL"]
        var environment = ProcessInfo.processInfo.environment.filter { inheritedKeys.contains($0.key) }
        for (key, value) in extraEnvironment { environment[key] = value }
        environment["PATH"] = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                               environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

    /// The last useful line of stderr, without colour codes, kept short. A line with a link
    /// is dropped, because it could be a sign-in link and the reason is posted as a note.
    static func reason(from stderr: String) -> String? {
        guard let line = CLIErrorText.reason(in: TerminalText.stripANSI(stderr)),
              !line.contains("://") else { return nil }
        return line.count > 200 ? String(line.prefix(200)) + "…" : line
    }
}

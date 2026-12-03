//
//  CodexDispatcher.swift
//  CommsDeckCore
//
//  Makes the Comms feed a conversation with Codex. It follows the same rules as
//  `GrokDispatcher`: a note is taken from Codex's inbox, answered in one headless turn,
//  and the answer is posted back to the sender. See that file for the reasoning.
//

import Foundation

public final class CodexDispatcher: @unchecked Sendable, SeatTurnDispatcher {

    /// The seat this dispatcher serves.
    public static let seat = "codex"

    /// A reply longer than this is cut, so one runaway answer cannot flood the feed.
    public static let maxReplyCharacters = 20_000

    private let mailbox: Mailbox
    private let cli: CodexCLI
    private let tools: AgentToolStore
    private let sessions: CodexSessionStore
    public let workspace: URL
    /// Fixed for tests. `nil` reads the owner's saved reply time limit at the start of each reply.
    private let turnTimeout: TimeInterval?

    private let lock = NSLock()
    private var isRunning = false

    public init(
        mailbox: Mailbox,
        cli: CodexCLI,
        workspace: URL? = nil,
        turnTimeout: TimeInterval? = nil
    ) {
        self.mailbox = mailbox
        self.cli = cli
        self.tools = AgentToolStore(root: mailbox.root)
        self.sessions = CodexSessionStore(root: mailbox.root)
        self.workspace = workspace ?? mailbox.root.appendingPathComponent("agents/codex/workspace", isDirectory: true)
        self.turnTimeout = turnTimeout
    }

    public var seatID: String { Self.seat }

    /// Whether a turn should start: a live (not FYI, not private) note is waiting.
    public func hasWork() -> Bool {
        mailbox.pending(for: Self.seat).contains { !$0.isPrivate && !$0.quiet }
    }

    /// Everything Codex would be told right now (standing rules, then the status block).
    public func currentBriefing() -> String {
        let briefing = makeBriefing()
        return briefing.rules() + "\n\n" + briefing.statusBlock()
    }

    private func makeBriefing() -> AgentBriefing {
        AgentBriefing(
            seat: Self.seat,
            otherAgents: mailbox.configuredSeatIDs().filter { $0 != Self.seat },
            policy: tools.load(seat: Self.seat),
            workspacePath: workspace.path,
            repositories: RepositoryContext.load(root: mailbox.root),
            nextVersionChange: VersionChangeStore(root: mailbox.root).load(),
            tasks: CommsTaskBoard.openTasks(for: Self.seat, in: CommsTaskStore(root: mailbox.root).load())
        )
    }

    /// Answers whatever is waiting. Blocks for the length of the turn, so call it off the main thread.
    /// - Parameter onProgress: Called as Codex's turn streams in.
    @discardableResult
    public func processInbox(onProgress: ((GrokTurnProgress) -> Void)? = nil) -> DispatchOutcome {
        lock.lock()
        if isRunning { lock.unlock(); return .busy }
        isRunning = true
        lock.unlock()
        defer { lock.lock(); isRunning = false; lock.unlock() }

        let waiting = mailbox.pending(for: Self.seat)
        let heldPrivate = waiting.filter(\.isPrivate).count
        guard waiting.contains(where: { !$0.isPrivate && !$0.quiet }) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }

        let notes: [Note]
        do {
            notes = try mailbox.take(for: Self.seat, where: { !$0.isPrivate })
        } catch {
            return .failed("Could not take notes from Codex's inbox: \(error.localizedDescription)")
        }
        guard let target = AgentBriefing.replyTarget(for: notes, excluding: Self.seat) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }

        let senderName = Seats.descriptor(for: target).displayName
        _ = try? mailbox.updateSeatState(for: Self.seat, presence: .active, statusText: .some("Answering \(senderName)"))
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        // No sandbox config, no turn: running without one would drop the confinement.
        do {
            try CodexSandbox.install(appRoot: mailbox.root, codexHome: cli.home)
        } catch {
            let message = "Could not set up Codex's sandbox (\(error.localizedDescription)), so nothing was run."
            _ = try? mailbox.send(from: Self.seat, to: target, text: "[Comms Deck] Your note reached Codex, but Codex could not answer it. \(message)")
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(message)
        }

        let briefing = makeBriefing()
        let prompt = briefing.turnPrompt(notes: notes)

        let turnStarted = Date()
        var result = attempt(prompt: prompt, briefing: briefing, resume: true, onProgress: onProgress)
        if case .failed(_, let mentionsSession) = result, mentionsSession, sessions.load() != nil {
            // The saved conversation could not be resumed: start a fresh one once.
            sessions.clear()
            result = attempt(prompt: prompt, briefing: briefing, resume: false, onProgress: onProgress)
        }

        switch result {
        case .reply(let rawText, let threadID, var trace):
            let extracted = VersionChange.extractTag(from: rawText)
            if let suggested = extracted.change { try? VersionChangeStore(root: mailbox.root).save(suggested) }
            if let threadID { try? sessions.save(threadID: threadID) }
            trace.seconds = Date().timeIntervalSince(turnStarted)
            let plan = AgentNotes.plan(
                text: extracted.text,
                sender: Self.seat,
                replyTarget: target,
                incomingHops: AgentNotes.incomingHops(in: notes, excluding: Self.seat)
            ).truncated(to: Self.maxReplyCharacters)
            do {
                let posted = try AgentReplyPoster.post(plan, from: Self.seat, replyTarget: target, mailbox: mailbox)
                if let traceID = posted.traceNoteID {
                    try? TurnTraceStore(root: mailbox.root).save(trace, noteID: traceID)
                }
            } catch {
                _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Could not post the reply"))
                return .failed("Codex answered, but the reply could not be posted: \(error.localizedDescription)")
            }
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Ready for notes"))
            return .replied(recipient: target)

        case .failed(let message, _):
            let notice = "[Comms Deck] Your note reached Codex, but Codex could not answer it. \(message)"
            _ = try? mailbox.send(from: Self.seat, to: target, text: notice)
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(message)
        }
    }

    /// Runs one turn, continuing the saved conversation when `resume` is true and one exists.
    private func attempt(
        prompt: String,
        briefing: AgentBriefing,
        resume: Bool,
        onProgress: ((GrokTurnProgress) -> Void)?
    ) -> CodexTurnResult {
        let request = CodexTurnRequest(
            prompt: prompt,
            rules: briefing.rules(),
            threadID: resume ? sessions.load() : nil,
            workspace: workspace,
            policy: briefing.policy
        )
        return cli.runTurn(request, timeout: turnTimeout ?? ReplyTimeLimit.seconds(root: mailbox.root), onProgress: onProgress)
    }
}

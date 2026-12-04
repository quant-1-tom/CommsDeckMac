//
//  GrokDispatcher.swift
//  CommsDeckCore
//
//  Makes the Comms feed a conversation with Grok: a note sent to Grok is taken from
//  its inbox (which is what stamps the real "delivered" receipt), answered in one
//  headless turn, and the answer is posted back as a note from Grok to the sender.
//
//  Rules it follows
//  ----------------
//  * Private notes are never sent: Grok is a cloud model, and "private" means local-only.
//    They stay queued, untouched.
//  * An FYI (quiet) note alone does not start a turn; it rides along with the next live one.
//  * One turn at a time. While it works the seat shows as Active.
//  * Each reply keeps its reasoning and tool steps (see `TurnTrace`) so the feed can show them.
//  * If a turn fails, the notes were still delivered, so a clearly labelled notice is
//    posted in the thread rather than leaving the sender waiting in silence.
//

import Foundation

/// What one pass over Grok's inbox did.
public enum DispatchOutcome: Equatable, Sendable {
    /// Nothing waiting that should start a turn. `heldPrivate` counts private notes left queued.
    case nothingToDo(heldPrivate: Int)
    /// Another pass is already running.
    case busy
    /// Grok answered; the reply went to `recipient`.
    case replied(recipient: String)
    /// The turn failed; a notice was posted and the seat shows the reason.
    case failed(String)
}

/// Something that answers the notes waiting in one agent's inbox. Grok and Codex both conform.
public protocol SeatTurnDispatcher: Sendable {

    /// The seat this dispatcher serves.
    var seatID: String { get }

    /// Whether a turn should start.
    func hasWork() -> Bool

    /// Everything the agent would be told right now, for the app's preview.
    func currentBriefing() -> String

    /// Answers whatever is waiting. Blocks for the length of the turn.
    @discardableResult
    func processInbox(onProgress: ((GrokTurnProgress) -> Void)?) -> DispatchOutcome
}

extension GrokDispatcher: SeatTurnDispatcher {
    public var seatID: String { Self.seat }
}

public final class GrokDispatcher: SubagentExecutor, @unchecked Sendable {

    /// The seat this dispatcher serves.
    public static let seat = "grok"

    /// Runs the sub-agents a reply asks for. Set once by the app; `nil` turns them off.
    public var subagentHub: SubagentHub?

    /// A reply longer than this is cut, so one runaway answer cannot flood the feed.
    public static let maxReplyCharacters = 20_000

    private let mailbox: Mailbox
    private let cli: GrokCLI
    private let tools: AgentToolStore
    private let sessions: GrokSessionStore
    private let workspaceOverride: URL?
    /// Fixed for tests. `nil` reads the owner's saved reply time limit at the start of each reply.
    private let turnTimeout: TimeInterval?

    private let lock = NSLock()
    private var isRunning = false

    /// The folder Grok works in: the owner's choice, read each time, or Grok's default folder.
    public var workspace: URL {
        workspaceOverride ?? AgentWorkspace.grokFolder(root: mailbox.root)
    }

    public init(
        mailbox: Mailbox,
        cli: GrokCLI,
        workspace: URL? = nil,
        turnTimeout: TimeInterval? = nil
    ) {
        self.mailbox = mailbox
        self.cli = cli
        self.tools = AgentToolStore(root: mailbox.root)
        self.sessions = GrokSessionStore(root: mailbox.root)
        self.workspaceOverride = workspace
        self.turnTimeout = turnTimeout
    }

    /// Whether a turn should start: a live (not FYI, not private) note is waiting.
    public func hasWork() -> Bool {
        mailbox.pending(for: Self.seat).contains { !$0.isPrivate && !$0.quiet }
    }

    /// Everything Grok would be told right now (standing rules, then the status block), for the app's preview.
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
            attachmentRoot: mailbox.root
        )
    }

    /// Answers whatever is waiting. Blocks for the length of the turn, so call it off the main thread.
    @discardableResult
    /// - Parameter onProgress: Called as Grok's turn streams in. See `GrokCLI.runTurn`.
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
            return .failed("Could not take notes from Grok's inbox: \(error.localizedDescription)")
        }
        guard let target = AgentBriefing.replyTarget(for: notes, excluding: Self.seat) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }

        let senderName = Seats.descriptor(for: target).displayName
        _ = try? mailbox.updateSeatState(for: Self.seat, presence: .active, statusText: .some("Answering \(senderName)"))
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        let briefing = makeBriefing()
        briefing.deliverAttachments(notes)
        let prompt = briefing.turnPrompt(notes: notes)

        let turnStarted = Date()
        var result = attempt(prompt: prompt, briefing: briefing, resume: true, onProgress: onProgress)
        if case .failed(_, let mentionsSession) = result, mentionsSession, sessions.load(seat: Self.seat) != nil {
            // The saved conversation could not be resumed: start a fresh one once.
            sessions.clear(seat: Self.seat)
            result = attempt(prompt: prompt, briefing: briefing, resume: false, onProgress: onProgress)
        }

        switch result {
        case .reply(let rawText, let sessionID, var trace):
            try? sessions.save(sessionID: sessionID, seat: Self.seat)
            // Continue the conversation that just answered, by its id, never a saved one.
            var active = sessionID
            let finalText = Subagents.resolve(
                reply: rawText, caller: Self.seat, callerPolicy: briefing.policy, hub: subagentHub
            ) { message in
                let request = GrokTurnRequest(
                    prompt: message, rules: briefing.rules(), sessionID: active, isNewSession: false,
                    workspace: self.workspace, policy: briefing.policy
                )
                let timeout = self.turnTimeout ?? ReplyTimeLimit.seconds(root: self.mailbox.root)
                if case .reply(let text, let next, _) = self.cli.runTurn(request, timeout: timeout, onProgress: onProgress) {
                    active = next
                    try? self.sessions.save(sessionID: next, seat: Self.seat)
                    return text
                }
                return nil
            }
            let extracted = VersionChange.extractTag(from: finalText)
            if let suggested = extracted.change { try? VersionChangeStore(root: mailbox.root).save(suggested) }
            trace.seconds = Date().timeIntervalSince(turnStarted)
            let plan = AgentNotes.plan(
                text: extracted.text,
                sender: Self.seat,
                replyTarget: target,
                incomingHops: AgentNotes.incomingHops(in: notes, excluding: Self.seat)
            ).truncated(to: Self.maxReplyCharacters)
            do {
                let posted = try AgentReplyPoster.post(plan, from: Self.seat, replyTarget: target, mailbox: mailbox)
                // Keep how it got there, so the reply can be opened to show it.
                if let traceID = posted.traceNoteID {
                    try? TurnTraceStore(root: mailbox.root).save(trace, noteID: traceID)
                }
            } catch {
                _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Could not post the reply"))
                return .failed("Grok answered, but the reply could not be posted: \(error.localizedDescription)")
            }
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Ready for notes"))
            return .replied(recipient: target)

        case .failed(let message, _):
            let notice = "[Comms Deck] Your note reached Grok, but Grok could not answer it. \(message)"
            _ = try? mailbox.send(from: Self.seat, to: target, text: notice)
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(message)
        }
    }

    /// One fresh Grok turn for another agent, in its own empty folder. Grok's saved
    /// conversation is not used or changed; the Grok CLI keeps its own record of the turn.
    public func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace scratch: URL) -> Result<String, SubagentFailure> {
        var briefing = makeBriefing()
        briefing.policy = policy
        briefing.workspacePath = scratch.path
        let request = GrokTurnRequest(
            prompt: briefing.subagentPrompt(task: task, caller: caller),
            rules: briefing.subagentRules(caller: caller),
            sessionID: UUID().uuidString.lowercased(),
            isNewSession: true,
            workspace: scratch,
            policy: policy
        )
        switch cli.runTurn(request, timeout: turnTimeout ?? ReplyTimeLimit.seconds(root: mailbox.root), onProgress: nil) {
        case .reply(let text, _, _): return .success(text)
        case .failed(let message, _): return .failure(SubagentFailure(message))
        }
    }

    /// Runs one turn, resuming the saved conversation when `resume` is true and one exists.
    private func attempt(
        prompt: String,
        briefing: AgentBriefing,
        resume: Bool,
        onProgress: ((GrokTurnProgress) -> Void)?
    ) -> GrokTurnResult {
        let saved = resume ? sessions.load(seat: Self.seat) : nil
        let request = GrokTurnRequest(
            prompt: prompt,
            rules: briefing.rules(),
            sessionID: saved ?? UUID().uuidString.lowercased(),
            isNewSession: saved == nil,
            workspace: workspace,
            policy: briefing.policy
        )
        return cli.runTurn(request, timeout: turnTimeout ?? ReplyTimeLimit.seconds(root: mailbox.root), onProgress: onProgress)
    }
}

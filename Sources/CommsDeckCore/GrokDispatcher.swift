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

    private var pilotDispatcher: PilotDispatcher {
        PilotDispatcher(mailbox: mailbox, seat: Self.seat, hub: subagentHub)
    }

    public func hasWork() -> Bool {
        let pilot = pilotDispatcher
        if pilot.isActive { return pilot.hasWork }
        return mailbox.pending(for: Self.seat).contains { !$0.isPrivate && !$0.quiet }
            || (subagentHub?.store.hasResults(for: Self.seat) ?? false)
    }

    /// Everything Grok would be told right now (standing rules, then the status block), for the app's preview.
    public func currentBriefing() -> String {
        let briefing = makeBriefing()
        let pilot = pilotDispatcher
        if pilot.isActive { return pilot.briefingText(briefing) }
        return briefing.rules() + "\n\n" + briefing.statusBlock()
    }

    /// `policy` overrides the seat's saved switches (a delegated turn's narrower policy);
    /// the briefing's `git status` is gated as `git.status` on that policy's grant.
    private func makeBriefing(policy override: AgentToolPolicy? = nil) -> AgentBriefing {
        let policy = override ?? tools.load(seat: Self.seat)
        var briefing = AgentBriefing(
            seat: Self.seat,
            otherAgents: mailbox.configuredSeatIDs().filter { $0 != Self.seat },
            policy: policy,
            workspacePath: workspace.path,
            repositories: RepositoryContext.load(root: mailbox.root, actor: Self.seat, grant: policy.brokerGrant),
            nextVersionChange: VersionChangeStore(root: mailbox.root).load(),
            attachmentRoot: mailbox.root,
            subagentKinds: subagentHub?.registeredSeats ?? Subagents.kinds,
            tasks: CommsTaskStore(root: mailbox.root).load()
        )
        briefing.subagents = subagentHub?.store.open(parent: Self.seat) ?? []
        return briefing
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

        let pilot = pilotDispatcher
        if pilot.isActive {
            let briefing = makeBriefing()
            try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            return pilot.process(briefing: briefing) { prompt, cancellation in
                let started = Date()
                switch attempt(prompt: prompt, briefing: briefing, resume: false, onProgress: onProgress,
                               rules: briefing.pilotRules(), cancellation: cancellation) {
                case .reply(let text, _, var trace):
                    trace.seconds = Date().timeIntervalSince(started)
                    return .success((text, trace))
                case .failed(let reason, _): return .failure(SubagentFailure(reason))
                }
            }
        }

        let waiting = mailbox.pending(for: Self.seat)
        let heldPrivate = waiting.filter(\.isPrivate).count
        let hasLive = waiting.contains(where: { !$0.isPrivate && !$0.quiet })
        guard hasLive || (subagentHub?.store.hasResults(for: Self.seat) ?? false) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }

        let notes: [Note]
        do {
            notes = hasLive ? try mailbox.take(for: Self.seat, where: { !$0.isPrivate }) : []
        } catch {
            return .failed("Could not take notes from Grok's inbox: \(error.localizedDescription)")
        }
        guard let turn = SubagentHub.turn(notes: notes, seat: Self.seat, hub: subagentHub) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }
        let target = turn.target
        let results = turn.results

        let senderName = Seats.descriptor(for: target).displayName
        _ = try? mailbox.updateSeatState(for: Self.seat, presence: .active, statusText: .some("Answering \(senderName)"))
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        let briefing = makeBriefing()
        briefing.deliverAttachments(notes)
        let prompt = briefing.turnPrompt(notes: notes, results: results)

        let turnStarted = Date()
        var result = attempt(prompt: prompt, briefing: briefing, resume: true, onProgress: onProgress)
        if case .failed(_, let mentionsSession) = result, mentionsSession, sessions.load(seat: Self.seat) != nil {
            // The saved conversation could not be resumed: start a fresh one once.
            sessions.clear(seat: Self.seat)
            ContextUsageStore(root: mailbox.root).clear(seat: Self.seat)
            result = attempt(prompt: prompt, briefing: briefing, resume: false, onProgress: onProgress)
        }

        switch result {
        case .reply(let rawText, let sessionID, var trace):
            try? sessions.save(sessionID: sessionID, seat: Self.seat)
            let finalText = SubagentHub.reply(rawText, hub: subagentHub, caller: Self.seat, callerPolicy: briefing.policy, replyTo: target, hops: turn.hops)
            let extracted = VersionChange.extractTag(from: finalText)
            if let suggested = extracted.change {
            VersionChangeStore(root: mailbox.root).save(suggested, actor: Self.seat, grant: briefing.policy.brokerGrant)
        }
            trace.seconds = Date().timeIntervalSince(turnStarted)
            let plan = AgentNotes.plan(
                text: extracted.text,
                sender: Self.seat,
                replyTarget: target,
                incomingHops: turn.hops
            ).truncated(to: Self.maxReplyCharacters)
            // A reply that only started or closed sub-agents has nothing to post.
            if plan.reply.isEmpty && plan.notes.isEmpty {
                subagentHub?.acknowledge(turn.batch)
                _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Ready for notes"))
                return .replied(recipient: target)
            }
            do {
                let posted = try AgentReplyPoster.post(plan, from: Self.seat, replyTarget: target, mailbox: mailbox,
                                                    grant: briefing.policy.brokerGrant)
                // Keep how it got there, so the reply can be opened to show it.
                if let traceID = posted.traceNoteID {
                    try? TurnTraceStore(root: mailbox.root).save(trace, noteID: traceID)
                }
                subagentHub?.acknowledge(turn.batch)
            } catch {
                subagentHub?.turnFailed(turn.batch)
                _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Could not post the reply"))
                return .failed("Grok answered, but the reply could not be posted: \(error.localizedDescription)")
            }
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Ready for notes"))
            return .replied(recipient: target)

        case .failed(let message, _):
            if let notice = SubagentHub.failureNotice(agentName: "Grok", message: message, notes: notes, turn: turn, hub: subagentHub) {
                _ = try? mailbox.send(from: Self.seat, to: target, text: notice)
            }
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(message)
        }
    }

    /// One Grok turn for another agent, in the sub-agent's own folder, continuing its
    /// conversation when there is one. Grok's own saved conversation is not used or changed.
    public func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace scratch: URL,
                                sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure> {
        runDelegatedTurn(task: task, caller: caller, policy: policy, workspace: scratch, sessionID: sessionID)
    }

    public func runSubagentTurn(_ request: SubagentTurnRequest) -> Result<SubagentTurnOutput, SubagentFailure> {
        runDelegatedTurn(task: request.task, caller: request.role.legacyCaller, policy: request.policy,
                         workspace: request.workspace, sessionID: request.sessionID, roleRequest: request)
    }

    private func runDelegatedTurn(
        task: String, caller: String, policy: AgentToolPolicy, workspace scratch: URL, sessionID: String?,
        roleRequest: SubagentTurnRequest? = nil
    ) -> Result<SubagentTurnOutput, SubagentFailure> {
        var briefing = makeBriefing(policy: policy)
        briefing.workspacePath = scratch.path
        let prompt = roleRequest.map { briefing.subagentPrompt(for: $0) }
            ?? briefing.subagentPrompt(task: task, caller: caller)
        let rules = roleRequest.map { briefing.subagentRules(for: $0, budget: subagentHub?.store.budget ?? SubagentStore(root: mailbox.root).budget) }
            ?? briefing.subagentRules(caller: caller)
        let request = GrokTurnRequest(
            prompt: prompt,
            rules: rules,
            sessionID: sessionID ?? UUID().uuidString.lowercased(),
            isNewSession: sessionID == nil,
            workspace: scratch,
            policy: policy
        )
        let cancellation = roleRequest?.cancellation
        switch cli.runTurn(request, timeout: turnTimeout ?? ReplyTimeLimit.seconds(root: mailbox.root),
                           cancellation: cancellation, onOutput: roleRequest?.onOutput) {
        case .reply(let text, let session, _): return .success(SubagentTurnOutput(text: text, sessionID: session))
        case .failed(let message, _):
            return .failure(SubagentFailure(message, word: ResultWord.runnerWord(
                cancelled: cancellation?.isCancelled == true, failure: message)))
        }
    }

    /// Runs one turn, resuming the saved conversation when `resume` is true and one exists.
    private func attempt(
        prompt: String,
        briefing: AgentBriefing,
        resume: Bool,
        onProgress: ((GrokTurnProgress) -> Void)?,
        rules: String? = nil,
        cancellation: TurnCancellation? = nil
    ) -> GrokTurnResult {
        let saved = resume ? sessions.load(seat: Self.seat) : nil
        let request = GrokTurnRequest(
            prompt: prompt,
            rules: rules ?? briefing.rules(),
            sessionID: saved ?? UUID().uuidString.lowercased(),
            isNewSession: saved == nil,
            workspace: workspace,
            policy: briefing.policy
        )
        let contextStore = ContextUsageStore(root: mailbox.root)
        return cli.runTurn(
            request,
            timeout: turnTimeout ?? ReplyTimeLimit.seconds(root: mailbox.root),
            cancellation: cancellation,
            onProgress: onProgress
        ) { usage in
            if let usage {
                try? contextStore.save(usage)
            } else {
                contextStore.clear(seat: Self.seat)
            }
        }
    }
}

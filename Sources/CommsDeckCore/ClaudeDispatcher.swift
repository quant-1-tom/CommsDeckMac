import Foundation

/// Answers Claude's inbox with one Claude Code turn. Tools follow the Accounts switches.
public final class ClaudeDispatcher: SeatTurnDispatcher, SubagentExecutor, @unchecked Sendable {
    public let seatID = "claude"
    /// Runs the sub-agents a reply asks for. Set once by the app; `nil` turns them off.
    public var subagentHub: SubagentHub?
    private let mailbox: Mailbox
    private let cli: ClaudeCLI
    private let tools: AgentToolStore
    private let sessions: ClaudeSessionStore
    private let lock = NSLock()

    public init(mailbox: Mailbox, cli: ClaudeCLI) {
        self.mailbox = mailbox
        self.cli = cli
        self.tools = AgentToolStore(root: mailbox.root)
        self.sessions = ClaudeSessionStore(root: mailbox.root)
    }

    /// Claude's own folder. File and shell tools start here. The config directory stays separate.
    public var workspace: URL {
        mailbox.root.appendingPathComponent("agents/claude/workspace", isDirectory: true)
    }

    public func hasWork() -> Bool {
        mailbox.pending(for: seatID).contains { !$0.isPrivate && !$0.quiet }
    }

    public func currentBriefing() -> String {
        let briefing = makeBriefing()
        return briefing.rules() + "\n\n" + briefing.statusBlock()
    }

    private func makeBriefing() -> AgentBriefing {
        AgentBriefing(
            seat: seatID,
            otherAgents: mailbox.configuredSeatIDs().filter { $0 != seatID },
            policy: tools.load(seat: seatID),
            workspacePath: workspace.path,
            repositories: RepositoryContext.load(root: mailbox.root),
            nextVersionChange: VersionChangeStore(root: mailbox.root).load(),
            attachmentRoot: mailbox.root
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
        let notes: [Note]
        do {
            notes = try mailbox.take(for: seatID, where: { !$0.isPrivate })
        } catch {
            return .failed("Could not take notes from Claude’s inbox.")
        }
        guard let target = AgentBriefing.replyTarget(for: notes, excluding: seatID) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }

        let senderName = Seats.descriptor(for: target).displayName
        _ = try? mailbox.updateSeatState(for: seatID, presence: .active, statusText: .some("Answering \(senderName)"))
        let briefing = makeBriefing()
        briefing.deliverAttachments(notes)
        let saved = sessions.load()
        let earlier = AgentBriefing.earlierNotes(
            in: mailbox.timeline(),
            seat: seatID,
            excluding: Set(notes.map(\.id))
        )
        let timeout = ReplyTimeLimit.seconds(root: mailbox.root)
        let started = Date()
        var (outcome, activity) = runTurn(
            prompt: briefing.turnPrompt(notes: notes, earlier: saved == nil ? earlier : []),
            briefing: briefing,
            sessionID: saved,
            timeout: timeout,
            onProgress: onProgress
        )
        if outcome.text == nil, outcome.mentionsSession, saved != nil {
            sessions.clear()
            onProgress?(GrokTurnProgress())
            (outcome, activity) = runTurn(
                prompt: briefing.turnPrompt(notes: notes, earlier: earlier),
                briefing: briefing,
                sessionID: nil,
                timeout: timeout,
                onProgress: onProgress
            )
        }
        guard let reply = outcome.text else {
            let reason = outcome.timedOut ? "The reply timed out." : "Claude Code did not return an answer. Check the Claude account in Accounts."
            _ = try? mailbox.send(
                from: seatID, to: target, text: "[Comms Deck] Your note reached Claude. " + reason,
                quiet: target != Seats.owner
            )
            _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(reason)
        }

        var currentSession = outcome.sessionID
        let finalReply = Subagents.resolve(
            reply: reply, caller: seatID, callerPolicy: briefing.policy, hub: subagentHub
        ) { message in
            guard let session = currentSession else { return nil }
            let (next, _) = self.runTurn(prompt: message, briefing: briefing, sessionID: session, timeout: timeout, onProgress: onProgress)
            if let id = next.sessionID { currentSession = id }
            return next.text
        }
        if let sessionID = currentSession { try? sessions.save(sessionID: sessionID) }
        let extracted = VersionChange.extractTag(from: finalReply)
        if let suggested = extracted.change { try? VersionChangeStore(root: mailbox.root).save(suggested) }
        let plan = AgentNotes.plan(
            text: extracted.text,
            sender: seatID,
            replyTarget: target,
            incomingHops: AgentNotes.incomingHops(in: notes, excluding: seatID)
        ).truncated(to: CodexDispatcher.maxReplyCharacters)
        do {
            let posted = try AgentReplyPoster.post(plan, from: seatID, replyTarget: target, mailbox: mailbox)
            if let id = posted.traceNoteID, let trace = activity.trace(seconds: Date().timeIntervalSince(started)) {
                try? TurnTraceStore(root: mailbox.root).save(trace, noteID: id)
            }
        } catch {
            _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Could not post the reply"))
            return .failed("Claude answered, but the reply could not be posted.")
        }
        _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Ready for notes"))
        return .replied(recipient: target)
    }

    /// One fresh Claude Code turn for another agent, in its own empty folder. No session is kept.
    public func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace scratch: URL) -> Result<String, SubagentFailure> {
        var briefing = makeBriefing()
        briefing.policy = policy
        briefing.workspacePath = scratch.path
        let output = cli.run(
            ClaudeCLI.replyArguments(rules: briefing.subagentRules(caller: caller), policy: policy, sessionID: nil, persistSession: false),
            timeout: ReplyTimeLimit.seconds(root: mailbox.root),
            input: briefing.subagentPrompt(task: task, caller: caller),
            workingDirectory: policy.allowsAnyTool ? scratch : nil
        ) { _ in }
        let reply = ClaudeCLI.interpret(output)
        if let text = reply.text { return .success(text) }
        return .failure(SubagentFailure(reply.timedOut ? "Claude timed out." : "Claude Code did not return an answer."))
    }

    /// One Claude Code turn. `sessionID` continues the saved conversation.
    private func runTurn(
        prompt: String, briefing: AgentBriefing, sessionID: String?, timeout: TimeInterval,
        onProgress: ((GrokTurnProgress) -> Void)?
    ) -> (ClaudeTurnReply, ClaudeTurnActivity) {
        var activity = ClaudeTurnActivity()
        let output = cli.run(
            ClaudeCLI.replyArguments(rules: briefing.rules(), policy: briefing.policy, sessionID: sessionID),
            timeout: timeout,
            input: prompt,
            workingDirectory: briefing.policy.allowsAnyTool ? workspace : nil
        ) { lines in
            let previous = activity.progress
            for line in lines { activity.apply(line) }
            if activity.progress != previous { onProgress?(activity.progress) }
        }
        return (ClaudeCLI.interpret(output), activity)
    }
}

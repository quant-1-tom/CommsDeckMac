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
    private let readGitStatus: (String) -> GitStatusSummary?
    private let lock = NSLock()

    public init(mailbox: Mailbox, cli: ClaudeCLI,
                readGitStatus: @escaping (String) -> GitStatusSummary? = { GitStatusSummary.read(folder: $0) }) {
        self.mailbox = mailbox
        self.cli = cli
        self.readGitStatus = readGitStatus
        self.tools = AgentToolStore(root: mailbox.root)
        self.sessions = ClaudeSessionStore(root: mailbox.root)
    }

    /// Claude's own folder. File and shell tools start here. The config directory stays separate.
    public var workspace: URL {
        mailbox.root.appendingPathComponent("agents/claude/workspace", isDirectory: true)
    }

    private var pilotDispatcher: PilotDispatcher {
        PilotDispatcher(mailbox: mailbox, seat: seatID, hub: subagentHub)
    }

    public func hasWork() -> Bool {
        let pilot = pilotDispatcher
        if pilot.isActive { return pilot.hasWork }
        return mailbox.pending(for: seatID).contains { !$0.isPrivate && !$0.quiet }
            || (subagentHub?.store.hasResults(for: seatID) ?? false)
    }

    public func currentBriefing() -> String {
        let briefing = makeBriefing()
        let pilot = pilotDispatcher
        if pilot.isActive { return pilot.briefingText(briefing) }
        return briefing.rules() + "\n\n" + briefing.statusBlock()
    }

    /// `policy` overrides the seat's saved switches (a delegated turn's narrower policy);
    /// the briefing's `git status` is gated as `git.status` on that policy's grant.
    private func makeBriefing(policy override: AgentToolPolicy? = nil) -> AgentBriefing {
        let policy = override ?? tools.load(seat: seatID)
        var briefing = AgentBriefing(
            seat: seatID,
            otherAgents: mailbox.configuredSeatIDs().filter { $0 != seatID },
            policy: policy,
            workspacePath: workspace.path,
            repositories: RepositoryContext.load(root: mailbox.root, actor: seatID, grant: policy.brokerGrant,
                                                 readStatus: readGitStatus),
            nextVersionChange: VersionChangeStore(root: mailbox.root).load(),
            attachmentRoot: mailbox.root,
            subagentKinds: subagentHub?.registeredSeats ?? Subagents.kinds,
            tasks: CommsTaskStore(root: mailbox.root).load()
        )
        briefing.subagents = subagentHub?.store.open(parent: seatID) ?? []
        return briefing
    }

    @discardableResult
    public func processInbox(onProgress: ((GrokTurnProgress) -> Void)? = nil) -> DispatchOutcome {
        guard lock.try() else { return .busy }
        defer { lock.unlock() }

        let pilot = pilotDispatcher
        if pilot.isActive {
            let briefing = makeBriefing()
            try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            return pilot.process(briefing: briefing) { prompt, cancellation in
                let started = Date()
                let (outcome, activity, usage) = runTurn(
                    prompt: prompt, briefing: briefing, sessionID: nil,
                    timeout: ReplyTimeLimit.seconds(root: mailbox.root), onProgress: onProgress,
                    rules: briefing.pilotRules(), cancellation: cancellation
                )
                guard let text = outcome.text else {
                    if cancellation.isCancelled { return .failure(SubagentFailure("The turn was stopped.", word: .cancelled)) }
                    return .failure(SubagentFailure(outcome.timedOut ? "The reply timed out." : "Claude Code did not return an answer.",
                                                    word: outcome.timedOut ? .timeout : nil))
                }
                let context = ContextUsageStore(root: mailbox.root)
                if let usage { try? context.save(usage) } else { context.clear(seat: seatID) }
                return .success((text, activity.trace(seconds: Date().timeIntervalSince(started))))
            }
        }

        let waiting = mailbox.pending(for: seatID)
        let heldPrivate = waiting.filter(\.isPrivate).count
        let hasLive = waiting.contains(where: { !$0.isPrivate && !$0.quiet })
        guard hasLive || (subagentHub?.store.hasResults(for: seatID) ?? false) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }
        let notes: [Note]
        do {
            notes = hasLive ? try mailbox.take(for: seatID, where: { !$0.isPrivate }) : []
        } catch {
            return .failed("Could not take notes from Claude’s inbox.")
        }
        guard let turn = SubagentHub.turn(notes: notes, seat: seatID, hub: subagentHub) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }
        let target = turn.target
        let results = turn.results

        let senderName = Seats.descriptor(for: target).displayName
        _ = try? mailbox.updateSeatState(for: seatID, presence: .active, statusText: .some("Answering \(senderName)"))
        let briefing = makeBriefing()
        briefing.deliverAttachments(notes)
        let contextStore = ContextUsageStore(root: mailbox.root)
        let saved = sessions.load()
        let earlier = AgentBriefing.earlierNotes(
            in: mailbox.timeline(),
            seat: seatID,
            excluding: Set(notes.map(\.id))
        )
        let timeout = ReplyTimeLimit.seconds(root: mailbox.root)
        let started = Date()
        var (outcome, activity, contextUsage) = runTurn(
            prompt: briefing.turnPrompt(notes: notes, earlier: saved == nil ? earlier : [], results: results),
            briefing: briefing,
            sessionID: saved,
            timeout: timeout,
            onProgress: onProgress
        )
        if outcome.text == nil, outcome.mentionsSession, saved != nil {
            sessions.clear()
            contextStore.clear(seat: seatID)
            onProgress?(GrokTurnProgress())
            (outcome, activity, contextUsage) = runTurn(
                prompt: briefing.turnPrompt(notes: notes, earlier: earlier, results: results),
                briefing: briefing,
                sessionID: nil,
                timeout: timeout,
                onProgress: onProgress
            )
        }
        guard let reply = outcome.text else {
            let reason = outcome.timedOut ? "The reply timed out." : "Claude Code did not return an answer. Check the Claude account in Accounts."
            if let notice = SubagentHub.failureNotice(agentName: "Claude", message: reason, notes: notes, turn: turn, hub: subagentHub) {
                _ = try? mailbox.send(from: seatID, to: target, text: notice, quiet: target != Seats.owner)
            }
            _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(reason)
        }

        if let sessionID = outcome.sessionID { try? sessions.save(sessionID: sessionID) }
        if let contextUsage {
            try? contextStore.save(contextUsage)
        } else {
            contextStore.clear(seat: seatID)
        }
        let finalReply = SubagentHub.reply(reply, hub: subagentHub, caller: seatID, callerPolicy: briefing.policy, replyTo: target, hops: turn.hops)
        let extracted = VersionChange.extractTag(from: finalReply)
        if let suggested = extracted.change {
            VersionChangeStore(root: mailbox.root).save(suggested, actor: seatID, grant: briefing.policy.brokerGrant)
        }
        let plan = AgentNotes.plan(
            text: extracted.text,
            sender: seatID,
            replyTarget: target,
            incomingHops: turn.hops
        ).truncated(to: CodexDispatcher.maxReplyCharacters)
        // A reply that only started or closed sub-agents has nothing to post.
        if plan.reply.isEmpty && plan.notes.isEmpty {
            subagentHub?.acknowledge(turn.batch)
            _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Ready for notes"))
            return .replied(recipient: target)
        }
        do {
            let posted = try AgentReplyPoster.post(plan, from: seatID, replyTarget: target, mailbox: mailbox,
                                                    grant: briefing.policy.brokerGrant)
            if let id = posted.traceNoteID, let trace = activity.trace(seconds: Date().timeIntervalSince(started)) {
                try? TurnTraceStore(root: mailbox.root).save(trace, noteID: id)
            }
            subagentHub?.acknowledge(turn.batch)
        } catch {
            subagentHub?.turnFailed(turn.batch)
            _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Could not post the reply"))
            return .failed("Claude answered, but the reply could not be posted.")
        }
        _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Ready for notes"))
        return .replied(recipient: target)
    }

    /// One Claude Code turn for another agent, in the sub-agent's own folder. Its conversation
    /// is kept so follow-ups have context; Claude Code ties it to that folder, so it always runs there.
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
        let output = cli.run(
            ClaudeCLI.replyArguments(rules: rules, policy: policy, sessionID: sessionID),
            timeout: ReplyTimeLimit.seconds(root: mailbox.root),
            input: prompt,
            workingDirectory: scratch,
            cancellation: roleRequest?.cancellation,
            onStdoutLines: roleRequest?.onOutput
        )
        let reply = ClaudeCLI.interpret(output)
        if let text = reply.text { return .success(SubagentTurnOutput(text: text, sessionID: reply.sessionID ?? sessionID)) }
        if output.cancelled { return .failure(SubagentFailure("Claude was stopped.", word: .cancelled)) }
        return .failure(SubagentFailure(reply.timedOut ? "Claude timed out." : "Claude Code did not return an answer.",
                                        word: reply.timedOut ? .timeout : nil))
    }

    /// One Claude Code turn. `sessionID` continues the saved conversation.
    private func runTurn(
        prompt: String, briefing: AgentBriefing, sessionID: String?, timeout: TimeInterval,
        onProgress: ((GrokTurnProgress) -> Void)?,
        rules: String? = nil,
        cancellation: TurnCancellation? = nil
    ) -> (ClaudeTurnReply, ClaudeTurnActivity, ContextUsage?) {
        var stdoutLines: [String] = []
        var activity = ClaudeTurnActivity()
        let output = cli.run(
            ClaudeCLI.replyArguments(rules: rules ?? briefing.rules(), policy: briefing.policy, sessionID: sessionID),
            timeout: timeout,
            input: prompt,
            workingDirectory: briefing.policy.allowsAnyTool ? workspace : nil,
            cancellation: cancellation
        ) { lines in
            stdoutLines.append(contentsOf: lines)
            let previous = activity.progress
            for line in lines { activity.apply(line) }
            if activity.progress != previous { onProgress?(activity.progress) }
        }
        return (ClaudeCLI.interpret(output), activity, ContextUsage.fromClaude(lines: stdoutLines))
    }
}

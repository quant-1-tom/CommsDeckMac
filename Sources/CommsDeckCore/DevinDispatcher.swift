import Foundation

/// Runs notes and delegated work (orbital briefs) through the signed-in Devin CLI.
public final class DevinDispatcher: SeatTurnDispatcher, SubagentExecutor, @unchecked Sendable {
    public let seatID = "devin"
    public var subagentHub: SubagentHub?

    private let mailbox: Mailbox
    private let cli: DevinCLI
    private let lock = NSLock()
    private var isRunning = false

    public init(mailbox: Mailbox, cli: DevinCLI) {
        self.mailbox = mailbox
        self.cli = cli
    }

    private var workspace: URL {
        mailbox.root.appendingPathComponent("agents/devin/workspace", isDirectory: true)
    }

    private func briefing(policy: AgentToolPolicy, workspace: URL) -> AgentBriefing {
        var briefing = AgentBriefing(
            seat: seatID,
            otherAgents: mailbox.configuredSeatIDs().filter { $0 != seatID },
            policy: policy,
            workspacePath: workspace.path,
            repositories: RepositoryContext.load(root: mailbox.root, actor: seatID, grant: policy.brokerGrant),
            nextVersionChange: VersionChangeStore(root: mailbox.root).load(),
            attachmentRoot: mailbox.root,
            subagentKinds: subagentHub?.registeredSeats ?? Subagents.kinds,
            tasks: CommsTaskStore(root: mailbox.root).load()
        )
        briefing.subagents = subagentHub?.store.open(parent: seatID) ?? []
        return briefing
    }

    private var seatBriefing: AgentBriefing {
        briefing(policy: AgentToolStore(root: mailbox.root).load(seat: seatID), workspace: workspace)
    }

    public func currentBriefing() -> String {
        let briefing = seatBriefing
        return briefing.rules() + "\n\n" + briefing.statusBlock()
    }

    public func hasWork() -> Bool {
        mailbox.pending(for: seatID).contains { !$0.isPrivate && !$0.quiet }
            || subagentHub?.store.hasResults(for: seatID) == true
    }

    @discardableResult
    public func processInbox(onProgress: ((GrokTurnProgress) -> Void)? = nil) -> DispatchOutcome {
        guard lock.withLock({
            guard !isRunning else { return false }
            isRunning = true
            return true
        }) else { return .busy }
        defer { lock.withLock { isRunning = false } }

        let waiting = mailbox.pending(for: seatID)
        let heldPrivate = waiting.filter(\.isPrivate).count
        let hasLive = waiting.contains { !$0.isPrivate && !$0.quiet }
        let notes: [Note]
        do {
            notes = hasLive ? try mailbox.take(for: seatID, where: { !$0.isPrivate }) : []
        } catch {
            return .failed("Could not take notes from Devin’s inbox: \(error.localizedDescription)")
        }
        guard let turn = SubagentHub.turn(notes: notes, seat: seatID, hub: subagentHub) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }

        let briefing = seatBriefing
        let target = turn.target
        let sender = Seats.descriptor(for: target).displayName
        _ = try? mailbox.updateSeatState(for: seatID, presence: .active, statusText: .some("Answering \(sender)"))
        var status = "Ready for notes"
        defer { _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some(status)) }

        briefing.deliverAttachments(notes)
        let session = DevinSeatSession(root: mailbox.root)
        let result = cli.runTurn(prompt: briefing.turnPrompt(notes: notes, results: turn.results),
                                 rules: briefing.rules(), workspace: workspace, policy: briefing.policy,
                                 seconds: Int(ReplyTimeLimit.seconds(root: mailbox.root)),
                                 sessionID: session.isSaved ? DevinCLI.continueMarker : nil)
        switch result {
        case .success(let output):
            let text = SubagentHub.reply(output.text, hub: subagentHub, caller: seatID,
                                         callerPolicy: briefing.policy, replyTo: target, hops: turn.hops)
            let extracted = VersionChange.extractTag(from: text)
            if let change = extracted.change {
                VersionChangeStore(root: mailbox.root).save(change, actor: seatID, grant: briefing.policy.brokerGrant)
            }
            let plan = AgentNotes.plan(text: extracted.text, sender: seatID, replyTarget: target,
                                       incomingHops: turn.hops).truncated(to: GrokDispatcher.maxReplyCharacters)
            do {
                if !plan.reply.isEmpty || !plan.notes.isEmpty {
                    _ = try AgentReplyPoster.post(plan, from: seatID, replyTarget: target, mailbox: mailbox,
                                                  grant: briefing.policy.brokerGrant)
                }
                if output.sessionID != nil { session.save() }
                subagentHub?.acknowledge(turn.batch)
                return .replied(recipient: target)
            } catch {
                subagentHub?.turnFailed(turn.batch)
                status = "Could not post the reply"
                return .failed("Devin answered, but the reply could not be posted: \(error.localizedDescription)")
            }

        case .failure(let failure):
            // A missing or invalid saved session should not block subsequent notes.
            session.clear()
            if let notice = SubagentHub.failureNotice(agentName: "Devin", message: failure.message,
                                                       notes: notes, turn: turn, hub: subagentHub) {
                _ = try? mailbox.send(from: seatID, to: target, text: notice)
            }
            status = "Last turn failed"
            return .failed(failure.message)
        }
    }

    public func runSubagentTurn(_ request: SubagentTurnRequest) -> Result<SubagentTurnOutput, SubagentFailure> {
        let briefing = briefing(policy: request.policy, workspace: request.workspace)
        return cli.runTurn(prompt: briefing.subagentPrompt(for: request),
                           rules: briefing.subagentRules(for: request, budget: subagentHub?.store.budget ?? SubagentStore(root: mailbox.root).budget),
                           workspace: request.workspace, policy: request.policy,
                           seconds: Int(ReplyTimeLimit.seconds(root: mailbox.root)), sessionID: request.sessionID, cancellation: request.cancellation)
    }

    public func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL,
                                sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure> {
        let briefing = briefing(policy: policy, workspace: workspace)
        return cli.runTurn(prompt: briefing.subagentPrompt(task: task, caller: caller),
                           rules: briefing.subagentRules(caller: caller), workspace: workspace,
                           policy: policy, seconds: Int(ReplyTimeLimit.seconds(root: mailbox.root)),
                           sessionID: sessionID)
    }
}

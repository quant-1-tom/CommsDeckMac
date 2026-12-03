import Foundation

/// Answers Claude's inbox with one Claude Code turn. Tools follow the Accounts switches.
public final class ClaudeDispatcher: SeatTurnDispatcher, @unchecked Sendable {
    public let seatID = "claude"
    private let mailbox: Mailbox
    private let cli: ClaudeCLI
    private let tools: AgentToolStore
    private let lock = NSLock()

    public init(mailbox: Mailbox, cli: ClaudeCLI) {
        self.mailbox = mailbox
        self.cli = cli
        self.tools = AgentToolStore(root: mailbox.root)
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
            nextVersionChange: VersionChangeStore(root: mailbox.root).load()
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
        let output = cli.run(
            ClaudeCLI.replyArguments(rules: briefing.rules(), policy: briefing.policy),
            timeout: ReplyTimeLimit.seconds(root: mailbox.root),
            input: briefing.turnPrompt(notes: notes),
            workingDirectory: briefing.policy.allowsAnyTool ? workspace : nil
        )
        guard let reply = ClaudeCLI.replyText(from: output) else {
            let reason = output.timedOut ? "The reply timed out." : "Claude Code did not return an answer. Check the Claude account in Accounts."
            _ = try? mailbox.send(
                from: seatID, to: target, text: "[Comms Deck] Your note reached Claude. " + reason,
                quiet: target != Seats.owner
            )
            _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(reason)
        }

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
            return .failed("Claude answered, but the reply could not be posted.")
        }
        _ = try? mailbox.updateSeatState(for: seatID, presence: .idle, statusText: .some("Ready for notes"))
        return .replied(recipient: target)
    }
}

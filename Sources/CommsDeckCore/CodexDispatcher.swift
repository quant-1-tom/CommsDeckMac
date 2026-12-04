//
//  CodexDispatcher.swift
//  CommsDeckCore
//
//  Makes the Comms feed a conversation with Codex. It follows the same rules as
//  `GrokDispatcher`: a note is taken from Codex's inbox, answered in one headless turn,
//  and the answer is posted back to the sender. See that file for the reasoning.
//

import Foundation

public final class CodexDispatcher: @unchecked Sendable, SeatTurnDispatcher, SubagentExecutor {

    /// The seat this dispatcher serves.
    public static let seat = "codex"

    /// Runs the sub-agents a reply asks for. Set once by the app; `nil` turns them off.
    public var subagentHub: SubagentHub?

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
            || (subagentHub?.store.hasResults(for: Self.seat) ?? false)
    }

    /// Everything Codex would be told right now (standing rules, then the status block).
    public func currentBriefing() -> String {
        let briefing = makeBriefing()
        return briefing.rules() + "\n\n" + briefing.statusBlock()
    }

    private func makeBriefing() -> AgentBriefing {
        var briefing = AgentBriefing(
            seat: Self.seat,
            otherAgents: mailbox.configuredSeatIDs().filter { $0 != Self.seat },
            policy: tools.load(seat: Self.seat),
            workspacePath: workspace.path,
            repositories: RepositoryContext.load(root: mailbox.root),
            nextVersionChange: VersionChangeStore(root: mailbox.root).load(),
            attachmentRoot: mailbox.root,
            subagentKinds: subagentHub?.registeredSeats ?? Subagents.kinds,
            tasks: CommsTaskStore(root: mailbox.root).load()
        )
        briefing.subagents = subagentHub?.store.open(parent: Self.seat) ?? []
        return briefing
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
        let hasLive = waiting.contains(where: { !$0.isPrivate && !$0.quiet })
        guard hasLive || (subagentHub?.store.hasResults(for: Self.seat) ?? false) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }

        let notes: [Note]
        do {
            notes = hasLive ? try mailbox.take(for: Self.seat, where: { !$0.isPrivate }) : []
        } catch {
            return .failed("Could not take notes from Codex's inbox: \(error.localizedDescription)")
        }
        guard let turn = SubagentHub.turn(notes: notes, seat: Self.seat, hub: subagentHub) else {
            return .nothingToDo(heldPrivate: heldPrivate)
        }
        let target = turn.target
        let results = turn.results

        let senderName = Seats.descriptor(for: target).displayName
        _ = try? mailbox.updateSeatState(for: Self.seat, presence: .active, statusText: .some("Answering \(senderName)"))
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        // No sandbox config, no turn: running without one would drop the confinement.
        do {
            try CodexSandbox.install(appRoot: mailbox.root, codexHome: cli.home)
        } catch {
            let message = "Could not set up Codex's sandbox (\(error.localizedDescription)), so nothing was run."
            if let notice = SubagentHub.failureNotice(agentName: "Codex", message: message, notes: notes, turn: turn, hub: subagentHub) {
                _ = try? mailbox.send(from: Self.seat, to: target, text: notice)
            }
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(message)
        }

        let briefing = makeBriefing()
        briefing.deliverAttachments(notes)
        let prompt = briefing.turnPrompt(notes: notes, results: results)

        let contextStore = ContextUsageStore(root: mailbox.root)
        let turnStarted = Date()
        var result = attempt(prompt: prompt, briefing: briefing, resume: true, onProgress: onProgress)
        if case .failed(_, let mentionsSession) = result, mentionsSession, sessions.load() != nil {
            // The saved conversation could not be resumed: start a fresh one once.
            sessions.clear()
            contextStore.clear(seat: Self.seat)
            result = attempt(prompt: prompt, briefing: briefing, resume: false, onProgress: onProgress)
        }

        switch result {
        case .reply(let rawText, let threadID, var trace):
            if let threadID { try? sessions.save(threadID: threadID) }
            if let saved = sessions.load(), threadID == nil || threadID == saved,
               let usage = contextUsage(threadID: saved) {
                try? contextStore.save(usage)
            } else {
                contextStore.clear(seat: Self.seat)
            }
            let finalText = SubagentHub.reply(rawText, hub: subagentHub, caller: Self.seat, callerPolicy: briefing.policy, replyTo: target, hops: turn.hops)
            let extracted = VersionChange.extractTag(from: finalText)
            if let suggested = extracted.change { try? VersionChangeStore(root: mailbox.root).save(suggested) }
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
                let posted = try AgentReplyPoster.post(plan, from: Self.seat, replyTarget: target, mailbox: mailbox)
                if let traceID = posted.traceNoteID {
                    try? TurnTraceStore(root: mailbox.root).save(trace, noteID: traceID)
                }
                subagentHub?.acknowledge(turn.batch)
            } catch {
                subagentHub?.turnFailed(turn.batch)
                _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Could not post the reply"))
                return .failed("Codex answered, but the reply could not be posted: \(error.localizedDescription)")
            }
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Ready for notes"))
            return .replied(recipient: target)

        case .failed(let message, _):
            if let notice = SubagentHub.failureNotice(agentName: "Codex", message: message, notes: notes, turn: turn, hub: subagentHub) {
                _ = try? mailbox.send(from: Self.seat, to: target, text: notice)
            }
            _ = try? mailbox.updateSeatState(for: Self.seat, presence: .idle, statusText: .some("Last turn failed"))
            return .failed(message)
        }
    }

    /// One Codex turn for another agent, in the sub-agent's own folder, continuing its thread
    /// when there is one. Codex's own saved thread is not used or changed.
    public func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace scratch: URL,
                                sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure> {
        var briefing = makeBriefing()
        briefing.policy = policy
        briefing.workspacePath = scratch.path
        do {
            try CodexSandbox.install(appRoot: mailbox.root, codexHome: cli.home)
        } catch {
            return .failure(SubagentFailure("Could not set up Codex's sandbox, so nothing was run."))
        }
        let request = CodexTurnRequest(
            prompt: briefing.subagentPrompt(task: task, caller: caller),
            rules: briefing.subagentRules(caller: caller),
            threadID: sessionID,
            workspace: scratch,
            policy: policy
        )
        switch cli.runTurn(request, timeout: turnTimeout ?? ReplyTimeLimit.seconds(root: mailbox.root), onProgress: nil) {
        case .reply(let text, let thread, _): return .success(SubagentTurnOutput(text: text, sessionID: thread ?? sessionID))
        case .failed(let message, _): return .failure(SubagentFailure(message))
        }
    }

    /// Reads the newest rollout for the saved conversation.
    private func contextUsage(threadID: String) -> ContextUsage? {
        let directory = cli.home.appendingPathComponent("sessions", isDirectory: true)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles]) else { return nil }
        let suffix = "-\(threadID.lowercased()).jsonl"
        var newest: (file: URL, modified: Date)?
        for case let file as URL in files {
            let name = file.lastPathComponent.lowercased()
            guard file.pathComponents.count == directory.pathComponents.count + 4,
                  name.hasPrefix("rollout-"), name.hasSuffix(suffix),
                  let attributes = try? file.resourceValues(forKeys: keys),
                  attributes.isRegularFile == true, let modified = attributes.contentModificationDate,
                  newest.map({ modified > $0.modified }) ?? true else { continue }
            newest = (file, modified)
        }
        guard let newest, let stdout = try? String(contentsOf: newest.file, encoding: .utf8) else { return nil }
        let lines = stdout.split(whereSeparator: \.isNewline).map(String.init)
        return ContextUsage.fromCodexRollout(lines: lines, now: newest.modified)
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

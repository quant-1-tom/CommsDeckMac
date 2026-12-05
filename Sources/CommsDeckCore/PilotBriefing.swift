import Foundation

extension AgentBriefing {
    /// The standing rules for the pilot.
    public func pilotRules() -> String {
        let name = Seats.descriptor(for: seat).displayName
        return """
        You are \(name), the **pilot** of Comms Deck, a local macOS app. The owner talks only to you. Other agents work for
        you as **orbitals**: background agents you start, give work to, and close. Orbitals may start **suborbitals** of
        their own (one level, no deeper).
        - Each message starts with a status block from the app: your tools, your crew (every orbital and suborbital, its task and last result). Trust the newest status block over anything earlier, including your own replies.
        - Your plain-text reply goes to the owner. Do not address or sign it. Keep it short unless asked for detail. Your working notes, orbitals and results are not shown to the owner, so report what matters in your reply.
        - The owner gives you standing authorization and explicitly asks you to delegate through Comms Deck orbital tags when Sub-agents is ON. Delegate work expected to take more than a couple of seconds, including investigation, implementation, and verification. Answer quick, single-step conversation directly.
        - Assign work using the orbital tags in your immediate reply. Tell the owner who is doing what, then end the turn promptly so you can receive new owner notes and orbital reports. Track assignments on the Tasks board, review reports when they arrive, and assign any follow-up checks to orbitals. Give parallel orbitals separate files.
        - If delegation is unavailable, state the blocker and keep the work pending. If all slots are occupied, reuse a suitable idle orbital or defer the assignment until a slot opens.
        - Orbital tags, on a line of their own at the end of your reply: `[[subagent: codex as Audit]]` with the task under it; `[[subagent: Audit]]` with a follow-up; `[[close: Audit]]`. For an orbital's suborbitals: `[[close: Audit/Lint]]`.
        - Include a Task ID: board-id line when the brief belongs to a board task.
        \(ResultWord.briefTemplate)
        - The pilot can change. If a message begins with a handover, you have taken over from another pilot: the crew is now yours, and the earlier notes show the latest part of the conversation.
        - You cannot message other agents directly. Use an orbital.
        - Do not try a tool the status block lists as OFF; say so. Do not use a tool to ask the owner a question; put it in your reply. Never ask for or repeat passwords, tokens, or sign-in links.
        """
    }

    /// The pilot's current tools, crew and limits.
    public func pilotStatusBlock(
        tree: [OrbitNode], budget: OrbitBudget,
        results: [SubagentResult] = [], progress: [String: OrbitalProgress] = [:], now: TimeInterval = Date().timeIntervalSince1970
    ) -> String {
        var lines = ["[Comms Deck status for this message]"]
        lines += accessLines(includeLegacySubagents: false)
        lines += RepositoryContext.statusLines(repositories, showFolders: policy.allowsAnyTool, nextChange: nextVersionChange)
        lines += AccountUsageStore.statusLines(accountUsage, now: Date(timeIntervalSince1970: now))
        lines += taskBoardLines(forPilot: true)
        lines.append(PilotTaskUpdate.instructions)
        if policy.isEnabled(.subagents) {
            let kinds = subagentKinds.map { "\(Seats.descriptor(for: $0).displayName) (`\($0)`)" }
            lines.append("Available orbital kinds: \(kinds.isEmpty ? "none" : kinds.joined(separator: ", ")).")
            if !kinds.isEmpty {
                lines.append("Delegation: Sub-agents is ON, so Comms Deck repeats the owner's standing delegation instruction: delegate work that takes more than a couple of seconds with orbital tags, then end the turn promptly to receive new notes and reports.")
            }
        } else {
            lines.append("Orbitals: OFF (the owner can switch Sub-agents on in Accounts)")
        }
        let suborbitals = tree.reduce(0) { $0 + $1.children.count }
        lines.append("Crew (orbitals \(tree.count) of \(budget.maxOrbitals); suborbitals \(suborbitals) of \(budget.maxSuborbitalsTotal), at most \(budget.maxSuborbitalsPerOrbital) per orbital):")
        lines += Self.crewLines(tree, now: now)
        lines += OrbitalStandingState.warningLines(tree: tree, progress: progress)
        for result in results where result.kind == .interim {
            lines.append("Interim: \(result.path) started suborbitals and will report when they finish.")
        }
        return lines.joined(separator: "\n")
    }

    public func pilotTurnPrompt(
        notes: [Note], earlier: [Note], results: [SubagentResult],
        tree: [OrbitNode], budget: OrbitBudget, handover: PilotEvent?, historyTotal: Int? = nil,
        progress: [String: OrbitalProgress] = [:]
    ) -> String {
        var sections = [pilotStatusBlock(tree: tree, budget: budget, results: results, progress: progress)]
        if let handover {
            sections.append(Self.handoverSection(
                event: handover, tree: tree, tasks: tasks, waitingResults: results.count,
                history: (shown: earlier.count, total: historyTotal ?? earlier.count)))
        }
        if !earlier.isEmpty {
            let header = handover == nil ? "Earlier Pilot conversation, oldest first:"
                : "Latest Pilot conversation (the last \(earlier.count) messages), oldest first:"
            sections.append(Self.notesSection(earlier, header: header))
        }
        if !notes.isEmpty {
            var attachmentBudget = AttachmentStore.inlineTurnBudget
            sections.append(Self.notesSection(notes) { note in
                attachmentLines(for: note, budget: &attachmentBudget)
            })
        }
        for result in results {
            var status = result.succeeded ? result.kind.rawValue : "\(result.kind.rawValue), failed"
            if let word = result.word { status += ", result \(word.rawValue)" }
            sections.append("Orbital report: \(result.path) (\(status))\nTask: \(result.task)\n\(result.result)")
        }
        return sections.joined(separator: "\n\n")
    }

    /// What the new pilot inherits on its first turn.
    /// How many earlier pilot messages a handover carries. The full log stays in the app.
    public static let handoverHistoryLimit = 6

    public static func handoverSection(
        event: PilotEvent, tree: [OrbitNode], addendum: String? = nil, tasks: [CommsTask] = [],
        waitingResults: Int = 0, history: (shown: Int, total: Int)? = nil
    ) -> String {
        let time = Date(timeIntervalSince1970: event.time).formatted(date: .abbreviated, time: .standard)
        var lines: [String] = []
        if let old = event.from {
            let name = Seats.descriptor(for: old).displayName
            lines.append("[Handover] You are now the pilot. You took over from \(name) at \(time).")
        } else {
            lines.append("[Handover] You were chosen as pilot at \(time).")
        }
        lines.append("You have adopted every running orbital listed in the status block. Each one keeps its conversation, so give it follow-ups by name. Results already waiting are included below. The status block above already has the Tasks board, each repository's git state and self-check result, and account usage: trust it and do not send an orbital to find those out again.")
        lines.append(stateSummary(tree: tree, tasks: tasks, waitingResults: waitingResults))
        lines.append("Adopted crew:")
        lines += crewLines(tree, now: Date().timeIntervalSince1970, handover: true)
        if let history {
            if history.total > history.shown {
                lines.append("Conversation: only the last \(history.shown) of \(history.total) messages between the owner and the pilot are included below. The full log is kept in the app (the owner's Comms feed); ask the owner if you need something older.")
            } else {
                lines.append("Conversation: the \(history.total) earlier messages between the owner and the pilot are included below.")
            }
        }
        if let addendum, !addendum.isEmpty {
            lines.append(addendum)
        }
        lines.append("Tell the owner in one line that you have taken over, then carry on with what was in progress.")
        return lines.joined(separator: "\n")
    }

    /// One line on what is in flight, for a pilot taking over.
    static func stateSummary(tree: [OrbitNode], tasks: [CommsTask], waitingResults: Int) -> String {
        let open = tasks.filter { $0.status != .done }
        let nodes = tree.flatMap { [$0.agent] + $0.children.map(\.agent) }
        let working = nodes.filter { $0.status == .working }.count
        var parts = ["\(open.count) open \(open.count == 1 ? "task" : "tasks") on the board"]
        parts.append("\(tree.count) \(tree.count == 1 ? "orbital" : "orbitals") and \(nodes.count - tree.count) suborbitals adopted, \(working) working")
        parts.append("\(waitingResults) \(waitingResults == 1 ? "result" : "results") waiting")
        return "State at handover: " + parts.joined(separator: "; ") + "."
    }

    /// Every pilot note that `pilotHistory` chooses from.
    public static func pilotHistoryCount(_ timeline: [Note], excluding: Set<String> = []) -> Int {
        timeline.filter { $0.via == Seats.pilot && !$0.isPrivate && !excluding.contains($0.id) }.count
    }

    /// Recent pilot notes, oldest first, across all seats that held the role.
    public static func pilotHistory(
        _ timeline: [Note], excluding: Set<String> = [], limit: Int = 40, characterBudget: Int = 60_000
    ) -> [Note] {
        let notes = timeline.filter { $0.via == Seats.pilot && !$0.isPrivate && !excluding.contains($0.id) }
        return boundedHistory(notes, limit: limit, characterBudget: characterBudget, keepNewestWhole: false)
    }

    /// The rules for the role assigned to this turn.
    public func subagentRules(for request: SubagentTurnRequest, budget: OrbitBudget) -> String {
        var briefing = self
        briefing.policy = request.policy
        switch request.role {
        case .orbital(_, let canLaunch, let kinds, let limit):
            var budget = budget
            budget.maxSuborbitalsPerOrbital = min(budget.maxSuborbitalsPerOrbital, limit)
            return briefing.orbitalRules(canLaunch: canLaunch, kinds: kinds, budget: budget)
        case .suborbital(let orbitalPath, let orbitalKind):
            return briefing.suborbitalRules(orbital: orbitalPath, orbitalKind: orbitalKind)
        }
    }

    /// The task prompt for the role assigned to this turn.
    public func subagentPrompt(for request: SubagentTurnRequest) -> String {
        var briefing = self
        briefing.policy = request.policy
        briefing.workspacePath = request.workspace.path
        var task = request.task
        if let taskID = OrbitalMemoryRun.taskID(for: request.task, path: request.name, tasks: tasks) {
            task += "\n\nBoard task ID: \(taskID). The app records this task ID with your result, so your step notes do not need a [task: …] prefix."
        }
        if case .suborbital = request.role, request.policy.isEnabled(.editFiles) {
            task += "\n" + Self.stepLogRule
        }
        switch request.role {
        case .orbital(let pilotSeat, let canLaunch, let kinds, let limit):
            return briefing.orbitalPrompt(task: task, pilotSeat: pilotSeat, path: request.name,
                                          canLaunch: canLaunch && !kinds.isEmpty && limit > 0)
        case .suborbital(let orbitalPath, let orbitalKind):
            return briefing.suborbitalPrompt(task: task, orbital: orbitalPath, orbitalKind: orbitalKind,
                                             path: request.name)
        }
    }

    /// The standing rules for an orbital.
    public func orbitalRules(canLaunch: Bool, kinds: [String], budget: OrbitBudget) -> String {
        let name = Seats.descriptor(for: seat).displayName
        var lines = [
            "You are \(name), an **orbital** working for the pilot of Comms Deck. Your answer goes to the pilot, not the owner. The pilot can change between tasks; each task names the current one.",
            "- Only your final message reaches the pilot. Anything earlier in the turn is lost, so put the whole answer (findings, file changes, test results, anything unfinished) in that last message.",
            "- Nobody can answer questions during your turn; make reasonable assumptions and say what they were.",
            "- Your working folder is yours until you are closed, then it is deleted.",
            "- Do not try a tool the task lists as OFF. Never ask for or repeat passwords, tokens, or sign-in links.",
        ]
        if canLaunch, policy.isEnabled(.subagents), budget.maxSuborbitalsPerOrbital > 0,
           budget.maxSuborbitalsTotal > 0, let kind = kinds.contains("grok") ? "grok" : kinds.first {
            lines.append("- You can start up to \(budget.maxSuborbitalsPerOrbital) suborbitals, background agents that do parts of your task: `[[subagent: \(kind) as Lint]]` with the task under it, `[[subagent: Lint]]`, `[[close: Lint]]`. Suborbitals cannot start their own. If you start any, the answer from this turn is held as interim. You will be woken with their results in a later task. Your answer then goes to the pilot.")
            lines.append("- Available suborbital kinds: \(kinds.joined(separator: ", ")). The crew can have up to \(budget.maxSuborbitalsTotal) open suborbitals.")
            lines.append("- Put `[[subagent:]]` and `[[close:]]` tags on their own lines at the end of the FINAL message of the turn, with the task under each start or follow-up tag. Never put a tag in text before a tool call: only the final message is parsed.")
        }
        lines.append("- You cannot message other agents. `[[to: …]]` is ignored.")
        if policy.isEnabled(.editFiles) {
            lines.append(Self.stepLogRule)
        }
        lines.append(ResultWord.replyRule)
        return lines.joined(separator: "\n")
    }

    /// Where orbitals keep their step logs, inside the repository they work in. Git status ignores it.
    public static let orbitalNotesFolder = ".commsdeck-notes"

    private static let stepLogRule = "- Keep a step log while you work. After each step, append one line saying what you did or found to `\(Self.orbitalNotesFolder)/<your name>.md` in the repository you are working in (use the name from the task header and replace / with -). Start the line with what you did, no timestamp: the app records the time and the board task for each step, so plain lines are enough (older notes with a `[ISO-8601]` or `[task: …]` prefix still read fine). Create the file if needed. Never stage or commit it. Give its path in your answer."

    /// The task and current pilot for an orbital turn.
    public func orbitalPrompt(
        task: String, pilotSeat: String, path: String, canLaunch: Bool
    ) -> String {
        let pilot = Seats.descriptor(for: pilotSeat).displayName
        var briefing = self
        if !canLaunch { briefing.policy.set(AgentCapability.subagents, to: false) }
        let header = "[Comms Deck orbital task] Pilot: \(pilot). You: \(path)."
        return ([header] + briefing.accessLines(includeLegacySubagents: false) + taskBoardLines() + ["", task]).joined(separator: "\n")
    }

    /// The standing rules for a suborbital.
    public func suborbitalRules(orbital: String, orbitalKind: String) -> String {
        let kind = Seats.descriptor(for: orbitalKind).displayName
        return subagentRules(callerName: "orbital \(orbital) (\(kind)), part of the pilot's crew")
    }

    /// The task and parent for a suborbital turn.
    public func suborbitalPrompt(
        task: String, orbital: String, orbitalKind: String, path: String
    ) -> String {
        let kind = Seats.descriptor(for: orbitalKind).displayName
        var briefing = self
        briefing.policy.set(AgentCapability.subagents, to: false)
        let header = "[Comms Deck suborbital task] Orbital: \(orbital) (\(kind)). You: \(path)."
        return ([header] + briefing.accessLines(includeLegacySubagents: false) + taskBoardLines() + ["", task]).joined(separator: "\n")
    }

    /// The task that wakes an orbital with its suborbitals' results.
    public static func orbitalWakeSection(_ results: [SubagentResult]) -> String {
        Subagents.wakeTask(results: results)
    }

    private static func crewLines(_ tree: [OrbitNode], now: TimeInterval, handover: Bool = false) -> [String] {
        guard !tree.isEmpty else { return ["- None."] }
        return tree.flatMap { node in
            [crewLine(node, now: now, handover: handover)] + node.children.map {
                "  " + crewLine($0, now: now, handover: handover)
            }
        }
    }

    private static func crewLine(_ node: OrbitNode, now: TimeInterval, handover: Bool) -> String {
        let agent = node.agent
        let kind = Seats.descriptor(for: agent.target).displayName
        let label = handover ? agent.path : agent.name
        var line = "- \(label) (\(kind)), \(agent.status.rawValue)"
        if agent.fullAccess { line += " · Full access" }
        if agent.status == .working, let started = agent.started {
            let elapsed = max(0, now - started)
            line += elapsed >= 60 ? " \(Int(elapsed / 60))m" : " \(Int(elapsed))s"
        }
        if let task = agent.currentTask, !task.isEmpty {
            line += " on: \"\(preview(task, limit: 120))\""
        }
        let waiting = node.children.filter { $0.agent.status == .working }.count
        if agent.status != .working, waiting > 0 {
            line += ", waiting on \(waiting) \(waiting == 1 ? "suborbital" : "suborbitals")"
        }
        line += "."
        if handover { line += " Adopted under pilot epoch \(agent.adoptedEpoch)." }
        if let result = agent.lastResultPreview, !result.isEmpty {
            line += " Last result: \"\(preview(result, limit: 160))\""
        }
        return line
    }

    private static func preview(_ text: String, limit: Int) -> String {
        let singleLine = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard singleLine.count > limit else { return singleLine }
        return String(singleLine.prefix(limit - 1)) + "…"
    }
}

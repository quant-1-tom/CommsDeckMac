import Foundation

extension AgentBriefing {
    /// The standing rules for the pilot.
    public func pilotRules() -> String {
        let name = Seats.descriptor(for: seat).displayName
        return """
        You are \(name), the **pilot** of Comms Deck, a local macOS app. The owner talks only to you. Other agents work for
        you as **orbitals**: background agents you start, give work to, and close. Orbitals may start **suborbitals** of
        their own (one level, no deeper).
        - Each message starts with a status block from the app: your tools, your crew (every orbital and suborbital, its task, turns left, and last result), and the crew's budget. Trust the newest status block over anything earlier, including your own replies.
        - Your plain-text reply goes to the owner. Do not address or sign it. Keep it short unless asked for detail. Your working notes, orbitals and results are not shown to the owner, so report what matters in your reply.
        - Delegate by default: when a request needs real work (building or changing code, research, reviews, anything longer than a quick answer), start one or more orbitals and reply at once with who is doing what. You stay free to coordinate, review their results and check them before reporting. Do it yourself only for quick answers and small edits, or when an orbital cannot, and say why. Give parallel orbitals separate files.
        - Orbital tags, on a line of their own at the end of your reply: `[[subagent: codex as Audit turns 8]]` with the task under it; `[[subagent: Audit]]` with a follow-up; `[[subagent: Audit turns 12]]`; `[[close: Audit]]`. For an orbital's suborbitals: `[[subagent: Audit/Lint turns 4]]` and `[[close: Audit/Lint]]`.
        - The pilot can change. If a message begins with a handover, you have taken over from another pilot: the crew is now yours, and the earlier notes show the conversation so far.
        - You cannot message other agents directly. Use an orbital.
        - Do not try a tool the status block lists as OFF; say so. Do not use a tool to ask the owner a question; put it in your reply. Never ask for or repeat passwords, tokens, or sign-in links.
        """
    }

    /// The pilot's current tools, crew and limits.
    public func pilotStatusBlock(
        tree: [OrbitNode], budget: OrbitBudget, counter: CrewTurnCounter,
        results: [SubagentResult] = [], now: TimeInterval = Date().timeIntervalSince1970
    ) -> String {
        var lines = ["[Comms Deck status for this message]"]
        lines += accessLines(includeLegacySubagents: false)
        lines += RepositoryContext.statusLines(repositories, showFolders: policy.allowsAnyTool, nextChange: nextVersionChange)
        lines += taskBoardLines()
        if policy.isEnabled(.subagents) {
            let kinds = subagentKinds.map { "\(Seats.descriptor(for: $0).displayName) (`\($0)`)" }
            lines.append("Available orbital kinds: \(kinds.isEmpty ? "none" : kinds.joined(separator: ", ")).")
        } else {
            lines.append("Orbitals: OFF (the owner can switch Sub-agents on in Accounts)")
        }
        let suborbitals = tree.reduce(0) { $0 + $1.children.count }
        lines.append("Crew (\(counter.treeTurnsUsed) of \(budget.treeTurnLimit) crew turns used; orbitals \(tree.count) of \(budget.maxOrbitals); suborbitals \(suborbitals) of \(budget.maxSuborbitalsTotal), at most \(budget.maxSuborbitalsPerOrbital) per orbital):")
        lines += Self.crewLines(tree, now: now)
        lines.append("Turns per orbital: \(budget.orbitalTurnsDefault) by default, up to \(budget.orbitalTurnsMax). Turns per suborbital: \(budget.suborbitalTurnsDefault) by default, up to \(budget.suborbitalTurnsMax).")
        for result in results where result.kind == .interim {
            lines.append("Interim: \(result.path) started suborbitals and will report when they finish.")
        }
        return lines.joined(separator: "\n")
    }

    /// What the new pilot inherits on its first turn.
    public static func handoverSection(
        event: PilotEvent, tree: [OrbitNode], addendum: String? = nil
    ) -> String {
        let time = Date(timeIntervalSince1970: event.time).formatted(date: .abbreviated, time: .standard)
        var lines: [String] = []
        if let old = event.from {
            let name = Seats.descriptor(for: old).displayName
            lines.append("[Handover] You are now the pilot. You took over from \(name) at \(time). The owner chose this.")
        } else {
            lines.append("[Handover] You were chosen as pilot at \(time).")
        }
        lines.append("You have adopted every running orbital listed in the status block. Each one keeps its conversation, so give it follow-ups by name. Results already waiting are included below. The earlier notes are the conversation between the owner and the pilot so far.")
        lines.append("Adopted crew:")
        lines += crewLines(tree, now: Date().timeIntervalSince1970, handover: true)
        if let addendum, !addendum.isEmpty {
            lines.append(addendum)
        }
        lines.append("Tell the owner in one line that you have taken over, then carry on with what was in progress.")
        return lines.joined(separator: "\n")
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
        switch request.role {
        case .orbital(let pilotSeat, let canLaunch, let kinds, let limit):
            return briefing.orbitalPrompt(task: request.task, pilotSeat: pilotSeat, path: request.name,
                                          turnsLeft: request.turnsLeft, turnLimit: request.turnLimit,
                                          canLaunch: canLaunch && !kinds.isEmpty && limit > 0)
        case .suborbital(let orbitalPath, let orbitalKind):
            return briefing.suborbitalPrompt(task: request.task, orbital: orbitalPath, orbitalKind: orbitalKind,
                                             path: request.name, turnsLeft: request.turnsLeft,
                                             turnLimit: request.turnLimit)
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
            let turns = budget.suborbitalTurnsDefault
            lines.append("- You can start up to \(budget.maxSuborbitalsPerOrbital) suborbitals, background agents that do parts of your task: `[[subagent: \(kind) as Lint turns \(turns)]]` with the task under it, `[[subagent: Lint]]`, `[[close: Lint]]`. Suborbitals cannot start their own. If you start any, the answer from this turn is held as interim. You will be woken with their results in a later task, which uses one of your turns. Your answer then goes to the pilot. Keep a turn for that.")
            lines.append("- Available suborbital kinds: \(kinds.joined(separator: ", ")). Each gets \(turns) turns by default, up to \(budget.suborbitalTurnsMax). The crew can have up to \(budget.maxSuborbitalsTotal) open suborbitals and use \(budget.treeTurnLimit) turns in total.")
        }
        lines.append("- You cannot message other agents. `[[to: …]]` is ignored.")
        return lines.joined(separator: "\n")
    }

    /// The task and current pilot for an orbital turn.
    public func orbitalPrompt(
        task: String, pilotSeat: String, path: String, turnsLeft: Int, turnLimit: Int, canLaunch: Bool
    ) -> String {
        let pilot = Seats.descriptor(for: pilotSeat).displayName
        var briefing = self
        if !canLaunch { briefing.policy.set(AgentCapability.subagents, to: false) }
        let header = "[Comms Deck orbital task] Pilot: \(pilot). You: \(path), \(turnsLeft) of \(turnLimit) turns left."
        return ([header] + briefing.accessLines(includeLegacySubagents: false) + taskBoardLines() + ["", task]).joined(separator: "\n")
    }

    /// The standing rules for a suborbital.
    public func suborbitalRules(orbital: String, orbitalKind: String) -> String {
        let kind = Seats.descriptor(for: orbitalKind).displayName
        return subagentRules(callerName: "orbital \(orbital) (\(kind)), part of the pilot's crew")
    }

    /// The task and parent for a suborbital turn.
    public func suborbitalPrompt(
        task: String, orbital: String, orbitalKind: String, path: String, turnsLeft: Int, turnLimit: Int
    ) -> String {
        let kind = Seats.descriptor(for: orbitalKind).displayName
        var briefing = self
        briefing.policy.set(AgentCapability.subagents, to: false)
        let header = "[Comms Deck suborbital task] Orbital: \(orbital) (\(kind)). You: \(path), \(turnsLeft) of \(turnLimit) turns left."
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
        line += ", \(agent.turnsLeft) of \(agent.turnLimit) turns left."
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

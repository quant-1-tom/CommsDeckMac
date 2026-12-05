import CommsDeckCore
import Foundation

private let briefingBudget = OrbitBudget(maxOrbitals: 7, maxSuborbitalsPerOrbital: 2, maxSuborbitalsTotal: 8)

private func crewBriefing(seat: String = "codex", subagents: Bool = true) -> AgentBriefing {
    var policy = AgentToolPolicy.allOff
    policy.set(AgentCapability.subagents, to: subagents)
    return AgentBriefing(seat: seat, otherAgents: [], policy: policy, workspacePath: "/work")
}

private func briefingTree() throws -> [OrbitNode] {
    let audit = try JSONDecoder().decode(Subagent.self, from: Data("""
        {"id":"a","parent":"pilot","target":"codex","name":"Audit","status":"working","turnLimit":8,
         "turnsUsed":6,"replyTo":"owner","hops":0,"created":10,"started":20,"currentTask":"Review the store"}
        """.utf8))
    let lint = try JSONDecoder().decode(Subagent.self, from: Data("""
        {"id":"l","parent":"sub:a","target":"grok","name":"Lint","path":"Audit/Lint","level":2,"status":"idle",
         "turnLimit":3,"turnsUsed":2,"replyTo":"owner","hops":0,"created":11,"lastResultPreview":"No issues"}
        """.utf8))
    let docs = try JSONDecoder().decode(Subagent.self, from: Data("""
        {"id":"d","parent":"pilot","target":"claude","name":"Docs","status":"idle","turnLimit":4,
         "turnsUsed":1,"replyTo":"owner","hops":0,"created":12}
        """.utf8))
    return [OrbitNode(agent: audit, children: [OrbitNode(agent: lint, children: [])]),
            OrbitNode(agent: docs, children: [])]
}

private func briefingEvent(from: String?) throws -> PilotEvent {
    let source = from.map { "\"\($0)\"" } ?? "null"
    return try JSONDecoder().decode(PilotEvent.self, from: Data("""
        {"kind":"\(from == nil ? "chosen" : "swapped")","from":\(source),"to":"codex","epoch":2,
         "time":200,"reason":"owner","adoptedOrbitals":2,"adoptedSuborbitals":1}
        """.utf8))
}

private func briefingNote(
    _ id: String, from: String, to: String, via: String? = Seats.pilot, isPrivate: Bool = false
) -> Note {
    Note(id: id, from: from, to: to, via: via, time: "2026-12-04 01:00:00",
         machine: "Mac", quiet: false, isPrivate: isPrivate, text: "Note \(id)")
}

let briefingChecks: [Check] = [
    Check(name: "briefing: every pilot launch carries the owner's delegation request") {
        let eligible = Seats.pilotSeats(among: Seats.agents)
        try expectEqual(Set(eligible), ["claude", "codex", "grok"], "each pilot kind is covered")
        let workspace = URL(fileURLWithPath: "/work")
        for seat in eligible {
            let briefing = crewBriefing(seat: seat)
            let rules = briefing.pilotRules()
            let prompt = briefing.pilotTurnPrompt(notes: [], earlier: [], results: [], tree: [],
                                                  budget: briefingBudget, handover: nil)
            try expect(rules.contains("standing authorization and explicitly asks you to delegate"),
                       "owner authorizes delegation")
            try expect(rules.contains("more than a couple of seconds") &&
                       rules.contains("Answer quick, single-step conversation directly"),
                       "pilot delegates longer work")
            try expect(rules.contains("end the turn promptly so you can receive new owner notes and orbital reports"),
                       "pilot yields after dispatch")
            try expect(rules.contains("If delegation is unavailable, state the blocker and keep the work pending"),
                       "unavailable work stays pending")
            try expect(prompt.contains("Comms Deck repeats the owner's standing delegation instruction"),
                       "pilot receives the request each turn")

            if seat == "claude" {
                let args = ClaudeCLI.replyArguments(rules: rules, policy: briefing.policy)
                try expectEqual(Array(args.suffix(2)), ["--append-system-prompt", rules], "Claude launch")
            } else if seat == "codex" {
                let args = CodexTurnRequest(prompt: prompt, rules: rules, threadID: nil,
                                            workspace: workspace, policy: briefing.policy).cliArguments()
                try expect(args.contains { $0.hasPrefix("developer_instructions=") &&
                    $0.contains("standing authorization and explicitly asks you to delegate") },
                           "Codex launch passes the briefing")
                try expect(args.contains("features.multi_agent=false"), "native delegation remains disabled")
                try expectEqual(args.last, prompt, "Codex launch passes the turn prompt")
            } else {
                let args = GrokTurnRequest(prompt: prompt, rules: rules, sessionID: "pilot",
                                           isNewSession: true, workspace: workspace, policy: briefing.policy).cliArguments()
                try expectEqual(args.firstIndex(of: "--rules").map { args[$0 + 1] }, rules, "Grok launch")
                try expectEqual(args[1], prompt, "Grok launch passes the turn prompt")
            }
        }
        let off = crewBriefing(subagents: false).pilotStatusBlock(tree: [], budget: briefingBudget)
        try expect(!off.contains("standing delegation instruction"), "no per-turn request with Sub-agents off")
    },

    Check(name: "briefing: Tasks board is concise and prioritizes open tasks") {
        var briefing = crewBriefing()
        let longTitle = String(repeating: "a", count: 160)
        briefing.tasks = (1...12).map { index in
            CommsTask(id: "done-\(index)", title: "Archived \(index)", detail: "", holder: "",
                      status: .done, updated: "")
        }
        briefing.tasks.append(CommsTask(id: "open", title: "Active\n\(longTitle)", detail: "",
                                        holder: "", status: .doing, updated: ""))
        let prompt = briefing.orbitalPrompt(task: "Review", pilotSeat: "codex", path: "Audit",
                                            canLaunch: false)
        try expect(prompt.contains("Doing · \"Active " + String(repeating: "a", count: 113) + "…\""),
                   "long multiline titles stay on one bounded line")
        try expect(prompt.contains("1 more on the board.") && !prompt.contains("Archived 12"),
                   "open work is shown before completed tasks")
        try expect(!prompt.contains("Held by"), "missing holders are omitted")
        briefing.tasks = []
        try expect(briefing.statusBlock().contains("Current Tasks board (read-only): empty."), "empty snapshot")
    },

    Check(name: "briefing: pilot status shows the nested crew and open limits") {
        let tree = try briefingTree()
        let status = crewBriefing(subagents: false).pilotStatusBlock(
            tree: tree, budget: briefingBudget, now: 200)
        try expect(status.contains("Orbitals: OFF (the owner can switch Sub-agents on in Accounts)"), "switch off")
        try expect(status.contains("orbitals 2 of 7; suborbitals 1 of 8, at most 2 per orbital"), "custom open limits")
        try expect(status.contains("- Audit (Codex), working 3m on: \"Review the store\"."), "orbital status")
        try expect(status.contains("\n  - Lint (Grok), idle. Last result: \"No issues\""), "indented child and result")
        try expect(!status.contains("turns left") && !status.contains("crew turns used"), "no turn-budget status")
    },

    Check(name: "briefing: handover lists every adopted node and the former pilot's addendum") {
        let chosen = try briefingEvent(from: nil)
        let swapped = try briefingEvent(from: "claude")
        let tree = try briefingTree()
        let addendum = "Claude's last answer, posted after the swap: The review is underway."
        let handover = AgentBriefing.handoverSection(event: swapped, tree: tree, addendum: addendum)
        try expect(handover.contains("You took over from Claude at"), "former pilot")
        try expect(handover.contains("- Audit (Codex)") && handover.contains("\n  - Audit/Lint (Grok)")
                   && handover.contains("- Docs (Claude)"), "every adopted node")
        try expect(handover.contains(addendum), "last answer")
        try expect(AgentBriefing.handoverSection(event: chosen, tree: tree)
            .hasPrefix("[Handover] You were chosen as pilot at "), "initial choice")
    },

    Check(name: "briefing: only permitted orbitals get suborbital command examples") {
        let briefing = crewBriefing()
        let allowed = briefing.orbitalRules(canLaunch: true, kinds: ["grok"], budget: briefingBudget)
        try expect(allowed.contains("[[subagent: grok as Lint]]"), "start command")
        try expect(allowed.contains("up to 2 suborbitals") && allowed.contains("up to 8 open suborbitals"), "custom caps")
        try expect(allowed.contains("own lines at the end of the FINAL message of the turn"), "tag placement")
        try expect(allowed.contains("task under each start or follow-up tag") && allowed.contains("Never put a tag in text before a tool call"), "tag placement detail")
        let blocked = briefing.orbitalRules(canLaunch: false, kinds: ["grok"], budget: briefingBudget)
        try expect(!blocked.contains("[[subagent:") && !blocked.contains("[[close:"), "role cannot launch")
        try expect(!blocked.contains("FINAL message of the turn"), "no tag placement without launch")
        let off = crewBriefing(subagents: false).orbitalRules(canLaunch: true, kinds: ["grok"], budget: briefingBudget)
        try expect(!off.contains("[[subagent:"), "policy cannot launch")
        try expect(!off.contains("FINAL message of the turn"), "no tag placement when subagents off")
        let suborbital = briefing.suborbitalRules(orbital: "Audit", orbitalKind: "codex")
        try expect(suborbital.contains("orbital Audit (Codex), part of the pilot's crew"), "parent is named")
        try expect(suborbital.contains("You cannot message other agents or start sub-agents"), "depth is limited")
        let prompt = briefing.orbitalPrompt(task: "Review", pilotSeat: "claude", path: "Audit",
                                            canLaunch: true)
        try expect(prompt.hasPrefix("[Comms Deck orbital task] Pilot: Claude. You: Audit."), "task header")
        try expect(!prompt.contains("Your open sub-agents") && prompt.hasSuffix("Review"), "task has no legacy section")
    },

    Check(name: "briefing: the app supplies the step-note time and task ID") {
        var policy = AgentToolPolicy.allOff
        policy.set(AgentCapability.editFiles, to: true)
        var briefing = crewBriefing()
        briefing.policy = policy
        briefing.tasks = [CommsTask(id: "build-check", title: "Verify build", detail: "",
                                    holder: "claude", status: .doing, updated: "")]
        let request = SubagentTurnRequest(
            role: .suborbital(orbitalPath: "Audit", orbitalKind: "claude"), name: "Audit/Lint",
            task: "Check the build.\nTask ID: build-check", policy: policy,
            workspace: URL(fileURLWithPath: "/work"), sessionID: nil)
        let prompt = briefing.subagentPrompt(for: request)
        try expect(prompt.contains("Board task ID: build-check. The app records this task ID"),
                   "the app records the task ID with the result")
        try expect(!prompt.contains("Use [task:") && !prompt.contains("after the timestamp"),
                   "step notes need no [task: …] prefix")
        try expect(prompt.contains("the app records the time and the board task"), "the app supplies the time")
        try expect(!prompt.contains("ISO 8601 timestamp"), "no per-step date command")
        let rules = briefing.orbitalRules(canLaunch: false, kinds: [], budget: briefingBudget)
        try expect(rules.contains("the app records the time and the board task for each step, so plain lines are enough"),
                   "the step log asks for plain lines")
        try expect(rules.contains("older notes with a `[ISO-8601]` or `[task: …]` prefix still read fine"),
                   "older notes keep their metadata")
    },

    Check(name: "briefing: pilot history follows the role across seats") {
        let request = briefingNote("1", from: Seats.owner, to: Seats.pilot)
        let claude = briefingNote("2", from: "claude", to: Seats.owner)
        let legacy = briefingNote("3", from: "claude", to: Seats.owner, via: nil)
        let privateNote = briefingNote("4", from: Seats.owner, to: Seats.pilot, isPrivate: true)
        let codex = briefingNote("5", from: "codex", to: Seats.owner)
        let timeline = [request, claude, legacy, privateNote, codex]
        try expectEqual(AgentBriefing.pilotHistory(timeline), [request, claude, codex], "pilot notes only")
        try expectEqual(AgentBriefing.pilotHistory(timeline, excluding: [codex.id], limit: 1), [claude], "exclusions and limit")
    },
]

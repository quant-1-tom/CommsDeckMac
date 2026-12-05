import CommsDeckCore
import Foundation

private let briefingBudget = OrbitBudget(maxOrbitals: 7, maxSuborbitalsPerOrbital: 2, maxSuborbitalsTotal: 8)

private func crewBriefing(subagents: Bool = true) -> AgentBriefing {
    var policy = AgentToolPolicy.allOff
    policy.set(AgentCapability.subagents, to: subagents)
    return AgentBriefing(seat: "codex", otherAgents: [], policy: policy, workspacePath: "/work")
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
    Check(name: "briefing: pilot delegates tool use and multi-step work") {
        let rules = crewBriefing().pilotRules()
        try expect(rules.contains("Always delegate any task that requires a tool, writing or editing code, running a program, or more than one step"),
                   "even single-step tool work is delegated")
        try expect(rules.contains("Answer simple, single-step conversation directly"), "the pilot stays available for conversation")
        try expect(rules.contains("then end the turn so you remain available"), "the pilot yields after dispatch")
        try expect(rules.contains("If delegation is unavailable, state the blocker and keep the work pending"),
                   "unavailable orbitals leave work pending")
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

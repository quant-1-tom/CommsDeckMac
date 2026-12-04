//
//  SubagentChecks.swift
//  CommsDeckSelfTest
//
//  Sub-agents that work in the background and stay open: reading the tags (only at the
//  start of a line, never in code), names, turn budgets, the open limit, the switches,
//  closing, results waking the creator, the briefing, and a whole Claude round trip
//  against a fake CLI.
//

import CommsDeckCore
import Foundation

private func subagentTempRoot() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-subagent-\(UUID().uuidString)", isDirectory: true)
}

/// Answers every task at once, and remembers what it was given.
private final class FakeExecutor: SubagentExecutor, @unchecked Sendable {
    let seatID: String
    private let lock = NSLock()
    private(set) var calls: [(task: String, caller: String, policy: AgentToolPolicy, workspace: URL, sessionID: String?)] = []
    var fails = false
    /// Runs during a turn, to act while the sub-agent is working.
    var during: (() -> Void)?

    init(seat: String) { self.seatID = seat }

    func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL,
                         sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure> {
        lock.lock(); calls.append((task, caller, policy, workspace, sessionID)); let count = calls.count; lock.unlock()
        during?()
        return fails ? .failure(SubagentFailure("broke")) : .success(SubagentTurnOutput(text: "\(seatID) did: \(task)", sessionID: "session-\(count)"))
    }
}

/// A hub that runs work immediately, with Sub-agents on for the given seats.
private func makeHub(root: URL, on seats: [String]) throws -> SubagentHub {
    var on = AgentToolPolicy.allOff
    on.set(AgentCapability.subagents, to: true)
    for seat in seats { try AgentToolStore(root: root).save(on, seat: seat) }
    return SubagentHub(root: root, schedule: { $0() })
}

/// Takes the next batch of Claude's results and marks it answered.
private func takeAll(_ hub: SubagentHub, answering recipient: String? = nil) -> [SubagentResult] {
    let batch = hub.batch(for: "claude", answering: recipient)
    hub.acknowledge(batch)
    return batch.results
}

private var subagentsOn: AgentToolPolicy {
    var on = AgentToolPolicy.allOff
    on.set(AgentCapability.subagents, to: true)
    return on
}

let subagentChecks: [Check] = [

    Check(name: "sub-agents: tags are read only at the start of a line and outside code, with names and budgets") {
        let text = """
        Starting two. A tag in a sentence like [[subagent: codex]] is not run.
        ```
        [[subagent: grok]]
        not this one either
        ```
        [[subagent: Codex as Audit turns 8]]
        Review the diff.
        [[to: grok]]
        FYI the build is green.
        [[subagent: Audit turns 12]]
        [[subagent: Scout]]
        Look again.
        [[close: Old]]
        [[subagent: codex as]]
        """
        let extracted = Subagents.extract(from: text)
        try expectEqual(extracted.commands, [
            .start(target: "codex", name: "Audit", turns: 8, task: "Review the diff."),
            .message(name: "Audit", turns: 12, task: nil),
            .message(name: "Scout", turns: nil, task: "Look again."),
            .close(name: "Old"),
        ], "four commands, in order")
        try expectEqual(extracted.problems.count, 1, "the broken tag is reported")
        try expect(extracted.text.contains("A tag in a sentence like [[subagent: codex]] is not run."), "the sentence is kept")
        try expect(extracted.text.contains("[[subagent: grok]]\nnot this one either"), "the code block is kept")
        try expect(extracted.text.contains("[[to: grok]]\nFYI the build is green."), "the note to Grok is kept")
        try expectEqual(Subagents.extract(from: "[[subagent: codex]]\n  ").commands, [], "a start needs a task")
    },

    Check(name: "notes to agents: a tag counts only at the start of a line and outside code") {
        let plan = AgentNotes.plan(
            text: "Tell them with [[to: codex]] inline.\n```\n[[to: grok]]\ncode\n```\n[[to: codex]]\nReal note.",
            sender: "claude", replyTarget: "owner", incomingHops: 0
        )
        try expectEqual(plan.notes.map(\.recipient), ["codex"], "only the line-start tag")
        try expectEqual(plan.notes.first?.text, "Real note.", "with its body")
        try expect(plan.reply.contains("[[to: codex]] inline") && plan.reply.contains("[[to: grok]]\ncode"), "the others stay in the reply")
    },

    Check(name: "sub-agents: names are one word, unique, and never a seat id") {
        try expect(Subagents.isValidName("Audit") && Subagents.isValidName("Scout2"), "plain words")
        try expect(!Subagents.isValidName("two words") && !Subagents.isValidName("2fast") && !Subagents.isValidName("a-b"), "not words")
        try expect(!Subagents.isValidName("codex") && !Subagents.isValidName("Owner"), "not seat ids")
        try expect(!Subagents.isValidName(String(repeating: "a", count: 21)), "not too long")
    },

    Check(name: "sub-agents: a sub-agent gets only the tools both have, never memory or sub-agents") {
        var caller = AgentToolPolicy.allOff
        caller.set(.administrator, to: true)
        caller.set(.web, to: true)
        caller.set(.memory, to: true)
        caller.set(AgentCapability.subagents, to: true)
        var target = AgentToolPolicy.allOff
        target.set(.web, to: true)
        target.set(.memory, to: true)
        target.set(AgentCapability.subagents, to: true)
        let both = Subagents.policy(caller: caller, target: target)
        try expect(both.isEnabled(.useWeb), "web, which both have")
        try expect(!both.isEnabled(.readFiles) && !both.grantsShell, "no files or shell: the target has them off")
        try expect(!both.isEnabled(.remember) && !both.isEnabled(.subagents), "never memory or sub-agents")
        target.set(.administrator, to: true)
        try expect(Subagents.policy(caller: caller, target: target).isOn(.administrator), "files when both have them")
    },

    Check(name: "sub-agents: a sub-agent runs in its own folder, keeps its conversation, and its result waits for its creator") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex"])
        let codex = FakeExecutor(seat: "codex")
        hub.register(codex)

        let first = hub.handle(reply: "On it.\n[[subagent: codex as Audit turns 3]]\nReview.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expectEqual(first.text, "On it.", "the reply without the tag")
        try expectEqual(first.notices, [], "no problems")
        try expect(hub.store.hasResults(for: "claude"), "a result is waiting, which wakes Claude")
        let results = takeAll(hub)
        try expectEqual(results.map(\.name), ["Audit"], "Audit's result")
        try expectEqual(results.first?.result, "codex did: Review.", "its answer")
        try expectEqual(results.first?.turnsLeft, 2, "2 of 3 turns left")
        try expectEqual(results.first?.replyTo, "owner", "for the owner")
        try expect(!hub.store.hasResults(for: "claude"), "taken once")
        try expect(codex.calls[0].workspace.path.hasSuffix("agents/subagent-runs/\(hub.store.open(parent: "claude")[0].id)"), "its own folder")
        try expectEqual(codex.calls[0].sessionID, nil, "a new conversation")

        _ = hub.handle(reply: "[[subagent: audit]]\nAnd again.", caller: "claude", callerPolicy: subagentsOn, replyTo: "grok")
        try expectEqual(codex.calls[1].sessionID, "session-1", "the follow-up continues its conversation (names ignore case)")
        try expectEqual(takeAll(hub).first?.replyTo, "grok", "for whoever asked this time")
        let agent = try expectNotNilSub(hub.store.find(parent: "claude", name: "Audit"), "still open")
        try expectEqual(agent.status, .idle, "idle between tasks")
        try expectEqual(hub.store.transcript(id: agent.id).map(\.task), ["Review.", "And again."], "both tasks in its transcript")
    },

    Check(name: "sub-agents: turn budgets are kept, and the creator can change them") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex"])
        hub.register(FakeExecutor(seat: "codex"))
        _ = hub.handle(reply: "[[subagent: codex as Solo turns 1]]\nOne.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        let refused = hub.handle(reply: "[[subagent: Solo]]\nTwo.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expect(refused.notices.first?.contains("used all 1 turns") == true, "out of turns")
        _ = hub.handle(reply: "[[subagent: Solo turns 3]]\nTwo.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        let solo = try expectNotNilSub(hub.store.find(parent: "claude", name: "Solo"), "open")
        try expectEqual(solo.turnsUsed, 2, "the raised budget let it run")
        try expectEqual(solo.turnLimit, 3, "3 turns now")
        _ = hub.handle(reply: "[[subagent: Solo turns 99]]", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expectEqual(hub.store.find(parent: "claude", name: "Solo")?.turnLimit, Subagents.maxTurns, "capped at the most")
        _ = hub.handle(reply: "[[subagent: Solo turns 1]]", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expectEqual(hub.store.find(parent: "claude", name: "Solo")?.turnLimit, 2, "never below what it has used")
        _ = hub.handle(reply: "[[subagent: codex as Fresh]]\nGo.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expectEqual(hub.store.find(parent: "claude", name: "Fresh")?.turnLimit, Subagents.defaultTurns, "the default")
    },

    Check(name: "sub-agents: names must be unique and valid, a missing name is made up, and at most five are open") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex"])
        hub.register(FakeExecutor(seat: "codex"))
        _ = hub.handle(reply: "[[subagent: codex as Audit]]\nA.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        let twice = hub.handle(reply: "[[subagent: codex as audit]]\nB.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expect(twice.notices.first?.contains("already have a sub-agent called audit") == true, "duplicate refused")
        let bad = hub.handle(reply: "[[subagent: codex as grok]]\nB.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expect(bad.notices.first?.contains("not a one-word name") == true, "a seat id is not a name")
        _ = hub.handle(reply: "[[subagent: codex]]\nreview the parser\n[[subagent: codex]]\nreview the parser too", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expectEqual(hub.store.open(parent: "claude").map(\.name), ["Audit", "Review", "Review2"], "names made from the task, kept unique")
        _ = hub.handle(reply: "[[subagent: codex as Four]]\nx\n[[subagent: codex as Five]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        let full = hub.handle(reply: "[[subagent: codex as Six]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expect(full.notices.first?.contains("\(Subagents.maxOpen) sub-agents are already open") == true, "five at most")
        try expectEqual(hub.store.open(parent: "codex").count, 0, "another agent's count is separate")
    },

    Check(name: "sub-agents: switches are checked on both sides before every turn") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude"])
        let codex = FakeExecutor(seat: "codex")
        hub.register(codex)
        let off = hub.handle(reply: "Hi\n[[subagent: codex as Audit]]\nx", caller: "grok", callerPolicy: .allOff, replyTo: "owner")
        try expectEqual(off.text, "Hi", "the tag is removed")
        try expect(off.notices.first?.contains("Sub-agents are off for Grok") == true, "and the caller is told")
        _ = hub.handle(reply: "[[subagent: codex as Audit]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expectEqual(codex.calls.count, 0, "Codex has the switch off, so it never ran")
        let result = takeAll(hub).first
        try expect(result?.succeeded == false && result?.result.contains("Codex has the Sub-agents switch off") == true, "Claude hears why")
        try expectEqual(hub.store.find(parent: "claude", name: "Audit")?.status, .failed, "shown as failed")
    },

    Check(name: "sub-agents: closing removes everything, and a result that arrives after closing is dropped") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex"])
        let codex = FakeExecutor(seat: "codex")
        hub.register(codex)
        _ = hub.handle(reply: "[[subagent: codex as Audit]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        let audit = try expectNotNilSub(hub.store.find(parent: "claude", name: "Audit"), "open")
        try expect(FileManager.default.fileExists(atPath: hub.store.workFolder(id: audit.id).path), "its folder exists")
        _ = hub.handle(reply: "[[close: Audit]]", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expect(hub.store.find(parent: "claude", name: "Audit") == nil, "closed")
        try expect(!hub.store.hasResults(for: "claude"), "its waiting result is gone")
        try expect(!FileManager.default.fileExists(atPath: hub.store.workFolder(id: audit.id).path), "its folder is gone")
        try expectEqual(hub.store.transcript(id: audit.id), [], "its transcript is gone")

        // The owner closes it while it works: the result must not bring it back.
        _ = hub.handle(reply: "[[subagent: codex as Late]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        _ = takeAll(hub)
        codex.during = {
            if let late = hub.store.find(parent: "claude", name: "Late") { hub.close(id: late.id) }
        }
        _ = hub.handle(reply: "[[subagent: Late]]\nmore", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expect(hub.store.find(parent: "claude", name: "Late") == nil, "still closed")
        try expect(!hub.store.hasResults(for: "claude"), "the late result was dropped")

        let missing = hub.handle(reply: "[[close: Nobody]]", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expect(missing.notices.first?.contains("no open sub-agent called Nobody") == true, "an unknown name is reported")
    },

    Check(name: "sub-agents: the briefing lists open sub-agents with turns left, and results name who they are for") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex"])
        hub.register(FakeExecutor(seat: "codex"))
        _ = hub.handle(reply: "[[subagent: codex as Audit turns 4]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        var briefing = AgentBriefing(seat: "claude", otherAgents: [], policy: subagentsOn, workspacePath: "/w")
        briefing.subagents = hub.store.open(parent: "claude")
        let status = briefing.statusBlock()
        try expect(status.contains("- Audit (Codex): idle, 3 of 4 turns left"), "turns left per sub-agent")
        try expect(status.contains("[[subagent: codex as Audit turns 8]]") && status.contains("[[close: Audit]]"), "how to use them")
        try expect(status.contains("Delegate by default"), "agents are told to hand real work to sub-agents")
        try expect(status.contains("another Claude like you (`claude`)") && status.contains("Codex (`codex`)") && status.contains("Grok (`grok`)"), "every kind, its own included")
        let grokStatus = AgentBriefing(seat: "grok", otherAgents: [], policy: subagentsOn, workspacePath: "/w").statusBlock()
        try expect(grokStatus.contains("another Grok like you (`grok`)") && grokStatus.contains("Claude (`claude`)"), "named for each agent")
        let without = AgentBriefing(seat: "claude", otherAgents: [], policy: .allOff, workspacePath: "/w").statusBlock()
        try expect(!without.contains("[[subagent:"), "nothing about it when off")

        let prompt = briefing.turnPrompt(notes: [], results: takeAll(hub))
        try expect(prompt.contains("A sub-agent has finished:"), "results section")
        try expect(prompt.contains("--- Audit (Codex), 3 of 4 turns left. Working for You. ---"), "name, turns, and who it is for")
        try expect(!prompt.contains("New note for you"), "no empty notes section")

        let rules = AgentBriefing(seat: "codex", otherAgents: [], policy: .allOff, workspacePath: "/w").subagentRules(caller: "claude")
        try expect(rules.contains("sub-agent for Claude") && rules.contains("follow-up tasks"), "a sub-agent knows its role")
        try expect(rules.contains("Only your final message reaches Claude"), "and that only its last message is delivered")
    },

    Check(name: "sub-agents: results go only to whoever asked for them, with that note's hop count") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex"])
        hub.register(FakeExecutor(seat: "codex"))
        _ = hub.handle(reply: "[[subagent: codex as Owners]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        _ = hub.handle(reply: "[[subagent: codex as Groks]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "grok", hops: 2)

        let mailbox = Mailbox(root: root)
        _ = try mailbox.send(from: "grok", to: "claude", text: "Anything?")
        let notes = try mailbox.take(for: "claude", where: { _ in true })
        let fromGrok = try expectNotNilSub(SubagentHub.turn(notes: notes, seat: "claude", hub: hub), "a turn for Grok's note")
        try expectEqual(fromGrok.target, "grok", "answering Grok")
        try expectEqual(fromGrok.results.map(\.name), ["Groks"], "only Grok's result joins it")
        try expect(fromGrok.hops >= 2, "with the hop count of Grok's original note")
        hub.acknowledge(fromGrok.batch)

        let alone = try expectNotNilSub(SubagentHub.turn(notes: [], seat: "claude", hub: hub), "the owner's result still waits")
        try expectEqual(alone.target, "owner", "answered to the owner, in its own turn")
        try expectEqual(alone.results.map(\.name), ["Owners"], "the owner's result")
        try expectEqual(alone.hops, 0, "the owner's hop count")
    },

    Check(name: "sub-agents: a result stays until the reply is posted, and is dropped after repeated failures") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex"])
        hub.register(FakeExecutor(seat: "codex"))
        _ = hub.handle(reply: "[[subagent: codex as Audit]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        for attempt in 1..<SubagentStore.maxAttempts {
            let turn = try expectNotNilSub(SubagentHub.turn(notes: [], seat: "claude", hub: hub), "a turn")
            let notice = SubagentHub.failureNotice(agentName: "Claude", message: "broke", notes: [], turn: turn, hub: hub)
            try expectEqual(notice, nil, "nothing to say yet (attempt \(attempt))")
            try expect(hub.store.hasResults(for: "claude"), "the result survives a failed turn")
        }
        let last = try expectNotNilSub(SubagentHub.turn(notes: [], seat: "claude", hub: hub), "a last turn")
        let notice = SubagentHub.failureNotice(agentName: "Claude", message: "broke", notes: [], turn: last, hub: hub)
        try expect(notice?.contains("(Audit) were dropped") == true, "the owner is told it was lost")
        try expect(!hub.store.hasResults(for: "claude"), "and it is gone, so it cannot loop")
    },

    Check(name: "sub-agents: a task closed or replaced before it runs never runs, and records nothing") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var on = AgentToolPolicy.allOff
        on.set(AgentCapability.subagents, to: true)
        for seat in ["claude", "codex"] { try AgentToolStore(root: root).save(on, seat: seat) }
        var queued: [() -> Void] = []
        let hub = SubagentHub(root: root, schedule: { queued.append($0) })
        let codex = FakeExecutor(seat: "codex")
        hub.register(codex)

        _ = hub.handle(reply: "[[subagent: codex as Audit]]\nold", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        let old = try expectNotNilSub(hub.store.find(parent: "claude", name: "Audit"), "accepted")
        try expectEqual(old.status, .working, "working as soon as it is accepted")
        try expectEqual(old.started, old.created, "the first task starts when the sub-agent is created")
        hub.close(id: old.id)
        _ = hub.handle(reply: "[[subagent: codex as Audit]]\nnew", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        for work in queued { work() }
        try expectEqual(codex.calls.map(\.task), ["new"], "only the new Audit ran")
        let results = takeAll(hub)
        try expectEqual(results.map(\.task), ["new"], "only its result was recorded")
        let finished = try expectNotNilSub(hub.store.find(parent: "claude", name: "Audit"), "the new Audit")
        try expectEqual(finished.status, .idle, "and the new one is idle")
        try expectEqual(finished.started, nil, "finishing clears the start time")

        _ = hub.handle(reply: "[[subagent: Audit]]\nagain", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        let followUp = try expectNotNilSub(hub.store.get(id: finished.id), "the follow-up was accepted")
        try expect(followUp.started.map { $0 >= followUp.created } == true, "the follow-up has a fresh start time")

        var legacy = followUp
        legacy.started = nil
        let decoded = try JSONDecoder().decode(Subagent.self, from: JSONEncoder().encode(legacy))
        try expectEqual(decoded, legacy, "a working record without a start time still decodes")
    },

    Check(name: "sub-agents: Claude starts one and replies at once; the result wakes it, and it answers the owner") {
        let root = subagentTempRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("claude")
        let session = "33333333-3333-3333-3333-333333333333"
        let script = """
        #!/bin/sh
        dir=$(dirname "$0")
        input=$(cat)
        { printf 'CALL\\n'; for arg in "$@"; do printf '%s\\n' "$arg"; done; printf 'PROMPT\\n%s\\nEND\\n' "$input"; } >> "$dir/calls.log"
        case "$input" in
          *"[Comms Deck sub-agent task]"*) answer="SUB_RESULT 42" ;;
          *"A sub-agent has finished"*) answer="FINAL_REPLY" ;;
          *) answer="Started a counter.\\n[[subagent: claude as Counter turns 2]]\\nCount the files." ;;
        esac
        printf '{"type":"result","subtype":"success","is_error":false,"result":"%s","session_id":"\(session)"}\\n' "$answer"
        """
        try expect(FileManager.default.createFile(
            atPath: executable.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]
        ), "create the fake Claude Code executable")

        let mailbox = Mailbox(root: root)
        let hub = try makeHub(root: root, on: ["claude"])
        let dispatcher = ClaudeDispatcher(
            mailbox: mailbox,
            cli: ClaudeCLI(home: root.appendingPathComponent("config/claude"), executableURL: executable)
        )
        hub.register(dispatcher)
        dispatcher.subagentHub = hub

        try expectEqual(hub.registeredSeats, ["claude"], "only seats with executors are registered")
        let preview = dispatcher.currentBriefing()
        try expect(preview.contains("another Claude like you"), "the briefing names the registered kind")
        try expect(!preview.contains("Codex (`codex`)") && !preview.contains("Grok (`grok`)"),
                   "the briefing skips unregistered kinds")

        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "How many files?")
        try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "first reply")
        try expectEqual(mailbox.timeline().last?.text, "Started a counter.", "posted at once, without the tag")
        try expect(dispatcher.hasWork(), "the sub-agent's result wakes Claude")
        try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "second reply")
        try expectEqual(mailbox.timeline().last?.text, "FINAL_REPLY", "the answer after the result, to the owner")
        try expect(!dispatcher.hasWork(), "nothing left")

        let calls = try String(contentsOf: root.appendingPathComponent("calls.log"), encoding: .utf8)
            .components(separatedBy: "CALL\n").filter { !$0.isEmpty }
        try expectEqual(calls.count, 3, "Claude, the sub-agent, then Claude again")
        try expect(calls[1].contains("[Comms Deck sub-agent task]") && calls[1].contains("sub-agent for Claude"), "the sub-agent's turn")
        try expect(calls[2].contains("SUB_RESULT 42") && calls[2].contains("Counter (Claude), 1 of 2 turns left"), "Claude sees the result and the turns left")
        let counter = hub.store.find(parent: "claude", name: "Counter")
        try expectEqual(counter?.sessionID, session, "the sub-agent's conversation is kept for follow-ups")
    },

    Check(name: "sub-agents: a request sent to several agents names one lead, the same for each of them") {
        let note = Note(id: "1", from: "owner", to: "codex+claude+grok", time: "2026-12-04 00:50:54", machine: "m", quiet: false, isPrivate: false, text: "Make the Warp Core resizable.")
        let lead = AgentBriefing.lead(for: note)
        try expect(lead != nil, "there is a lead")
        let prompts = ["claude", "codex", "grok"].map {
            AgentBriefing(seat: $0, otherAgents: [], policy: .allOff, workspacePath: "/w").turnPrompt(notes: [note])
        }
        try expectEqual(prompts.filter { $0.contains("you lead it") }.count, 1, "exactly one agent leads")
        try expectEqual(prompts.filter { $0.contains("do not start the work yourself") }.count, 2, "the others stand back")
        let single = Note(id: "2", from: "owner", to: "claude", time: "2026-12-04 00:50:54", machine: "m", quiet: false, isPrivate: false, text: "x")
        try expect(AgentBriefing.lead(for: single) == nil, "no lead for a note to one agent")
    },
]

private func expectNotNilSub<T>(_ value: T?, _ message: String, file: String = #fileID, line: Int = #line) throws -> T {
    guard let value else { throw CheckFailure(message: "\(message): was nil (\(file):\(line))") }
    return value
}

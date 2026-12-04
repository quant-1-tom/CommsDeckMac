//
//  SubagentChecks.swift
//  CommsDeckSelfTest
//
//  Sub-agents that work in the background and stay open: reading the tags (only at the
//  start of a line, never in code), names, turn budgets, the open limit, the switches,
//  closing, results waking the creator, the briefing, and a whole Claude round trip
//  against a fake CLI. Then the pilot's crew: orbitals and suborbitals, depth and caps,
//  the crew's turn budget, interim results and wakes, bubbling, cascade close, claims,
//  interrupted work after a restart, and migrating legacy records.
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

let subagentChecks: [Check] = legacySubagentChecks + orbitChecks

private let legacySubagentChecks: [Check] = [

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

// MARK: - The pilot's crew

/// Work the hub scheduled, run when the check says so.
private final class WorkQueue: @unchecked Sendable {
    private var items: [() -> Void] = []
    func add(_ work: @escaping () -> Void) { items.append(work) }
    var count: Int { items.count }
    /// Runs the oldest piece of work (which may add more).
    func runNext() { guard !items.isEmpty else { return }; items.removeFirst()() }
    func runAll() { while !items.isEmpty { runNext() } }
}

/// An executor written against the request form only. Answers through `answer`, keyed on the
/// sub-agent's path, and remembers every request.
private final class TreeExecutor: SubagentExecutor, @unchecked Sendable {
    let seatID: String
    private let lock = NSLock()
    private(set) var requests: [SubagentTurnRequest] = []
    var answer: (SubagentTurnRequest) -> String
    /// Runs during a turn, while the sub-agent is still working.
    var during: ((SubagentTurnRequest) -> Void)?

    init(seat: String, answer: @escaping (SubagentTurnRequest) -> String = { "\($0.name) did: \($0.task.prefix(40))" }) {
        self.seatID = seat
        self.answer = answer
    }

    func runSubagentTurn(_ request: SubagentTurnRequest) -> Result<SubagentTurnOutput, SubagentFailure> {
        lock.lock(); requests.append(request); let count = requests.count; lock.unlock()
        during?(request)
        return .success(SubagentTurnOutput(text: answer(request), sessionID: "\(seatID)-session-\(count)"))
    }

    func requests(for name: String) -> [SubagentTurnRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.name == name }
    }
}

/// A crew with Sub-agents on for Claude (the pilot), Codex and Grok, Codex orbitals and Grok
/// suborbitals. With `queue`, work waits until the check runs it; otherwise it runs at once.
private func makeCrew(root: URL, budget: OrbitBudget = OrbitBudget(), queue: WorkQueue? = nil,
                      codex: @escaping (SubagentTurnRequest) -> String = { "\($0.name) did: \($0.task.prefix(40))" },
                      grok: @escaping (SubagentTurnRequest) -> String = { "\($0.name) did: \($0.task.prefix(40))" })
    throws -> (hub: SubagentHub, codex: TreeExecutor, grok: TreeExecutor) {
    for seat in ["claude", "codex", "grok"] { try AgentToolStore(root: root).save(subagentsOn, seat: seat) }
    let hub: SubagentHub
    if let queue {
        hub = SubagentHub(root: root, budget: budget, schedule: { queue.add($0) })
    } else {
        hub = SubagentHub(root: root, budget: budget, schedule: { $0() })
    }
    let codexExecutor = TreeExecutor(seat: "codex", answer: codex)
    let grokExecutor = TreeExecutor(seat: "grok", answer: grok)
    hub.register(codexExecutor)
    hub.register(grokExecutor)
    return (hub, codexExecutor, grokExecutor)
}

private let asPilot = SubagentCaller.pilot(seat: "claude")

private func pilotResults(_ hub: SubagentHub) -> [SubagentResult] {
    hub.store.waitingResults(queue: SubagentStore.pilotQueue)
}

private let orbitChecks: [Check] = [

    Check(name: "orbitals: the pilot starts orbitals, orbitals start suborbitals, and depth 2 is refused") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let crew = try makeCrew(root: root, codex: { request in
            request.task.hasPrefix("Your suborbitals finished")
                ? "Combined."
                : "Planned.\n[[subagent: grok as Lint turns 2]]\nLint the parser."
        }, grok: { _ in "Linted.\n[[subagent: codex as Deep]]\nGo deeper." })
        let reply = crew.hub.handle(reply: "On it.\n[[subagent: codex as Audit turns 6]]\nReview the parser.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(reply.text, "On it.", "the pilot's reply without the tag")
        try expectEqual(reply.notices, [], "nothing to report")

        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit is an orbital")
        try expectEqual(audit.parentRef, .pilot, "attached to the pilot role")
        try expectEqual(audit.level, 1, "level 1")
        try expectEqual(audit.requestedBy, "claude", "requested by the pilot seat")
        let lint = try expectNotNilSub(crew.hub.store.node(path: "audit/lint"), "Lint is found by path, ignoring case")
        try expectEqual(lint.parentRef, .orbital(audit.id), "Lint hangs under Audit")
        try expectEqual(lint.level, 2, "level 2")
        try expectEqual(lint.path, "Audit/Lint", "its path")
        try expectEqual(lint.requestedBy, "codex", "requested by the orbital's agent")
        try expectEqual(lint.turnLimit, 2, "the orbital set its turns")
        try expectEqual(crew.hub.store.all().count, 2, "no third level was started")
        try expectEqual(crew.hub.store.tree().map { $0.children.map(\.agent.name) }, [["Lint"]], "the tree")
        try expectEqual(crew.hub.store.counts(), SubagentTreeCounts(orbitals: 1, suborbitals: 1), "the counts")

        let lintTurn = try expectNotNilSub(crew.grok.requests.first, "Lint ran")
        try expectEqual(lintTurn.role, .suborbital(orbitalPath: "Audit", orbitalKind: "codex"), "as a suborbital of Audit")
        try expect(!lintTurn.policy.isEnabled(.subagents), "a suborbital never gets Sub-agents")
        let auditTurn = try expectNotNilSub(crew.codex.requests.first, "Audit ran")
        try expectEqual(auditTurn.role, .orbital(pilotSeat: "claude", canLaunch: true, kinds: ["codex", "grok"], suborbitalLimit: 3), "as an orbital of Claude")
        try expect(auditTurn.policy.isEnabled(.subagents), "an orbital keeps Sub-agents when both have it")

        let wake = try expectNotNilSub(crew.codex.requests.last, "Audit was woken")
        try expect(wake.task.contains("Linted.") && wake.task.contains("[Comms Deck: Suborbitals cannot start agents.]"),
                   "Lint's tags were removed, with a notice")
        let direct = crew.hub.handle(reply: "[[subagent: codex as Deep]]\nx", caller: .orbital(id: lint.id), callerPolicy: subagentsOn)
        try expectEqual(direct.notices, ["Suborbitals cannot start agents."], "a suborbital caller is refused")
    },

    Check(name: "orbitals: the open caps per orbital and for the crew, and the crew's turn budget") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let budget = OrbitBudget(maxOrbitals: 2, orbitalTurnsDefault: 4, orbitalTurnsMax: 6, maxSuborbitalsPerOrbital: 1,
                                 maxSuborbitalsTotal: 1, suborbitalTurnsDefault: 2, suborbitalTurnsMax: 3, treeTurnLimit: 5)
        let crew = try makeCrew(root: root, budget: budget, queue: queue)
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit turns 99]]\na\n[[subagent: codex as Docs]]\nb", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(crew.hub.store.node(path: "Audit")?.turnLimit, 6, "capped at the orbital maximum")
        try expectEqual(crew.hub.store.node(path: "Docs")?.turnLimit, 4, "the orbital default")
        let third = crew.hub.handle(reply: "[[subagent: codex as Third]]\nc", caller: asPilot, callerPolicy: subagentsOn)
        try expect(third.notices.first?.contains("2 orbitals are open and the most is 2") == true, "at most two orbitals")

        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        let docs = try expectNotNilSub(crew.hub.store.node(path: "Docs"), "Docs")
        let first = crew.hub.handle(reply: "[[subagent: grok as Lint turns 9]]\nx\n[[subagent: grok as Fmt]]\ny", caller: .orbital(id: audit.id), callerPolicy: subagentsOn)
        try expectEqual(crew.hub.store.node(path: "Audit/Lint")?.turnLimit, 3, "capped at the suborbital maximum")
        try expect(first.notices.first?.contains("you already have 1 suborbitals open") == true, "one per orbital")
        let other = crew.hub.handle(reply: "[[subagent: grok as Spell]]\nz", caller: .orbital(id: docs.id), callerPolicy: subagentsOn)
        try expect(other.notices.first?.contains("the crew already has 1 suborbitals open") == true, "one in the whole crew")

        try expectEqual(crew.hub.store.crewCounter().treeTurnsUsed, 3, "three turns counted: Audit, Docs, Lint")
        crew.hub.close(id: docs.id)
        _ = crew.hub.handle(reply: "[[subagent: codex as Docs]]\nb", caller: asPilot, callerPolicy: subagentsOn)
        queue.runAll()
        try expectEqual(crew.hub.store.crewCounter().treeTurnsUsed, 5, "a wake counts too")
        let refused = crew.hub.handle(reply: "[[subagent: Docs]]\nagain", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(refused.notices, ["The crew's turn budget (5) is used up. Ask the owner to raise it."], "refused once the budget is used")
        crew.hub.store.resetCrewCounter()
        try expectEqual(crew.hub.handle(reply: "[[subagent: Docs]]\nagain", caller: asPilot, callerPolicy: subagentsOn).notices, [], "allowed after a reset")
    },

    Check(name: "orbitals: an orbital with working suborbitals records an interim result and is woken once, after the last") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { request in
            request.task.hasPrefix("Your suborbitals finished")
                ? "Combined."
                : "Split it.\n[[subagent: grok as Lint]]\nlint\n[[subagent: grok as Fmt]]\nformat"
        })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        try expectEqual(pilotResults(crew.hub).map(\.kind), [.interim], "an interim result")
        try expectEqual(pilotResults(crew.hub).first?.wakes, false, "that does not wake the pilot")
        try expectEqual(pilotResults(crew.hub).first?.result, "Split it.", "its answer so far")
        try expect(!crew.hub.hasWakingResults, "nothing wakes the pilot yet")
        try expectEqual(queue.count, 2, "Lint and Fmt are queued")
        queue.runNext()
        try expectEqual(crew.codex.requests.count, 1, "not woken while Fmt still works")
        queue.runNext()
        try expectEqual(queue.count, 1, "woken after the last one")
        queue.runAll()
        try expectEqual(crew.codex.requests.count, 2, "exactly one wake")
        let wake = crew.codex.requests[1]
        try expect(wake.task.contains("Lint did: lint") && wake.task.contains("Fmt did: format"), "with both results")
        try expectEqual(wake.turnsLeft, 3, "the wake used one of Audit's turns")
        try expectEqual(pilotResults(crew.hub).map(\.kind), [.interim, .final], "then a final result")
        try expectEqual(pilotResults(crew.hub).last?.result, "Combined.", "the combined answer")
        try expect(crew.hub.hasWakingResults, "which wakes the pilot")
        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        try expectEqual(crew.hub.store.transcript(id: audit.id).last?.wokenBy, ["Lint", "Fmt"], "the transcript marks the wake")
        try expectEqual(audit.lastResultPreview, "Combined.", "the preview for the status tree")
        try expect(crew.hub.store.waitingResults(queue: SubagentStore.queueKey(forOrbital: audit.id)).isEmpty, "Audit's queue is empty")
    },

    Check(name: "orbitals: with no turns left, or no crew budget, a suborbital's result bubbles up to the pilot") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let crew = try makeCrew(root: root, codex: { _ in "Delegated.\n[[subagent: grok as Lint]]\nlint" })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit turns 1]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(crew.codex.requests.count, 1, "Audit was not woken: it has no turns")
        let results = pilotResults(crew.hub)
        try expectEqual(results.map(\.kind), [.interim, .bubbled], "interim, then Lint's result passed up")
        let bubbled = try expectNotNilSub(results.last, "bubbled")
        try expectEqual(bubbled.path, "Audit/Lint", "named by path")
        try expectEqual(bubbled.level, 2, "a suborbital's result")
        try expect(bubbled.wakes, "it wakes the pilot")
        try expect(bubbled.result.contains("Audit had no turns left to read Lint’s result") && bubbled.result.contains("Lint did: lint"),
                   "with the reason and the result")

        let root2 = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root2) }
        var tight = OrbitBudget()
        tight.treeTurnLimit = 2
        let crew2 = try makeCrew(root: root2, budget: tight, codex: { _ in "Delegated.\n[[subagent: grok as Lint]]\nlint" })
        _ = crew2.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(crew2.codex.requests.count, 1, "no wake without crew budget")
        try expect(pilotResults(crew2.hub).last?.result.contains("crew's turn budget of 2 is used up") == true, "bubbled for the budget")
    },

    Check(name: "orbitals: a busy orbital is woken after its own task finishes") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { request in
            if request.task.hasPrefix("Your suborbitals finished") { return "Woken." }
            if request.task.hasPrefix("Follow-up") { return "Followed up." }
            return "Started Lint.\n[[subagent: grok as Lint]]\nlint"
        })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        try expectEqual(crew.hub.handle(reply: "[[subagent: Audit]]\nFollow-up please.", caller: asPilot, callerPolicy: subagentsOn).notices, [],
                        "the pilot gives Audit more work while Lint runs")
        queue.runNext()
        let busy = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        try expectEqual(crew.hub.store.waitingResults(queue: SubagentStore.queueKey(forOrbital: busy.id)).count, 1,
                        "Lint's result waits while Audit is busy")
        queue.runAll()
        try expectEqual(crew.codex.requests.map { String($0.task.prefix(9)) }, ["Review.", "Follow-up", "Your subo"], "the wake came after the follow-up")
        try expectEqual(pilotResults(crew.hub).map(\.kind), [.interim, .interim, .final], "each answer before the wake is interim")
    },

    Check(name: "orbitals: a new task to an idle orbital takes in the suborbital results waiting for it") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { request in
            request.task.hasPrefix("Your suborbitals finished") ? "Woken."
                : request.task.hasPrefix("Next") ? "Did next."
                : "Two.\n[[subagent: grok as Lint]]\nlint\n[[subagent: grok as Fmt]]\nformat"
        })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        queue.runNext()
        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        try expectEqual(crew.hub.store.waitingResults(queue: SubagentStore.queueKey(forOrbital: audit.id)).map(\.name), ["Lint"],
                        "Lint's result waits for Fmt")
        _ = crew.hub.handle(reply: "[[subagent: Audit]]\nNext task.", caller: asPilot, callerPolicy: subagentsOn)
        try expect(crew.hub.store.waitingResults(queue: SubagentStore.queueKey(forOrbital: audit.id)).isEmpty, "taken out of the queue")
        queue.runAll()
        let next = crew.codex.requests[1]
        try expect(next.task.hasPrefix("Next task.") && next.task.contains("Your suborbitals also finished") && next.task.contains("Lint did: lint"),
                   "folded into the new task")
        try expectEqual(crew.hub.store.transcript(id: audit.id)[1].wokenBy, ["Lint"], "and marked in the transcript")
        try expectEqual(crew.codex.requests.count, 3, "Fmt's result still wakes Audit once")
        try expect(crew.codex.requests[2].task.contains("Fmt did: format") && !crew.codex.requests[2].task.contains("Lint did"), "with only Fmt's result")
    },

    Check(name: "orbitals: closing an orbital closes its suborbitals first, and late results are dropped") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { request in
            request.task.hasPrefix("Your suborbitals finished") ? "Woken." : "Two.\n[[subagent: grok as Lint]]\nlint\n[[subagent: grok as Fmt]]\nformat"
        })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        let lint = try expectNotNilSub(crew.hub.store.node(path: "Audit/Lint"), "Lint")
        var closeNotices: [String] = []
        crew.grok.during = { request in
            if request.name == "Audit/Lint" {
                closeNotices = crew.hub.handle(reply: "[[close: Audit]]", caller: asPilot, callerPolicy: subagentsOn).notices
            }
        }
        queue.runAll()
        try expectEqual(closeNotices, ["Closed Audit (and 2 suborbitals)."], "the pilot hears the cascade")
        try expectEqual(crew.grok.requests.map(\.name), ["Audit/Lint"], "Fmt never ran after the close")
        try expect(crew.hub.store.all().isEmpty, "every node is closed")
        try expect(pilotResults(crew.hub).isEmpty, "Audit's interim result is gone, and Lint's late result was dropped")
        try expect(crew.hub.store.waitingResults(queue: SubagentStore.queueKey(forOrbital: audit.id)).isEmpty, "Audit's queue is gone")
        try expectEqual(crew.hub.store.transcript(id: lint.id), [], "Lint's transcript is gone")
        try expect(!FileManager.default.fileExists(atPath: crew.hub.store.workFolder(id: lint.id).path), "Lint's folder is gone")

        _ = crew.hub.handle(reply: "[[subagent: codex as Docs]]\nx", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        let byPath = crew.hub.handle(reply: "[[close: Docs/Lint]]\n[[subagent: Docs/Fmt turns 3]]\n[[subagent: Docs/Fmt]]\nwork", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(byPath.notices, ["Give Fmt work through Docs: by path you can only change its turns or close it."], "the pilot closes and budgets by path, but gives no work")
        try expectEqual(crew.hub.store.node(path: "Docs/Fmt")?.turnLimit, 3, "Fmt's turns changed")
        try expect(crew.hub.store.node(path: "Docs/Lint") == nil && crew.hub.store.node(path: "Docs") != nil, "only Lint was closed")
        queue.runAll()
        try expectEqual(crew.codex.requests.filter { $0.name == "Docs" }.count, 2, "closing a suborbital lets its orbital wake for the other one")
    },

    Check(name: "orbitals: two claimants never share a result, and released claims return") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var roomy = OrbitBudget()
        roomy.maxOrbitals = 12
        let crew = try makeCrew(root: root, budget: roomy)
        for name in ["Aa", "Bb", "Cc", "Dd", "Ee", "Ff", "Gg", "Hh"] {
            _ = crew.hub.handle(reply: "[[subagent: codex as \(name)]]\nx", caller: asPilot, callerPolicy: subagentsOn)
        }
        try expectEqual(pilotResults(crew.hub).count, 8, "eight results wait")
        let lock = NSLock()
        var batches: [SubagentResultBatch] = []
        DispatchQueue.concurrentPerform(iterations: 6) { index in
            let batch = crew.hub.claimBatch(by: "seat\(index)")
            lock.lock(); batches.append(batch); lock.unlock()
        }
        let claimedIDs = batches.flatMap { $0.results.map(\.subagentID) }
        try expectEqual(claimedIDs.count, 8, "every result was claimed once")
        try expectEqual(Set(claimedIDs).count, 8, "and never by two claimants")
        try expect(!crew.hub.store.hasResults(for: SubagentStore.pilotQueue), "the queue is empty while claimed")

        let owner = try expectNotNilSub(batches.first { !$0.isEmpty }, "a claimant with results")
        crew.hub.releaseClaims(seat: owner.claimedBy)
        try expectEqual(pilotResults(crew.hub).count, owner.results.count, "one seat's claims came back")
        crew.hub.releaseClaims(seat: nil)
        try expectEqual(pilotResults(crew.hub).count, 8, "all claims came back at launch")

        let claude = crew.hub.claimBatch(by: "claude")
        try expectEqual(crew.hub.claimBatch(by: "codex").results.count, 0, "nothing left for a second pilot")
        crew.hub.turnFailed(claude)
        try expectEqual(pilotResults(crew.hub).map(\.attempts), Array(repeating: 1, count: 8), "a failed turn returns them, counting the try")
        let again = crew.hub.claimBatch(by: "codex")
        crew.hub.acknowledge(again)
        try expect(pilotResults(crew.hub).isEmpty && crew.hub.claimBatch(by: "claude").isEmpty, "acknowledged results are gone")
    },

    Check(name: "orbitals: after a restart, interrupted work unwinds to the pilot and nothing is left working") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { _ in "Delegated.\n[[subagent: grok as Lint]]\nlint" })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.\n[[subagent: codex as Solo]]\nalone", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        try expectEqual(crew.hub.store.all().filter { $0.status == .working }.map(\.path), ["Solo", "Audit/Lint"], "Solo and Lint are working when the app quits")

        let restarted = SubagentHub(root: root, schedule: { _ in })
        restarted.store.recoverInterrupted()
        try expect(restarted.store.all().allSatisfy { $0.status == .failed || $0.status == .idle }, "nothing is left working")
        let results = pilotResults(restarted)
        try expectEqual(Set(results.map(\.path)), ["Audit", "Solo", "Audit/Lint"], "every level reaches the pilot")
        try expectEqual(results.first { $0.path == "Solo" }?.kind, .interrupted, "Solo was interrupted")
        let lint = try expectNotNilSub(results.first { $0.path == "Audit/Lint" }, "Lint's result")
        try expectEqual(lint.kind, .bubbled, "passed up past its parked orbital")
        try expect(lint.result.contains("Interrupted when the app quit") && lint.result.contains("Audit was parked"), "saying why")
        try expect(restarted.hasWakingResults, "the pilot hears on its next turn")
        let audit = try expectNotNilSub(restarted.store.node(path: "Audit"), "Audit stays open, parked")
        try expect(restarted.store.waitingResults(queue: SubagentStore.queueKey(forOrbital: audit.id)).isEmpty, "Audit's queue is empty")
        try expectEqual(restarted.store.adopt(epoch: 4), SubagentTreeCounts(orbitals: 2, suborbitals: 1), "a new pilot adopts the whole tree")
        try expect(restarted.store.all().allSatisfy { $0.adoptedEpoch == 4 }, "under the new epoch")
    },

    Check(name: "orbitals: legacy records and results decode, and migrate with clashing names renamed") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex", "grok"])
        hub.register(FakeExecutor(seat: "grok"))
        _ = hub.handle(reply: "[[subagent: grok as Audit]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        _ = hub.handle(reply: "[[subagent: grok as Audit]]\ny", caller: "codex", callerPolicy: subagentsOn, replyTo: "claude", hops: 2)
        try expect(hub.store.hasResults(for: "claude") && hub.store.hasResults(for: "codex"), "legacy results wait per seat")

        let legacy = try expectNotNilSub(hub.store.find(parent: "claude", name: "Audit"), "a legacy record")
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any] ?? [:]
        for key in ["level", "requestedBy", "adoptedEpoch", "lastResultPreview", "path"] { object[key] = nil }
        let old = try JSONDecoder().decode(Subagent.self, from: JSONSerialization.data(withJSONObject: object))
        try expectEqual(old.level, 1, "old records are level 1")
        try expectEqual(old.path, "Audit", "their path is their name")
        try expectEqual(old.requestedBy, "claude", "requested by their seat")
        try expectEqual(old.parentRef, .legacySeat("claude"), "and still legacy")
        let oldResult = #"{"subagentID":"1","name":"A","target":"grok","task":"t","result":"r","succeeded":true,"turnsLeft":1,"turnLimit":2,"replyTo":"owner","hops":0,"attempts":0}"#
        let decoded = try JSONDecoder().decode(SubagentResult.self, from: Data(oldResult.utf8))
        try expect(decoded.kind == .final && decoded.wakes && decoded.level == 1 && decoded.path == "A", "old results are final and wake")

        let report = hub.store.migrateLegacy()
        try expectEqual(report.orbitals, 2, "both became orbitals")
        try expectEqual(report.renamed, [.init(seat: "codex", from: "Audit", to: "Audit2")], "the clash was renamed")
        try expectEqual(report.resultsMoved, 2, "both results moved")
        try expectEqual(hub.store.orbitals().map(\.name), ["Audit", "Audit2"], "under the pilot")
        try expectEqual(hub.store.orbitals().map(\.requestedBy), ["claude", "codex"], "remembering who started them")
        try expect(!hub.store.hasResults(for: "claude") && !hub.store.hasResults(for: "codex"), "the seat queues are empty")
        let moved = hub.store.waitingResults(queue: SubagentStore.pilotQueue)
        try expectEqual(moved.map(\.name), ["Audit", "Audit2"], "results follow the rename, oldest first")
        try expect(moved.allSatisfy { $0.replyTo == "owner" && $0.hops == 0 && $0.kind == .final && $0.wakes }, "for the owner, final and waking")
        try expect(hub.store.migrateLegacy().isEmpty, "a second run does nothing")
    },

    Check(name: "orbitals: an executor with only the older method still runs, through the bridge") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex", "grok"])
        let codex = FakeExecutor(seat: "codex")
        let grok = FakeExecutor(seat: "grok")
        hub.register(codex)
        hub.register(grok)
        codex.during = {
            if let audit = hub.store.node(path: "Audit"), hub.store.children(of: audit.id).isEmpty {
                _ = hub.handle(reply: "[[subagent: grok as Lint]]\nlint", caller: .orbital(id: audit.id), callerPolicy: subagentsOn)
            }
        }
        _ = hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(codex.calls.first?.caller, "claude", "an orbital's caller is the pilot seat")
        try expectEqual(grok.calls.first?.caller, "codex", "a suborbital's caller is its orbital's kind")
        try expect(grok.calls.first.map { !$0.policy.isEnabled(.subagents) } == true, "never with Sub-agents")

        let budgets = OrbitBudgetStore(root: root)
        try expectEqual(budgets.load(), OrbitBudget(), "the defaults without a file")
        var wild = OrbitBudget()
        wild.orbitalTurnsDefault = 99
        wild.treeTurnLimit = -3
        try budgets.save(wild)
        try expectEqual(budgets.load().orbitalTurnsDefault, 30, "a default above the maximum is clamped")
        try expectEqual(budgets.load().treeTurnLimit, 1, "a crew limit below 1 is clamped")
    },
]

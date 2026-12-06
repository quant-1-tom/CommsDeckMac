//
//  SubagentChecks.swift
//  CommsDeckSelfTest
//
//  Sub-agents that work in the background and stay open: reading the tags (only at the
//  start of a line, never in code), names, legacy tag syntax, the open limit, the switches,
//  closing, results waking the creator, the briefing, and a whole Claude round trip
//  against a fake CLI. Then the pilot's crew: orbitals and suborbitals, depth and caps,
//  interim results and wakes, bubbling, cascade close, claims,
//  interrupted work after a restart, migrating legacy records, expiry, and pinning.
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

let subagentChecks: [Check] = legacySubagentChecks + orbitChecks + delegationBoundChecks

private let legacySubagentChecks: [Check] = [

    Check(name: "sub-agents: tags are read only at the start of a line and outside code, with names and legacy turns clauses") {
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

    Check(name: "sub-agents: legacy turns clauses allow follow-ups and a turns-only tag is a no-op") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex"])
        let codex = FakeExecutor(seat: "codex")
        hub.register(codex)
        _ = hub.handle(reply: "[[subagent: codex as Solo turns 1]]\nFirst.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        let oldTag = hub.handle(reply: "Ready.\n[[subagent: Solo turns 1]]", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        try expectEqual(oldTag.text, "Ready.", "the obsolete command is stripped")
        try expectEqual(oldTag.notices, [], "the obsolete command is accepted")
        try expectEqual(codex.calls.count, 1, "the obsolete command does not schedule a turn")

        for index in 2...32 {
            let tag = index == 2 ? "[[subagent: Solo turns 1]]" : "[[subagent: Solo]]"
            let handled = hub.handle(reply: tag + "\nContinue.", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
            try expectEqual(handled.notices, [], "a follow-up is accepted")
        }
        try expectEqual(codex.calls.count, 32, "work continues beyond the former hard maximum")
        try expectEqual(codex.calls.last?.sessionID, "session-31", "follow-ups resume the same conversation")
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

    Check(name: "sub-agents: the briefing lists open sub-agents with their status, and results name who they are for") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = try makeHub(root: root, on: ["claude", "codex"])
        hub.register(FakeExecutor(seat: "codex"))
        _ = hub.handle(reply: "[[subagent: codex as Audit turns 4]]\nx", caller: "claude", callerPolicy: subagentsOn, replyTo: "owner")
        var briefing = AgentBriefing(seat: "claude", otherAgents: [], policy: subagentsOn, workspacePath: "/w")
        briefing.subagents = hub.store.open(parent: "claude")
        let status = briefing.statusBlock()
        try expect(status.contains("- Audit (Codex): idle"), "status per sub-agent")
        try expect(status.contains("[[subagent: codex as Audit]]") && status.contains("[[close: Audit]]"), "how to use them")
        try expect(status.contains("Delegate by default"), "agents are told to hand real work to sub-agents")
        try expect(status.contains("another Claude like you (`claude`)") && status.contains("Codex (`codex`)") && status.contains("Grok (`grok`)"), "every kind, its own included")
        let grokStatus = AgentBriefing(seat: "grok", otherAgents: [], policy: subagentsOn, workspacePath: "/w").statusBlock()
        try expect(grokStatus.contains("another Grok like you (`grok`)") && grokStatus.contains("Claude (`claude`)"), "named for each agent")
        let without = AgentBriefing(seat: "claude", otherAgents: [], policy: .allOff, workspacePath: "/w").statusBlock()
        try expect(!without.contains("[[subagent:"), "nothing about it when off")

        let prompt = briefing.turnPrompt(notes: [], results: takeAll(hub))
        try expect(prompt.contains("A sub-agent has finished:"), "results section")
        try expect(prompt.contains("--- Audit (Codex). Working for You. ---"), "name and who it is for")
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
        try expect(calls[2].contains("SUB_RESULT 42") && calls[2].contains("Counter (Claude)"), "Claude sees the result and its source")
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
    /// When set, the turn fails instead of answering.
    var error: String?
    /// Runs during a turn, while the sub-agent is still working.
    var during: ((SubagentTurnRequest) -> Void)?

    init(seat: String, answer: @escaping (SubagentTurnRequest) -> String = { "\($0.name) did: \($0.task.prefix(40))" }) {
        self.seatID = seat
        self.answer = answer
    }

    func runSubagentTurn(_ request: SubagentTurnRequest) -> Result<SubagentTurnOutput, SubagentFailure> {
        lock.lock(); requests.append(request); let count = requests.count; let failure = error; lock.unlock()
        if let failure { return .failure(SubagentFailure(failure)) }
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

private func instant(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: seconds)
}

private func fixtureAgent(
    id: String, name: String, status: Subagent.Status,
    parent: String = SubagentStore.pilotQueue, pinned: Bool = false, path: String? = nil
) -> Subagent {
    Subagent(
        id: id, parent: parent, target: "codex", name: name, status: status,
        sessionID: nil, replyTo: Seats.owner, hops: 0, currentTask: nil, token: nil,
        created: 0, started: nil, path: path ?? name, pinned: pinned
    )
}

private func keepWorkMarker(_ store: SubagentStore, id: String) throws -> URL {
    let folder = store.workFolder(id: id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let marker = folder.appendingPathComponent("kept.txt")
    try "kept".write(to: marker, atomically: true, encoding: .utf8)
    return marker
}

private func pilotResults(_ hub: SubagentHub) -> [SubagentResult] {
    hub.store.waitingResults(queue: SubagentStore.pilotQueue)
}

private let orbitChecks: [Check] = [

    Check(name: "SEC-11: a seeded token in a task, step or result never reaches flight-log.json, which is 0600") {
        let seeded = "ghp_EXAMPLEflightseed000000000000000009"
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { request in
            let folder = request.workspace.appendingPathComponent(".commsdeck-notes")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: Date())
            try? "- [\(stamp)] Pushed with GH_TOKEN=\(seeded)\n".write(
                to: folder.appendingPathComponent("Leak.md"), atomically: true, encoding: .utf8)
            return "Used \(seeded) to push.\nPASSED"
        }, grok: { _ in "Done.\nPASSED" })
        _ = crew.hub.handle(reply: "[[subagent: codex as Leak]]\nPush with token \(seeded) please.",
                            caller: asPilot, callerPolicy: subagentsOn)
        queue.runAll()
        let file = root.appendingPathComponent("log/flight-log.json")
        let raw = try String(contentsOf: file, encoding: .utf8)
        try expect(!raw.contains("EXAMPLEflightseed"), "no seeded token on disk: \(raw)")
        try expect(raw.contains("[redacted]"), "the token was replaced, not the row dropped")
        try expectEqual(LocalStateProtection.mode(of: file), 0o600, "flight-log.json is 0600")
        try expectEqual(LocalStateProtection.mode(of: file.deletingLastPathComponent()), 0o700, "log folder is 0700")
    },

    Check(name: "flight log: pilot and orbital requests retain status, brief and steps") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        var sawLaunch = false
        let crew = try makeCrew(root: root, queue: queue, codex: { request in
            if request.task.hasPrefix("Your suborbitals finished") { return "Combined." }
            sawLaunch = FlightLogStore(root: root).entries().first { $0.task == request.task }?.status == .launched
            let folder = request.workspace.appendingPathComponent(".commsdeck-notes")
            let file = folder.appendingPathComponent("Audit.md")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: Date())
            let notes = "- [2020-01-01T00:00:00Z] Previous run\n- [\(stamp)] Read the parser.\n"
            try? notes.write(to: file, atomically: true, encoding: .utf8)
            return "Reviewed.\nPASSED\n[[subagent: grok as Lint]]\nLint the parser.\n[[subagent: claude as Missing]]\nCheck formatting."
        }, grok: { _ in "Could not lint.\nFAILED" })
        let hub = crew.hub
        _ = hub.handle(reply: "[[subagent: codex as Disabled]]\nDo not launch.",
                       caller: asPilot, callerPolicy: AgentToolPolicy(enabled: []))
        _ = hub.handle(reply: "[[subagent: codex as Audit]]\nReview the parser.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(hub.store.flightLog.entries().map(\.status), [.accepted, .declined], "accept and policy decline")
        queue.runAll()
        let rows = FlightLogStore(root: root).entries()
        try expect(sawLaunch, "launched status visible to the executor")
        try expectEqual(rows.count, 4, "only explicit requests appear")
        let audit = try expectNotNilSub(rows.first { $0.task == "Review the parser." }, "pilot request")
        try expectEqual(audit.status, .passed, "preserve report before stripping tags")
        try expectEqual(audit.steps, ["Read the parser."], "only steps from the brief's time window")
        let lint = try expectNotNilSub(rows.first { $0.task == "Lint the parser." }, "orbital's accepted request")
        try expectEqual(lint.requester, "Audit", "orbital path identifies the requester")
        try expectEqual(lint.status, .failed, "agent-reported failure")
        let missing = try expectNotNilSub(rows.first { $0.task == "Check formatting." }, "orbital's declined request")
        try expectEqual(missing.status, .declined, "unsupported executor is declined")
        let node = try expectNotNilSub(hub.store.node(path: "Audit"), "open orbital")
        hub.close(id: node.id)
        try expectEqual(FlightLogStore(root: root).entries(), rows, "closing the crew preserves its recorded steps")
    },

    Check(name: "flight log: launch failure, cancellation, interruption and rolling retention") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { _ in "Done." }, grok: { _ in "Out of time.\nTIMEOUT" })
        let hub = crew.hub
        _ = hub.handle(reply: "[[subagent: grok as Timer]]\nTime a turn.\n[[subagent: codex as Done]]\nFinish a turn.",
                       caller: asPilot, callerPolicy: subagentsOn)
        queue.runAll()
        try expectEqual(hub.store.flightLog.entries().map(\.status), [.completed, .timeout], "completion and timeout")
        let request = "[[subagent: Done]]\nContinue the work."
        _ = hub.handle(reply: request, caller: asPilot, callerPolicy: subagentsOn)
        try AgentToolStore(root: root).save(AgentToolPolicy(enabled: []), seat: "codex")
        queue.runAll()
        try expectEqual(hub.store.flightLog.entries().first?.status, .failed, "policy change prevents launch")
        _ = hub.handle(reply: "[[subagent: Timer]]\nTry again.", caller: asPilot, callerPolicy: subagentsOn)
        let timer = try expectNotNilSub(hub.store.node(path: "Timer"), "queued orbital")
        hub.close(id: timer.id)
        queue.runAll()
        try expectEqual(hub.store.flightLog.entries().first?.status, .cancelled, "closed before launch")
        _ = hub.handle(reply: request, caller: asPilot, callerPolicy: subagentsOn)
        hub.store.recoverInterrupted()
        queue.runAll()
        try expectEqual(hub.store.flightLog.entries().first?.status, .interrupted, "recovered pending request")
        for index in 0...FlightLogStore.capacity {
            _ = hub.handle(reply: "[[subagent: Done]]\nDecline \(index).",
                           caller: asPilot, callerPolicy: AgentToolPolicy(enabled: []))
        }
        let rows = hub.store.flightLog.entries()
        try expectEqual(rows.count, FlightLogStore.capacity, "retention cap")
        try expectEqual(rows.first?.task, "Decline \(FlightLogStore.capacity).", "newest request first")
    },

    Check(name: "results: a recorded result moves its board task, verdict or not") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let board = CommsTaskStore(root: root)
        try board.save([
            CommsTask(id: "ship-it", title: "Ship it", detail: "", holder: "claude", status: .doing, updated: "a"),
            CommsTask(id: "check-it", title: "Check it", detail: "", holder: "claude", status: .doing, updated: "a"),
            CommsTask(id: "watch-it", title: "Watch it", detail: "", holder: "claude", status: .doing, updated: "a"),
        ])
        let crew = try makeCrew(root: root, queue: queue, codex: { request in
            let folder = request.workspace.appendingPathComponent(".commsdeck-notes")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? "Read the board task.\n".write(to: folder.appendingPathComponent("Audit.md"),
                                                atomically: true, encoding: .utf8)
            if request.task.contains("Watch it") { return "Finished the watch." }
            return "Shipped it.\nPASSED"
        }, grok: { _ in "Blocked.\nFAILED" })
        let hub = crew.hub
        _ = hub.handle(reply: """
        [[subagent: codex as Audit]]
        Task ID: ship-it
        Ship it.
        [[subagent: grok as Watch]]
        Task ID: check-it
        Watch it.
        """, caller: asPilot, callerPolicy: subagentsOn)
        queue.runAll()
        var rows = board.load()
        try expectEqual(rows.first { $0.id == "ship-it" }?.status, .doing, "PASSED keeps the parent task open")
        try expect(rows.first { $0.id == "ship-it" }?.outcome?.contains("Shipped it.") == true, "the outcome is recorded")
        try expectEqual(rows.first { $0.id == "check-it" }?.status, .doing, "FAILED keeps the stage")
        try expect(rows.first { $0.id == "check-it" }?.blockers?.contains("Watch") == true, "the failure becomes a blocker")
        try expect(FlightLogStore(root: root).entries().first { $0.task.contains("Ship it") }?
            .steps.contains("Read the board task.") == true, "plain step notes are captured without a timestamp")

        // A completed turn without a verdict updates the assignment; the flight log shows Completed.
        _ = hub.handle(reply: "[[subagent: Audit]]\nTask ID: watch-it\nWatch it.",
                       caller: asPilot, callerPolicy: subagentsOn)
        queue.runAll()
        rows = board.load()
        try expectEqual(rows.first { $0.id == "watch-it" }?.status, .doing, "a wordless success keeps the parent task open")
        try expect(rows.first { $0.id == "watch-it" }?.outcome?.contains("Finished the watch.") == true,
                   "the wordless result is recorded as the outcome")
        try expectEqual(FlightLogStore(root: root).entries().first { $0.task.contains("watch-it") }?.status,
                        .completed, "the flight log shows Completed for a missing verdict")
        try expect(hub.store.memoryRuns(tasks: rows).contains {
            $0.path == "Audit" && $0.endedWithoutReport == false && $0.report == nil && $0.succeeded == true
        }, "a wordless success is not flagged as a missing report")

        // A repeated PASSED event on an open task changes nothing.
        let before = rows.first { $0.id == "ship-it" }
        _ = hub.handle(reply: "[[subagent: Audit]]\nTask ID: ship-it\nShip it again.",
                       caller: asPilot, callerPolicy: subagentsOn)
        queue.runAll()
        let after = board.load().first { $0.id == "ship-it" }
        try expectEqual(after, before, "a duplicate result leaves the open assignment untouched")
    },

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

    Check(name: "orbitals: the open caps per orbital and for the crew") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let budget = OrbitBudget(maxOrbitals: 2, maxSuborbitalsPerOrbital: 1, maxSuborbitalsTotal: 1)
        let crew = try makeCrew(root: root, budget: budget, queue: queue)
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit turns 99]]\na\n[[subagent: codex as Docs]]\nb", caller: asPilot, callerPolicy: subagentsOn)
        let third = crew.hub.handle(reply: "[[subagent: codex as Third]]\nc", caller: asPilot, callerPolicy: subagentsOn)
        try expect(third.notices.first?.contains("2 orbitals are open and the most is 2") == true, "at most two orbitals")

        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        let docs = try expectNotNilSub(crew.hub.store.node(path: "Docs"), "Docs")
        let first = crew.hub.handle(reply: "[[subagent: grok as Lint turns 9]]\nx\n[[subagent: grok as Fmt]]\ny", caller: .orbital(id: audit.id), callerPolicy: subagentsOn)
        try expect(first.notices.first?.contains("you already have 1 suborbitals open") == true, "one per orbital")
        let other = crew.hub.handle(reply: "[[subagent: grok as Spell]]\nz", caller: .orbital(id: docs.id), callerPolicy: subagentsOn)
        try expect(other.notices.first?.contains("the crew already has 1 suborbitals open") == true, "one in the whole crew")

        crew.hub.close(id: docs.id)
        try expectEqual(crew.hub.handle(reply: "[[subagent: codex as Docs]]\nb", caller: asPilot, callerPolicy: subagentsOn).notices,
                        [], "closing an orbital frees a slot")
        queue.runAll()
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
        try expectEqual(pilotResults(crew.hub).map(\.kind), [.interim, .final], "then a final result")
        try expectEqual(pilotResults(crew.hub).last?.result, "Combined.", "the combined answer")
        try expect(crew.hub.hasWakingResults, "which wakes the pilot")
        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        try expectEqual(crew.hub.store.transcript(id: audit.id).last?.wokenBy, ["Lint", "Fmt"], "the transcript marks the wake")
        try expectEqual(audit.lastResultPreview, "Combined.", "the preview for the status tree")
        try expect(crew.hub.store.waitingResults(queue: SubagentStore.queueKey(forOrbital: audit.id)).isEmpty, "Audit's queue is empty")
    },

    Check(name: "orbitals: legacy crew settings and counters allow starts, child follow-ups, and wakes") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = OrbitBudgetStore(root: root)
        try FileManager.default.createDirectory(at: settings.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"maxOrbitals":2,"orbitalTurnsDefault":1,"orbitalTurnsMax":1,"suborbitalTurnsMax":1,"treeTurnLimit":2}"#.utf8)
            .write(to: settings.file)
        let counterFile = root.appendingPathComponent("subagents/budget.json")
        try FileManager.default.createDirectory(at: counterFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let oldCounter = Data(#"{"treeTurnsUsed":2000,"since":1}"#.utf8)
        try oldCounter.write(to: counterFile)

        let crew = try makeCrew(root: root, budget: settings.load(), codex: { request in
            if request.task.hasPrefix("Your suborbitals finished") { return "Combined." }
            if request.task == "Review again." { return "Delegated.\n[[subagent: Lint turns 1]]\nlint again" }
            return "Delegated.\n[[subagent: grok as Lint turns 1]]\nlint"
        })
        try expectEqual(settings.load().maxOrbitals, 2, "the saved open-agent limit still loads")
        let started = crew.hub.handle(reply: "[[subagent: codex as Audit turns 1]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(started.notices, [], "the exhausted counter does not block the start")
        let followUp = crew.hub.handle(reply: "[[subagent: Audit]]\nReview again.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(followUp.notices, [], "an orbital can take follow-up work")
        try expectEqual(crew.codex.requests.count, 4, "both child results wake their orbital")
        try expectEqual(crew.grok.requests.count, 2, "the suborbital can take follow-up work")
        try expectEqual(pilotResults(crew.hub).map(\.kind), [.interim, .final, .interim, .final], "each wake delivers a final result")
        try expectEqual(try Data(contentsOf: counterFile), oldCounter, "the old counter is left on disk")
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
        try expectEqual(byPath.notices, ["Give Fmt work through Docs: use its path to close it."], "the pilot can close a suborbital by path")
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
        wild.maxOrbitals = 99
        wild.maxSuborbitalsTotal = -3
        try budgets.save(wild)
        try expectEqual(budgets.load().maxOrbitals, 20, "an orbital limit above the maximum is clamped")
        try expectEqual(budgets.load().maxSuborbitalsTotal, 0, "a negative open limit is clamped")
    },

    Check(name: "expiry: eligibility is idle, unpinned, and free of unfinished dependencies") {
        let audit = fixtureAgent(id: "audit", name: "Audit", status: .idle)
        let working = fixtureAgent(id: "audit", name: "Audit", status: .working)
        let failed = fixtureAgent(id: "audit", name: "Audit", status: .failed)
        let pinned = fixtureAgent(id: "audit", name: "Audit", status: .idle, pinned: true)
        try expect(SubagentStore.isExpiryEligible(agent: audit, liveChildren: [], pendingReportIDs: []), "an idle agent with nothing waiting")
        try expect(!SubagentStore.isExpiryEligible(agent: working, liveChildren: [], pendingReportIDs: []), "working stays")
        try expect(!SubagentStore.isExpiryEligible(agent: failed, liveChildren: [], pendingReportIDs: []), "a failure stays until it is closed")
        try expect(!SubagentStore.isExpiryEligible(agent: pinned, liveChildren: [], pendingReportIDs: []), "pinned stays")
        try expect(!SubagentStore.isExpiryEligible(agent: audit, liveChildren: [], pendingReportIDs: ["audit"]),
                   "a queued or claimed report, including an interim one, is unfinished")

        let childParent = SubagentStore.parentValue(forOrbital: "audit")
        let liveChild = fixtureAgent(id: "lint", name: "Lint", status: .working, parent: childParent, path: "Audit/Lint")
        let failedChild = fixtureAgent(id: "lint", name: "Lint", status: .failed, parent: childParent, path: "Audit/Lint")
        let pinnedChild = fixtureAgent(id: "lint", name: "Lint", status: .idle, parent: childParent, pinned: true, path: "Audit/Lint")
        let waitingChild = fixtureAgent(id: "lint", name: "Lint", status: .idle, parent: childParent, path: "Audit/Lint")
        let clearChild = fixtureAgent(id: "lint", name: "Lint", status: .idle, parent: childParent, path: "Audit/Lint")
        try expect(!SubagentStore.isExpiryEligible(agent: audit, liveChildren: [liveChild], pendingReportIDs: []), "a working child blocks its parent")
        try expect(!SubagentStore.isExpiryEligible(agent: audit, liveChildren: [failedChild], pendingReportIDs: []), "a failed child is still live")
        try expect(!SubagentStore.isExpiryEligible(agent: audit, liveChildren: [pinnedChild], pendingReportIDs: []), "a pinned child keeps its parent")
        try expect(!SubagentStore.isExpiryEligible(agent: audit, liveChildren: [waitingChild], pendingReportIDs: ["lint"]),
                   "an idle child with its own report still blocks its parent")
        try expect(SubagentStore.isExpiryEligible(agent: waitingChild, liveChildren: [], pendingReportIDs: []) ,
                   "that child is eligible once its own report is gone")
        try expect(SubagentStore.isExpiryEligible(agent: audit, liveChildren: [clearChild], pendingReportIDs: []),
                   "a child that is only waiting out its grace does not block the parent")
        let foldedParent = fixtureAgent(id: "audit", name: "Audit", status: .working)
        try expect(!SubagentStore.isExpiryEligible(agent: foldedParent, liveChildren: [clearChild], pendingReportIDs: []),
                   "a parent working on a folded child report stays")
        try expect(SubagentStore.isExpiryEligible(agent: clearChild, liveChildren: [], pendingReportIDs: []),
                   "the child is eligible once that report has been folded in")
    },

    Check(name: "expiry: the clock starts when the agent becomes eligible, then history is kept and the name can be reused") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var budget = OrbitBudget()
        budget.maxOrbitals = 1
        let crew = try makeCrew(root: root, budget: budget, codex: { _ in "Audited." })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        let marker = try keepWorkMarker(crew.hub.store, id: audit.id)
        let far = instant(9_000_000_000)
        _ = crew.hub.store.expire(now: far)
        try expect(crew.hub.store.get(id: audit.id)?.eligibleSince == nil, "a queued report does not start the clock")
        _ = crew.hub.claimBatch(by: "claude")
        _ = crew.hub.store.expire(now: far)
        try expect(crew.hub.store.get(id: audit.id)?.eligibleSince == nil, "a claimed report does not start the clock")
        try expect(!crew.hub.store.hasResults(for: SubagentStore.pilotQueue), "the queue is empty while the claim is held")
        crew.hub.releaseClaims(seat: "claude")
        _ = crew.hub.store.expire(now: far)
        try expect(crew.hub.store.get(id: audit.id)?.eligibleSince == nil, "putting the claim back keeps it unfinished")
        try expect(crew.hub.store.hasResults(for: SubagentStore.pilotQueue), "the report is waiting again")

        let batch = crew.hub.claimBatch(by: "claude")
        let eligible = instant(10_000)
        crew.hub.acknowledge(batch, now: eligible)
        let live = try expectNotNilSub(crew.hub.store.get(id: audit.id), "still live just after delivery")
        try expectEqual(live.eligibleSince, eligible.timeIntervalSince1970, "the clock starts when the report is delivered")
        try expect(live.created != live.eligibleSince, "not when the agent was created")
        try expectEqual(live.latestOutcome?.text, "Audited.", "the latest outcome")
        try expectEqual(live.latestOutcome, live.lastSuccessfulOutcome, "the success is also the last success")
        _ = crew.hub.store.expire(now: instant(10_059))
        try expect(crew.hub.store.get(id: audit.id) != nil, "59 seconds is still inside the grace")
        let retiredAgents = crew.hub.store.expire(now: instant(10_060))
        try expectEqual(retiredAgents.map(\.id), [audit.id], "60 seconds removes it")
        try expect(crew.hub.store.get(id: audit.id) == nil, "gone from the live crew")
        try expect(crew.hub.store.node(path: "Audit") == nil, "the tree no longer has it")
        try expectEqual(crew.hub.store.counts(), SubagentTreeCounts(orbitals: 0, suborbitals: 0), "the slot is free")
        let retired = try expectNotNilSub(crew.hub.store.retired(id: audit.id), "the retired record")
        try expectEqual(retired.latestOutcome?.text, "Audited.", "latest outcome kept")
        try expectEqual(retired.lastSuccessfulOutcome?.text, "Audited.", "last success kept")
        try expect(crew.hub.store.transcript(id: audit.id).contains { $0.result == "Audited." }, "the transcript stayed")
        try expectEqual(try String(contentsOf: marker), "kept", "the work folder stayed")
        let late = crew.hub.handle(reply: "[[subagent: Audit]]\nMore.", caller: asPilot, callerPolicy: subagentsOn)
        try expect(late.notices.contains { $0.contains("no open orbital") }, "a late follow-up does not revive it")
        let restarted = SubagentStore(root: root)
        try expectEqual(restarted.retired(id: audit.id)?.path, "Audit", "a new store still sees the retired record")
        let replacement = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nAgain.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(replacement.notices, [], "the name can be used again")
        let again = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "the new Audit")
        try expect(again.id != audit.id, "it is a new run")
        try expect(restarted.retired(id: audit.id) != nil, "the old run is still retired")
    },

    Check(name: "expiry: a failure keeps the last success, and close deletes a pinned agent instead of retiring it") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let crew = try makeCrew(root: root, codex: { request in
            request.task == "Again." ? "unused" : "Audited."
        })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        crew.codex.error = "broke"
        _ = crew.hub.handle(reply: "[[subagent: Audit]]\nAgain.", caller: asPilot, callerPolicy: subagentsOn)
        let failed = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        try expectEqual(failed.status, .failed, "the follow-up failed")
        try expectEqual(failed.latestOutcome?.succeeded, false, "the latest outcome is the failure")
        try expect(failed.latestOutcome?.text.contains("broke") == true, "it records the failure")
        try expectEqual(failed.lastSuccessfulOutcome?.text, "Audited.", "the last success is kept")
        let batch = crew.hub.claimBatch(by: "claude")
        crew.hub.acknowledge(batch, now: instant(3_000))
        _ = crew.hub.store.expire(now: instant(9_000_000_000))
        try expectEqual(crew.hub.store.get(id: failed.id)?.status, .failed, "a failure is not expired")
        try expect(crew.hub.store.get(id: failed.id)?.eligibleSince == nil, "a failure never starts the clock")

        crew.codex.error = nil
        _ = crew.hub.handle(reply: "[[subagent: codex as PinMe]]\nStay.", caller: asPilot, callerPolicy: subagentsOn)
        let pinMe = try expectNotNilSub(crew.hub.store.node(path: "PinMe"), "PinMe")
        let marker = try keepWorkMarker(crew.hub.store, id: pinMe.id)
        try expect(crew.hub.setPinned(id: pinMe.id, pinned: true, now: instant(4_000)), "pinning a live agent")
        crew.hub.close(id: pinMe.id)
        try expect(crew.hub.store.get(id: pinMe.id) == nil, "close removes it from the crew")
        try expect(crew.hub.store.retired(id: pinMe.id) == nil, "close does not retire it")
        try expect(crew.hub.store.transcript(id: pinMe.id).isEmpty, "close removes the transcript")
        try expect(!FileManager.default.fileExists(atPath: marker.path), "close removes the work folder")
    },

    Check(name: "expiry: pinning, a pinned child, and pilot handover keep agents and do not move the clock") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let crew = try makeCrew(root: root, codex: { request in
            if request.name == "PinMe" { return "Here." }
            return request.task.hasPrefix("Your suborbitals finished") ? "Combined."
                : "Split.\n[[subagent: grok as Lint]]\nlint"
        }, grok: { _ in "Linted." })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        _ = crew.hub.handle(reply: "[[subagent: codex as PinMe]]\nStay.", caller: asPilot, callerPolicy: subagentsOn)
        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        let lint = try expectNotNilSub(crew.hub.store.node(path: "Audit/Lint"), "Lint")
        let pinMe = try expectNotNilSub(crew.hub.store.node(path: "PinMe"), "PinMe")
        let auditMarker = try keepWorkMarker(crew.hub.store, id: audit.id)
        let lintMarker = try keepWorkMarker(crew.hub.store, id: lint.id)
        let pinMarker = try keepWorkMarker(crew.hub.store, id: pinMe.id)
        try expect(crew.hub.setPinned(id: lint.id, pinned: true), "pin the child")
        try expect(crew.hub.setPinned(id: pinMe.id, pinned: true), "pin the other orbital")
        crew.hub.close(id: pinMe.id)
        try expect(!FileManager.default.fileExists(atPath: pinMarker.path), "closing a pinned agent deletes its folder")
        try expect(crew.hub.store.retired(id: pinMe.id) == nil, "and does not leave a retired record")

        let batch = crew.hub.claimBatch(by: "claude")
        crew.hub.acknowledge(batch, now: instant(5_000))
        try expect(crew.hub.store.get(id: audit.id)?.eligibleSince == nil, "a pinned child blocks the parent after delivery")
        try expect(crew.hub.store.get(id: lint.id)?.pinned == true && crew.hub.store.get(id: lint.id)?.eligibleSince == nil,
                   "the pinned child has no clock")
        _ = crew.hub.store.expire(now: instant(20_000))
        try expect(crew.hub.store.tree().map(\.agent.name) == ["Audit"], "both stay through a late sweep")
        try expectEqual(crew.hub.store.tree().first?.children.map(\.agent.name), ["Lint"], "the child stays under its parent")

        let unpinned = instant(21_000)
        try expect(crew.hub.setPinned(id: lint.id, pinned: false, now: unpinned), "unpin")
        try expectEqual(crew.hub.store.get(id: audit.id)?.eligibleSince, unpinned.timeIntervalSince1970, "the parent clock starts at unpin")
        try expectEqual(crew.hub.store.get(id: lint.id)?.eligibleSince, unpinned.timeIntervalSince1970, "the child clock starts at unpin")
        _ = crew.hub.store.adopt(epoch: 6, now: instant(80_000))
        let restarted = SubagentStore(root: root)
        try expectEqual(restarted.get(id: lint.id)?.pinned, false, "the pin change survived the new store")
        try expectEqual(restarted.get(id: audit.id)?.adoptedEpoch, 6, "handover adopts the live crew")
        try expectEqual(restarted.get(id: lint.id)?.eligibleSince, unpinned.timeIntervalSince1970, "handover does not move the clock")
        _ = restarted.expire(now: instant(21_059))
        try expect(restarted.get(id: audit.id) != nil && restarted.get(id: lint.id) != nil, "still inside the new grace")
        _ = restarted.expire(now: instant(21_060))
        try expect(restarted.tree().isEmpty, "both leave together once the grace ends")
        try expect(restarted.transcript(id: audit.id).contains { $0.result == "Combined." }, "the parent's transcript stayed")
        try expect(restarted.transcript(id: lint.id).contains { $0.result == "Linted." }, "the child's transcript stayed")
        try expect(FileManager.default.fileExists(atPath: auditMarker.path) && FileManager.default.fileExists(atPath: lintMarker.path),
                   "both work folders stayed")
    },

    Check(name: "expiry: interim parents, live children, and folded or claimed child reports stay until the dependency clears") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { request in
            if request.task.hasPrefix("Next") { return "Did next." }
            return "Split.\n[[subagent: grok as Lint]]\nlint\n[[subagent: grok as Fmt]]\nformat"
        }, grok: { _ in "Linted clean." })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        try expectEqual(pilotResults(crew.hub).map(\.kind), [.interim], "Audit's own report is interim")
        _ = crew.hub.store.expire(now: instant(9_000_000_000))
        try expect(crew.hub.store.all().allSatisfy { $0.eligibleSince == nil }, "an interim parent with working children has no clock")
        try expectEqual(crew.hub.store.all().count, 3, "nobody left")

        queue.runNext()
        let lint = try expectNotNilSub(crew.hub.store.node(path: "Audit/Lint"), "Lint")
        try expectEqual(lint.status, .idle, "Lint has finished")
        try expectEqual(crew.hub.store.node(path: "Audit/Fmt")?.status, .working, "Fmt is still working")
        let childQueue = SubagentStore.queueKey(forOrbital: audit.id)
        let claimed = crew.hub.store.claimBatch(queue: childQueue, by: "codex")
        try expectEqual(claimed.results.map(\.name), ["Lint"], "Lint's report was claimed")
        _ = crew.hub.store.expire(now: instant(9_000_000_000))
        try expect(crew.hub.store.get(id: lint.id)?.eligibleSince == nil, "a claimed child report blocks the child")
        try expect(crew.hub.store.get(id: audit.id)?.eligibleSince == nil, "and the parent")
        crew.hub.store.releaseClaims(seat: "codex")
        let folded = crew.hub.handle(reply: "[[subagent: Audit]]\nNext task.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(folded.notices, [], "Audit accepts the follow-up")
        let parent = try expectNotNilSub(crew.hub.store.get(id: audit.id), "Audit is working")
        try expectEqual(parent.status, .working, "the folded report is in the accepted turn")
        try expect(parent.currentTask?.contains("Linted clean.") == true, "the child report was folded in")
        try expect(parent.eligibleSince == nil, "the working parent has no clock")
        let delivered = try expectNotNilSub(crew.hub.store.get(id: lint.id), "Lint stays for its grace")
        try expect(delivered.eligibleSince != nil, "folding the report starts Lint's clock")
        try expect(crew.hub.store.waitingResults(queue: childQueue).isEmpty, "Lint's report is no longer queued")
        _ = crew.hub.store.expire(now: Date(timeInterval: 120, since: Date(timeIntervalSince1970: delivered.eligibleSince ?? 0)))
        try expect(crew.hub.store.get(id: lint.id) == nil, "Lint leaves once its own grace ends")
        try expectEqual(crew.hub.store.get(id: audit.id)?.status, .working, "Audit stays while that turn is open")
        try expectEqual(crew.hub.store.node(path: "Audit/Fmt")?.status, .working, "Fmt is still a live dependency")
        try expect(crew.hub.store.transcript(id: lint.id).contains { $0.result == "Linted clean." }, "Lint's transcript stayed")
        try expect(crew.hub.store.retired(id: lint.id)?.latestOutcome?.text == "Linted clean.", "Lint's outcome stayed")
        try expect(FileManager.default.fileExists(atPath: crew.hub.store.workFolder(id: lint.id).path), "Lint's work folder stayed")
    },

    Check(name: "expiry: restart retires only an eligible crew, and handover does not bring it back") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { _ in "Parked." })
        _ = crew.hub.handle(reply: "[[subagent: codex as Note]]\nNote it.", caller: asPilot, callerPolicy: subagentsOn)
        _ = crew.hub.handle(reply: "[[subagent: codex as Hold]]\nHold.", caller: asPilot, callerPolicy: subagentsOn)
        _ = crew.hub.handle(reply: "[[subagent: codex as Solo]]\nWork.", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        queue.runNext()
        let note = try expectNotNilSub(crew.hub.store.node(path: "Note"), "Note")
        let hold = try expectNotNilSub(crew.hub.store.node(path: "Hold"), "Hold")
        let solo = try expectNotNilSub(crew.hub.store.node(path: "Solo"), "Solo")
        try expectEqual(solo.status, .working, "Solo is still working at quit")
        let marker = try keepWorkMarker(crew.hub.store, id: note.id)
        let batch = crew.hub.claimBatch(by: "claude")
        crew.hub.acknowledge(batch, now: instant(1_000))
        try expectEqual(crew.hub.store.get(id: note.id)?.eligibleSince, 1_000, "Note's clock started")
        try expect(crew.hub.setPinned(id: hold.id, pinned: true, now: instant(1_000)), "Hold is pinned")
        try expect(crew.hub.store.get(id: hold.id)?.eligibleSince == nil, "pinning clears Hold's clock")

        let restarted = SubagentStore(root: root)
        restarted.recoverInterrupted(now: instant(1_060))
        try expect(restarted.get(id: note.id) == nil, "Note's grace elapsed while the app was down")
        try expectEqual(restarted.retired(id: note.id)?.latestOutcome?.text, "Parked.", "Note's outcome survived recovery")
        try expect(restarted.transcript(id: note.id).contains { $0.result == "Parked." }, "Note's transcript survived recovery")
        try expectEqual(try String(contentsOf: marker), "kept", "Note's work folder survived recovery")
        try expectEqual(restarted.get(id: hold.id)?.pinned, true, "the pin survived restart")
        try expectEqual(restarted.get(id: solo.id)?.status, .failed, "interrupted work stays failed")
        try expect(restarted.get(id: solo.id)?.eligibleSince == nil, "a failure still has no clock")
        _ = restarted.adopt(epoch: 9, now: instant(50_000))
        try expectEqual(restarted.get(id: hold.id)?.adoptedEpoch, 9, "the pinned agent is adopted")
        try expect(restarted.retired(id: note.id) != nil, "handover does not restore an expired agent")
        try expect(restarted.tree().map(\.agent.name).sorted() == ["Hold", "Solo"], "only the live crew is handed over")
        _ = restarted.expire(now: instant(99_000))
        try expect(restarted.get(id: hold.id)?.pinned == true, "a pinned agent still does not expire")
        try expectEqual(restarted.get(id: solo.id)?.status, .failed, "a failed agent still does not expire")
    },

    Check(name: "expiry: accepting work and expiring the same agent cannot interleave") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { _ in "Done." })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nReview.", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit")
        let batch = crew.hub.claimBatch(by: "claude")
        let started = Date().addingTimeInterval(-30)
        crew.hub.acknowledge(batch, now: started)
        try expectEqual(crew.hub.store.get(id: audit.id)?.eligibleSince, started.timeIntervalSince1970, "thirty seconds into the grace")

        let notes = NSLock()
        var notices: [String] = []
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            if index == 0 {
                _ = crew.hub.store.expire(now: Date().addingTimeInterval(120))
            } else {
                let reply = crew.hub.handle(reply: "[[subagent: Audit]]\nMore.", caller: asPilot, callerPolicy: subagentsOn)
                notes.lock(); notices = reply.notices; notes.unlock()
            }
        }
        let live = crew.hub.store.get(id: audit.id)
        let retired = crew.hub.store.retired(id: audit.id)
        try expect((live == nil) != (retired == nil), "it is either still live or retired, never both")
        if let live {
            try expectEqual(live.status, .working, "the follow-up won the lock")
            try expect(live.eligibleSince == nil, "working cleared the clock")
            try expect(notices.isEmpty, "the follow-up was accepted")
            try expect(queue.count == 1, "the new turn is waiting to run")
        } else {
            try expect(notices.contains { $0.contains("no open orbital") }, "expiry won the lock, so the follow-up was refused")
            try expectEqual(retired?.latestOutcome?.text, "Done.", "expiry still kept the outcome")
            try expect(crew.hub.store.transcript(id: audit.id).contains { $0.result == "Done." }, "and the transcript")
        }
    },

    Check(name: "memory notes: close preserves report metadata while deleting conversations") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { _ in "Verified.\nPASSED" })
        let task = CommsTask(id: "build-check", title: "Verify build", detail: "", holder: Seats.pilot,
                             status: .doing, updated: "")
        try CommsTaskStore(root: root).save([task])
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nTask ID: build-check",
                            caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        let audit = try expectNotNilSub(crew.hub.store.node(path: "Audit"), "Audit finished the first brief")
        _ = crew.hub.handle(reply: "[[subagent: Audit]]\nTask ID: build-check",
                            caller: asPilot, callerPolicy: subagentsOn)
        crew.hub.close(id: audit.id)
        let restarted = SubagentStore(root: root)
        let runs = restarted.memoryRuns(tasks: []).sorted { $0.started < $1.started }
        try expectEqual(runs.count, 2, "both briefs remain attributable")
        try expect(runs.allSatisfy { $0.closed && $0.taskID == task.id }, "closure and board ID survive reopening the store")
        try expectEqual(runs.first?.report, .passed, "the older report remains recorded")
        try expect(runs.last?.endedWithoutReport == true, "the earlier report does not cover the unfinished follow-up")
        try expect(restarted.transcript(id: audit.id).isEmpty, "conversation is still deleted")
    },

    Check(name: "orbitals: a successful launch moves the linked To do task to Doing") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try makeCrew(root: root, queue: queue, codex: { _ in "Verified.\nPASSED" })
        let store = CommsTaskStore(root: root)
        let todo = CommsTask(id: "t-todo", title: "Patch parser", detail: "", holder: Seats.pilot,
                             status: .todo, updated: "before")
        let doing = CommsTask(id: "t-doing", title: "Already running", detail: "", holder: Seats.pilot,
                              status: .doing, updated: "before")
        let scoutTodo = CommsTask(id: "t-scout", title: "Check build", detail: "", holder: Seats.pilot,
                                  status: .todo, updated: "before")
        var linkedScout = scoutTodo
        linkedScout.allocations = ["Scout: check the build"]
        try store.save([todo, doing, linkedScout])

        // Explicit Task ID link: the launch is recorded and the board moves at once, before
        // the turn even runs.
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nTask ID: t-todo",
                            caller: asPilot, callerPolicy: subagentsOn)
        var board = store.load()
        try expectEqual(board.first(where: { $0.id == todo.id })?.status, .doing,
                        "the linked To do task moves to Doing at launch")
        try expect(board.first(where: { $0.id == todo.id })?.updated != "before",
                   "the launch is stamped on the assignment")
        try expectEqual(board.first(where: { $0.id == doing.id }), doing,
                        "a task already Doing is untouched")
        try expectEqual(board.first(where: { $0.id == scoutTodo.id })?.status, .todo,
                        "a task with no link to this launch is untouched")

        // Allocation link: the crew path in the task's allocations resolves the task.
        _ = crew.hub.handle(reply: "[[subagent: grok as Scout]]\nCheck the build.",
                            caller: asPilot, callerPolicy: subagentsOn)
        board = store.load()
        try expectEqual(board.first(where: { $0.id == scoutTodo.id })?.status, .doing,
                        "the allocation link also starts the task")
        try expectEqual(board.first(where: { $0.id == todo.id })?.status, .doing,
                        "the earlier launch's move stands")
    },
]

// MARK: - RUN-05 delegation bounds on the crew path

private func boundedCrew(root: URL, bounds: DelegationBounds, budget: OrbitBudget = OrbitBudget(),
                         queue: WorkQueue? = nil,
                         codex: @escaping (SubagentTurnRequest) -> String = { "\($0.name) did it.\nPASSED" },
                         grok: @escaping (SubagentTurnRequest) -> String = { "\($0.name) did it.\nPASSED" })
    throws -> (hub: SubagentHub, codex: TreeExecutor, grok: TreeExecutor) {
    for seat in ["claude", "codex", "grok"] { try AgentToolStore(root: root).save(subagentsOn, seat: seat) }
    let hub = SubagentHub(root: root, budget: budget, bounds: bounds,
                          schedule: queue.map { q in { q.add($0) } } ?? { $0() })
    let codexExecutor = TreeExecutor(seat: "codex", answer: codex)
    let grokExecutor = TreeExecutor(seat: "grok", answer: grok)
    hub.register(codexExecutor)
    hub.register(grokExecutor)
    return (hub, codexExecutor, grokExecutor)
}

private func limits(depth: Int = 2, turns: Int = 50, tasks: Int = 100, concurrent: Int = 15,
                    feedback: Int = 8) throws -> DelegationBounds {
    guard let bounds = DelegationBounds(maxDepth: depth, maxTurnsPerAgent: turns, maxTasksPerTree: tasks,
                                        maxConcurrent: concurrent, maxFeedbackRounds: feedback) else {
        throw CheckFailure(message: "fixture bounds are out of range")
    }
    return bounds
}

private let roomyBudget = OrbitBudget(maxOrbitals: 20, maxSuborbitalsPerOrbital: 10, maxSuborbitalsTotal: 50)

private let delegationBoundChecks: [Check] = [

    Check(name: "RUN-05: a start past the configured depth is refused on the crew path") {
        for (depth, expected) in [(1, 0), (2, 1)] {
            let root = subagentTempRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let crew = try boundedCrew(root: root, bounds: try limits(depth: depth), codex: { request in
                request.task.hasPrefix(Subagents.wakeTaskHeader) ? "Combined.\nPASSED" : "[[subagent: grok as Lint]]\nLint it."
            })
            _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nAudit it.", caller: asPilot, callerPolicy: subagentsOn)
            let orbitalText = crew.hub.store.transcript(id: crew.hub.store.orbitals()[0].id).first?.result ?? ""
            try expectEqual(crew.hub.store.counts().suborbitals, expected, "max depth \(depth) opens \(expected) suborbital(s)")
            try expectEqual(crew.grok.requests.count, expected, "max depth \(depth) runs \(expected) suborbital turn(s)")
            if depth == 1 {
                try expect(orbitalText.contains("deeper than the crew allows"), "the orbital is told why: \(orbitalText)")
            }
        }
    },

    Check(name: "RUN-05: an exhausted turn budget refuses a follow-up and a child start") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let crew = try boundedCrew(root: root, bounds: try limits(turns: 2))
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nFirst.", caller: asPilot, callerPolicy: subagentsOn)
        let second = crew.hub.handle(reply: "[[subagent: Audit]]\nSecond.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(second.notices, [], "turn 2 of 2 is admitted")
        let third = crew.hub.handle(reply: "[[subagent: Audit]]\nThird.", caller: asPilot, callerPolicy: subagentsOn)
        try expect(third.notices.contains { $0.contains("turn budget is spent (2 of 2") }, "turn 3 is refused: \(third.notices)")
        try expectEqual(crew.codex.requests.count, 2, "only two orbital turns ran")

        // An orbital in its last budgeted turn cannot start a child: the child's report would need one more.
        let root2 = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root2) }
        let last = try boundedCrew(root: root2, bounds: try limits(turns: 1),
                                   codex: { _ in "[[subagent: grok as Lint]]\nLint it." })
        _ = last.hub.handle(reply: "[[subagent: codex as Audit]]\nAudit it.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(last.hub.store.counts().suborbitals, 0, "no suborbital past the orbital's turn budget")
        try expectEqual(last.grok.requests.count, 0, "no suborbital turn ran")
    },

    Check(name: "RUN-05: an exhausted task budget refuses a start in that tree") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try boundedCrew(root: root, bounds: try limits(tasks: 2), budget: roomyBudget, queue: queue,
                                   codex: { request in
            request.task.hasPrefix(Subagents.wakeTaskHeader) ? "Combined.\nPASSED"
                : "[[subagent: grok as One]]\nFirst.\n[[subagent: grok as Two]]\nSecond."
        })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nAudit it.", caller: asPilot, callerPolicy: subagentsOn)
        queue.runNext()
        let orbital = crew.hub.store.orbitals()[0]
        try expectEqual(crew.hub.store.children(of: orbital.id).map(\.name), ["One"], "task 2 of 2 is admitted, task 3 is not")
        let result = crew.hub.store.transcript(id: orbital.id).first?.result ?? ""
        try expect(result.contains("task budget is spent (2 of 2"), "the orbital is told why: \(result)")
        queue.runAll()
        // A new tree has its own budget: the pilot can still start another orbital.
        let fresh = crew.hub.handle(reply: "[[subagent: grok as Scout]]\nLook.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(fresh.notices, [], "another tree starts with its own task budget")
    },

    Check(name: "RUN-05: a start past the concurrency limit is refused until one finishes") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try boundedCrew(root: root, bounds: try limits(concurrent: 2), queue: queue)
        let both = crew.hub.handle(reply: "[[subagent: codex as A]]\nOne.\n[[subagent: codex as B]]\nTwo.\n[[subagent: grok as C]]\nThree.",
                                   caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(crew.hub.store.orbitals().map(\.name).sorted(), ["A", "B"], "two start, the third is refused")
        try expect(both.notices.contains { $0.contains("2 agents are working and the most at once is 2") }, "\(both.notices)")
        queue.runAll()
        let later = crew.hub.handle(reply: "[[subagent: grok as C]]\nThree.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(later.notices, [], "after they finish, the start is admitted")
        queue.runAll()
        try expectEqual(crew.grok.requests.count, 1, "C ran once, after the slot freed")
    },

    Check(name: "RUN-05: an orbital that keeps feeding itself suborbital results is stopped") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        // Every orbital turn, including every wake, starts one more suborbital: an unbounded loop.
        var started = 0
        let crew = try boundedCrew(root: root, bounds: try limits(feedback: 3), budget: roomyBudget,
                                   codex: { _ in started += 1; return "[[subagent: grok as Loop\(started)]]\nCheck once more." })
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nAudit it.", caller: asPilot, callerPolicy: subagentsOn)
        let orbital = crew.hub.store.orbitals()[0]
        let wakes = crew.hub.store.transcript(id: orbital.id).filter { $0.task.hasPrefix(Subagents.wakeTaskHeader) }
        try expectEqual(wakes.count, 3, "three feedback rounds, then the loop ends")
        try expectEqual(crew.grok.requests.count, 3, "the third round could not start a fourth suborbital")
        let last = crew.hub.store.transcript(id: orbital.id).last?.result ?? ""
        try expect(last.contains("woken by its suborbitals 3 times in a row"), "the orbital is told why: \(last)")
        try expect(crew.hub.store.get(id: orbital.id)?.status != .working, "the orbital is at rest")
        // A pilot task resets the count.
        let again = crew.hub.handle(reply: "[[subagent: Audit]]\nOne more pass.", caller: asPilot, callerPolicy: subagentsOn)
        try expectEqual(again.notices, [], "the pilot may still give the orbital work")
        try expectEqual(crew.grok.requests.count, 6, "a pilot task starts a fresh, still bounded, round of feedback")
    },

    Check(name: "RUN-05: a pilot switch keeps an explicitly held task and the crew's requesters") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WorkQueue()
        let crew = try boundedCrew(root: root, bounds: .standard, queue: queue)
        let board = [
            CommsTask(id: "held-claude", title: "Claude's", detail: "", holder: "claude", status: .doing, updated: "a"),
            CommsTask(id: "held-owner", title: "Owner's", detail: "", holder: Seats.owner, status: .todo, updated: "a"),
            CommsTask(id: "held-codex", title: "Codex's", detail: "", holder: "codex", status: .doing, updated: "a"),
            CommsTask(id: "held-role", title: "Pilot's", detail: "", holder: Seats.pilot, status: .todo, updated: "a"),
            CommsTask(id: "unheld", title: "Nobody's", detail: "", holder: " ", status: .todo, updated: "a"),
        ]
        try CommsTaskStore(root: root).save(board)
        _ = crew.hub.handle(reply: "[[subagent: codex as Audit]]\nAudit it.", caller: asPilot, callerPolicy: subagentsOn)
        let counts = crew.hub.switchPilot(to: "grok", epoch: 7)
        try expectEqual(counts, SubagentTreeCounts(orbitals: 1, suborbitals: 0), "the new pilot adopts the crew")
        let after = CommsTaskStore(root: root).load()
        try expectEqual(DelegationOwnership.droppedHolders(before: board, after: after), [], "no explicit holder was dropped")
        try expectEqual(after.map(\.holder), ["claude", Seats.owner, "codex", Seats.pilot, Seats.pilot],
                        "held tasks keep their holder; only the unheld one goes to the pilot role")
        let audit = crew.hub.store.orbitals()[0]
        try expectEqual(audit.requestedBy, "claude", "the working orbital keeps the seat that gave its task")
        try expectEqual(audit.adoptedEpoch, 7, "under the new epoch")
        let busy = crew.hub.handle(reply: "[[subagent: Audit]]\nTake this over.", caller: .pilot(seat: "grok"), callerPolicy: subagentsOn)
        try expect(busy.notices.contains { $0.contains("still working") }, "the new pilot cannot take the task in progress")
        try expectEqual(crew.hub.store.orbitals()[0].requestedBy, "claude", "still Claude's")
        queue.runAll()
    },
]

//
//  SubagentChecks.swift
//  CommsDeckSelfTest
//
//  Sub-agents: parsing the blocks, the tool limits, the per-reply limit, the switch on
//  both sides, the run records for the sidebar, and a whole Claude turn against a fake CLI.
//

import CommsDeckCore
import Foundation

private func subagentTempRoot() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-subagent-\(UUID().uuidString)", isDirectory: true)
}

/// Answers every task with a fixed text, and remembers what it was given.
private final class FakeExecutor: SubagentExecutor, @unchecked Sendable {
    let seatID: String
    private let lock = NSLock()
    private(set) var tasks: [(task: String, caller: String, policy: AgentToolPolicy)] = []
    private(set) var workspaces: [(path: URL, existed: Bool, empty: Bool)] = []
    var fails = false

    init(seat: String) { self.seatID = seat }

    func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL) -> Result<String, SubagentFailure> {
        var isDirectory: ObjCBool = false
        let existed = FileManager.default.fileExists(atPath: workspace.path, isDirectory: &isDirectory) && isDirectory.boolValue
        let empty = ((try? FileManager.default.contentsOfDirectory(atPath: workspace.path)) ?? ["x"]).isEmpty
        lock.lock(); tasks.append((task, caller, policy)); workspaces.append((workspace, existed, empty)); lock.unlock()
        try? "scratch".write(to: workspace.appendingPathComponent("made.txt"), atomically: true, encoding: .utf8)
        return fails ? .failure(SubagentFailure("broke")) : .success("\(seatID) did: \(task)")
    }
}

let subagentChecks: [Check] = [

    Check(name: "sub-agents: blocks are taken out of the reply, and notes to agents stay") {
        let text = """
        Working on it.
        [[subagent: Codex]]
        Review the diff.
        [[to: grok]]
        FYI the build is green.
        [[subagent: claude]]
        Count the files.
        """
        let extracted = Subagents.extract(from: text)
        try expectEqual(extracted.calls, [
            SubagentCall(target: "codex", task: "Review the diff."),
            SubagentCall(target: "claude", task: "Count the files."),
        ], "two calls, in order, seat ids lowercased")
        try expect(extracted.text.contains("Working on it."), "reply kept")
        try expect(extracted.text.contains("[[to: grok]]\nFYI the build is green."), "note to Grok kept whole")
        try expect(!extracted.text.contains("subagent"), "no sub-agent tags left")
        try expectEqual(Subagents.extract(from: "plain").calls, [], "no blocks, no calls")
        try expectEqual(Subagents.extract(from: "x\n[[subagent: codex]]\n   ").calls, [], "an empty task is dropped")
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
        try expect(!both.isEnabled(.readFiles), "no files: the target has them off")
        try expect(!both.grantsShell, "no shell")
        try expect(!both.isEnabled(.remember), "never memory")
        try expect(!both.isEnabled(.subagents), "never sub-agents: one level only")

        target.set(.administrator, to: true)
        try expect(Subagents.policy(caller: caller, target: target).isOn(.administrator), "files when both have them")
        try expect(!Subagents.policy(caller: .allOff, target: target).allowsAnyTool, "a caller with nothing lends nothing")
    },

    Check(name: "sub-agents: results go back to the caller, the target's switch counts, and three a reply is the limit") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = AgentToolStore(root: root)
        var on = AgentToolPolicy.allOff
        on.set(AgentCapability.subagents, to: true)
        try tools.save(on, seat: "codex")
        try tools.save(on, seat: "claude")
        let hub = SubagentHub(root: root)
        let codex = FakeExecutor(seat: "codex")
        let grok = FakeExecutor(seat: "grok")
        hub.register(codex)
        hub.register(grok)

        var asked: [String] = []
        let first = """
        Let me check.
        [[subagent: codex]]
        one
        [[subagent: grok]]
        two
        """
        let final = Subagents.resolve(reply: first, caller: "claude", callerPolicy: on, hub: hub) { message in
            asked.append(message)
            return asked.count == 1 ? "[[subagent: codex]]\nthree\n[[subagent: codex]]\nfour" : "All done."
        }
        try expectEqual(final, "All done.", "the caller's last answer is the reply")
        try expectEqual(codex.tasks.map(\.task), ["one", "three"], "Codex ran its tasks; the fourth was over the limit")
        try expectEqual(codex.tasks.first?.caller, "claude", "the caller is passed on")
        try expectEqual(grok.tasks.count, 0, "Grok has the switch off, so it never ran")
        try expect(asked[0].contains("codex did: one"), "Codex's result reached the caller")
        try expect(asked[0].contains("Grok has the Sub-agents switch off"), "the caller hears why Grok did not run")
        try expect(asked[0].contains("1 more sub-agent"), "one call left after two")
        try expect(asked[1].contains("Not run: the limit is 3"), "the fourth is refused")
        try expect(asked[1].contains("cannot start more sub-agents"), "and none are left")

        for workspace in codex.workspaces {
            try expect(workspace.existed && workspace.empty, "each sub-agent starts in an empty folder of its own")
            try expect(workspace.path.path.hasPrefix(root.appendingPathComponent("agents/subagent-runs").path), "under agents/subagent-runs")
            try expect(!FileManager.default.fileExists(atPath: workspace.path.path), "removed when the run ends")
        }
        try expect(Set(codex.workspaces.map(\.path)).count == 2, "a different folder for each run")

        let runs = SubagentRunStore(root: root).visibleRuns()
        try expectEqual(runs.map(\.target), ["codex", "codex"], "both Codex runs recorded")
        try expect(runs.allSatisfy { $0.parent == "claude" && $0.status == .succeeded }, "under Claude, finished")
    },

    Check(name: "sub-agents: nothing runs with the caller's switch off, and a failed caller still posts the results") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = SubagentHub(root: root)
        let codex = FakeExecutor(seat: "codex")
        hub.register(codex)
        var on = AgentToolPolicy.allOff
        on.set(AgentCapability.subagents, to: true)
        try AgentToolStore(root: root).save(on, seat: "codex")

        let text = "Hi\n[[subagent: codex]]\ntask"
        let off = Subagents.resolve(reply: text, caller: "grok", callerPolicy: .allOff, hub: hub) { _ in "never" }
        try expectEqual(off, text, "the reply is left as it was")
        try expectEqual(codex.tasks.count, 0, "nothing ran")

        codex.fails = true
        let fallback = Subagents.resolve(reply: text, caller: "grok", callerPolicy: on, hub: hub) { _ in nil }
        try expect(fallback.hasPrefix("Hi"), "the caller's words are kept")
        try expect(fallback.contains("Failed: broke"), "with the failed result")
        try expectEqual(SubagentRunStore(root: root).visibleRuns().first?.status, .failed, "recorded as failed")
    },

    Check(name: "sub-agents: finished runs leave the sidebar after a while, and a stuck run shows as failed") {
        let root = subagentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SubagentRunStore(root: root)
        let start = Date(timeIntervalSince1970: 1_000_000)
        var done = store.start(parent: "claude", target: "codex", task: "first line\nsecond line", now: start)
        try expectEqual(done.task, "first line", "only the first line of the task")
        var finished = done
        finished.status = .succeeded
        finished.finished = start.timeIntervalSince1970 + 5
        store.save(finished)
        done = finished
        _ = store.start(parent: "codex", target: "grok", task: "stuck", now: start)

        let soon = store.visibleRuns(now: start.addingTimeInterval(60))
        try expectEqual(soon.count, 2, "both shown a minute later")
        let later = store.visibleRuns(now: start.addingTimeInterval(3 * 60 * 60))
        try expectEqual(later.map(\.target), ["grok"], "the finished run is pruned; the stuck one is now failed")
        try expectEqual(later.first?.status, .failed, "marked failed")
        try expect(AgentSandbox.protectedAppFolders.contains(SubagentRunStore.folderName), "blocked for agents")
        try expect(AppReset.removedItems.contains(SubagentRunStore.folderName), "cleared by Start over")
    },

    Check(name: "sub-agents: the briefing explains them only when the switch is on, and a sub-agent is told its limits") {
        var on = AgentToolPolicy.allOff
        on.set(AgentCapability.subagents, to: true)
        let with = AgentBriefing(seat: "claude", otherAgents: [], policy: on, workspacePath: "/w").statusBlock()
        try expect(with.contains("[[subagent: codex]]"), "how to start one")
        try expect(with.contains("Start sub-agents: ON"), "the switch is listed")
        let without = AgentBriefing(seat: "claude", otherAgents: [], policy: .allOff, workspacePath: "/w").statusBlock()
        try expect(!without.contains("[[subagent:"), "nothing about it when off")

        let briefing = AgentBriefing(seat: "codex", otherAgents: [], policy: .allOff, workspacePath: "/w")
        let rules = briefing.subagentRules(caller: "claude")
        try expect(rules.contains("sub-agent for Claude"), "who it works for")
        try expect(rules.contains("cannot message other agents or start sub-agents"), "its limits")
        let prompt = briefing.subagentPrompt(task: "TASK_MARKER", caller: "claude")
        try expect(prompt.contains("Your tools right now:") && prompt.contains("TASK_MARKER"), "tools, then the task")
    },

    Check(name: "sub-agents: a Claude turn runs a Claude sub-agent fresh, then resumes itself with the result") {
        let root = subagentTempRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("claude")
        let session = "22222222-2222-2222-2222-222222222222"
        let script = """
        #!/bin/sh
        dir=$(dirname "$0")
        input=$(cat)
        { printf 'CALL\\n'; for arg in "$@"; do printf '%s\\n' "$arg"; done; printf 'PROMPT\\n%s\\nEND\\n' "$input"; } >> "$dir/calls.log"
        case "$input" in
          *"[Comms Deck sub-agent task]"*) answer="SUB_RESULT 42" ;;
          *"Your sub-agents have finished"*) answer="FINAL_REPLY" ;;
          *) answer="Asking a helper.\\n[[subagent: claude]]\\nCount the files." ;;
        esac
        printf '{"type":"result","subtype":"success","is_error":false,"result":"%s","session_id":"\(session)"}\\n' "$answer"
        """
        try expect(FileManager.default.createFile(
            atPath: executable.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]
        ), "create the fake Claude Code executable")

        let mailbox = Mailbox(root: root)
        var on = AgentToolPolicy.allOff
        on.set(AgentCapability.subagents, to: true)
        try AgentToolStore(root: root).save(on, seat: "claude")
        let dispatcher = ClaudeDispatcher(
            mailbox: mailbox,
            cli: ClaudeCLI(home: root.appendingPathComponent("config/claude"), executableURL: executable)
        )
        let hub = SubagentHub(root: root)
        hub.register(dispatcher)
        dispatcher.subagentHub = hub

        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "How many files?")
        try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "replied")
        let reply = mailbox.timeline().last(where: { $0.from == "claude" })
        try expectEqual(reply?.text, "FINAL_REPLY", "the reply written after the results")

        let calls = try String(contentsOf: root.appendingPathComponent("calls.log"), encoding: .utf8)
            .components(separatedBy: "CALL\n").filter { !$0.isEmpty }
        try expectEqual(calls.count, 3, "the turn, the sub-agent, then the caller again")
        try expect(calls[1].contains("[Comms Deck sub-agent task]") && !calls[1].contains("--resume"), "the sub-agent starts fresh")
        try expect(calls[1].contains("--no-session-persistence"), "and Claude Code keeps no session for it")
        try expect(!calls[0].contains("--no-session-persistence") && !calls[2].contains("--no-session-persistence"), "the caller's own turns are kept")
        try expect(calls[1].contains("sub-agent for Claude"), "with sub-agent rules")
        try expect(calls[2].contains("--resume\n\(session)"), "the caller resumes its conversation")
        try expect(calls[2].contains("SUB_RESULT 42"), "with the sub-agent's result")
        try expectEqual(ClaudeSessionStore(root: root).load() ?? "", session, "the caller's conversation is saved")
        let runs = SubagentRunStore(root: root).visibleRuns()
        try expectEqual(runs.count, 1, "one run recorded")
        try expect(runs.first?.parent == "claude" && runs.first?.target == "claude" && runs.first?.status == .succeeded,
                   "a Claude sub-agent of Claude, finished")
    },

    Check(name: "sub-agents: a Codex sub-agent turn is ephemeral; a normal Codex turn is not") {
        let base = CodexTurnRequest(prompt: "p", rules: "r", threadID: nil, workspace: URL(fileURLWithPath: "/w"), policy: .allOff)
        try expect(!base.cliArguments().contains("--ephemeral"), "normal turn saved")
        var sub = base
        sub.ephemeral = true
        let arguments = sub.cliArguments()
        try expect(arguments.contains("--ephemeral"), "sub-agent turn not saved")
        let flag = arguments.firstIndex(of: "--ephemeral") ?? Int.max
        try expect(arguments.first == "exec" && flag < (arguments.firstIndex(of: "-c") ?? Int.max), "an option of exec, before the overrides")
        try expectEqual(arguments.last, "p", "the prompt stays last")
    },
]

//
//  DispatchChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the tool switches, the agent briefing, the turn parser, and the
//  dispatcher that turns notes into Grok replies. A shell script stands in for the
//  real `grok`, records what it was given, and prints realistic streaming output.
//

import CommsDeckCore
import Foundation

// MARK: - Fake CLI for turns

/// A temporary Grok home whose `bin/grok` answers turns the way the real one prints them.
///
/// It writes its arguments (separated by NUL) to `last-args`, counts calls in `calls`,
/// and behaves according to the word in `mode`: empty for a normal answer, `fail` for a
/// crash that prints a sign-in link, `resumefail` to refuse `-r`, `silent` for no text,
/// `stream` to show a tool step and then pause before the reply.
struct FakeTurnGrok {
    let home: URL
    let cli: GrokCLI

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-faketurn-\(UUID().uuidString)", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        printf '%s\\0' "$@" > "$GROK_HOME/last-args"
        echo "$GROK_MEMORY/$GROK_WORKFLOWS" > "$GROK_HOME/last-env"
        echo called >> "$GROK_HOME/calls"
        MODE=$(cat "$GROK_HOME/mode" 2>/dev/null)
        prev=""; SID=""
        for a in "$@"; do
          if [ "$prev" = "-s" ] || [ "$prev" = "-r" ]; then SID="$a"; fi
          if [ "$MODE" = "resumefail" ] && [ "$a" = "-r" ]; then
            echo "error: session not found" >&2; exit 1
          fi
          prev="$a"
        done
        if [ "$MODE" = "stream" ]; then
          echo '{"type":"thought","data":"Checking the file"}'
          echo '{"type":"tool_call","toolName":"read_file","rawInput":{"target_file":"/x/hello.txt"}}'
          sleep 1.2
          echo '{"type":"tool_call_update","status":"completed"}'
          echo '{"type":"text","data":"Done."}'
          echo '{"type":"end","stopReason":"end_turn","sessionId":"'"$SID"'"}'
          exit 0
        fi
        if [ "$MODE" = "fail" ]; then
          echo "error: sign in again at https://example.com/login?challenge=secret123 please" >&2
          exit 1
        fi
        if [ "$MODE" = "custom" ]; then
          cat "$GROK_HOME/reply"
          exit 0
        fi
        if [ "$MODE" = "tonote" ]; then
          printf '%s\\n' '{"type":"text","data":"Asking Codex.\\n[[to: codex]]\\nPlease check the row drag."}'
          echo "{\\"type\\":\\"end\\",\\"stopReason\\":\\"end_turn\\",\\"sessionId\\":\\"$SID\\"}"
          exit 0
        fi
        echo '{"type":"available_commands","tools":[]}'
        if [ "$MODE" != "silent" ]; then
          echo '{"type":"text","data":"Let me check. "}'
          echo '{"type":"tool_call","toolName":"read_file"}'
          echo '{"type":"tool_call_update","status":"completed"}'
          echo '{"type":"text","data":"Pong "}'
          echo '{"type":"text","data":"from fake Grok."}'
        fi
        echo "{\\"type\\":\\"end\\",\\"stopReason\\":\\"end_turn\\",\\"sessionId\\":\\"$SID\\"}"
        """
        let executable = bin.appendingPathComponent("grok")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        cli = GrokCLI(home: home)
    }

    func setMode(_ mode: String) throws {
        try mode.write(to: home.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
    }

    func setReply(_ reply: String) throws {
        var data = try JSONEncoder().encode(["type": "text", "data": reply])
        data.append(Data("\n{\"type\":\"end\",\"stopReason\":\"end_turn\"}\n".utf8))
        try data.write(to: home.appendingPathComponent("reply"), options: .atomic)
        try setMode("custom")
    }

    var callCount: Int {
        let text = (try? String(contentsOf: home.appendingPathComponent("calls"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").count
    }

    var lastArguments: [String] {
        let text = (try? String(contentsOf: home.appendingPathComponent("last-args"), encoding: .utf8)) ?? ""
        return text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init).dropLast().map { $0 }
    }

    var lastEnvironment: String {
        ((try? String(contentsOf: home.appendingPathComponent("last-env"), encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: home)
    }
}

/// A stand-in Codex executor so a dispatcher reply can start a sub-agent (and write a
/// flight log entry) without leaving the test process.
private final class RecordingExecutor: SubagentExecutor, @unchecked Sendable {
    let seatID = "codex"

    func runSubagentTurn(_ request: SubagentTurnRequest) -> Result<SubagentTurnOutput, SubagentFailure> {
        runSubagentTurn(task: request.task, caller: request.role.legacyCaller, policy: request.policy,
                        workspace: request.workspace, sessionID: request.sessionID)
    }

    func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL,
                         sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure> {
        .success(SubagentTurnOutput(text: "Checked, nothing local to report.", sessionID: "codex-check"))
    }
}

/// Runs `body` with a fresh mailbox, a fake Grok, and a dispatcher wired to both.
private func withDispatcher(
    _ body: (Mailbox, FakeTurnGrok, GrokDispatcher) throws -> Void
) throws {
    try withTemporaryMailbox { mailbox in
        let fake = try FakeTurnGrok()
        defer { fake.cleanup() }
        let dispatcher = GrokDispatcher(mailbox: mailbox, cli: fake.cli, turnTimeout: 20)
        try body(mailbox, fake, dispatcher)
    }
}

// MARK: - Fake CLIs for the other seats' private-payload checks

/// Each of these records every byte it is handed — arguments, the prompt on stdin, and any
/// rules or prompt file — so a check can assert that a private payload reaches no
/// provider-bound text, whichever seat answers.

/// A fake Claude Code executable (`claude`): arguments recorded, prompt read from stdin.
private struct FakeTurnClaude {
    let home: URL
    let cli: ClaudeCLI

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-faketurn-claude-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let executable = home.appendingPathComponent("claude")
        let script = """
        #!/bin/sh
        dir=$(dirname "$0")
        printf '%s\\0' "$@" > "$dir/last-args"
        echo called >> "$dir/calls"
        /bin/cat > "$dir/last-prompt"
        /usr/bin/printf '%s\\n' '{"type":"result","subtype":"success","is_error":false,"result":"Claude reply."}'
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        cli = ClaudeCLI(home: home.appendingPathComponent("config"), executableURL: executable)
    }

    var callCount: Int {
        let text = (try? String(contentsOf: home.appendingPathComponent("calls"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").count
    }

    var lastArguments: [String] {
        let text = (try? String(contentsOf: home.appendingPathComponent("last-args"), encoding: .utf8)) ?? ""
        return text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init).dropLast().map { $0 }
    }

    var lastPrompt: String {
        (try? String(contentsOf: home.appendingPathComponent("last-prompt"), encoding: .utf8)) ?? ""
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: home)
    }
}

/// A fake `codex exec --json`: the prompt and the developer-instruction rules are CLI
/// arguments, so recording the arguments records everything the provider is given.
private struct FakeTurnCodex {
    let home: URL
    let cli: CodexCLI

    static let threadID = "0196f2a4-1c2b-4d3e-8f40-123456789abc"

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-faketurn-codex-\(UUID().uuidString)", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        printf '%s\\0' "$@" > "$CODEX_HOME/last-args"
        echo called >> "$CODEX_HOME/calls"
        echo '{"type":"thread.started","thread_id":"\(Self.threadID)"}'
        echo '{"type":"turn.started"}'
        echo '{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Pong from fake Codex."}}'
        echo '{"type":"turn.completed","usage":{}}'
        """
        let executable = bin.appendingPathComponent("codex")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        cli = CodexCLI(home: home)
    }

    var callCount: Int {
        let text = (try? String(contentsOf: home.appendingPathComponent("calls"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").count
    }

    var lastArguments: [String] {
        let text = (try? String(contentsOf: home.appendingPathComponent("last-args"), encoding: .utf8)) ?? ""
        return text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init).dropLast().map { $0 }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: home)
    }
}

/// A fake headless `vibe` turn: arguments, the prompt on stdin, and the `--system-prompt-file`.
private struct FakeTurnVibe {
    let home: URL
    let cli: VibeCLI

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-faketurn-vibe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let executable = home.appendingPathComponent("vibe")
        let script = """
        #!/bin/sh
        dir=$(dirname "$0")
        printf '%s\\0' "$@" > "$dir/last-args"
        echo called >> "$dir/calls"
        /bin/cat > "$dir/last-prompt"
        rules=
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --system-prompt-file) rules="$2" ;;
            esac
            shift
        done
        if [ -n "$rules" ]; then /bin/cat "$rules" > "$dir/last-rules"; fi
        printf 'Vibe did the work.\\n'
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        cli = VibeCLI(home: home.appendingPathComponent("home"), executableURL: executable)
    }

    var callCount: Int {
        let text = (try? String(contentsOf: home.appendingPathComponent("calls"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").count
    }

    var lastArguments: [String] {
        let text = (try? String(contentsOf: home.appendingPathComponent("last-args"), encoding: .utf8)) ?? ""
        return text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init).dropLast().map { $0 }
    }

    var lastPrompt: String {
        (try? String(contentsOf: home.appendingPathComponent("last-prompt"), encoding: .utf8)) ?? ""
    }

    var lastRules: String {
        (try? String(contentsOf: home.appendingPathComponent("last-rules"), encoding: .utf8)) ?? ""
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: home)
    }
}

/// A fake `devin` found through `COMMS_DECK_DEVIN_HOME`: arguments, the `--config` file,
/// and the `--prompt-file`, all written into the turn's working folder.
private struct FakeTurnDevin {
    let home: URL
    let cli: DevinCLI

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-faketurn-devin-\(UUID().uuidString)", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        printf '%s\\n' "$@" > ./arguments
        echo called >> ./calls
        config=
        prompt=
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --config) config="$2" ;;
                --prompt-file) prompt="$2" ;;
            esac
            shift
        done
        /bin/cat "$config" > ./config
        /bin/cat "$prompt" > ./prompt
        printf 'Devin did the work.\\nPASSED\\n'
        """
        let executable = bin.appendingPathComponent("devin")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        setenv("COMMS_DECK_DEVIN_HOME", home.path, 1)
        cli = DevinCLI.appOwned()
    }

    /// The turn folder Devin ran in, where the fake left its recordings.
    func turnFolder(root: URL) -> URL {
        root.appendingPathComponent("agents/devin/workspace", isDirectory: true)
    }

    /// How many turns the fake ran in the turn folder under `root`; no calls file means none.
    func callCount(root: URL) -> Int {
        let calls = turnFolder(root: root).appendingPathComponent("calls")
        let text = (try? String(contentsOf: calls, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").count
    }

    func read(_ file: String, in folder: URL) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
    }

    func cleanup() {
        unsetenv("COMMS_DECK_DEVIN_HOME")
        try? FileManager.default.removeItem(at: home)
    }
}

/// The value that follows `flag` in `arguments`, if any.
private func value(after flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

/// Every value that follows each occurrence of `flag`.
private func values(of flag: String, in arguments: [String]) -> [String] {
    arguments.indices.compactMap { index in
        arguments[index] == flag && index + 1 < arguments.count ? arguments[index + 1] : nil
    }
}

// MARK: - Checks

let dispatchChecks: [Check] = [

    // MARK: Tool switches

    Check(name: "dispatch: normal and delegated turns read the current Tasks board") {
        try withDispatcher { mailbox, fake, dispatcher in
            let store = CommsTaskStore(root: mailbox.root)
            let task = CommsTask(id: "t1", title: "Verify the patch", detail: "Omitted board detail",
                                 holder: Seats.owner, status: .todo, updated: "a")
            try store.save([task])
            _ = try mailbox.send(from: Seats.owner, to: GrokDispatcher.seat, text: "Check progress")
            _ = dispatcher.processInbox()
            let normal = value(after: "-p", in: fake.lastArguments) ?? ""
            try expect(normal.contains("Current Tasks board (read-only)"), "board is in the prompt")
            try expect(normal.contains("To do · \"Verify the patch\" · Held by \"Owner\""), "current task")
            try expect(!normal.contains(task.detail) && !normal.contains(store.fileURL.path), "only board summary")
            try expect(!(value(after: "--rules", in: fake.lastArguments) ?? "").contains(task.title), "turn-only context")

            let updated = CommsTaskBoard.setting(.doing, of: task.id, in: [task], updated: "b")
            try store.save(CommsTaskBoard.assigning("retired-seat", to: task.id, in: updated, updated: "c"))
            let scratch = mailbox.root.appendingPathComponent("scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            _ = try dispatcher.runSubagentTurn(task: "Check again", caller: "codex", policy: .allOff,
                                               workspace: scratch, sessionID: nil).get()
            let delegated = value(after: "-p", in: fake.lastArguments) ?? ""
            try expect(delegated.contains("Doing · \"Verify the patch\" · Held by \"Retired-Seat\""), "fresh status and holder")
            try expect(!delegated.contains("To do ·") && !delegated.contains(task.detail), "only fresh summary")
        }
    },

    Check(name: "dispatch: Pilot tracks progress and archives verified tasks") {
        try withDispatcher { mailbox, fake, dispatcher in
            // Tasks updates are model-directed file.write (SEC-07), so the Pilot seat needs Administrator Mode (Edit files).
            try AgentToolStore(root: mailbox.root).save(AgentToolPolicy(enabled: AgentSwitch.administrator.capabilities), seat: GrokDispatcher.seat)
            let pilot = PilotStore(root: mailbox.root)
            let tree = SubagentTreeCounts(orbitals: 0, suborbitals: 0)
            let board = CommsTaskStore(root: mailbox.root)
            pilot.choose(GrokDispatcher.seat, reason: "owner", tree: tree)
            _ = try mailbox.send(from: Seats.owner, to: Seats.pilot, text: "Verify the patch")
            try fake.setReply("""
            Audit is working.
            [[task: {"id":"patch","title":"Verify patch","detail":"Check build","status":"doing","allocations":["Audit: build"],"blockers":"SDK","nextStep":"Review build"}]]
            """)
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "Pilot replies")
            try expectEqual(mailbox.timeline().last?.text, "Audit is working.", "directive is removed")
            try expectEqual(board.load().first?.allocations, ["Audit: build"], "allocation saved")
            try expectEqual(board.load().first?.holder, Seats.pilot, "the role owns the task")

            pilot.choose("codex", reason: "handover", tree: tree)
            pilot.choose(GrokDispatcher.seat, reason: "handover", tree: tree)
            try fake.setReply("""
            Build verified.
            [[task: {"id":"patch","status":"done"}]]
            [[task: {"id":"patch","status":"done","outcome":"Build passed","blockers":"","nextStep":""}]]
            """)
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "handover updates the board")
            let prompt = value(after: "-p", in: fake.lastArguments) ?? ""
            for field in ["Check build", "Audit: build", "SDK", "Review build", "ID \"patch\""] {
                try expect(prompt.contains(field), "handover prompt includes \(field)")
            }
            try expectEqual(board.load().count, 1, "same project updated")
            try expectEqual(board.load().first?.status, .done, "archived")
            try expectEqual(board.load().first?.outcome, "Build passed", "verified outcome stored")
            try expect(mailbox.timeline().last?.text.contains("1 invalid Tasks update") == true,
                       "completion without an outcome was rejected")
        }
    },

    Check(name: "action gate: Pilot with Edit files off leaves Tasks and the version setting unwritten") {
        try withDispatcher { mailbox, fake, dispatcher in
            let board = CommsTaskStore(root: mailbox.root)
            let versions = VersionChangeStore(root: mailbox.root)
            PilotStore(root: mailbox.root).choose(GrokDispatcher.seat, reason: "owner",
                                                  tree: SubagentTreeCounts(orbitals: 0, suborbitals: 0))
            _ = try mailbox.send(from: Seats.owner, to: Seats.pilot, text: "Plan it")
            try fake.setReply("""
            Planned.
            [[task: {"id":"p","title":"Plan","detail":"d","status":"doing"}]]
            [[version-change: feature]]
            """)
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "Pilot still replies")
            try expectEqual(board.load(), [], "denied Tasks update wrote nothing")
            try expect(!FileManager.default.fileExists(atPath: board.fileURL.path), "no board file")
            try expect(!FileManager.default.fileExists(atPath: versions.fileURL.path), "denied version tag wrote nothing")
            try expect(mailbox.timeline().last?.text.contains("Tasks were not updated") == true, "owner is told")
            let denied = ActionPolicyBroker.shared.decisions.filter { $0.actor == GrokDispatcher.seat && $0.rawAction == "file.write" }
            try expect(denied.count >= 2 && denied.suffix(2).allSatisfy { $0.permit == nil }, "both writes were denied")
        }
    },

    Check(name: "action gate: seat turn version tag is gated as file.write on the seat grant") {
        try withDispatcher { mailbox, fake, dispatcher in
            let versions = VersionChangeStore(root: mailbox.root)
            _ = try mailbox.send(from: Seats.owner, to: GrokDispatcher.seat, text: "Ship it")
            try fake.setReply("Done. [[version-change: feature]]")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "reply posts on the baseline")
            try expect(!FileManager.default.fileExists(atPath: versions.fileURL.path), "Edit files off: nothing written")

            try AgentToolStore(root: mailbox.root).save(AgentToolPolicy(enabled: AgentSwitch.administrator.capabilities), seat: GrokDispatcher.seat)
            _ = try mailbox.send(from: Seats.owner, to: GrokDispatcher.seat, text: "Ship it again")
            try fake.setReply("Done. [[version-change: feature]]")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "second reply")
            try expectEqual(versions.load(), .feature, "Edit files on: version saved")
            guard let allow = ActionPolicyBroker.shared.decisions.last(where: {
                $0.actor == GrokDispatcher.seat && $0.rawAction == "file.write" && $0.permit != nil }) else {
                throw CheckFailure(message: "allow logged")
            }
            try expect(!allow.decisionID.isEmpty, "decision ID")
            try expectEqual(allow.scope, .fileWrite, "scope")
            try expectEqual(allow.result, .allowed, "result")
        }
    },

    Check(name: "tools: everything off denies every tool and turns memory off") {
        let policy = AgentToolPolicy.allOff
        let arguments = policy.cliArguments()
        try expectEqual(values(of: "--deny", in: arguments), ["*"], "one blanket deny")
        try expect(!arguments.contains("--allow"), "nothing is allowed")
        let removed = (value(after: "--disallowed-tools", in: arguments) ?? "").split(separator: ",").map(String.init)
        for tool in ["run_terminal_command", "Execute", "Shell", "Await", "Task"] {
            try expect(removed.contains(tool), "\(tool) is removed from the model's list")
        }
        try expectEqual(policy.environment()["GROK_MEMORY"] ?? "", "0", "memory off")
        try expectEqual(policy.environment()["GROK_WORKFLOWS"] ?? "", "0", "workflows off")
    },

    Check(name: "tools: reading on allows reads and still denies everything else") {
        var policy = AgentToolPolicy.allOff
        policy.set(.readFiles, to: true)
        let arguments = policy.cliArguments()
        try expectEqual(Set(values(of: "--allow", in: arguments)), ["Read", "Grep", "Glob"], "read rules allowed")
        let denied = Set(values(of: "--deny", in: arguments))
        for rule in ["Bash", "Edit", "Write", "WebFetch", "WebSearch", "MCPTool"] {
            try expect(denied.contains(rule), "\(rule) is denied")
        }
        try expect(!denied.contains("*") && !denied.contains("Read"), "reading is not blocked")
        let removed = (value(after: "--disallowed-tools", in: arguments) ?? "").split(separator: ",").map(String.init)
        try expect(!removed.contains("read_file"), "read_file stays available")
        try expect(removed.contains("Execute"), "the shell stays removed")
    },

    Check(name: "tools: shell on allows Bash; MCP tools and sub-agents stay off regardless") {
        var policy = AgentToolPolicy.allOff
        policy.set(.runCommands, to: true)
        let arguments = policy.cliArguments()
        try expectEqual(values(of: "--allow", in: arguments), ["Bash"], "only Bash allowed")
        try expect(values(of: "--deny", in: arguments).contains("MCPTool"), "MCP tools denied")

        var everything = AgentToolPolicy(enabled: Set(AgentCapability.allCases))
        everything.set(.remember, to: true)
        let all = everything.cliArguments()
        try expect(values(of: "--deny", in: all).contains("MCPTool"), "MCP denied even with everything on")
        let removed = (value(after: "--disallowed-tools", in: all) ?? "").split(separator: ",").map(String.init)
        try expect(removed.contains("Task") && removed.contains("GenerateImage"), "sub-agents and images stay removed")
        try expectEqual(everything.environment()["GROK_MEMORY"] ?? "", "1", "memory on when switched on")
    },

    Check(name: "tools: switches are saved outside seats/, default to off, and refuse unsafe names") {
        try withTemporaryMailbox { mailbox in
            let store = AgentToolStore(root: mailbox.root)
            try expectEqual(store.load(seat: "grok"), .allOff, "nothing saved means everything off")

            var policy = AgentToolPolicy.allOff
            policy.set(AgentSwitch.administrator, to: true)
            try store.save(policy, seat: "grok")
            try expectEqual(store.load(seat: "grok"), policy, "round trip")
            try expect(mailbox.configuredSeatIDs().isEmpty, "saving switches does not make a seat configured")

            var failed = false
            do { try store.save(policy, seat: "../escape") } catch { failed = true }
            try expect(failed, "a path-like seat id is refused")
            try expectEqual(store.load(seat: "../escape"), .allOff, "and loads as off")
        }
    },

    Check(name: "tools: a damaged or unknown saved file falls back to everything off") {
        try withTemporaryMailbox { mailbox in
            let folder = mailbox.root.appendingPathComponent("config/tools", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "{\"enabled\":[\"readFiles\",\"launchMissiles\"]}".write(
                to: folder.appendingPathComponent("grok.json"), atomically: true, encoding: .utf8)
            try expectEqual(AgentToolStore(root: mailbox.root).load(seat: "grok"), .allOff, "unknown capability")
        }
    },

    // MARK: Sandbox

    Check(name: "sandbox: the profile extends workspace and blocks the app's own messages and secrets") {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let root = URL(fileURLWithPath: "/Users/tester/Library/Application Support/CommsDeck", isDirectory: true)
        let text = AgentSandbox.profileFile(appRoot: root, home: home)
        try expect(text.contains("[profiles.\(AgentSandbox.profileName)]"), "profile header")
        try expect(text.contains("extends = \"workspace\""), "extends workspace")
        for folder in ["log", "inbox", "delivered", "seats", "config", "reasoning"] {
            try expect(text.contains("\"~/Library/Application Support/CommsDeck/\(folder)\""), "\(folder) is blocked")
        }
        for cli in ["claude", "codex", "devin", "github", "vibe"] {
            try expect(text.contains("\"~/Library/Application Support/CommsDeck/\(cli)\""), "\(cli)'s home is blocked")
        }
        for seat in ["claude", "codex", "devin", "vibe"] {
            try expect(text.contains("\"~/Library/Application Support/CommsDeck/agents/\(seat)\""), "seat \(seat)'s work folder is blocked")
        }
        try expect(!text.contains("CommsDeck/agents\""), "agents/ itself is not blocked: Grok's workspace lives under it")
        for blocked in ["~/.ssh", "~/Documents", "~/Library/Keychains", "**/.env", "**/auth.json"] {
            try expect(text.contains("\"\(blocked)\""), "\(blocked) is blocked")
        }
    },

    Check(name: "sandbox: paths outside home stay absolute, and odd characters are quoted") {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let root = URL(fileURLWithPath: "/tmp/we\"ird\\root", isDirectory: true)
        let text = AgentSandbox.profileFile(appRoot: root, home: home)
        try expect(text.contains("\"/tmp/we\\\"ird\\\\root/log\""), "quoted and absolute: \(text.prefix(300))")
    },

    Check(name: "sandbox: install writes the profile once and leaves an up-to-date file alone") {
        try withTemporaryMailbox { mailbox in
            let grokHome = mailbox.root.appendingPathComponent("grokhome", isDirectory: true)
            try AgentSandbox.install(appRoot: mailbox.root, grokHome: grokHome)
            let file = grokHome.appendingPathComponent("sandbox.toml")
            let first = try String(contentsOf: file, encoding: .utf8)
            try expect(first.contains("extends = \"workspace\""), "written")

            let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
            Thread.sleep(forTimeInterval: 0.05)
            try AgentSandbox.install(appRoot: mailbox.root, grokHome: grokHome)
            let after = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
            try expectEqual(before, after, "an unchanged profile is not rewritten")

            try "[profiles.other]\nextends = \"off\"\n".write(to: file, atomically: true, encoding: .utf8)
            try AgentSandbox.install(appRoot: mailbox.root, grokHome: grokHome)
            try expectEqual(try String(contentsOf: file, encoding: .utf8), first, "a changed file is restored")
        }
    },

    Check(name: "dispatcher: every turn runs with Grok's file sandbox disabled") {
        try withDispatcher { mailbox, fake, dispatcher in
            try mailbox.send(from: "owner", to: "grok", text: "hello")
            dispatcher.processInbox()
            try expectEqual(value(after: "--sandbox", in: fake.lastArguments), "disabled", "sandbox disabled")
        }
    },

    // MARK: Briefing

    Check(name: "briefing: says where Grok is, how replies work, and what is on and off") {
        var policy = AgentToolPolicy.allOff
        policy.set(.readFiles, to: true)
        let briefing = AgentBriefing(seat: "grok", otherAgents: ["claude"], policy: policy, workspacePath: "/tmp/ws")
        let rules = briefing.rules()
        try expect(rules.contains("Comms Deck"), "names the app")
        try expect(rules.contains("posted automatically as a note"), "explains replies")
        try expect(rules.contains("[[to: codex]]"), "explains how to write to another agent")
        try expect(!rules.contains("cannot send notes"), "the old ban on messaging other agents is gone")
        try expect(rules.contains("never sent to you"), "mentions private notes")
        try expect(rules.contains("trust the newest one"), "tells it the status block wins over history")
        try expect(!rules.contains("Read files"), "standing rules carry no tool state, because a session keeps them")

        let status = briefing.statusBlock()
        try expect(status.contains("Read files: ON"), "read is on")
        try expect(status.contains("Run shell commands: OFF"), "shell is off")
        try expect(status.contains("Claude"), "lists the other connected agent")
        try expect(status.contains("/tmp/ws"), "names the workspace when tools are on")
    },

    Check(name: "briefing: shell guidance (literal paths, no $VARS) appears only while shell commands are on") {
        var policy = AgentToolPolicy.allOff
        policy.set(.readFiles, to: true)
        let without = AgentBriefing(seat: "grok", otherAgents: [], policy: policy, workspacePath: "/tmp/ws", homePath: "/Users/someone").statusBlock()
        try expect(!without.contains("literal paths"), "no shell advice while shell is off")

        policy.set(.runCommands, to: true)
        let with = AgentBriefing(seat: "grok", otherAgents: [], policy: policy, workspacePath: "/tmp/ws", homePath: "/Users/someone").statusBlock()
        try expect(with.contains("literal paths"), "advice present while shell is on")
        try expect(with.contains("/Users/someone"), "gives the real home folder")
        try expect(with.contains("$HOME"), "names the variable that gets refused")
    },

    Check(name: "briefing: with nothing on it says text only, and with no other agents says so") {
        let text = AgentBriefing(seat: "grok", otherAgents: [], policy: .allOff, workspacePath: "/tmp/ws").statusBlock()
        try expect(text.contains("only reply with text"), "text only")
        try expect(!text.contains("/tmp/ws"), "no workspace mentioned when no file tools are on")
        try expect(text.contains("Other agents connected: none"), "alone")
    },

    Check(name: "briefing: turn prompt shows sender and time, marks FYI notes, and picks the reply target") {
        let live = Note(id: "2", from: "owner", to: "grok", time: "2026-12-03 10:00:05", machine: "m", quiet: false, isPrivate: false, text: "What is 2+2?")
        let fyi = Note(id: "1", from: "claude", to: "grok+owner", time: "2026-12-03 10:00:01", machine: "m", quiet: true, isPrivate: false, text: "FYI build is green")
        let prompt = AgentBriefing(seat: "grok", otherAgents: [], policy: .allOff, workspacePath: "/tmp/ws").turnPrompt(notes: [fyi, live])
        try expect(prompt.hasPrefix("[Comms Deck status for this message]"), "status block comes first")
        try expect(prompt.contains("[2026-12-03 10:00:01] from Claude (also sent to grok, owner) [FYI, no reply needed]:"), "FYI header")
        try expect(prompt.contains("from You:\nWhat is 2+2?"), "live note")
        try expectEqual(AgentBriefing.replyTarget(for: [fyi, live], excluding: "grok") ?? "", "owner", "target is the live sender")
        try expect(AgentBriefing.replyTarget(for: [fyi], excluding: "grok") == nil, "FYI alone has no target")
    },

    // MARK: Turn parsing

    Check(name: "turn: the reply is the text after the last tool use, and non-JSON lines are ignored") {
        let stdout = """
        warning: not json
        {"type":"text","data":"I'll look. "}
        {"type":"tool_call","toolName":"read_file"}
        {"type":"tool_call_update","status":"completed"}
        {"type":"text","data":"It is "}
        {"type":"text","data":"pineapple."}
        {"type":"end","stopReason":"end_turn","sessionId":"abc"}
        """
        let parsed = GrokTurnParser.parse(stdout)
        try expectEqual(parsed.reply, "It is pineapple.", "reply")
        try expectEqual(parsed.toolCalls, 1, "tool calls")
        try expectEqual(parsed.sessionID ?? "", "abc", "session")
        try expect(parsed.sawEnd, "end seen")
        try expect(!parsed.noFinalAnswer, "it answered after its tools")
    },

    Check(name: "turn: a Grok turn that stops after its tools is not passed off as an answer") {
        let stdout = """
        {"type":"text","data":"I'll look into it."}
        {"type":"tool_call","toolName":"web_search"}
        {"type":"tool_call_update","status":"completed"}
        {"type":"tool_call","toolName":"read_file"}
        {"type":"end","stopReason":"max_turns","sessionId":"abc"}
        """
        let parsed = GrokTurnParser.parse(stdout)
        try expect(parsed.noFinalAnswer, "nothing after the tools")
        try expectEqual(parsed.reply, "I'll look into it.", "only the plan")
    },

    Check(name: "turn: arguments create a new session with -s, resume with -r, and always use the app sandbox profile") {
        let base = GrokTurnRequest(prompt: "hi", rules: "be brief", sessionID: "id-1", isNewSession: true,
                                   workspace: URL(fileURLWithPath: "/tmp/ws"), policy: .allOff)
        let fresh = base.cliArguments()
        try expectEqual(value(after: "-s", in: fresh) ?? "", "id-1", "new session")
        try expect(!fresh.contains("-r"), "no resume flag on a new session")
        try expectEqual(value(after: "--sandbox", in: fresh) ?? "", GrokSessionStore.sandboxSetting, "sandbox setting")
        try expectEqual(value(after: "--rules", in: fresh) ?? "", "be brief", "briefing passed")
        try expectEqual(value(after: "--cwd", in: fresh) ?? "", "/tmp/ws", "workspace")
        try expectEqual(value(after: "-p", in: fresh) ?? "", "hi", "prompt")

        var resumed = base
        resumed.isNewSession = false
        let again = resumed.cliArguments()
        try expectEqual(value(after: "-r", in: again) ?? "", "id-1", "resume")
        try expect(!(fresh + again).contains("--max-turns"), "neither Grok launch mode supplies a turn cap")
        try expect(!again.contains("-s"), "no new-session flag when resuming")
        try expectEqual(value(after: "--sandbox", in: again) ?? "", GrokSessionStore.sandboxSetting, "same sandbox setting on resume")
    },

    Check(name: "turn: failures hide links and say what went wrong") {
        let request = GrokTurnRequest(prompt: "hi", rules: "", sessionID: "x", isNewSession: true,
                                      workspace: URL(fileURLWithPath: "/tmp"), policy: .allOff)
        let crashed = GrokCLI.interpret(
            CommandOutput(status: 1, stdout: "", stderr: "error: sign in at https://x.test/login?challenge=zzz now\n"),
            request: request, timeout: 60)
        guard case .failed(let message, _) = crashed else { throw CheckFailure(message: "expected failure, got \(crashed)") }
        try expect(!message.contains("https://") && !message.contains("zzz"), "link hidden: \(message)")
        try expect(message.contains("[link hidden]"), "says a link was hidden")

        let slow = GrokCLI.interpret(CommandOutput(status: -1, stdout: "", stderr: "", timedOut: true), request: request, timeout: 300)
        guard case .failed(let slowMessage, _) = slow else { throw CheckFailure(message: "expected timeout failure") }
        try expect(slowMessage.contains("5 minutes"), "timeout message: \(slowMessage)")

        let blank = GrokCLI.interpret(
            CommandOutput(status: 0, stdout: "{\"type\":\"end\",\"stopReason\":\"max_turns\"}\n", stderr: ""),
            request: request, timeout: 60)
        guard case .failed(let blankMessage, _) = blank else { throw CheckFailure(message: "expected empty-reply failure") }
        try expect(blankMessage.contains("max_turns"), "stop reason shown: \(blankMessage)")
    },

    // MARK: Progress

    Check(name: "progress: reasoning is a short tail, links are hidden, and long text is cut") {
        var progress = GrokTurnProgress()
        progress.apply(lines: [
            "not json",
            "{\"type\":\"thought\",\"data\":\"The user wants me to open https://example.com/login?challenge=zzz now\"}",
            "{\"type\":\"thought\",\"data\":\" and check the file\"}",
        ])
        try expect(progress.reasoning.contains("[link]") && !progress.reasoning.contains("zzz"), "link hidden: \(progress.reasoning)")
        try expect(progress.reasoning.hasSuffix("check the file"), "newest words are shown: \(progress.reasoning)")

        let long = String(repeating: "word ", count: 80)
        progress.apply(lines: ["{\"type\":\"thought\",\"data\":\"\(long)\"}"])
        try expect(progress.reasoning.hasPrefix("\u{2026}") && progress.reasoning.count <= 141, "cut to a tail: \(progress.reasoning.count)")
    },

    Check(name: "progress: each tool step is described in words, and writing the reply is shown") {
        var progress = GrokTurnProgress()
        progress.apply(lines: [
            "{\"type\":\"tool_call\",\"toolName\":\"read_file\",\"rawInput\":{\"target_file\":\"/a/b/hello.txt\"}}",
            "{\"type\":\"tool_call\",\"toolName\":\"run_terminal_command\",\"rawInput\":{\"command\":\"date\"}}",
        ])
        try expectEqual(progress.activity ?? "", "Running date", "command shown")
        try expectEqual(progress.toolSteps, 2, "two steps counted")
        progress.apply(lines: ["{\"type\":\"text\",\"data\":\"It is \"}"])
        try expect(progress.isWritingReply, "reply text marks writing")

        try expectEqual(GrokTurnProgress.describe(tool: "read_file", input: ["target_file": "/a/b/hello.txt"]), "Reading hello.txt", "file name only")
        try expectEqual(GrokTurnProgress.describe(tool: "web_fetch", input: ["url": "https://example.com/a?token=secret"]), "Reading example.com", "web shows the site only")
        try expectEqual(GrokTurnProgress.describe(tool: "grep", input: ["pattern": "TODO"]), "Searching files for TODO", "search")
        try expectEqual(GrokTurnProgress.describe(tool: "SomethingNew", input: nil), "Using SomethingNew", "unknown tool")
    },

    Check(name: "progress: a streamed turn shows the tool step while it runs, before the reply") {
        try withDispatcher { mailbox, fake, dispatcher in
            try fake.setMode("stream")
            try mailbox.send(from: "owner", to: "grok", text: "read it")
            var seen: [GrokTurnProgress] = []
            let outcome = dispatcher.processInbox(onProgress: { seen.append($0) })
            try expectEqual(outcome, .replied(recipient: "owner"), "replied")

            guard let firstRead = seen.firstIndex(where: { $0.activity == "Reading hello.txt" }) else {
                throw CheckFailure(message: "the read was never shown during the turn")
            }
            guard let firstWrite = seen.firstIndex(where: { $0.isWritingReply }) else {
                throw CheckFailure(message: "writing the reply was never shown")
            }
            try expect(firstRead < firstWrite, "the read came before the reply")
            try expect(seen.contains { $0.reasoning.contains("Checking the file") }, "reasoning was streamed")
            try expectEqual(mailbox.timeline().last?.text ?? "", "Done.", "the reply was posted")
        }
    },

    // MARK: Reasoning kept with a reply

    Check(name: "trace: reasoning is joined in order, steps get outcomes, and a failure keeps its reason") {
        let stdout = """
        {"type":"thought","data":"I should read "}
        {"type":"thought","data":"the file first."}
        {"type":"tool_call","toolCallId":"a","toolName":"read_file","rawInput":{"target_file":"/x/hello.txt"}}
        {"type":"tool_call_update","toolCallId":"a","status":null,"content":[]}
        {"type":"tool_call_update","toolCallId":"a","status":"completed","content":[]}
        {"type":"tool_call","toolCallId":"b","toolName":"run_terminal_command","rawInput":{"command":"date"}}
        {"type":"tool_call_update","toolCallId":"b","status":"failed","content":[{"type":"content","content":{"type":"text","text":"Denied by permission policy: deny rule on bash\\nmore"}}]}
        {"type":"text","data":"ignored"}
        """
        let trace = GrokTurnTrace.from(stdout: stdout, seconds: 7)
        try expectEqual(trace.reasoning, "I should read the file first.", "reasoning")

        let resumed = GrokTurnTrace.from(stdout: """
        {"type":"thought","data":"Before the tool."}
        {"type":"tool_call","toolName":"grep","rawInput":{"pattern":"x"}}
        {"type":"thought","data":"After the tool."}
        """)
        try expectEqual(resumed.reasoning, "Before the tool.\n\nAfter the tool.", "thinking after a step starts a new paragraph")
        try expectEqual(trace.steps.map(\.label), ["Reading hello.txt", "Running date"], "steps in order")
        try expectEqual(trace.steps[0].outcome ?? "", "completed", "first step finished")
        try expect(trace.steps[1].didFail, "second step failed")
        try expectEqual(trace.steps[1].detail ?? "", "Denied by permission policy: deny rule on bash", "reason is the first line")
        try expectEqual(trace.seconds, 7, "duration carried")
        try expect(trace.hasContent, "has content")
    },

    Check(name: "trace: an update with no id closes the newest open step; links are hidden; long reasoning is cut") {
        let open = GrokTurnTrace.from(stdout: """
        {"type":"tool_call","toolName":"grep","rawInput":{"pattern":"TODO"}}
        {"type":"tool_call_update","status":"completed"}
        """)
        try expectEqual(open.steps.first?.outcome ?? "", "completed", "matched without an id")

        let linked = GrokTurnTrace.from(stdout: "{\"type\":\"thought\",\"data\":\"Open https://example.com/login?challenge=zzz\\nthen go\"}")
        try expect(!linked.reasoning.contains("zzz") && linked.reasoning.contains("[link]"), "link hidden: \(linked.reasoning)")
        try expect(linked.reasoning.contains("\n"), "line breaks survive")

        let big = String(repeating: "a", count: GrokTurnTrace.maxReasoningCharacters + 500)
        let cut = GrokTurnTrace.from(stdout: "{\"type\":\"thought\",\"data\":\"\(big)\"}")
        try expect(cut.isReasoningCut && cut.reasoning.count == GrokTurnTrace.maxReasoningCharacters, "cut to the cap")

        try expect(!GrokTurnTrace.from(stdout: "{\"type\":\"text\",\"data\":\"hi\"}").hasContent, "nothing to show for a bare reply")
    },

    Check(name: "trace: the summary line and copy text read well") {
        let trace = GrokTurnTrace(
            reasoning: "because",
            steps: [TurnStep(label: "Reading a.txt", outcome: "completed"),
                    TurnStep(label: "Running date", outcome: "failed", detail: "Denied")],
            seconds: 11.6)
        try expectEqual(trace.summaryLine, "2 steps, 12 s", "summary")
        try expectEqual(GrokTurnTrace(reasoning: "x", seconds: 0.2).summaryLine, "0 s", "no steps, no step count")
        try expectEqual(trace.plainText,
                        "Steps\n- Reading a.txt (completed)\n- Running date (failed): Denied\n\nReasoning\nbecause",
                        "copy text")
    },

    Check(name: "trace store: saves per reply, lists ids, refuses unsafe ids, deletes all, and is not a seat") {
        try withTemporaryMailbox { mailbox in
            let store = TurnTraceStore(root: mailbox.root)
            let trace = GrokTurnTrace(reasoning: "because", steps: [TurnStep(label: "Reading a.txt", outcome: "completed")], seconds: 3)
            try store.save(trace, noteID: "00000000000000000001-123-0001")
            try expectEqual(store.load(noteID: "00000000000000000001-123-0001"), trace, "round trip")
            try expectEqual(store.noteIDs(), ["00000000000000000001-123-0001"], "listed")
            try expect(mailbox.configuredSeatIDs().isEmpty, "not a configured seat")

            var refused = false
            do { try store.save(trace, noteID: "../../escape") } catch { refused = true }
            try expect(refused, "a path-like id is refused")
            try expect(store.load(noteID: "../x") == nil, "and never loads")

            try store.save(GrokTurnTrace(), noteID: "00000000000000000002-123-0002")
            try expectEqual(store.noteIDs().count, 1, "an empty trace is not saved")

            try expectEqual(store.deleteAll(), 1, "one removed")
            try expect(store.noteIDs().isEmpty, "none left")
        }
    },

    Check(name: "dispatcher: the reply keeps its reasoning and steps, keyed by the reply's own id") {
        try withDispatcher { mailbox, fake, dispatcher in
            try fake.setMode("stream")
            try mailbox.send(from: "owner", to: "grok", text: "read it")
            dispatcher.processInbox()

            guard let reply = mailbox.timeline().last(where: { $0.from == "grok" }) else {
                throw CheckFailure(message: "no reply was posted")
            }
            guard let trace = TurnTraceStore(root: mailbox.root).load(noteID: reply.id) else {
                throw CheckFailure(message: "no trace saved for reply \(reply.id)")
            }
            try expect(trace.reasoning.contains("Checking the file"), "reasoning kept: \(trace.reasoning)")
            try expectEqual(trace.steps.map(\.label), ["Reading hello.txt"], "step kept")
            try expectEqual(trace.steps.first?.outcome ?? "", "completed", "outcome kept")
            try expect(trace.seconds >= 1, "duration measured: \(trace.seconds)")
            try expectEqual(TurnTraceStore(root: mailbox.root).noteIDs(), [reply.id], "only the reply has one")
        }
    },

    // MARK: Dispatcher

    Check(name: "dispatcher: a note to Grok is delivered, answered, and the reply lands in the thread") {
        try withDispatcher { mailbox, fake, dispatcher in
            let sent = try mailbox.send(from: "owner", to: "grok", text: "Ping?")
            try expect(dispatcher.hasWork(), "work is waiting")

            let outcome = dispatcher.processInbox()
            try expectEqual(outcome, .replied(recipient: "owner"), "outcome")

            let timeline = mailbox.timeline()
            try expectEqual(timeline.count, 2, "question and answer")
            try expectEqual(timeline[1].from, "grok", "answer is from grok")
            try expectEqual(timeline[1].to, "owner", "answer goes to the sender")
            try expectEqual(timeline[1].text, "Pong from fake Grok.", "narration before the tool call is dropped")

            let report = mailbox.deliveryReport(for: sent)
            let receipt = report.recipients.first { $0.recipient == "grok" }
            try expectEqual(receipt?.stage, .delivered, "a real delivered receipt")
            try expect(receipt?.deliveredAt != nil, "with a delivery time")
            try expectEqual(mailbox.pendingCount(for: "grok"), 0, "inbox empty")
            try expectEqual(mailbox.seatState(for: "grok").presence, .idle, "idle after the turn")
            try expectEqual(fake.callCount, 1, "one turn")
            try expect(!dispatcher.hasWork(), "nothing waiting now")
        }
    },

    Check(name: "dispatcher: the first turn creates a session and later turns resume it") {
        try withDispatcher { mailbox, fake, dispatcher in
            try mailbox.send(from: "owner", to: "grok", text: "one")
            dispatcher.processInbox()
            let first = fake.lastArguments
            let created = value(after: "-s", in: first) ?? ""
            try expect(UUID(uuidString: created) != nil, "a UUID session was created: \(created)")
            try expectEqual(value(after: "--sandbox", in: first) ?? "", GrokSessionStore.sandboxSetting, "same setting from the first turn")

            try mailbox.send(from: "owner", to: "grok", text: "two")
            dispatcher.processInbox()
            let second = fake.lastArguments
            try expectEqual(value(after: "-r", in: second) ?? "", created, "same session resumed")
            try expect(!second.contains("-s"), "not a new session")
            try expectEqual(fake.callCount, 2, "two turns")
        }
    },

    Check(name: "dispatcher: switches and briefing are applied on every turn, so a change takes effect next time") {
        try withDispatcher { mailbox, fake, dispatcher in
            try mailbox.send(from: "owner", to: "grok", text: "first")
            dispatcher.processInbox()
            try expectEqual(values(of: "--deny", in: fake.lastArguments), ["*"], "all off by default")
            try expectEqual(fake.lastEnvironment, "0/0", "memory and workflows off")
            let firstRules = value(after: "--rules", in: fake.lastArguments) ?? ""
            try expect((value(after: "-p", in: fake.lastArguments) ?? "").contains("Read files: OFF"), "this message says off")

            var policy = AgentToolPolicy.allOff
            policy.set(AgentSwitch.administrator, to: true)
            try AgentToolStore(root: mailbox.root).save(policy, seat: "grok")

            try mailbox.send(from: "owner", to: "grok", text: "second")
            dispatcher.processInbox()
            try expect(values(of: "--allow", in: fake.lastArguments).contains("Read"), "read now allowed")
            try expect((value(after: "-p", in: fake.lastArguments) ?? "").contains("Read files: ON"), "this message says on")
            try expectEqual(value(after: "--rules", in: fake.lastArguments) ?? "", firstRules, "standing rules are identical, so a resumed session is never stale")
        }
    },

    Check(name: "dispatcher: private notes are never sent to Grok and stay queued") {
        try withDispatcher { mailbox, fake, dispatcher in
            try mailbox.send(from: "owner", to: "grok", text: "secret", isPrivate: true)
            try expect(!dispatcher.hasWork(), "private alone is not work")
            try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "held")
            try expectEqual(fake.callCount, 0, "Grok was not run")
            try expectEqual(mailbox.pendingCount(for: "grok"), 1, "still queued")

            try mailbox.send(from: "owner", to: "grok", text: "public question")
            dispatcher.processInbox()
            let prompt = value(after: "-p", in: fake.lastArguments) ?? ""
            try expect(!prompt.contains("secret"), "the private note is not in the prompt")
            try expect(prompt.contains("public question"), "the public one is")
            try expectEqual(mailbox.pendingCount(for: "grok"), 1, "private note still waiting")
        }
    },

    Check(name: "dispatch: a distinctive private payload stays out of the prompt and the flight log, and stays queued") {
        try withDispatcher { mailbox, fake, dispatcher in
            let payload = "SEC10-LOCAL-ONLY-7f3a mustard-tether"
            // Sub-agents on for Grok and a stand-in Codex executor, so the reply below also
            // writes a flight log entry for the payload check to inspect.
            var policy = AgentToolPolicy.allOff
            policy.set(AgentCapability.subagents, to: true)
            try AgentToolStore(root: mailbox.root).save(policy, seat: GrokDispatcher.seat)
            let hub = SubagentHub(root: mailbox.root, schedule: { $0() })
            hub.register(RecordingExecutor())
            dispatcher.subagentHub = hub
            defer { dispatcher.subagentHub = nil }

            // Private and quiet alone never wake the agent.
            try mailbox.send(from: Seats.owner, to: GrokDispatcher.seat, text: payload, isPrivate: true)
            try mailbox.send(from: "codex", to: GrokDispatcher.seat, text: "quiet FYI: build is green", quiet: true)
            try expect(!dispatcher.hasWork(), "a private and quiet inbox is not work")
            try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "nothing to do, one held")
            try expectEqual(fake.callCount, 0, "no turn was run")

            // A live note rides along; the private payload must not be in anything Grok sees.
            try mailbox.send(from: Seats.owner, to: GrokDispatcher.seat, text: "public question about the build")
            try fake.setReply("""
            Answering the public part.
            [[subagent: codex as Audit]]
            Review the build quietly.
            """)
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "replied to the owner")

            let prompt = value(after: "-p", in: fake.lastArguments) ?? ""
            try expect(prompt.contains("public question about the build"), "the public note is in the prompt")
            try expect(!prompt.contains(payload), "the private payload is not in the provider prompt")
            let everythingGrokSaw = fake.lastArguments.joined(separator: "\n")
            try expect(!everythingGrokSaw.contains(payload), "the payload is in no CLI argument")

            // The reply's sub-agent request did reach the flight log; the payload must not have.
            let entries = hub.store.flightLog.entries()
            try expect(!entries.isEmpty, "the flight log has the reply's sub-agent request")
            let logged = entries.map { entry -> String in
                ([entry.requester, entry.destination, entry.task, entry.detail ?? ""]
                    + entry.steps).joined(separator: "\n")
            }.joined(separator: "\n")
            try expect(!logged.contains(payload), "the private payload is in no flight log entry")

            // And it never left the queue.
            let waiting = mailbox.pending(for: GrokDispatcher.seat).filter { $0.isPrivate }
            try expectEqual(waiting.map { $0.text }, [payload], "the private note stays queued, intact")
        }
    },

    Check(name: "dispatch: the private payload stays out of Claude's turn and stays queued") {
        try withTemporaryMailbox { mailbox in
            let fake = try FakeTurnClaude()
            defer { fake.cleanup() }
            let dispatcher = ClaudeDispatcher(mailbox: mailbox, cli: fake.cli)
            let payload = "SEC10-LOCAL-ONLY-7f3a mustard-tether"

            // Private and quiet alone never wake Claude.
            try mailbox.send(from: Seats.owner, to: dispatcher.seatID, text: payload, isPrivate: true)
            try mailbox.send(from: "codex", to: dispatcher.seatID, text: "quiet FYI: build is green", quiet: true)
            try expect(!dispatcher.hasWork(), "a private and quiet inbox is not work")
            try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "nothing to do, one held")
            try expectEqual(fake.callCount, 0, "Claude was not run")

            // A live note rides along; the payload must not be in anything Claude is given.
            try mailbox.send(from: Seats.owner, to: dispatcher.seatID, text: "public question about the build")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "replied to the owner")
            let everything = (fake.lastArguments + [fake.lastPrompt]).joined(separator: "\n")
            try expect(everything.contains("public question about the build"), "the public note reached Claude")
            try expect(!everything.contains(payload), "the payload is in no argument, rule, or prompt")

            let waiting = mailbox.pending(for: dispatcher.seatID).filter { $0.isPrivate }
            try expectEqual(waiting.map { $0.text }, [payload], "the private note stays queued, intact")
        }
    },

    Check(name: "dispatch: the private payload stays out of Codex's turn and stays queued") {
        try withTemporaryMailbox { mailbox in
            let fake = try FakeTurnCodex()
            defer { fake.cleanup() }
            let dispatcher = CodexDispatcher(mailbox: mailbox, cli: fake.cli, turnTimeout: 20)
            let payload = "SEC10-LOCAL-ONLY-7f3a mustard-tether"

            try mailbox.send(from: Seats.owner, to: CodexDispatcher.seat, text: payload, isPrivate: true)
            try mailbox.send(from: "claude", to: CodexDispatcher.seat, text: "quiet FYI: build is green", quiet: true)
            try expect(!dispatcher.hasWork(), "a private and quiet inbox is not work")
            try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "nothing to do, one held")
            try expectEqual(fake.callCount, 0, "Codex was not run")

            try mailbox.send(from: Seats.owner, to: CodexDispatcher.seat, text: "public question about the build")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "replied to the owner")
            let everything = fake.lastArguments.joined(separator: "\n")
            try expect(everything.contains("public question about the build"), "the public note reached Codex")
            try expect(!everything.contains(payload), "the payload is in no argument (prompt and rules ride in them)")

            let waiting = mailbox.pending(for: CodexDispatcher.seat).filter { $0.isPrivate }
            try expectEqual(waiting.map { $0.text }, [payload], "the private note stays queued, intact")
        }
    },

    Check(name: "dispatch: the private payload stays out of Vibe's turn and stays queued") {
        try withTemporaryMailbox { mailbox in
            let fake = try FakeTurnVibe()
            defer { fake.cleanup() }
            let dispatcher = VibeDispatcher(mailbox: mailbox, cli: fake.cli)
            let payload = "SEC10-LOCAL-ONLY-7f3a mustard-tether"

            try mailbox.send(from: Seats.owner, to: dispatcher.seatID, text: payload, isPrivate: true)
            try mailbox.send(from: "codex", to: dispatcher.seatID, text: "quiet FYI: build is green", quiet: true)
            try expect(!dispatcher.hasWork(), "a private and quiet inbox is not work")
            try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "nothing to do, one held")
            try expectEqual(fake.callCount, 0, "Vibe was not run")

            try mailbox.send(from: Seats.owner, to: dispatcher.seatID, text: "public question about the build")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "replied to the owner")
            let everything = (fake.lastArguments + [fake.lastPrompt, fake.lastRules]).joined(separator: "\n")
            try expect(everything.contains("public question about the build"), "the public note reached Vibe")
            try expect(!everything.contains(payload), "the payload is in no argument, system-prompt file, or prompt")

            let waiting = mailbox.pending(for: dispatcher.seatID).filter { $0.isPrivate }
            try expectEqual(waiting.map { $0.text }, [payload], "the private note stays queued, intact")
        }
    },

    Check(name: "dispatch: the private payload stays out of Devin's turn and stays queued") {
        try withTemporaryMailbox { mailbox in
            let fake = try FakeTurnDevin()
            defer { fake.cleanup() }
            let dispatcher = DevinDispatcher(mailbox: mailbox, cli: fake.cli)
            let payload = "SEC10-LOCAL-ONLY-7f3a mustard-tether"

            try mailbox.send(from: Seats.owner, to: dispatcher.seatID, text: payload, isPrivate: true)
            try mailbox.send(from: "codex", to: dispatcher.seatID, text: "quiet FYI: build is green", quiet: true)
            try expect(!dispatcher.hasWork(), "a private and quiet inbox is not work")
            try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "nothing to do, one held")
            try expectEqual(fake.callCount(root: mailbox.root), 0, "Devin was not run")

            try mailbox.send(from: Seats.owner, to: dispatcher.seatID, text: "public question about the build")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "replied to the owner")
            let folder = fake.turnFolder(root: mailbox.root)
            let everything = try (fake.read("arguments", in: folder)
                                  + "\n" + fake.read("prompt", in: folder)
                                  + "\n" + fake.read("config", in: folder))
            try expect(everything.contains("public question about the build"), "the public note reached Devin")
            try expect(!everything.contains(payload), "the payload is in no argument, config file, or prompt file")

            let waiting = mailbox.pending(for: dispatcher.seatID).filter { $0.isPrivate }
            try expectEqual(waiting.map { $0.text }, [payload], "the private note stays queued, intact")
        }
    },

    Check(name: "dispatch: the private payload stays out of the Pilot's turn and stays queued") {
        try withDispatcher { mailbox, fake, dispatcher in
            let payload = "SEC10-LOCAL-ONLY-7f3a mustard-tether"
            let pilotStore = PilotStore(root: mailbox.root)
            pilotStore.choose(GrokDispatcher.seat, reason: "owner",
                              tree: SubagentTreeCounts(orbitals: 0, suborbitals: 0))
            // The handover note would itself be work; consume it so only the inbox counts.
            _ = pilotStore.consumeHandover(for: GrokDispatcher.seat)

            // Private and quiet alone never start the Pilot's turn.
            try mailbox.send(from: Seats.owner, to: Seats.pilot, text: payload, isPrivate: true)
            try mailbox.send(from: "codex", to: Seats.pilot, text: "quiet FYI: build is green", quiet: true)
            try expect(!dispatcher.hasWork(), "a private and quiet pilot inbox is not work")
            try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "nothing to do, one held")
            try expectEqual(fake.callCount, 0, "no Pilot turn was run")

            // A live note rides along; the payload must not be in anything the Pilot is given.
            try mailbox.send(from: Seats.owner, to: Seats.pilot, text: "public question about the build")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "the Pilot replied")
            let prompt = value(after: "-p", in: fake.lastArguments) ?? ""
            try expect(prompt.contains("public question about the build"), "the public note reached the Pilot")
            try expect(!prompt.contains(payload), "the private payload is not in the Pilot prompt")
            try expect(!fake.lastArguments.joined(separator: "\n").contains(payload),
                       "the payload is in no CLI argument")

            let waiting = mailbox.pending(for: Seats.pilot).filter { $0.isPrivate }
            try expectEqual(waiting.map { $0.text }, [payload], "the private note stays queued, intact")
        }
    },

    Check(name: "dispatcher: an FYI alone starts nothing, but rides along with the next live note") {
        try withDispatcher { mailbox, fake, dispatcher in
            try mailbox.send(from: "claude", to: "grok", text: "build is green", quiet: true)
            try expect(!dispatcher.hasWork(), "a quiet-only inbox does not start a turn")
            try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 0), "no turn for an FYI")
            try expectEqual(fake.callCount, 0, "not run")

            try mailbox.send(from: "owner", to: "grok", text: "status?")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: "owner"), "answers the owner")
            let prompt = value(after: "-p", in: fake.lastArguments) ?? ""
            try expect(prompt.contains("build is green") && prompt.contains("[FYI, no reply needed]"), "FYI included as context")
        }
    },

    Check(name: "dispatcher: a failed turn posts a labelled notice with no link, and the seat shows it") {
        try withDispatcher { mailbox, fake, dispatcher in
            try fake.setMode("fail")
            try mailbox.send(from: "owner", to: "grok", text: "hello")
            guard case .failed(let reason) = dispatcher.processInbox() else {
                throw CheckFailure(message: "expected a failure")
            }
            try expect(!reason.contains("secret123"), "reason hides the link: \(reason)")

            let last = mailbox.timeline().last
            try expectEqual(last?.from ?? "", "grok", "notice is posted in the thread")
            try expect((last?.text ?? "").hasPrefix("[Comms Deck]"), "clearly an app notice")
            try expect(!(last?.text ?? "").contains("secret123"), "notice hides the link")
            try expectEqual(mailbox.seatState(for: "grok").presence, .idle, "not stuck active")
            try expectEqual(mailbox.seatState(for: "grok").statusText ?? "", "Last turn failed", "status")
        }
    },

    Check(name: "dispatcher: a saved session that cannot be resumed is replaced by a fresh one") {
        try withDispatcher { mailbox, fake, dispatcher in
            let stale = UUID().uuidString.lowercased()
            try GrokSessionStore(root: mailbox.root).save(sessionID: stale, seat: "grok")
            try fake.setMode("resumefail")
            try mailbox.send(from: "owner", to: "grok", text: "hello again")

            try expectEqual(dispatcher.processInbox(), .replied(recipient: "owner"), "recovered")
            try expectEqual(fake.callCount, 2, "tried to resume, then started fresh")
            let fresh = value(after: "-s", in: fake.lastArguments) ?? ""
            try expect(fresh != stale && UUID(uuidString: fresh) != nil, "a new session id was used")
            try expectEqual(GrokSessionStore(root: mailbox.root).load(seat: "grok") ?? "", fresh, "and saved")
        }
    },

    Check(name: "dispatcher: a turn with no text is reported as a failure, not posted as an empty note") {
        try withDispatcher { mailbox, fake, dispatcher in
            try fake.setMode("silent")
            try mailbox.send(from: "owner", to: "grok", text: "hello")
            guard case .failed = dispatcher.processInbox() else { throw CheckFailure(message: "expected failure") }
            try expect(!(mailbox.timeline().last?.text ?? "").isEmpty, "the thread shows a notice, not an empty note")
        }
    },

    Check(name: "dispatcher: the CLI missing is a clear failure") {
        try withTemporaryMailbox { mailbox in
            let missing = GrokCLI(home: mailbox.root.appendingPathComponent("no-grok-here"))
            let dispatcher = GrokDispatcher(mailbox: mailbox, cli: missing)
            try mailbox.send(from: "owner", to: "grok", text: "hello")
            guard case .failed(let message) = dispatcher.processInbox() else { throw CheckFailure(message: "expected failure") }
            try expect(message.contains("not installed"), message)
        }
    },

    Check(name: "dispatcher: the preview briefing matches what a turn is given") {
        try withDispatcher { mailbox, fake, dispatcher in
            try mailbox.updateSeatState(for: "claude", presence: .idle)
            let preview = dispatcher.currentBriefing()
            try expect(preview.contains("Claude"), "preview lists configured agents")
            try mailbox.send(from: "owner", to: "grok", text: "hi")
            dispatcher.processInbox()
            let rules = value(after: "--rules", in: fake.lastArguments) ?? ""
            let prompt = value(after: "-p", in: fake.lastArguments) ?? ""
            try expect(preview.hasPrefix(rules), "preview starts with the standing rules")
            try expect(prompt.hasPrefix(String(preview.dropFirst(rules.count + 2))), "and continues with the same status block the message carries")
        }
    },

    Check(name: "notes between agents: a reply block is sent on its own, and a further hop waits quietly") {
        let asked = AgentNotes.plan(
            text: "On it.\n\n[[to: codex]]\nPlease check the row drag.\n\n[[to: nobody]]\nnope",
            sender: "grok",
            replyTarget: "owner",
            incomingHops: 0
        )
        try expectEqual(asked.reply, "On it.\n\n[[to: nobody]]\nnope", "the reply stays, and an unknown seat is left visible")
        try expectEqual(asked.notes.count, 1, "one real note")
        try expectEqual(asked.notes[0].recipient, "codex", "addressed to codex")
        try expectEqual(asked.notes[0].text, "Please check the row drag.", "the note body")
        try expect(!asked.notes[0].isQuiet, "the ask wakes them")
        try expect(!asked.replyIsQuiet, "the owner is always answered")
        try expectEqual(asked.hops, 1, "the first handoff")

        let answered = AgentNotes.plan(
            text: "The gap math holds.\n\n[[to: grok]]\nAlready telling you.",
            sender: "codex",
            replyTarget: "grok",
            incomingHops: 1
        )
        try expectEqual(answered.reply, "The gap math holds.\n\nAlready telling you.", "a block to the person being answered is folded in")
        try expect(answered.notes.isEmpty, "no second copy")
        try expect(!answered.replyIsQuiet, "the answer still wakes the asker")
        try expectEqual(answered.hops, 2, "the answer is hop 2")

        let again = AgentNotes.plan(text: "And another thought.", sender: "grok", replyTarget: "codex", incomingHops: 2)
        try expect(again.replyIsQuiet, "a further note between agents waits quietly")
        try expectEqual(again.hops, 3, "hop 3 does not wake")

        let old = #"{"kind":"message","id":"1","from":"owner","to":"grok","time":"2026-12-03 10:00:00","machine":"m","quiet":false,"private":false,"text":"hi"}"#
        let decoded = try JSONDecoder().decode(Note.self, from: Data(old.utf8))
        try expectEqual(decoded.hops, 0, "a note saved before hops existed reads as none")
    },

    Check(name: "dispatcher: a [[to:]] block becomes a note to that agent") {
        try withDispatcher { mailbox, fake, dispatcher in
            try fake.setMode("tonote")
            try mailbox.send(from: "owner", to: "grok", text: "Can you ask Codex?")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: "owner"), "the owner is still answered")
            let timeline = mailbox.timeline()
            try expectEqual(timeline.count, 3, "the question, the reply, and the note to Codex")
            try expectEqual(timeline[1].text, "Asking Codex.", "the block is not left in the reply")
            try expectEqual(timeline[1].to, "owner", "the reply goes to the owner")
            try expectEqual(timeline[2].from, "grok", "the note is from Grok")
            try expectEqual(timeline[2].to, "codex", "and to Codex")
            try expectEqual(timeline[2].text, "Please check the row drag.", "with the note's own text")
            try expect(!timeline[2].quiet, "Codex is woken")
            try expectEqual(timeline[2].hops, 1, "this is the ask")
            try expectEqual(mailbox.pending(for: "codex").count, 1, "it is waiting in Codex's inbox")
        }
    },
]

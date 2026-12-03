import CommsDeckCore
import Foundation

private func value(after flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

private func values(after flag: String, in arguments: [String]) -> [String] {
    arguments.indices.compactMap { index in
        arguments[index] == flag && index + 1 < arguments.count ? arguments[index + 1] : nil
    }
}

/// A temporary root with a fake executable written from `script`.
private func withFakeCLI<T>(named name: String, script: String, _ body: (URL, URL) throws -> T) throws -> T {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent(name)
    try expect(FileManager.default.createFile(
        atPath: executable.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]
    ), "create the fake \(name) executable")
    return try body(root, executable)
}

let vibeDevinChecks: [Check] = [
    Check(name: "Vibe turns with every switch off disable all tools and approve nothing") {
        let workspace = URL(fileURLWithPath: "/tmp/ws")
        let out = URL(fileURLWithPath: "/tmp/out")
        let arguments = VibeCLI.replyArguments(policy: .allOff, sessionID: nil, workspace: workspace,
                                               outputDirectory: out, timeout: 600)
        try expectEqual(value(after: "--disabled-tools", in: arguments), "*", "every tool disabled")
        try expect(!arguments.contains("--enabled-tools"), "nothing enabled")
        try expect(!arguments.contains("--auto-approve") && !arguments.contains("--yolo"), "nothing approved")
        try expectEqual(value(after: "--workdir", in: arguments), "/tmp/ws", "starts in the workspace")
        try expectEqual(value(after: "--output", in: arguments), "text", "plain-text answer")
        try expectEqual(value(after: "--output-dir", in: arguments), "/tmp/out", "export for the session id")
        try expectEqual(value(after: "--time-limit", in: arguments), "600", "Vibe stops itself at the reply limit")
        try expectEqual(arguments.last, "-p", "the prompt comes from stdin")
        try expect(!arguments.contains("--resume"), "a new conversation")

        let unlimited = VibeCLI.replyArguments(policy: .allOff, sessionID: nil, workspace: workspace,
                                               outputDirectory: out, timeout: 365 * 86_400)
        try expect(!unlimited.contains("--time-limit"), "no limit is not passed as a year")
    },

    Check(name: "Vibe enables only the switched-on tools, never sub-agents or memory") {
        let arguments = VibeCLI.replyArguments(
            policy: AgentToolPolicy(enabled: [.readFiles, .githubAccess, .remember]), sessionID: "abc-123_X",
            workspace: URL(fileURLWithPath: "/tmp/ws"), outputDirectory: URL(fileURLWithPath: "/tmp/out"), timeout: 60
        )
        try expectEqual(values(after: "--enabled-tools", in: arguments), ["read_file", "grep", "bash"],
                        "read tools plus the shell for GitHub")
        try expect(arguments.contains("--auto-approve"), "a headless turn approves only the enabled tools")
        try expect(!arguments.contains("--disabled-tools"), "not everything disabled")
        try expect(!arguments.contains("task") && !arguments.contains("skill"), "no sub-agents or skills")
        try expectEqual(value(after: "--resume", in: arguments), "abc-123_X", "continues the saved conversation")

        for unsafe in ["--yolo", "../x", "a b", ""] {
            let rejected = VibeCLI.replyArguments(policy: .allOff, sessionID: unsafe, workspace: URL(fileURLWithPath: "/tmp"),
                                                  outputDirectory: URL(fileURLWithPath: "/tmp/o"), timeout: 60)
            try expect(!rejected.contains("--resume"), "unsafe id \(unsafe) is not passed")
        }
        try expectEqual(VibeCLI.toolNames(for: AgentToolPolicy(enabled: [.editFiles, .useWeb])),
                        ["write_file", "edit", "web_fetch", "web_search"], "edit and web tools")
    },

    Check(name: "Vibe replies need a zero exit and a finished run, and keep the session id") {
        let finished = Data(#"{"outcome":"finished","session_id":"sess-1","error":null}"#.utf8)
        let ok = VibeCLI.interpret(CommandOutput(status: 0, stdout: "\u{1B}[94m Hello\n", stderr: ""), export: finished)
        try expectEqual(ok.text ?? "", "Hello", "reply text without colour codes")
        try expectEqual(ok.sessionID ?? "", "sess-1", "session id from export.json")

        let limit = Data(#"{"outcome":"turn_limit","session_id":"sess-1"}"#.utf8)
        try expect(VibeCLI.interpret(CommandOutput(status: 0, stdout: "partial", stderr: ""), export: limit).text == nil,
                   "a run that stopped early is not a reply")
        try expect(VibeCLI.interpret(CommandOutput(status: 2, stdout: "x", stderr: "boom"), export: nil).text == nil,
                   "nonzero exit is a failure")
        let failed = VibeCLI.interpret(CommandOutput(status: 1, stdout: "", stderr: "Error: session not found: sess-1"), export: nil)
        try expect(failed.mentionsSession, "a missing session starts a new conversation")
        try expectEqual(failed.failureReason ?? "", "Error: session not found: sess-1", "short reason")
        let link = VibeCLI.interpret(CommandOutput(status: 1, stdout: "", stderr: "Error: open https://example.com/login?code=1"), export: nil)
        try expect(link.failureReason == nil, "a line with a link is never posted")
        let unrelated = VibeCLI.interpret(CommandOutput(status: 2, stdout: "", stderr: "rate limit"), export: nil)
        try expect(!unrelated.mentionsSession, "an unrelated failure keeps the conversation")
    },

    Check(name: "Vibe counts as signed in only when it has a key somewhere") {
        try expectEqual(VibeCLI.authStatus(keychain: false, envFile: false, environment: false), .signedOut, "no key")
        if case .signedIn = VibeCLI.authStatus(keychain: true, envFile: false, environment: false) {} else {
            throw CheckFailure(message: "keychain item connects the seat")
        }
        if case .signedIn = VibeCLI.authStatus(keychain: false, envFile: true, environment: false) {} else {
            throw CheckFailure(message: ".env file connects the seat")
        }
        let missing = VibeCLI(home: URL(fileURLWithPath: "/nonexistent"), executableURL: URL(fileURLWithPath: "/nonexistent/vibe"),
                              keychainHasKey: { true })
        try expectEqual(missing.authStatus(), .cliMissing, "no executable")
        try expect(missing.signsInThroughTerminal && !missing.canSignOut, "sign-in in Terminal, no sign-out")
        try expectEqual(missing.loginArguments, ["--setup"], "Vibe's own setup screen")
    },

    Check(name: "Devin permission rules deny every switch that is off, and MCP always") {
        let off = DevinCLI.permissions(for: .allOff)
        try expectEqual(off.allow, [], "nothing allowed")
        try expectEqual(off.deny, ["read", "grep", "glob", "edit", "exec", "Fetch(*)", "mcp__*"], "everything denied")

        let some = DevinCLI.permissions(for: AgentToolPolicy(enabled: [.readFiles, .githubAccess, .remember]))
        try expectEqual(some.allow, ["read", "grep", "glob", "exec"], "read tools and the shell for GitHub")
        try expectEqual(some.deny, ["edit", "Fetch(*)", "mcp__*"], "the rest stays denied")

        let json = DevinCLI.configJSON(for: AgentToolPolicy(enabled: [.useWeb]))
        let object = try JSONSerialization.jsonObject(with: json) as? [String: Any]
        let permissions = object?["permissions"] as? [String: [String]]
        try expectEqual(permissions?["allow"] ?? [], ["Fetch(*)"], "config file allows the web")
        try expect(permissions?["deny"]?.contains("mcp__*") == true, "config file denies MCP")

        let arguments = DevinCLI.replyArguments(configFile: URL(fileURLWithPath: "/tmp/c.json"),
                                                promptFile: URL(fileURLWithPath: "/tmp/p.md"), continuing: false)
        try expectEqual(value(after: "--config", in: arguments), "/tmp/c.json", "app-written rules")
        try expectEqual(value(after: "--permission-mode", in: arguments), "normal", "rules decide; no bypass mode")
        try expect(!arguments.contains("dangerous") && !arguments.contains("--sandbox"), "never bypass")
        try expectEqual(value(after: "--prompt-file", in: arguments), "/tmp/p.md", "prompt from a file")
        try expect(!arguments.contains("--continue"), "first turn starts fresh")
        try expect(DevinCLI.replyArguments(configFile: URL(fileURLWithPath: "/c"), promptFile: URL(fileURLWithPath: "/p"),
                                           continuing: true).contains("--continue"), "later turns continue")
    },

    Check(name: "Devin account status reads the exit status and signed-out wording") {
        if case .signedIn = DevinCLI.parseAuthStatus(CommandOutput(status: 0, stdout: "Logged in as someone", stderr: "")) {} else {
            throw CheckFailure(message: "zero exit is signed in")
        }
        try expectEqual(DevinCLI.parseAuthStatus(CommandOutput(status: 1, stdout: "Not logged in. Run devin auth login", stderr: "")),
                        .signedOut, "signed out")
        try expectEqual(DevinCLI.parseAuthStatus(CommandOutput(status: 0, stdout: "You are not signed in", stderr: "")),
                        .signedOut, "wording wins over a zero exit")
        if case .unknown = DevinCLI.parseAuthStatus(CommandOutput(status: 3, stdout: "", stderr: "crash")) {} else {
            throw CheckFailure(message: "an unexplained failure must not connect the seat")
        }
    },

    Check(name: "status block marks unsupported switches and does not claim an unenforced workspace limit") {
        let briefing = AgentBriefing(
            seat: "vibe", otherAgents: [], policy: AgentToolPolicy(enabled: [.readFiles, .remember]),
            workspacePath: "/tmp/ws", supportedCapabilities: VibeCLI.supportedCapabilities, limitsWorkspace: false
        )
        let status = briefing.statusBlock()
        try expect(status.contains("Remember across conversations: not available for this seat"), "memory not available")
        try expect(status.contains("Read files: ON"), "supported switch on")
        try expect(!briefing.policy.isEnabled(.remember), "a saved switch the CLI cannot honour is dropped")
        try expect(status.contains("start in your workspace folder, /tmp/ws"), "says where tools start")
        try expect(!status.contains("only inside your workspace"), "no limit claimed")

        let claude = AgentBriefing(seat: "claude", otherAgents: [], policy: AgentToolPolicy(enabled: [.readFiles]),
                                   workspacePath: "/tmp/ws")
        try expect(claude.statusBlock().contains("only inside your workspace"), "existing seats keep their wording")
    },

    Check(name: "Vibe dispatcher posts the reply, keeps private notes out, and resumes the session") {
        let script = """
        #!/bin/sh
        out=""; resume=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --output-dir) out="$2"; shift ;;
            --resume) resume="$2"; shift ;;
          esac
          shift
        done
        prompt=$(/bin/cat)
        case "$prompt" in *PRIVATE_MARKER*) exit 41 ;; esac
        case "$prompt" in *"You are Vibe"*) ;; *) exit 43 ;; esac
        /usr/bin/printf '%s' '{"outcome":"finished","session_id":"vibe-session-1"}' > "$out/export.json"
        if [ -n "$resume" ]; then /usr/bin/printf 'resumed %s\\n' "$resume"; else /usr/bin/printf 'Vibe reply\\n'; fi
        """
        try withFakeCLI(named: "vibe", script: script) { root, executable in
            let mailbox = Mailbox(root: root)
            let cli = VibeCLI(home: root.appendingPathComponent("vibe-home"), executableURL: executable, keychainHasKey: { false })
            let dispatcher = CLISeatDispatcher(mailbox: mailbox, engine: VibeTurnEngine(cli: cli))
            _ = try mailbox.send(from: Seats.owner, to: "vibe", text: "PRIVATE_MARKER", isPrivate: true)
            _ = try mailbox.send(from: Seats.owner, to: "vibe", text: "FYI", quiet: true)
            try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "quiet and private notes do not wake Vibe")
            _ = try mailbox.send(from: Seats.owner, to: "vibe", text: "hello")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "posts a reply")
            try expectEqual(mailbox.pending(for: Seats.owner).map(\.text), ["Vibe reply"], "owner receives Vibe's answer")
            try expectEqual(SeatSessionStore(root: root, seat: "vibe").load() ?? "", "vibe-session-1", "session saved")
            _ = try mailbox.take(for: Seats.owner)
            _ = try mailbox.send(from: Seats.owner, to: "vibe", text: "again")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "second reply")
            try expectEqual(mailbox.pending(for: Seats.owner).map(\.text), ["resumed vibe-session-1"], "second turn resumes")
            try expect(FileManager.default.fileExists(atPath: dispatcher.workspace.path), "workspace created")
        }
    },

    Check(name: "Devin dispatcher writes deny rules, continues the conversation, and recovers from a lost one") {
        let script = """
        #!/bin/sh
        config=""; prompt=""; cont=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --config) config="$2"; shift ;;
            --prompt-file) prompt="$2"; shift ;;
            --continue) cont="yes" ;;
          esac
          shift
        done
        /usr/bin/grep -q 'mcp__\\*' "$config" || exit 44
        /usr/bin/grep -q '"exec"' "$config" || exit 45
        /usr/bin/grep -q 'STALE_MARKER' "$prompt" && [ -n "$cont" ] && { echo "Error: no previous session found" >&2; exit 1; }
        /usr/bin/grep -q 'You are Devin' "$prompt" || exit 43
        if [ -n "$cont" ]; then echo "continued"; else echo "Devin reply"; fi
        """
        try withFakeCLI(named: "devin", script: script) { root, executable in
            let mailbox = Mailbox(root: root)
            let cli = DevinCLI(home: root.appendingPathComponent("config/devin"), executableURL: executable)
            let dispatcher = CLISeatDispatcher(mailbox: mailbox, engine: DevinTurnEngine(cli: cli))
            _ = try mailbox.send(from: Seats.owner, to: "devin", text: "hello")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "posts a reply")
            try expectEqual(mailbox.pending(for: Seats.owner).map(\.text), ["Devin reply"], "first turn is fresh")
            _ = try mailbox.take(for: Seats.owner)
            _ = try mailbox.send(from: Seats.owner, to: "devin", text: "again")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "second reply")
            try expectEqual(mailbox.pending(for: Seats.owner).map(\.text), ["continued"], "second turn continues")
            _ = try mailbox.take(for: Seats.owner)
            _ = try mailbox.send(from: Seats.owner, to: "devin", text: "STALE_MARKER")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "retried without the lost conversation")
            try expectEqual(mailbox.pending(for: Seats.owner).map(\.text), ["Devin reply"], "fresh conversation after a lost one")
        }
    },

    Check(name: "seat session ids are plain tokens") {
        for good in ["abc", "a1-b2_c3", "11111111-1111-1111-1111-111111111111"] {
            try expect(SeatSessionStore.isSafe(good), "\(good) accepted")
        }
        for bad in ["", "-p", "../x", "a/b", "a b", "é", String(repeating: "a", count: 129)] {
            try expect(!SeatSessionStore.isSafe(bad), "\(bad) rejected")
        }
    },
]

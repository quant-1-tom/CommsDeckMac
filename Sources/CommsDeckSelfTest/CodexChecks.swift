//
//  CodexChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the Codex seat: sign-in parsing, the turn command line, the sandbox
//  profiles, the turn parser, and the dispatcher. A shell script stands in for the
//  real `codex` and prints the same JSON lines the real CLI prints.
//

import CommsDeckCore
import Foundation

// MARK: - Fake CLI

/// A temporary Codex home whose `bin/codex` answers sign-in, status and turns.
///
/// Turns write their arguments (NUL separated) to `last-args` and count in `calls`.
/// `mode` in the home folder picks the behaviour: empty for a normal answer, `stream`
/// for a command step before the reply, `fail` for a crash that prints a link,
/// `resumefail` to refuse `resume`, `silent` for no reply.
private struct FakeCodex {
    let home: URL
    let cli: CodexCLI

    static let threadID = "0196f2a4-1c2b-4d3e-8f40-123456789abc"

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-fakecodex-\(UUID().uuidString)", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = #"""
        #!/bin/sh
        if [ "$1" = "login" ] && [ "$2" = "status" ]; then
          if [ -f "$CODEX_HOME/signed-in" ]; then echo "Logged in using ChatGPT"; exit 0; fi
          echo "Not logged in" >&2; exit 1
        fi
        if [ "$1" = "login" ]; then
          echo "Follow these steps to sign in with ChatGPT using device code authorization:"
          echo "1. Open this link in your browser and sign in to your account"
          echo "   https://auth.example.com/codex/device"
          echo "2. Enter this one-time code (expires in 15 minutes)"
          echo "   GQOJ-1EWOS"
          sleep 0.3; touch "$CODEX_HOME/signed-in"; exit 0
        fi
        if [ "$1" = "logout" ]; then rm -f "$CODEX_HOME/signed-in"; echo "Successfully logged out"; exit 0; fi

        printf '%s\0' "$@" > "$CODEX_HOME/last-args"
        echo called >> "$CODEX_HOME/calls"
        MODE=$(cat "$CODEX_HOME/mode" 2>/dev/null)
        prev=""; RESUME=0; THREAD="0196f2a4-1c2b-4d3e-8f40-123456789abc"
        for a in "$@"; do
          if [ "$prev" = "resume" ]; then RESUME=1; THREAD="$a"; fi
          prev="$a"
        done
        if [ "$MODE" = "resumefail" ] && [ "$RESUME" = "1" ]; then
          echo "error: session not found" >&2; exit 1
        fi
        if [ "$MODE" = "fail" ]; then
          echo "error: sign in again at https://example.com/x?c=secret please" >&2; exit 1
        fi
        printf '{"type":"thread.started","thread_id":"%s"}\n' "$THREAD"
        echo '{"type":"turn.started"}'
        if [ "$MODE" = "pilot" ]; then
          printf '%s\n' '{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"I started the research.\n[[subagent: grok as Research]]\nReview the proposal."}}'
          echo '{"type":"turn.completed","usage":{}}'; exit 0
        fi
        if [ "$MODE" = "silent" ]; then
          echo '{"type":"turn.completed","usage":{}}'; exit 0
        fi
        if [ "$MODE" = "stream" ]; then
          echo '{"type":"item.completed","item":{"id":"r1","type":"reasoning","text":"I should look at the file first."}}'
          echo '{"type":"item.started","item":{"id":"c1","type":"command_execution","command":"cat hello.txt","status":"in_progress"}}'
          sleep 1.2
          echo '{"type":"item.completed","item":{"id":"c1","type":"command_execution","command":"cat hello.txt","status":"completed","exit_code":0,"aggregated_output":"hi"}}'
          echo '{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Done."}}'
          echo '{"type":"turn.completed","usage":{}}'
          exit 0
        fi
        echo '{"type":"item.completed","item":{"id":"r1","type":"reasoning","text":"Thinking first."}}'
        echo '{"type":"item.started","item":{"id":"c1","type":"command_execution","command":"ls","status":"in_progress"}}'
        echo '{"type":"item.completed","item":{"id":"c1","type":"command_execution","command":"ls","status":"failed","exit_code":1,"aggregated_output":"Operation not permitted"}}'
        echo '{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Pong from fake Codex."}}'
        echo '{"type":"turn.completed","usage":{}}'
        """#
        let executable = bin.appendingPathComponent("codex")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        cli = CodexCLI(home: home)
    }

    func setMode(_ mode: String) throws {
        try mode.write(to: home.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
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

/// Runs `body` with a fresh mailbox, a fake Codex, and a Codex dispatcher wired to both.
private func withCodexDispatcher(
    _ body: (Mailbox, FakeCodex, CodexDispatcher) throws -> Void
) throws {
    try withTemporaryMailbox { mailbox in
        let fake = try FakeCodex()
        defer { fake.cleanup() }
        let dispatcher = CodexDispatcher(mailbox: mailbox, cli: fake.cli, turnTimeout: 20)
        try body(mailbox, fake, dispatcher)
    }
}

/// Collects the progress reports a turn makes, from the background thread that reports them.
private final class CodexProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [GrokTurnProgress] = []

    func record(_ progress: GrokTurnProgress) {
        lock.lock(); items.append(progress); lock.unlock()
    }

    var all: [GrokTurnProgress] {
        lock.lock(); defer { lock.unlock() }
        return items
    }
}

/// Collects sign-in states from the background login session.
private final class CodexStateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [GrokLoginState] = []

    func record(_ state: GrokLoginState) {
        lock.lock(); recorded.append(state); lock.unlock()
    }

    var states: [GrokLoginState] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func wait(timeout: TimeInterval = 20, until done: ([GrokLoginState]) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if done(states) { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return done(states)
    }
}

private func isCodexTerminal(_ state: GrokLoginState) -> Bool {
    switch state {
    case .signedIn, .failed, .cancelled: return true
    default: return false
    }
}

private let codexLoginLink = URL(string: "https://auth.example.com/codex/device")!

/// The text of a TOML file between two header lines (exclusive of the first, up to the second).
private func tomlSection(_ text: String, from header: String, to nextHeader: String) -> String {
    guard let start = text.range(of: header) else { return "" }
    let rest = text[start.upperBound...]
    guard let end = rest.range(of: nextHeader) else { return String(rest) }
    return String(rest[..<end.lowerBound])
}

private let codexHomePath = "/Users/tester"
private let codexAppRoot = URL(fileURLWithPath: "/Users/tester/Library/Application Support/CommsDeck", isDirectory: true)

// MARK: - Checks

let codexChecks: [Check] = [

    // MARK: Sign-in status

    Check(name: "codex status: a logged-in CLI reports who is signed in") {
        let status = CodexCLI.parseLoginStatus(
            CommandOutput(status: 0, stdout: "Logged in using ChatGPT\n", stderr: "")
        )
        try expectEqual(status, .signedIn(summary: "Logged in using ChatGPT"), "signed in")
    },

    Check(name: "codex status: 'not logged in' is signed out, whichever stream it uses") {
        let onErr = CodexCLI.parseLoginStatus(CommandOutput(status: 1, stdout: "", stderr: "Not logged in\n"))
        try expectEqual(onErr, .signedOut, "signed out on stderr")
        let onOut = CodexCLI.parseLoginStatus(CommandOutput(status: 1, stdout: "Not logged in", stderr: ""))
        try expectEqual(onOut, .signedOut, "signed out on stdout")
    },

    Check(name: "codex status: a failed check is unknown, not signed out") {
        let failed = CodexCLI.parseLoginStatus(CommandOutput(status: 2, stdout: "", stderr: "boom\n"))
        guard case .unknown(let message) = failed else {
            throw CheckFailure(message: "expected unknown, got \(failed)")
        }
        try expect(message.contains("boom"), "message carries the reason: \(message)")

        let timedOut = CodexCLI.parseLoginStatus(CommandOutput(status: 0, stdout: "", stderr: "", timedOut: true))
        guard case .unknown = timedOut else {
            throw CheckFailure(message: "timeout should be unknown, got \(timedOut)")
        }
        let silent = CodexCLI.parseLoginStatus(CommandOutput(status: 0, stdout: "  \n", stderr: ""))
        guard case .unknown = silent else {
            throw CheckFailure(message: "silent success should be unknown, got \(silent)")
        }
    },

    Check(name: "codex status: a missing binary says cli missing") {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-nocodex-\(UUID().uuidString)", isDirectory: true)
        try expectEqual(CodexCLI(home: empty).authStatus(), .cliMissing, "status without a binary")
    },

    Check(name: "codex status: a fake CLI is checked through its real status command") {
        let fake = try FakeCodex()
        defer { fake.cleanup() }
        try expectEqual(fake.cli.authStatus(), .signedOut, "signed out before sign-in")
        try "".write(to: fake.home.appendingPathComponent("signed-in"), atomically: true, encoding: .utf8)
        try expectEqual(fake.cli.authStatus(), .signedIn(summary: "Logged in using ChatGPT"), "signed in after")
    },

    Check(name: "codex sign-in: the one-time code is surfaced with the link, then the account is verified") {
        let fake = try FakeCodex()
        defer { fake.cleanup() }

        let recorder = CodexStateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isCodexTerminal) }, "attempt ends")

        let states = recorder.states
        try expect(
            states.contains(.awaitingBrowser(codexLoginLink, code: "GQOJ-1EWOS")),
            "link and code surfaced: \(states)"
        )
        try expectEqual(
            states.last,
            .signedIn(summary: "Logged in using ChatGPT"),
            "ends signed in after the status check"
        )
    },

    // MARK: Turn command line

    Check(name: "codex turn: with every switch off, shell and web are removed and memory is off") {
        let request = CodexTurnRequest(
            prompt: "Hello",
            rules: "Be brief.",
            threadID: nil,
            workspace: URL(fileURLWithPath: "/tmp/ws", isDirectory: true),
            policy: .allOff
        )
        let arguments = request.cliArguments()
        try expect(!arguments.contains("--max-turns"), "Codex launches without a turn cap")
        try expectEqual(Array(arguments.prefix(5)), ["exec", "--json", "--skip-git-repo-check", "-C", "/tmp/ws"], "base")
        try expectEqual(arguments.last, "Hello", "prompt is last on a new thread")
        try expect(!arguments.contains("resume"), "no resume for a new thread")
        try expect(arguments.contains("features.shell_tool=false"), "shell tool off")
        try expect(arguments.contains("features.unified_exec=false"), "unified exec off")
        try expect(arguments.contains("web_search=\"disabled\""), "web search disabled")
        try expect(arguments.contains("features.memories=false"), "memory off")
        try expect(arguments.contains("default_permissions=\"commsdeck-read\""), "read-only profile")
        try expect(arguments.contains("approval_policy=\"never\""), "never asks for approval")
    },

    Check(name: "codex turn: each switch maps to its Codex setting") {
        let policy = AgentToolPolicy(enabled: [.readFiles, .useWeb, .remember])
        let request = CodexTurnRequest(
            prompt: "Hi",
            rules: "",
            threadID: nil,
            workspace: URL(fileURLWithPath: "/tmp/ws", isDirectory: true),
            policy: policy
        )
        let overrides = request.configOverrides()
        try expect(overrides.contains("features.shell_tool=false") == false, "shell stays on when reading files")
        try expect(overrides.contains("web_search=\"live\""), "web on")
        try expect(overrides.contains("features.memories=true"), "memory on")
        try expect(overrides.contains("default_permissions=\"commsdeck-read\""), "reading only uses the read profile")

        let writing = CodexTurnRequest(
            prompt: "Hi", rules: "", threadID: nil,
            workspace: URL(fileURLWithPath: "/tmp/ws", isDirectory: true),
            policy: AgentToolPolicy(enabled: [.editFiles])
        ).configOverrides()
        try expect(writing.contains("default_permissions=\"commsdeck-write\""), "editing uses the write profile")

        let shell = CodexTurnRequest(
            prompt: "Hi", rules: "", threadID: nil,
            workspace: URL(fileURLWithPath: "/tmp/ws", isDirectory: true),
            policy: AgentToolPolicy(enabled: [.runCommands])
        ).configOverrides()
        try expect(shell.contains("default_permissions=\"commsdeck-write-net\""), "commands use the network profile")
        try expect(!shell.contains("features.shell_tool=false"), "shell tool on")
    },

    Check(name: "codex turn: a reply continues the saved thread with resume before the prompt") {
        let request = CodexTurnRequest(
            prompt: "Again?",
            rules: "",
            threadID: FakeCodex.threadID,
            workspace: URL(fileURLWithPath: "/tmp/ws", isDirectory: true),
            policy: .allOff
        )
        let arguments = request.cliArguments()
        try expect(!arguments.contains("--max-turns"), "Codex launches without a turn cap")
        try expectEqual(
            Array(arguments.suffix(3)),
            ["resume", FakeCodex.threadID, "Again?"],
            "resume, thread, then prompt"
        )
    },

    Check(name: "codex turn: rules are passed as developer instructions with quotes escaped") {
        let request = CodexTurnRequest(
            prompt: "x",
            rules: "Say \"hi\" and \\ stop",
            threadID: nil,
            workspace: URL(fileURLWithPath: "/tmp/ws", isDirectory: true),
            policy: .allOff
        )
        let override = request.configOverrides().first { $0.hasPrefix("developer_instructions=") }
        try expectEqual(
            override,
            "developer_instructions=\"Say \\\"hi\\\" and \\\\ stop\"",
            "TOML string with escapes"
        )
    },

    // MARK: Sandbox profiles

    Check(name: "codex sandbox: three profiles, with network only on the command profile") {
        let text = CodexSandbox.configFile(appRoot: codexAppRoot, home: URL(fileURLWithPath: codexHomePath))
        try expect(text.contains("default_permissions = \"commsdeck-read\""), "default profile is read-only")
        try expect(
            text.contains("[permissions.commsdeck-write-net.network]\nenabled = true"),
            "command profile has network"
        )
        try expect(
            text.contains("[permissions.commsdeck-write.network]\nenabled = false"),
            "write profile has no network"
        )
        try expect(
            text.contains("[permissions.commsdeck-read.network]\nenabled = false"),
            "read profile has no network"
        )
    },

    Check(name: "codex sandbox: app folders are denied by path, and globs sit under the workspace table") {
        let text = CodexSandbox.configFile(appRoot: codexAppRoot, home: URL(fileURLWithPath: codexHomePath))
        let exact = tomlSection(
            text,
            from: "[permissions.commsdeck-read.filesystem]",
            to: "[permissions.commsdeck-read.filesystem.\":workspace_roots\"]"
        )
        let workspace = tomlSection(
            text,
            from: "[permissions.commsdeck-read.filesystem.\":workspace_roots\"]",
            to: "[permissions.commsdeck-read.network]"
        )
        try expect(
            !exact.contains("\"~/Library/Application Support/CommsDeck/codex\" = \"deny\""),
            "Codex's own folder stays readable, because the sandbox runs its binary from there"
        )
        try expect(
            exact.contains("\"~/Library/Application Support/CommsDeck/codex/auth.json\" = \"deny\""),
            "Codex's sign-in file is denied"
        )
        try expect(
            exact.contains("\"~/Library/Application Support/CommsDeck/grok\" = \"deny\""),
            "Grok's folder is denied too"
        )
        try expect(!exact.contains("*"), "no globs in the exact-path table")
        try expect(workspace.contains("\".\" = \"read\""), "workspace is readable in the read profile")
        try expect(workspace.contains("*"), "glob denies sit under the workspace table")
    },

    Check(name: "codex sandbox: the other CLI homes, the other seats' work folders and credential globs are denied") {
        let text = CodexSandbox.configFile(appRoot: codexAppRoot, home: URL(fileURLWithPath: codexHomePath))
        let exact = tomlSection(
            text,
            from: "[permissions.commsdeck-read.filesystem]",
            to: "[permissions.commsdeck-read.filesystem.\":workspace_roots\"]"
        )
        for cli in ["claude", "devin", "github", "grok", "vibe"] {
            try expect(
                exact.contains("\"~/Library/Application Support/CommsDeck/\(cli)\" = \"deny\""),
                "\(cli)'s home is denied"
            )
        }
        for seat in ["claude", "devin", "grok", "vibe"] {
            try expect(
                exact.contains("\"~/Library/Application Support/CommsDeck/agents/\(seat)\" = \"deny\""),
                "seat \(seat)'s work folder is denied"
            )
        }
        try expect(
            !exact.contains("\"~/Library/Application Support/CommsDeck/agents\" = \"deny\""),
            "agents/ itself is not denied: Codex's workspace lives under it"
        )
        try expect(
            !exact.contains("\"~/Library/Application Support/CommsDeck/agents/codex\" = \"deny\""),
            "Codex's own work folder is not denied"
        )
        let workspace = tomlSection(
            text,
            from: "[permissions.commsdeck-read.filesystem.\":workspace_roots\"]",
            to: "[permissions.commsdeck-read.network]"
        )
        for glob in ["**/auth.json", "**/.credentials.json"] {
            try expect(workspace.contains("\"\(glob)\" = \"deny\""), "\(glob) is denied in the workspace")
        }
        let github = tomlSection(
            text,
            from: "[permissions.\(CodexSandbox.githubProfile).filesystem]",
            to: "[permissions.\(CodexSandbox.githubProfile).filesystem.\":workspace_roots\"]"
        )
        try expect(
            !github.contains("\"~/Library/Application Support/CommsDeck/github\" = \"deny\""),
            "the github profile keeps the gh home readable, because gh runs from there"
        )
        let shell = tomlSection(
            text,
            from: "[permissions.\(CodexSandbox.networkWriteProfile).filesystem]",
            to: "[permissions.\(CodexSandbox.networkWriteProfile).filesystem.\":workspace_roots\"]"
        )
        try expect(
            shell.contains("\"~/Library/Application Support/CommsDeck/github\" = \"deny\""),
            "the shell profile still denies the gh home"
        )
    },

    Check(name: "codex sandbox: install writes the profiles once and rewrites them when they change") {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-codexsbx-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try CodexSandbox.install(appRoot: codexAppRoot, codexHome: home, home: URL(fileURLWithPath: codexHomePath))
        let file = home.appendingPathComponent("config.toml")
        let written = try String(contentsOf: file, encoding: .utf8)
        try expectEqual(
            written,
            CodexSandbox.configFile(appRoot: codexAppRoot, home: URL(fileURLWithPath: codexHomePath)),
            "file matches the generated profiles"
        )
        try "stale".write(to: file, atomically: true, encoding: .utf8)
        try CodexSandbox.install(appRoot: codexAppRoot, codexHome: home, home: URL(fileURLWithPath: codexHomePath))
        try expectEqual(
            try String(contentsOf: file, encoding: .utf8),
            written,
            "a stale file is replaced"
        )
    },

    // MARK: Parsing the turn output

    Check(name: "codex parser: a finished turn yields the thread, reasoning, a failed command step, and the reply") {
        let sample = #"""
        {"type":"thread.started","thread_id":"0196f2a4-1c2b-4d3e-8f40-123456789abc"}
        {"type":"turn.started"}
        {"type":"item.completed","item":{"id":"item_0","type":"reasoning","text":"Planning the reply"}}
        {"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"cat hello.txt","status":"in_progress"}}
        {"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"cat hello.txt","status":"failed","exit_code":1,"aggregated_output":"cat: hello.txt: Operation not permitted"}}
        {"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"I could not read it."}}
        {"type":"turn.completed","usage":{"input_tokens":1}}
        """#
        let output = CodexTurnParser.parse(sample)
        try expectEqual(output.threadID, "0196f2a4-1c2b-4d3e-8f40-123456789abc", "thread id")
        try expect(output.sawCompleted, "turn completed")
        try expectEqual(output.reply, "I could not read it.", "reply is the agent message")
        try expectEqual(output.steps.count, 1, "one command step")
        try expectEqual(output.steps.first?.didFail, true, "the command failed")
        try expect(output.steps.first?.label.contains("cat hello.txt") == true, "step names the command")
        try expect(output.reasoningParts.contains("Planning the reply"), "reasoning kept")
        try expectEqual(output.failureMessage, nil, "no failure")
    },

    Check(name: "codex parser: a real transcript with a metadata warning still yields the reply") {
        // Captured from codex 0.173.0 against a local stand-in model. The warning is an
        // `error` item, which must not count as a failure.
        let sample = #"""
        {"type":"thread.started","thread_id":"01a23b57-e263-7cf2-9fa2-2d67866f39f9"}
        {"type":"item.completed","item":{"id":"item_0","type":"error","message":"Model metadata for `mock-model` not found. Defaulting to fallback metadata; this can degrade performance and cause issues."}}
        {"type":"turn.started"}
        {"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"ok"}}
        {"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":5,"reasoning_output_tokens":0}}
        """#
        let output = CodexTurnParser.parse(sample)
        try expect(output.sawCompleted, "completed")
        try expectEqual(output.reply, "ok", "reply")
        try expectEqual(output.threadID, "01a23b57-e263-7cf2-9fa2-2d67866f39f9", "thread id")
        try expectEqual(output.failureMessage, nil, "warning is not a failure")
    },

    Check(name: "codex parser: a failed turn is not completed and keeps the error") {
        let sample = #"""
        {"type":"thread.started","thread_id":"0196f2a4-1c2b-4d3e-8f40-123456789abc"}
        {"type":"turn.failed","error":{"message":"usage limit reached"}}
        """#
        let output = CodexTurnParser.parse(sample)
        try expect(!output.sawCompleted, "not completed")
        try expect(output.failureMessage?.contains("usage limit") == true, "error kept: \(output.failureMessage ?? "nil")")
        try expectEqual(output.reply, "", "no reply")
    },

    Check(name: "codex parser: lines that are not JSON are ignored") {
        let output = CodexTurnParser.parse("WARNING: something\n{not json\n")
        try expect(!output.sawCompleted, "nothing completed")
        try expectEqual(output.reply, "", "no reply")
    },

    Check(name: "cli errors: warnings and notices are skipped, the real error line is reported") {
        let stderr = """
        Reading additional input from stdin...
        2026-12-03T10:09:12.950065Z ERROR codex_core::session: Failed to create session: sandbox helper failed
        Error: thread/start: thread/start failed: error creating thread: sandbox helper failed (code -32603)
        """
        try expectEqual(
            CLIErrorText.reason(in: stderr),
            "Error: thread/start: thread/start failed: error creating thread: sandbox helper failed (code -32603)",
            "the final Error: line"
        )
        try expectEqual(CLIErrorText.reason(in: "Reading additional input from stdin...\n"), nil, "notice alone is not a reason")
        try expectEqual(CLIErrorText.reason(in: "Reading additional input from stdin...\nquota exceeded\n"), "quota exceeded", "falls back to the last line")
        let grokStderr = "warning: --disallowed-tools \"generate_image\" names no tool, so it removes nothing\nError: Not signed in. Run grok login.\n"
        try expectEqual(CLIErrorText.reason(in: grokStderr), "Error: Not signed in. Run grok login.", "Grok's warning is not the reason")
    },

    Check(name: "codex commands: the label names the command without the shell wrapper") {
        let label = CodexTurnParser.commandLabel("/bin/zsh -lc \"cat hello.txt\"")
        try expect(label.contains("cat hello.txt"), "names the file: \(label)")
        try expect(!label.contains("/bin/zsh"), "no shell path: \(label)")
        try expect(!CodexTurnParser.commandLabel(nil).isEmpty, "a label even with no command")
    },

    Check(name: "codex progress: steps, reasoning and the reply start are tracked as lines arrive") {
        var progress = GrokTurnProgress()
        CodexTurnParser.applyProgress(line: "not json", to: &progress)
        try expectEqual(progress.toolSteps, 0, "junk ignored")

        CodexTurnParser.applyProgress(
            line: #"{"type":"item.completed","item":{"id":"r1","type":"reasoning","text":"Checking the folder"}}"#,
            to: &progress
        )
        try expect(progress.reasoning.contains("Checking the folder"), "reasoning shown")

        CodexTurnParser.applyProgress(
            line: #"{"type":"item.started","item":{"id":"c1","type":"command_execution","command":"ls","status":"in_progress"}}"#,
            to: &progress
        )
        try expectEqual(progress.toolSteps, 1, "one step started")
        try expect(progress.activity?.contains("ls") == true, "activity names the command: \(progress.activity ?? "nil")")

        CodexTurnParser.applyProgress(
            line: #"{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Done."}}"#,
            to: &progress
        )
        try expect(progress.isWritingReply, "reply has started")
    },

    // MARK: Session store

    Check(name: "codex session: the thread id is saved, read back, and cleared") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-codexsession-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CodexSessionStore(root: root)
        try expectEqual(store.load(), nil, "nothing saved yet")
        try store.save(threadID: FakeCodex.threadID)
        try expectEqual(store.load(), FakeCodex.threadID, "saved id is read back")
        store.clear()
        try expectEqual(store.load(), nil, "cleared")
    },

    Check(name: "codex full access: fresh and resumed arguments require explicit opt-in") {
        for threadID in [nil, FakeCodex.threadID] {
            var request = CodexTurnRequest(prompt: "Review this task.", rules: "Reply briefly.",
                                           threadID: threadID, workspace: URL(fileURLWithPath: "/tmp"),
                                           policy: AgentToolPolicy(enabled: []))
            let defaultArgs = request.cliArguments()
            let bypass = "--dangerously-bypass-approvals-and-sandbox"
            try expect(!defaultArgs.contains(bypass), "request defaults to sandboxed")
            try expect(defaultArgs.contains("default_permissions=\"\(CodexSandbox.readProfile)\""), "the sandbox profile is present")

            request.fullAccess = true
            let fullArgs = request.cliArguments()
            try expectEqual(fullArgs.filter { $0 == bypass }.count, 1, "opt-in adds exactly one bypass flag")
            try expect(!fullArgs.contains { $0.hasPrefix("default_permissions=") }, "opt-in omits the sandbox profile")
            try expect(fullArgs.contains("features.shell_tool=false"), "opt-in preserves the tool switch")
            try expectEqual(fullArgs.last, defaultArgs.last, "the prompt stays at the end")
        }
    },

    Check(name: "codex full access: only opted-in crew turns bypass the sandbox") {
        try withCodexDispatcher { mailbox, fake, dispatcher in
            let hub = SubagentHub(root: mailbox.root, schedule: { $0() })
            hub.register(dispatcher)
            var policy = AgentToolPolicy(enabled: [])
            policy.set(AgentSwitch.administrator, to: true)
            policy.set(AgentCapability.subagents, to: true)
            try AgentToolStore(root: mailbox.root).save(policy, seat: "codex")

            let settings = CodexFullAccess(root: mailbox.root)
            let bypass = "--dangerously-bypass-approvals-and-sandbox"
            let profile = "default_permissions=\"\(policy.codexProfile)\""
            func send(_ tag: String) throws {
                let result = hub.handle(reply: "\(tag)\nReview this task.", caller: .pilot(seat: "codex"), callerPolicy: policy)
                try expectEqual(result.notices, [], "crew task accepted")
            }

            try expect(!settings.load(), "a missing setting defaults off")
            try send("[[subagent: codex as Audit]]")
            try expect(!fake.lastArguments.contains(bypass), "default launch is sandboxed")
            try expect(fake.lastArguments.contains(profile), "default launch uses the existing profile")
            try expectEqual(hub.store.node(path: "Audit")?.fullAccess, false, "default launch has no badge")

            try settings.save(true)
            try expect(CodexFullAccess(root: mailbox.root).load(), "a fresh store reads the opt-in")
            try send("[[subagent: Audit]]")
            try expectEqual(fake.lastArguments.filter { $0 == bypass }.count, 1, "resumed crew turn bypasses the sandbox")
            try expect(!fake.lastArguments.contains(profile), "full access omits the per-turn sandbox profile")
            try expect(fake.lastArguments.contains { $0.contains("Full access is enabled for this Codex turn.") },
                       "the crew prompt describes the actual permissions")
            try expectEqual(hub.store.node(path: "Audit")?.fullAccess, true, "full access launch has a badge")

            _ = try mailbox.send(from: Seats.owner, to: "codex", text: "Reply directly.")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "direct seat reply")
            try expect(!fake.lastArguments.contains(bypass), "direct seat reply stays sandboxed while enabled")

            try settings.save(false)
            try expectEqual(hub.store.node(path: "Audit")?.fullAccess, true, "changing the setting preserves the last launch badge")
            try send("[[subagent: Audit]]")
            try expect(!fake.lastArguments.contains(bypass), "the next turn after disabling is sandboxed")
            try expect(fake.lastArguments.contains(profile), "disabling restores the existing profile")
            try expectEqual(hub.store.node(path: "Audit")?.fullAccess, false, "sandboxed launch clears the badge")
        }
    },

    Check(name: "pilot dispatch: owner notes and orbital results use the shared role") {
        try withCodexDispatcher { mailbox, fake, dispatcher in
            let pilot = PilotStore(root: mailbox.root)
            let hub = SubagentHub(root: mailbox.root, schedule: { $0() })
            let fakeGrok = try FakeTurnGrok()
            defer { fakeGrok.cleanup() }
            let incoming = GrokDispatcher(mailbox: mailbox, cli: fakeGrok.cli, turnTimeout: 20)
            incoming.subagentHub = hub
            dispatcher.subagentHub = hub
            hub.register(incoming)
            var policy = AgentToolPolicy(enabled: [])
            policy.set(AgentCapability.subagents, to: true)
            let tools = AgentToolStore(root: mailbox.root)
            try tools.save(policy, seat: "codex")
            try tools.save(policy, seat: "grok")

            let request = try mailbox.send(from: Seats.owner, to: Seats.pilot, text: "Review my proposal.")
            let hidden = try mailbox.send(from: Seats.owner, to: Seats.pilot, text: "Private", isPrivate: true)
            try expect(!dispatcher.hasWork(), "shared work waits for a pilot")
            pilot.choose("codex", reason: "owner", tree: hub.store.counts())
            try fake.setMode("pilot")
            try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "pilot replies")
            try expect(fake.lastArguments.contains { $0.contains("[Handover]") && $0.contains(request.text) },
                       "prompt includes handover and the owner's note")
            try expectEqual(mailbox.timeline().last?.text, "I started the research.", "delegation tag is removed")
            try expectEqual(mailbox.timeline().last?.via, Seats.pilot, "reply belongs to the shared conversation")
            try expectEqual(mailbox.deliveryReport(for: request).recipients.first?.takenBy, "codex", "taking seat is recorded")
            try expectEqual(mailbox.pending(for: Seats.pilot), [hidden], "private note stays queued")
            try expectEqual(hub.store.orbitals().first?.name, "Research", "task became an orbital")
            try expect(dispatcher.hasWork(), "orbital completion wakes the pilot")
            try expect(fakeGrok.lastArguments.contains {
                $0.contains("[Comms Deck orbital task]") && $0.contains("Review the proposal.")
            }, "the actual Grok executor receives the orbital briefing")

            try fake.setMode("fail")
            guard case .failed = dispatcher.processInbox() else {
                throw CheckFailure(message: "the fake Pilot turn should fail")
            }
            try expect(hub.hasWakingResults, "a CLI failure keeps the report available for handover")
            try expect(!dispatcher.hasWork(), "an identical failed batch does not loop")
            let queued = try mailbox.send(from: Seats.owner, to: Seats.pilot, text: "Any progress?")

            try fake.setMode("stream")
            let interrupted = dispatcher.processInbox { _ in
                pilot.choose("grok", reason: "owner", tree: hub.store.counts())
            }
            try expectEqual(interrupted, .nothingToDo(heldPrivate: 0), "outgoing pilot cannot publish")
            try expect(hub.hasWakingResults, "result claim was released")
            try expect(!dispatcher.hasWork(), "outgoing seat leaves shared work for the new pilot")

            try expectEqual(mailbox.pending(for: Seats.pilot), [hidden, queued], "the interrupted turn leaves the request queued")
            try expect(incoming.hasWork(), "the incoming seat can claim the shared work")
            try expectEqual(incoming.processInbox(), .replied(recipient: Seats.owner), "the new seat answers")
            try expect(fakeGrok.lastArguments.contains {
                $0.contains("Pong from fake Grok.") && $0.contains(queued.text)
                    && $0.contains("I started the research.") && $0.contains("[Handover]")
            }, "handover sees the waiting result, new note, and earlier pilot conversation")
            try expectEqual(hub.store.orbitals().first?.adoptedEpoch, pilot.load().epoch, "crew was adopted")
            try expect(!hub.hasWakingResults && !incoming.hasWork(), "work is acknowledged")
        }
    },

    Check(name: "pilot dispatch: an interrupted owner note remains available after a swap") {
        try withCodexDispatcher { mailbox, fake, dispatcher in
            let pilot = PilotStore(root: mailbox.root)
            let tree = SubagentTreeCounts(orbitals: 0, suborbitals: 0)
            pilot.choose("codex", reason: "owner", tree: tree)
            let request = try mailbox.send(from: Seats.owner, to: Seats.pilot, text: "Keep this request.")
            try fake.setMode("stream")
            _ = dispatcher.processInbox { _ in
                pilot.choose("grok", reason: "owner", tree: tree)
            }
            try expectEqual(mailbox.pending(for: Seats.pilot), [request], "note is still waiting")
            try expectEqual(mailbox.timeline(), [request], "stale output was discarded")
            try expectEqual(pilot.load().handoverPendingFor, "grok", "incoming handover is intact")
        }
    },

    // MARK: Dispatcher, end to end with the fake CLI

    Check(name: "codex dispatcher: a note to Codex is answered and the reply lands in the thread") {
        try withCodexDispatcher { mailbox, fake, dispatcher in
            try mailbox.send(from: "owner", to: "codex", text: "Ping?")
            try expect(dispatcher.hasWork(), "work is waiting")

            let outcome = dispatcher.processInbox()
            try expectEqual(outcome, .replied(recipient: "owner"), "outcome")

            let timeline = mailbox.timeline()
            try expectEqual(timeline.count, 2, "question and answer")
            try expectEqual(timeline[1].from, "codex", "answer is from codex")
            try expectEqual(timeline[1].to, "owner", "answer goes to the sender")
            try expectEqual(timeline[1].text, "Pong from fake Codex.", "reply text")
            try expectEqual(fake.callCount, 1, "one turn")
            try expect(fake.lastArguments.contains("exec"), "runs exec")
            try expect(fake.lastArguments.contains("--json"), "asks for JSON lines")
            try expectEqual(mailbox.pendingCount(for: "codex"), 0, "inbox empty")
            try expectEqual(mailbox.seatState(for: "codex").presence, .idle, "idle after the turn")
            try expect(!dispatcher.hasWork(), "nothing waiting now")
        }
    },

    Check(name: "codex dispatcher: the second turn resumes the saved thread") {
        try withCodexDispatcher { mailbox, fake, dispatcher in
            try mailbox.send(from: "owner", to: "codex", text: "one")
            dispatcher.processInbox()
            try mailbox.send(from: "owner", to: "codex", text: "two")
            let outcome = dispatcher.processInbox()
            try expectEqual(outcome, .replied(recipient: "owner"), "second reply")
            try expectEqual(fake.callCount, 2, "two turns")
            let args = fake.lastArguments
            guard let index = args.firstIndex(of: "resume"), index + 1 < args.count else {
                throw CheckFailure(message: "second turn did not resume: \(args)")
            }
            try expectEqual(args[index + 1], FakeCodex.threadID, "resumes the saved thread")
        }
    },

    Check(name: "codex dispatcher: a stale thread is retried as a fresh conversation") {
        try withCodexDispatcher { mailbox, fake, dispatcher in
            try mailbox.send(from: "owner", to: "codex", text: "one")
            dispatcher.processInbox()
            try fake.setMode("resumefail")
            try mailbox.send(from: "owner", to: "codex", text: "two")
            let outcome = dispatcher.processInbox()
            try expectEqual(outcome, .replied(recipient: "owner"), "the retry answers")
            try expectEqual(fake.callCount, 3, "one turn, a refused resume, then the fresh retry")
            try expect(!fake.lastArguments.contains("resume"), "the retry starts fresh")
            try expectEqual(mailbox.timeline().last?.text, "Pong from fake Codex.", "the reply is posted")
        }
    },

    Check(name: "codex dispatcher: a failed turn posts a notice without the sign-in link") {
        try withCodexDispatcher { mailbox, fake, dispatcher in
            try fake.setMode("fail")
            try mailbox.send(from: "owner", to: "codex", text: "Ping?")
            let outcome = dispatcher.processInbox()
            guard case .failed = outcome else {
                throw CheckFailure(message: "expected failure, got \(outcome)")
            }
            let notice = mailbox.timeline().last?.text ?? ""
            try expect(notice.hasPrefix("[Comms Deck]"), "notice is marked: \(notice)")
            try expect(!notice.contains("c=secret"), "link query is not shown: \(notice)")
        }
    },

    Check(name: "codex dispatcher: while a turn runs, the reasoning and the command step are reported") {
        try withCodexDispatcher { mailbox, fake, dispatcher in
            try fake.setMode("stream")
            try mailbox.send(from: "owner", to: "codex", text: "Read it")
            let log = CodexProgressLog()
            let outcome = dispatcher.processInbox(onProgress: { log.record($0) })
            try expectEqual(outcome, .replied(recipient: "owner"), "outcome")
            let seen = log.all
            try expect(seen.contains { $0.toolSteps == 1 }, "a step was shown while the turn ran")
            try expect(seen.contains { $0.reasoning.contains("look at the file") }, "reasoning was shown")
            let saved = (try? FileManager.default.contentsOfDirectory(
                atPath: mailbox.root.appendingPathComponent("reasoning").path
            )) ?? []
            try expect(!saved.isEmpty, "the trace was saved for the reply")
        }
    },

    Check(name: "codex dispatcher: a turn that prints no reply is reported as a failure") {
        try withCodexDispatcher { mailbox, fake, dispatcher in
            try fake.setMode("silent")
            try mailbox.send(from: "owner", to: "codex", text: "Ping?")
            let outcome = dispatcher.processInbox()
            guard case .failed = outcome else {
                throw CheckFailure(message: "expected failure, got \(outcome)")
            }
            try expect(
                mailbox.timeline().last?.text.contains("without writing a reply") == true,
                "says why"
            )
        }
    },
]

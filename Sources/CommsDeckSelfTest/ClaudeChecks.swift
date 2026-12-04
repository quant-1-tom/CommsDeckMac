import CommsDeckCore
import Foundation

private final class ClaudeInstallerFixture: URLProtocol {
    static var status = 200
    static var body = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://claude.ai/install.sh",
              let response = HTTPURLResponse(url: url, statusCode: Self.status,
                                             httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

let claudeChecks: [Check] = [
    Check(name: "Claude Code installation requires a successful download and an executable") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-claude-install-check-\(UUID().uuidString)", isDirectory: true)
        let executable = root.appendingPathComponent("claude")
        let cli = ClaudeCLI(home: root, executableURL: executable)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ClaudeInstallerFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        ClaudeInstallerFixture.status = 503
        ClaudeInstallerFixture.body = Data("exit 0".utf8)
        var failure: String?
        do {
            try awaitValue { try await cli.install(session: session) }
        } catch {
            failure = error.localizedDescription
        }
        try expect(failure?.contains("Could not download") == true, "an HTTP error stops the install")

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let installer = """
        /usr/bin/printf '#!/bin/sh\\nexit 0\\n' > \(destination)
        /bin/chmod 700 \(destination)
        """
        ClaudeInstallerFixture.status = 200
        ClaudeInstallerFixture.body = Data(installer.utf8)
        try awaitValue { try await cli.install(session: session) }
        try expect(cli.isInstalled, "successful installation is visible to the same CLI instance")

        ClaudeInstallerFixture.status = 503
        try awaitValue { try await cli.install(session: session) }
    },

    Check(name: "Claude Code account status follows the CLI JSON") {
        let signedIn = CommandOutput(status: 0, stdout: #"{"loggedIn":true,"authMethod":"claude.ai"}"#, stderr: "")
        let signedOut = CommandOutput(status: 1, stdout: #"{"loggedIn":false}"#, stderr: "")
        let malformed = CommandOutput(status: 0, stdout: "unexpected output", stderr: "")
        try expectEqual(ClaudeCLI.parseAuthStatus(signedIn), .signedIn(summary: "Signed in to Claude Code"), "signed in")
        try expectEqual(ClaudeCLI.parseAuthStatus(signedOut), .signedOut, "signed out")
        if case .unknown = ClaudeCLI.parseAuthStatus(malformed) { return }
        throw CheckFailure(message: "unrecognized output must not connect the seat")
    },

    Check(name: "Claude Code replies use the successful JSON result") {
        let success = #"{"type":"result","subtype":"success","is_error":false,"result":" Hello\n"}"#
        let toolError = #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"Internal error"}"#
        try expectEqual(ClaudeCLI.replyText(from: CommandOutput(status: 0, stdout: success, stderr: "")),
                        "Hello", "the reply uses only result text")
        try expectEqual(ClaudeCLI.replyText(from: CommandOutput(status: 0, stdout: toolError, stderr: "")),
                        nil, "structured errors cannot become replies")
        try expectEqual(ClaudeCLI.replyText(from: CommandOutput(status: 1, stdout: success, stderr: "")),
                        nil, "nonzero exit is still failure")
    },

    Check(name: "Claude Code turns disable tools, hooks, external settings, and MCP, and can resume") {
        let arguments = ClaudeCLI.replyArguments(rules: "Reply rules")
        func value(after flag: String, in arguments: [String]) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        try expectEqual(value(after: "--tools", in: arguments), "", "no built-in tools")
        try expectEqual(value(after: "--allowedTools", in: arguments), nil, "nothing is pre-approved")
        try expectEqual(value(after: "--setting-sources", in: arguments), "", "no local or project config")
        try expectEqual(value(after: "--settings", in: arguments), #"{"disableAllHooks":true}"#, "no hooks")
        try expectEqual(value(after: "--mcp-config", in: arguments), #"{"mcpServers":{}}"#, "empty MCP list")
        try expect(arguments.contains("--strict-mcp-config"), "use only the supplied MCP list")
        try expect(!arguments.contains("--no-session-persistence"), "the conversation is saved for the next note")
        try expect(!arguments.contains("--resume"), "a new conversation has no resume id")
        try expectEqual(value(after: "--append-system-prompt", in: arguments), "Reply rules", "briefing rules")
        let session = "11111111-1111-1111-1111-111111111111"
        let resumed = ClaudeCLI.replyArguments(rules: "Reply rules", sessionID: session)
        try expect(!(arguments + resumed).contains("--max-turns"), "neither Claude launch mode supplies a turn cap")
        try expectEqual(value(after: "--resume", in: resumed), session, "resume the saved conversation")
        try expect(!resumed.contains("--no-session-persistence"), "a resumed conversation stays saved")
        let ignored = ClaudeCLI.replyArguments(rules: "Reply rules", sessionID: "not-a-session")
        try expect(!ignored.contains("--resume"), "a non-UUID is not passed to the CLI")

        let reading = ClaudeCLI.replyArguments(
            rules: "Reply rules",
            policy: AgentToolPolicy(enabled: [.readFiles, .githubAccess])
        )
        func enabled(_ flag: String, in arguments: [String]) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        try expectEqual(enabled("--tools", in: reading), "Read,Grep,Glob,Bash", "read and GitHub tools")
        try expectEqual(enabled("--allowedTools", in: reading), "Read,Grep,Glob,Bash", "those tools skip the prompt")
        try expect(!reading.contains("Task") && !reading.contains("WebFetch"), "sub-agents and the web stay off")
    },

    Check(name: "Claude dispatcher posts replies and keeps private notes out of the CLI") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-claude-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("claude")
        let script = """
        #!/bin/sh
        prompt=$(/bin/cat)
        case "$prompt" in *PRIVATE_MARKER*) exit 41 ;; esac
        case "$prompt" in *LIVE_MARKER*) ;; *) exit 42 ;; esac
        /usr/bin/printf '%s\\n' '{"type":"result","subtype":"success","is_error":false,"result":"Claude reply"}'
        """
        try expect(FileManager.default.createFile(
            atPath: executable.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]
        ), "create the fake Claude Code executable")

        let mailbox = Mailbox(root: root)
        let cli = ClaudeCLI(home: root.appendingPathComponent("config/claude"), executableURL: executable)
        let process = cli.makeProcess(arguments: cli.loginArguments)
        let directory = cli.home.appendingPathComponent("work", isDirectory: true)
        try expectEqual(process.currentDirectoryURL?.path, directory.path, "Claude uses an app-owned working directory")
        let contents = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try expectEqual(contents, [], "no project files")
        let dispatcher = ClaudeDispatcher(mailbox: mailbox, cli: cli)
        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "PRIVATE_MARKER", isPrivate: true)
        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "FYI", quiet: true)
        try expectEqual(dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "quiet and private notes do not wake Claude")
        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "LIVE_MARKER")
        try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "posts a reply from Claude")
        try expectEqual(mailbox.pending(for: "claude").map(\.text), ["PRIVATE_MARKER"], "private note stays queued")
        try expectEqual(mailbox.pending(for: Seats.owner).map(\.text), ["Claude reply"], "owner receives Claude's answer")
    },

    Check(name: "Claude Code keeps a conversation id and recognizes a missing one") {
        let session = "11111111-1111-1111-1111-111111111111"
        let success = #"{"type":"result","subtype":"success","is_error":false,"result":"Hello","session_id":"\#(session)"}"#
        let parsed = ClaudeCLI.interpret(CommandOutput(status: 0, stdout: success, stderr: ""))
        try expectEqual(parsed.text ?? "", "Hello", "reply text")
        try expectEqual(parsed.sessionID ?? "", session, "conversation id")
        try expect(!parsed.mentionsSession, "a successful reply is not a resume failure")

        let talking = #"{"type":"result","subtype":"success","is_error":false,"result":"the session is fine","session_id":"\#(session)"}"#
        try expect(!ClaudeCLI.interpret(CommandOutput(status: 0, stdout: talking, stderr: "")).mentionsSession,
                   "the word session in a reply is not a failure")

        let missing = ClaudeCLI.interpret(CommandOutput(
            status: 1, stdout: "", stderr: "No conversation found with session ID: stale"
        ))
        try expect(missing.text == nil, "no reply")
        try expect(missing.mentionsSession, "the CLI rejected the conversation")

        let other = ClaudeCLI.interpret(CommandOutput(status: 1, stdout: "", stderr: "rate limit"))
        try expect(!other.mentionsSession, "an unrelated failure does not drop the conversation")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-claude-session-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeSessionStore(root: root)
        try expect(store.load() == nil, "nothing saved yet")
        try store.save(sessionID: session)
        try expectEqual(store.load() ?? "", session, "saved id")
        try store.save(sessionID: "not-a-session")
        try expectEqual(store.load() ?? "", session, "a non-UUID is ignored")
        store.clear()
        try expect(store.load() == nil, "cleared")
    },

    Check(name: "earlier notes keep Claude's own thread and leave out private and other seats") {
        func note(_ id: String, from: String, to: String, text: String, isPrivate: Bool = false) -> Note {
            Note(id: id, from: from, to: to, time: "2026-12-03 15:30:00", machine: "m",
                 quiet: false, isPrivate: isPrivate, text: text)
        }
        let timeline = [
            note("1", from: "owner", to: "claude", text: "one"),
            note("2", from: "owner", to: "codex", text: "CODEX_ONLY"),
            note("3", from: "owner", to: "claude", text: "PRIVATE_BODY", isPrivate: true),
            note("4", from: "claude", to: "owner", text: "the review"),
            note("5", from: "owner", to: "claude", text: "please pass it on"),
        ]
        let kept = AgentBriefing.earlierNotes(in: timeline, seat: "claude", excluding: ["5"])
        try expectEqual(kept.map(\.id), ["1", "4"], "oldest first, without the note being answered")
        try expect(!kept.contains { $0.text.contains("CODEX_ONLY") || $0.text.contains("PRIVATE_BODY") },
                   "private notes and other seats stay out")

        let long = String(repeating: "B", count: 400)
        let sized = [
            note("a", from: "owner", to: "claude", text: String(repeating: "A", count: 400)),
            note("b", from: "owner", to: "claude", text: long),
            note("c", from: "owner", to: "claude", text: String(repeating: "C", count: 400)),
        ]
        let trimmed = AgentBriefing.earlierNotes(in: sized, seat: "claude", characterBudget: 800)
        try expectEqual(trimmed.map(\.id), ["b", "c"], "the newest notes win and the oldest is dropped")
        try expect(trimmed[0].text.hasSuffix("…"), "the note that does not fit is shortened")
        try expectEqual(trimmed[0].text.count, 241, "shortened to the remaining room")
        try expectEqual(trimmed[1].text, String(repeating: "C", count: 400), "the newest note stays whole")
    },

    Check(name: "Claude dispatcher resumes the saved conversation and seeds a new one with earlier notes") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-claude-memory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("claude")
        let session = "11111111-1111-1111-1111-111111111111"
        let script = """
        #!/bin/sh
        dir=$(dirname "$0")
        {
          printf 'CALL\\n'
          for arg in "$@"; do printf '%s\\n' "$arg"; done
          printf 'PROMPT\\n'
          cat
          printf '\\nEND\\n'
        } >> "$dir/calls.log"
        mode=""
        if [ -f "$dir/mode" ]; then mode=$(cat "$dir/mode"); fi
        if [ "$mode" = "resumefail" ]; then
          for arg in "$@"; do
            if [ "$arg" = "--resume" ]; then
              echo "No conversation found with session ID: stale" >&2
              exit 1
            fi
          done
        fi
        echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"Reviewing the note"}}}'
        echo '{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"Reviewing the note"},{"type":"tool_use","id":"read1","name":"Read"}]}}'
        echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"read1","is_error":false}]}}'
        printf '%s\\n' '{"type":"result","subtype":"success","is_error":false,"result":"Claude reply","session_id":"\(session)"}'
        """
        try expect(FileManager.default.createFile(
            atPath: executable.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]
        ), "create the fake Claude Code executable")
        let mailbox = Mailbox(root: root)
        let dispatcher = ClaudeDispatcher(
            mailbox: mailbox,
            cli: ClaudeCLI(home: root.appendingPathComponent("config/claude"), executableURL: executable)
        )
        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "FIRST_MARKER")
        var progress: [GrokTurnProgress] = []
        try expectEqual(dispatcher.processInbox { progress.append($0) }, .replied(recipient: Seats.owner), "first reply")
        try expect(progress.contains { $0.reasoning == "Reviewing the note" && $0.toolSteps == 1 },
                   "Claude reports thinking and tools without repeating the streamed summary")
        guard let reply = mailbox.timeline().first(where: { $0.from == "claude" }) else {
            throw CheckFailure(message: "Claude reply missing")
        }
        let trace = TurnTraceStore(root: root).load(noteID: reply.id)
        try expectEqual(trace?.reasoning, "Reviewing the note", "thinking is saved with the reply")
        try expectEqual(trace?.steps.first?.outcome, "completed", "tool results close steps")
        try expectEqual(ClaudeSessionStore(root: root).load() ?? "", session, "the conversation id is saved")

        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "SECOND_MARKER")
        try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "second reply")

        let resumed = try claudeCalls(in: root)
        try expectEqual(resumed.count, 2, "two turns")
        try expect(!resumed[0].arguments.contains("--resume"), "the first turn starts the conversation")
        try expect(resumed[1].arguments.contains("--resume"), "the second turn resumes it")
        try expectEqual(resumed[1].arguments.firstIndex(of: "--resume").map { resumed[1].arguments[$0 + 1] } ?? "",
                        session, "the saved id")
        try expect(!resumed[1].prompt.contains("FIRST_MARKER"), "a resumed turn is not handed the old notes again")
        try expect(!resumed[1].prompt.contains("Earlier notes"), "resume does not restate the thread")

        ClaudeSessionStore(root: root).clear()
        _ = try mailbox.send(from: Seats.owner, to: "codex", text: "CODEX_ONLY")
        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "PRIVATE_MARKER", isPrivate: true)
        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "THIRD_MARKER")
        try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "fresh reply after the id was cleared")
        let fresh = try claudeCalls(in: root)
        let seeded = fresh[2]
        try expect(!seeded.arguments.contains("--resume"), "a cleared id starts a new conversation")
        try expect(seeded.prompt.contains("Earlier notes you were part of"), "the new conversation is shown the thread")
        try expect(seeded.prompt.contains("FIRST_MARKER"), "the earlier note is included")
        try expect(seeded.prompt.contains("SECOND_MARKER"), "the later note is included")
        try expect(seeded.prompt.contains("THIRD_MARKER"), "the note being answered is included")
        try expect(!seeded.prompt.contains("CODEX_ONLY"), "another seat's note stays out")
        try expect(!seeded.prompt.contains("PRIVATE_MARKER"), "a private note stays out")

        try "resumefail".write(to: root.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
        _ = try mailbox.send(from: Seats.owner, to: "claude", text: "FOURTH_MARKER")
        try expectEqual(dispatcher.processInbox(), .replied(recipient: Seats.owner), "a rejected resume still gets an answer")
        let retried = try claudeCalls(in: root)
        try expectEqual(retried.count, 5, "the rejected resume was tried, then a fresh turn")
        try expect(retried[3].arguments.contains("--resume"), "the saved conversation was tried first")
        try expect(!retried[4].arguments.contains("--resume"), "the retry starts fresh")
        try expect(retried[4].prompt.contains("Earlier notes you were part of"), "the fresh retry can see the thread")
        try expectEqual(ClaudeSessionStore(root: root).load() ?? "", session, "the new conversation id replaces the rejected one")
    },
]

private struct ClaudeCall {
    var arguments: [String]
    var prompt: String
}

private func claudeCalls(in root: URL) throws -> [ClaudeCall] {
    let log = try String(contentsOf: root.appendingPathComponent("calls.log"), encoding: .utf8)
    return log.components(separatedBy: "\nEND\n").compactMap { chunk in
        guard let call = chunk.range(of: "CALL\n"), let prompt = chunk.range(of: "\nPROMPT\n") else { return nil }
        let arguments = chunk[call.upperBound..<prompt.lowerBound]
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !$0.isEmpty }
        return ClaudeCall(arguments: arguments, prompt: String(chunk[prompt.upperBound...]))
    }
}

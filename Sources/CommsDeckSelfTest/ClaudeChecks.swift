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

    Check(name: "Claude Code turns disable tools, hooks, external settings, MCP, and persistence") {
        let arguments = ClaudeCLI.replyArguments(rules: "Reply rules")
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        try expectEqual(value(after: "--tools"), "", "no built-in tools")
        try expectEqual(value(after: "--allowedTools"), nil, "nothing is pre-approved")
        try expectEqual(value(after: "--setting-sources"), "", "no local or project config")
        try expectEqual(value(after: "--settings"), #"{"disableAllHooks":true}"#, "no hooks")
        try expectEqual(value(after: "--mcp-config"), #"{"mcpServers":{}}"#, "empty MCP list")
        try expect(arguments.contains("--strict-mcp-config"), "use only the supplied MCP list")
        try expect(arguments.contains("--no-session-persistence"), "do not save the conversation")
        try expectEqual(value(after: "--append-system-prompt"), "Reply rules", "briefing rules")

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
]

import Foundation

/// Claude Code owns authentication. Comms Deck uses a separate configuration directory.
public struct ClaudeCLI: AgentCLI {
    public let home: URL
    public let executableURL: URL

    public init(home: URL, executableURL: URL) {
        self.home = home
        self.executableURL = executableURL
    }

    public static func appOwned(root: URL) -> ClaudeCLI {
        let user = FileManager.default.homeDirectoryForCurrentUser
        let standard = [
            user.appendingPathComponent(".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
        ]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = standard + path.split(separator: ":").filter { $0.hasPrefix("/") }.map {
            URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent("claude")
        }
        return ClaudeCLI(
            home: root.appendingPathComponent("config/claude", isDirectory: true),
            executableURL: candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) } ?? standard[0]
        )
    }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    /// Runs Anthropic's native user-local installer. Called only after the owner clicks Install.
    public func install(session: URLSession? = nil) async throws {
        guard !isInstalled else { return }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        let client = session ?? URLSession(configuration: configuration)
        defer { if session == nil { client.finishTasksAndInvalidate() } }

        let source = URL(string: "https://claude.ai/install.sh")!
        let data: Data
        do {
            let (body, response) = try await client.data(from: source)
            guard let http = response as? HTTPURLResponse,
                  http.url?.scheme == "https", (200..<300).contains(http.statusCode), !body.isEmpty else {
                throw InstallationError.download
            }
            data = body
        } catch {
            throw InstallationError.download
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("commsdeck-claude-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("install.sh")
        try data.write(to: script, options: .withoutOverwriting)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
        let inheritedKeys: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL"]
        var environment = ProcessInfo.processInfo.environment.filter { inheritedKeys.contains($0.key) }
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment

        let result = ProcessRunner.run(process, timeout: 300)
        if result.timedOut { throw InstallationError.timedOut }
        guard result.status == 0 else { throw InstallationError.failed(result.status) }
        guard isInstalled else { throw InstallationError.binaryMissing }
    }

    private enum InstallationError: LocalizedError {
        case download
        case timedOut
        case failed(Int32)
        case binaryMissing

        var errorDescription: String? {
            switch self {
            case .download: return "Could not download the Claude Code installer from Anthropic. Check your internet connection and try again."
            case .timedOut: return "The Claude Code installer timed out. Try again."
            case .failed(let status): return "The Claude Code installer failed (exit status \(status))."
            case .binaryMissing: return "The installer finished, but Comms Deck could not find the Claude Code executable."
            }
        }
    }

    public var loginArguments: [String] { ["auth", "login"] }

    public func makeProcess(arguments: [String], extraEnvironment: [String: String]) -> Process {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        // Use a dedicated directory with no project files or inherited project settings.
        let workingDirectory = home.appendingPathComponent("work", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: workingDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        // If setup failed and the directory is absent, Process.run fails before Claude starts.
        process.currentDirectoryURL = workingDirectory

        let inheritedKeys: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "PATH"]
        var environment = ProcessInfo.processInfo.environment.filter { inheritedKeys.contains($0.key) }
        for (key, value) in extraEnvironment { environment[key] = value }
        // Finder's PATH omits the usual directories for a Node-based Claude Code installation.
        environment["PATH"] = [executableURL.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                               environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        environment["CLAUDE_CONFIG_DIR"] = home.path
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

    public func authStatus() -> GrokAuthStatus {
        guard isInstalled else { return .cliMissing }
        return Self.parseAuthStatus(run(["auth", "status", "--json"], timeout: 25))
    }

    @discardableResult
    public func signOut() -> Bool {
        isInstalled && run(["auth", "logout"], timeout: 25).status == 0
    }

    public static func parseAuthStatus(_ output: CommandOutput) -> GrokAuthStatus {
        struct Status: Decodable { let loggedIn: Bool }
        if output.timedOut { return .unknown("Checking the Claude Code account timed out.") }
        guard let status = try? JSONDecoder().decode(Status.self, from: Data(output.stdout.utf8)) else {
            return .unknown("Claude Code did not return an account status. Check that the CLI is up to date.")
        }
        guard status.loggedIn else { return .signedOut }
        guard output.status == 0 else { return .unknown("Claude Code could not confirm the account.") }
        return .signedIn(summary: "Signed in to Claude Code")
    }

    /// Built-in Claude Code tools for the switches that are on. Empty means text only.
    /// Sub-agents, MCP, and hooks are never included.
    public static func toolList(for policy: AgentToolPolicy) -> String {
        var names: [String] = []
        if policy.isEnabled(.readFiles) { names += ["Read", "Grep", "Glob"] }
        if policy.isEnabled(.editFiles) { names += ["Edit", "Write"] }
        if policy.grantsShell { names += ["Bash"] }
        if policy.isEnabled(.useWeb) { names += ["WebFetch", "WebSearch"] }
        return names.joined(separator: ",")
    }

    /// The prompt is passed on stdin. Tools that are off are not offered. MCP and hooks
    /// stay disabled. Allowed tools skip the permission prompt, because a headless turn
    /// has nobody to approve it.
    ///
    /// The conversation is saved under this CLI's config directory. Pass `sessionID` to
    /// continue that conversation with `--resume`. A new turn omits it, so Claude Code
    /// starts a conversation and returns its id.
    public static func replyArguments(
        rules: String, policy: AgentToolPolicy = .allOff, sessionID: String? = nil,
        desktop: URL = AgentToolPolicy.desktopFolder(), persistSession: Bool = true
    ) -> [String] {
        let tools = toolList(for: policy)
        var arguments = [
            "--print", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--disable-slash-commands",
            "--tools", tools,
            "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
            "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#,
        ]
        if let sessionID, UUID(uuidString: sessionID) != nil {
            arguments += ["--resume", sessionID]
        }
        // A sub-agent turn is one-off: Claude Code keeps no session file for it.
        if !persistSession { arguments.append("--no-session-persistence") }
        if !tools.isEmpty {
            arguments += ["--allowedTools", tools]
            // The Desktop is a second working folder, so its files can be edited without a prompt.
            if policy.grantsDesktop { arguments += ["--add-dir", desktop.path] }
        }
        arguments += ["--append-system-prompt", rules]
        return arguments
    }

    public static func replyText(from output: CommandOutput) -> String? {
        interpret(output).text
    }

    /// The reply text, the conversation id, and whether a failed turn was about that conversation.
    public static func interpret(_ output: CommandOutput) -> ClaudeTurnReply {
        struct Reply: Decodable {
            let type: String
            let subtype: String
            let is_error: Bool
            let result: String?
            let session_id: String?
        }
        let decoded = output.stdout.split(whereSeparator: \.isNewline).reversed().lazy.compactMap { line in
            try? JSONDecoder().decode(Reply.self, from: Data(line.utf8))
        }.first { $0.type == "result" }
        let text: String?
        if output.status == 0, !output.timedOut,
           let reply = decoded,
           reply.type == "result", reply.subtype == "success", !reply.is_error,
           let raw = reply.result?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            text = raw
        } else {
            text = nil
        }
        let sessionID: String?
        if text != nil, let raw = decoded?.session_id, UUID(uuidString: raw) != nil {
            sessionID = raw
        } else {
            sessionID = nil
        }
        let stderr = output.stderr.lowercased()
        let failureDetail = (decoded?.result ?? "").lowercased()
        let stdout = output.stdout.lowercased()
        let mentionsSession = text == nil && (
            stderr.contains("no conversation found")
            || stderr.contains("session not found")
            || failureDetail.contains("no conversation found")
            || failureDetail.contains("session not found")
            || (decoded == nil && (stdout.contains("no conversation found") || stdout.contains("session not found")))
        )
        return ClaudeTurnReply(text: text, sessionID: sessionID, mentionsSession: mentionsSession, timedOut: output.timedOut)
    }
}

/// What one Claude Code turn returned.
public struct ClaudeTurnReply: Equatable, Sendable {
    public var text: String?
    public var sessionID: String?
    /// True when the CLI rejected the conversation id, so the caller can start a fresh one.
    public var mentionsSession: Bool
    public var timedOut: Bool
}

/// The conversation id Claude Code returned, saved in `config/sessions/claude.json`.
public struct ClaudeSessionStore: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    private struct Record: Codable {
        var sessionID: String
    }

    private var file: URL {
        root.appendingPathComponent("config/sessions/claude.json")
    }

    /// The saved conversation id, when it is a UUID Claude Code can resume.
    public func load() -> String? {
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              UUID(uuidString: record.sessionID) != nil else {
            return nil
        }
        return record.sessionID
    }

    public func save(sessionID: String) throws {
        guard UUID(uuidString: sessionID) != nil else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Record(sessionID: sessionID)).write(to: file, options: .atomic)
    }

    /// Forgets the saved conversation, so the next turn starts a new one.
    public func clear() {
        try? FileManager.default.removeItem(at: file)
    }
}

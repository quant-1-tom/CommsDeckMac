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

    /// The prompt is passed on stdin. Tool and MCP access are disabled for every turn.
    public static func replyArguments(rules: String) -> [String] {
        [
            "--print", "--output-format", "json",
            "--no-session-persistence", "--disable-slash-commands",
            "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
            "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#,
            "--append-system-prompt", rules,
        ]
    }

    public static func replyText(from output: CommandOutput) -> String? {
        struct Reply: Decodable {
            let type: String
            let subtype: String
            let is_error: Bool
            let result: String?
        }
        guard output.status == 0, !output.timedOut,
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(output.stdout.utf8)),
              reply.type == "result", reply.subtype == "success", !reply.is_error,
              let text = reply.result?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }
}

//
//  VibeCLI.swift
//  CommsDeckCore
//
//  Mistral Vibe (`vibe`, github.com/mistralai/mistral-vibe) as a Comms Deck seat.
//
//  * Sign-in belongs to Vibe. `vibe --setup` is an interactive screen, so the app opens
//    it in Terminal. Vibe keeps the key in the macOS keychain (service `ai.mistral.vibe`)
//    or in `~/.vibe/.env`. The app only checks that one of them exists; it never reads
//    the key. Vibe has no sign-out command.
//  * A turn is `vibe -p` in programmatic mode. The prompt goes on stdin, the reply is the
//    plain-text answer on stdout, and `--output-dir` writes `export.json`, whose
//    `session_id` continues the conversation with `--resume` on the next note.
//  * `--enabled-tools` names the only tools the agent may use and disables all others,
//    including sub-agents (`task`), skills and MCP tools. With every switch off, every
//    tool is disabled. Vibe has no long-term memory, so that switch is not offered.
//

import Foundation

public struct VibeCLI: AgentCLI {
    /// Vibe's own folder (`VIBE_HOME`, normally `~/.vibe`).
    public let home: URL
    public let executableURL: URL
    /// Whether the keychain holds a Vibe key. Replaceable in the self-checks.
    let keychainHasKey: @Sendable () -> Bool

    public init(home: URL, executableURL: URL, keychainHasKey: @escaping @Sendable () -> Bool = VibeCLI.keychainHasKey) {
        self.home = home
        self.executableURL = executableURL
        self.keychainHasKey = keychainHasKey
    }

    /// Vibe as installed on this Mac, with the Mac's own sign-in.
    public static func appOwned() -> VibeCLI {
        let environment = ProcessInfo.processInfo.environment
        let home = environment["VIBE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vibe", isDirectory: true)
        return VibeCLI(home: home, executableURL: SeatCLISupport.locate("vibe"))
    }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    public var loginArguments: [String] { ["--setup"] }
    public var signsInThroughTerminal: Bool { true }
    public var canSignOut: Bool { false }

    public func makeProcess(arguments: [String], extraEnvironment: [String: String]) -> Process {
        SeatCLISupport.process(
            executable: executableURL, arguments: arguments, extraEnvironment: extraEnvironment,
            workingDirectory: home.deletingLastPathComponent()
        )
    }

    /// Asks the keychain whether Vibe's item exists. `security` without `-w` prints
    /// only the item's attributes, never the key, and the output is discarded.
    public static let keychainHasKey: @Sendable () -> Bool = {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "ai.mistral.vibe", "-a", "MISTRAL_API_KEY"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let result = ProcessRunner.run(process, timeout: 10)
        return !result.timedOut && result.status == 0
    }

    public func authStatus() -> GrokAuthStatus {
        guard isInstalled else { return .cliMissing }
        let environmentKey = !(ProcessInfo.processInfo.environment["MISTRAL_API_KEY"] ?? "").isEmpty
        let envFile = FileManager.default.fileExists(atPath: home.appendingPathComponent(".env").path)
        return Self.authStatus(keychain: keychainHasKey(), envFile: envFile, environment: environmentKey)
    }

    /// Signed in when Vibe has a key in any of the places it reads one from.
    public static func authStatus(keychain: Bool, envFile: Bool, environment: Bool) -> GrokAuthStatus {
        if keychain { return .signedIn(summary: "Mistral Vibe key found in your keychain") }
        if envFile { return .signedIn(summary: "Mistral Vibe settings found in its .env file") }
        if environment { return .signedIn(summary: "Mistral Vibe key found in the environment") }
        return .signedOut
    }

    /// Vibe has no sign-out command. Remove the key with `vibe --setup` or Keychain Access.
    @discardableResult
    public func signOut() -> Bool { false }

    // MARK: - Turns

    /// The switches Vibe can honour. It has no long-term memory.
    public static let supportedCapabilities: Set<AgentCapability> = [.readFiles, .editFiles, .runCommands, .githubAccess, .useWeb]

    /// Built-in Vibe tools for the switches that are on. Empty means text only.
    public static func toolNames(for policy: AgentToolPolicy) -> [String] {
        let policy = policy.restricted(to: supportedCapabilities)
        var names: [String] = []
        if policy.isEnabled(.readFiles) { names += ["read_file", "grep"] }
        if policy.isEnabled(.editFiles) { names += ["write_file", "edit"] }
        if policy.grantsShell { names += ["bash"] }
        if policy.isEnabled(.useWeb) { names += ["web_fetch", "web_search"] }
        return names
    }

    /// Arguments for one programmatic turn. The prompt is read from stdin.
    public static func replyArguments(policy: AgentToolPolicy, sessionID: String?, workspace: URL,
                                      outputDirectory: URL, timeout: TimeInterval) -> [String] {
        var arguments = [
            "--workdir", workspace.path,
            "--output", "text",
            "--output-dir", outputDirectory.path,
            "--trust",
        ]
        if timeout > 0, timeout < 86_400 {
            arguments += ["--time-limit", String(Int(timeout))]
        }
        if let sessionID, SeatSessionStore.isSafe(sessionID) {
            arguments += ["--resume", sessionID]
        }
        let tools = toolNames(for: policy)
        if tools.isEmpty {
            arguments += ["--disabled-tools", "*"]
        } else {
            for tool in tools { arguments += ["--enabled-tools", tool] }
            // A headless turn has nobody to approve a call. Only the tools above exist.
            arguments.append("--auto-approve")
        }
        arguments.append("-p")
        return arguments
    }

    /// Reads the reply from stdout and the conversation id from `export.json`.
    public static func interpret(_ output: CommandOutput, export: Data?) -> SeatTurnReply {
        struct Export: Decodable {
            struct Failure: Decodable { let message: String? }
            let outcome: String?
            let session_id: String?
            let error: Failure?
        }
        let decoded = export.flatMap { try? JSONDecoder().decode(Export.self, from: $0) }
        let raw = TerminalText.stripANSI(output.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        let finished = decoded?.outcome.map { $0 == "finished" } ?? true
        let text = output.status == 0 && !output.timedOut && finished && !raw.isEmpty ? raw : nil
        let sessionID = text != nil ? decoded?.session_id.flatMap { SeatSessionStore.isSafe($0) ? $0 : nil } : nil
        let detail = ((decoded?.error?.message ?? "") + "\n" + output.stderr).lowercased()
        let mentionsSession = text == nil && detail.contains("session")
            && (detail.contains("not found") || detail.contains("no session") || detail.contains("unknown session"))
        let reason = text == nil
            ? (decoded?.error?.message).flatMap { $0.contains("://") ? nil : String($0.prefix(200)) }
                ?? SeatCLISupport.reason(from: output.stderr)
            : nil
        return SeatTurnReply(text: text, sessionID: sessionID, mentionsSession: mentionsSession,
                             timedOut: output.timedOut, failureReason: reason)
    }
}

/// Runs Vibe turns for the `vibe` seat.
public struct VibeTurnEngine: SeatTurnEngine {
    public let cli: VibeCLI
    public var seatID: String { "vibe" }
    public var productName: String { "Mistral Vibe" }
    public var supportedCapabilities: Set<AgentCapability> { VibeCLI.supportedCapabilities }

    public init(cli: VibeCLI) {
        self.cli = cli
    }

    public func runTurn(rules: String, prompt: String, policy: AgentToolPolicy, sessionID: String?,
                        workspace: URL, timeout: TimeInterval) -> SeatTurnReply {
        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("commsdeck-vibe-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: outputDirectory) }
        // Vibe has no flag that adds to its own instructions, so the rules lead the prompt.
        let output = cli.run(
            VibeCLI.replyArguments(policy: policy, sessionID: sessionID, workspace: workspace,
                                   outputDirectory: outputDirectory, timeout: timeout),
            timeout: timeout,
            input: rules + "\n\n" + prompt,
            workingDirectory: workspace
        )
        let export = try? Data(contentsOf: outputDirectory.appendingPathComponent("export.json"))
        return VibeCLI.interpret(output, export: export)
    }
}

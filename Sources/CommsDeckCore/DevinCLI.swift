//
//  DevinCLI.swift
//  CommsDeckCore
//
//  Devin for Terminal (`devin`, docs.devin.ai/cli) as a Comms Deck seat. This is the
//  local agent, not a Devin cloud session.
//
//  * Sign-in belongs to Devin: `devin auth login`, `devin auth status`, `devin auth logout`.
//  * A turn is `devin -p --prompt-file <file>`. The answer is printed as plain text.
//    Devin has no flag for a session id in print mode, so the seat keeps one working
//    folder and continues its most recent conversation there with `--continue`.
//  * Tools follow permission rules in a config file the app writes for each turn and
//    passes with `--config`. Rules for switches that are on are allowed (so a headless
//    turn needs no approval); everything else is denied, and a deny rule always wins.
//    MCP tools are always denied. Devin has no long-term memory switch.
//

import Foundation

public struct DevinCLI: AgentCLI {
    /// Folder for the app's Devin settings (the per-turn config file).
    public let home: URL
    public let executableURL: URL

    public init(home: URL, executableURL: URL) {
        self.home = home
        self.executableURL = executableURL
    }

    public static func appOwned(root: URL) -> DevinCLI {
        DevinCLI(home: root.appendingPathComponent("config/devin", isDirectory: true),
                 executableURL: SeatCLISupport.locate("devin"))
    }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    public var loginArguments: [String] { ["auth", "login"] }

    public func makeProcess(arguments: [String], extraEnvironment: [String: String]) -> Process {
        SeatCLISupport.process(
            executable: executableURL, arguments: arguments, extraEnvironment: extraEnvironment,
            workingDirectory: home.appendingPathComponent("work", isDirectory: true)
        )
    }

    public func authStatus() -> GrokAuthStatus {
        guard isInstalled else { return .cliMissing }
        return Self.parseAuthStatus(run(["auth", "status"], timeout: 25))
    }

    @discardableResult
    public func signOut() -> Bool {
        isInstalled && run(["auth", "logout"], timeout: 25).status == 0
    }

    /// `devin auth status` has no documented machine-readable form, so this reads the
    /// exit status and looks for the usual signed-out wording.
    public static func parseAuthStatus(_ output: CommandOutput) -> GrokAuthStatus {
        if output.timedOut { return .unknown("Checking the Devin account timed out.") }
        let text = TerminalText.stripANSI(output.stdout + "\n" + output.stderr).lowercased()
        let signedOutWords = ["not logged in", "not signed in", "not authenticated", "logged out",
                              "no credentials", "please log in", "please login", "devin auth login"]
        if signedOutWords.contains(where: text.contains) { return .signedOut }
        guard output.status == 0 else {
            return .unknown("Devin could not confirm the account. Check that the CLI is up to date.")
        }
        return .signedIn(summary: "Signed in to Devin")
    }

    // MARK: - Turns

    /// The switches Devin can honour. It has no long-term memory switch.
    public static let supportedCapabilities: Set<AgentCapability> = [.readFiles, .editFiles, .runCommands, .githubAccess, .useWeb]

    /// Permission rules for one turn.
    public static func permissions(for policy: AgentToolPolicy) -> (allow: [String], deny: [String]) {
        let policy = policy.restricted(to: supportedCapabilities)
        var allow: [String] = []
        var deny: [String] = []
        func rule(_ isOn: Bool, _ names: [String]) {
            if isOn { allow += names } else { deny += names }
        }
        rule(policy.isEnabled(.readFiles), ["read", "grep", "glob"])
        rule(policy.isEnabled(.editFiles), ["edit"])
        rule(policy.grantsShell, ["exec"])
        rule(policy.isEnabled(.useWeb), ["Fetch(*)"])
        deny.append("mcp__*")
        return (allow, deny)
    }

    /// The config file text passed with `--config`.
    public static func configJSON(for policy: AgentToolPolicy) -> Data {
        let rules = permissions(for: policy)
        let object: [String: Any] = ["permissions": ["allow": rules.allow, "deny": rules.deny, "ask": [String]()]]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    }

    /// Arguments for one print-mode turn.
    public static func replyArguments(configFile: URL, promptFile: URL, continuing: Bool) -> [String] {
        var arguments = [
            "--config", configFile.path,
            "--permission-mode", "normal",
            // The app made this folder for the seat. Print mode cannot show the trust prompt.
            "--respect-workspace-trust", "false",
        ]
        if continuing { arguments.append("--continue") }
        arguments += ["--prompt-file", promptFile.path, "-p"]
        return arguments
    }

    /// The marker saved after a successful turn. Devin continues by folder, not by id.
    public static let continueMarker = "continue"

    public static func interpret(_ output: CommandOutput) -> SeatTurnReply {
        let raw = TerminalText.stripANSI(output.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = output.status == 0 && !output.timedOut && !raw.isEmpty ? raw : nil
        let stderr = output.stderr.lowercased()
        let mentionsSession = text == nil && stderr.contains("session")
            && (stderr.contains("not found") || stderr.contains("no previous") || stderr.contains("no session"))
        return SeatTurnReply(
            text: text,
            sessionID: text != nil ? continueMarker : nil,
            mentionsSession: mentionsSession,
            timedOut: output.timedOut,
            failureReason: text == nil ? SeatCLISupport.reason(from: output.stderr) : nil
        )
    }
}

/// Runs Devin turns for the `devin` seat.
public struct DevinTurnEngine: SeatTurnEngine {
    public let cli: DevinCLI
    public var seatID: String { "devin" }
    public var productName: String { "Devin" }
    public var supportedCapabilities: Set<AgentCapability> { DevinCLI.supportedCapabilities }

    public init(cli: DevinCLI) {
        self.cli = cli
    }

    public func runTurn(rules: String, prompt: String, policy: AgentToolPolicy, sessionID: String?,
                        workspace: URL, timeout: TimeInterval) -> SeatTurnReply {
        let turnFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("commsdeck-devin-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: turnFolder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            return SeatTurnReply(text: nil, sessionID: nil, mentionsSession: false, timedOut: false,
                                 failureReason: "Could not prepare the turn.")
        }
        defer { try? FileManager.default.removeItem(at: turnFolder) }
        let configFile = turnFolder.appendingPathComponent("config.json")
        let promptFile = turnFolder.appendingPathComponent("prompt.md")
        guard FileManager.default.createFile(atPath: configFile.path, contents: DevinCLI.configJSON(for: policy),
                                             attributes: [.posixPermissions: 0o600]),
              FileManager.default.createFile(atPath: promptFile.path, contents: Data((rules + "\n\n" + prompt).utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            return SeatTurnReply(text: nil, sessionID: nil, mentionsSession: false, timedOut: false,
                                 failureReason: "Could not prepare the turn.")
        }
        let output = cli.run(
            DevinCLI.replyArguments(configFile: configFile, promptFile: promptFile, continuing: sessionID != nil),
            timeout: timeout,
            workingDirectory: workspace
        )
        return DevinCLI.interpret(output)
    }
}

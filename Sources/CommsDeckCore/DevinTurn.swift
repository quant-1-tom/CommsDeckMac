//
//  DevinTurn.swift
//  CommsDeckCore
//
//  One headless Devin turn: `devin -p --prompt-file <file> --config <file>`.
//  Ported from PR #2 (Devin half only) onto main's Vibe-style orbital runner.
//
//  * Tools follow permission rules in a config file written for each turn. Rules
//    for switches that are on are allowed, so a headless turn needs no approval;
//    everything else is denied, and a deny rule always wins in Devin. MCP tools are
//    always denied. Devin has no long-term memory switch.
//  * Devin has no flag for a session id in print mode, so each seat or orbital keeps
//    its own folder and continues the most recent conversation there with `--continue`.
//    The saved "session" is only a marker; it is never passed to the CLI.
//

import Foundation

extension DevinCLI {

    /// The switches Devin can honour. It has no long-term memory switch.
    public static let supportedCapabilities: Set<AgentCapability> = [
        .readFiles, .editFiles, .runCommands, .githubAccess, .useWeb, .desktop,
    ]

    /// Saved after a successful turn. Devin continues by folder, not by id.
    public static let continueMarker = "continue"

    /// Permission rules for one turn.
    public static func permissions(for policy: AgentToolPolicy,
                                   desktop: URL = AgentToolPolicy.desktopFolder()) -> (allow: [String], deny: [String]) {
        var allow: [String] = []
        var deny: [String] = []
        func rule(_ isOn: Bool, _ names: [String]) {
            if isOn { allow += names } else { deny += names }
        }
        rule(policy.isEnabled(.readFiles), ["read", "grep", "glob"])
        rule(policy.isEnabled(.editFiles), ["edit"])
        rule(policy.grantsShell, ["exec"])
        if policy.grantsShell {
            // Privilege cap (SEC-03): sudo and the other privileged commands stay denied
            // even with the shell on, and deny always wins over allow.
            deny += AgentSandbox.privilegedDenyRules(tool: "exec")
        }
        if policy.isEnabled(.useWeb) {
            // Egress allowlist (SEC-03): the Fetch tool only for the deck's allowed
            // hosts, never `Fetch(*)`, so any other host is not allowed at all. A
            // headless turn cannot approve, so an unmatched host is refused.
            allow += AgentSandbox.egressAllowlist.map { "Fetch(https://\($0)/*)" }
        } else {
            deny.append("Fetch(*)")
        }
        if !policy.isEnabled(.desktop) {
            let path = desktop.standardizedFileURL.path
            deny += ["Read(\(path)/**)", "Write(\(path)/**)"]
        }
        deny.append("mcp__*")
        return (allow, deny)
    }

    /// The reason the turn must not start, or `nil` when the rule set may be handed to
    /// the CLI. `runTurn` applies this gate before it starts the worker process, so a
    /// rule set that would let a privileged command or a non-allowlisted `https://`
    /// host through is refused with no model call. The gate uses the shared
    /// `AgentSandbox` scanners: every Fetch rule must name an allowlisted host
    /// (`Fetch(*)` is never allowed), no allow rule may grant a privileged command, and
    /// with the shell allowed, every privileged command must carry a deny rule, because
    /// deny always wins in Devin.
    public static func configDenial(allow: [String], deny: [String]) -> String? {
        for rule in allow {
            if rule == "Fetch(*)" { return "the rules allow every host (Fetch(*))" }
            if rule.hasPrefix("Fetch("), let host = AgentSandbox.blockedEgressHosts(in: rule).first {
                return "the rules allow \(host), which is not on the egress allow-list"
            }
            if rule.hasPrefix("exec("), rule.hasSuffix(":*)"),
               AgentSandbox.isPrivilegedCommand(String(rule.dropFirst(5).dropLast(3))) {
                return "the rules allow the privileged command \(rule)"
            }
        }
        if allow.contains("exec") {
            let denied = Set(deny.compactMap { rule -> String? in
                guard rule.hasPrefix("exec("), rule.hasSuffix(":*)") else { return nil }
                return String(rule.dropFirst(5).dropLast(3))
            })
            for name in AgentSandbox.privilegedCommands where !denied.contains(name) {
                return "the shell is allowed but \(name) is not denied"
            }
        }
        return nil
    }

    /// The config file text passed with `--config`.
    public static func configJSON(for policy: AgentToolPolicy, desktop: URL = AgentToolPolicy.desktopFolder()) -> Data {
        let rules = permissions(for: policy, desktop: desktop)
        let object: [String: Any] = ["permissions": ["allow": rules.allow, "deny": rules.deny, "ask": [String]()]]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]))
            ?? Data("{}".utf8)
    }

    /// Arguments for one print-mode turn.
    public static func turnArguments(configFile: URL, promptFile: URL, continuing: Bool) -> [String] {
        var arguments = [
            "--config", configFile.path,
            // Rules decide; never a bypass mode.
            "--permission-mode", "normal",
            // Run inside this process so the app's environment and timeout apply.
            "--process-model", "in-process",
            // The app made this folder. Print mode cannot show the trust prompt.
            "--respect-workspace-trust", "false",
        ]
        if continuing { arguments.append("--continue") }
        arguments += ["--prompt-file", promptFile.path, "-p"]
        return arguments
    }

    /// The last useful stderr line, kept short. A line with a link is dropped,
    /// because it could be a sign-in link and the reason can be posted as a note.
    static func failureReason(from stderr: String) -> String? {
        guard let line = CLIErrorText.reason(in: TerminalText.stripANSI(stderr)),
              !line.contains("://"), !line.lowercased().contains("token") else { return nil }
        return line.count > 200 ? String(line.prefix(200)) + "…" : line
    }

    /// True when Devin could not find the conversation to continue.
    static func lostConversation(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return (lower.contains("session") || lower.contains("conversation"))
            && (lower.contains("not found") || lower.contains("no previous") || lower.contains("no session")
                || lower.contains("nothing to continue"))
    }

    func runTurn(prompt: String, rules: String, workspace: URL, policy: AgentToolPolicy,
                 seconds: Int, sessionID: String? = nil,
                 cancellation: TurnCancellation? = nil) -> Result<SubagentTurnOutput, SubagentFailure> {
        guard isInstalled else { return .failure(SubagentFailure("The Devin CLI is missing.")) }

        // Pre-spawn gate (SEC-03): refuse the turn before any process starts when the
        // rule set would let a privileged command or a non-allowlisted host through.
        let launchRules = Self.permissions(for: policy)
        if let denial = Self.configDenial(allow: launchRules.allow, deny: launchRules.deny) {
            return .failure(SubagentFailure("Devin turn refused before it started: \(denial)"))
        }

        let files = FileManager.default
        let turnFolder = files.temporaryDirectory.appendingPathComponent("commsdeck-devin-\(UUID())", isDirectory: true)
        defer { try? files.removeItem(at: turnFolder) }
        let configFile = turnFolder.appendingPathComponent("config.json")
        let promptFile = turnFolder.appendingPathComponent("prompt.md")
        do {
            try files.createDirectory(at: turnFolder, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            try files.createDirectory(at: workspace, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        } catch {
            return .failure(SubagentFailure("Could not prepare the Devin turn."))
        }
        guard files.createFile(atPath: configFile.path, contents: Self.configJSON(for: policy),
                               attributes: [.posixPermissions: 0o600]),
              files.createFile(atPath: promptFile.path, contents: Data((rules + "\n\n" + prompt).utf8),
                               attributes: [.posixPermissions: 0o600]) else {
            return .failure(SubagentFailure("Could not prepare the Devin turn."))
        }

        let environment = policy.environment(gitHubBin: GitHubCLI.appOwned().home.appendingPathComponent("bin").path)
        func attempt(continuing: Bool) -> CommandOutput {
            run(Self.turnArguments(configFile: configFile, promptFile: promptFile, continuing: continuing),
                timeout: TimeInterval(seconds) + 5, environment: environment,
                workingDirectory: workspace, cancellation: cancellation)
        }
        var output = attempt(continuing: sessionID != nil)
        if sessionID != nil, output.status != 0, !output.timedOut, !output.cancelled,
           Self.lostConversation(output.stderr) {
            output = attempt(continuing: false)
        }
        if output.cancelled || cancellation?.isCancelled == true {
            return .failure(SubagentFailure("The Devin turn was cancelled.", word: .cancelled))
        }
        if output.timedOut {
            return .failure(SubagentFailure("Devin reached the reply time limit.", word: .timeout))
        }
        guard output.status == 0 else {
            let reason = Self.failureReason(from: output.stderr).map { " (\($0))" } ?? ""
            return .failure(SubagentFailure("Devin exited with status \(output.status). Check the Devin account in Accounts.\(reason)"))
        }
        let reply = TerminalText.stripANSI(output.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else { return .failure(SubagentFailure("Devin returned an empty reply.")) }
        return .success(SubagentTurnOutput(text: reply, sessionID: Self.continueMarker))
    }
}

/// Whether the Devin seat has a conversation to continue, in `config/sessions/devin-continue`.
struct DevinSeatSession {
    let root: URL

    private var file: URL { root.appendingPathComponent("config/sessions/devin-continue") }

    var isSaved: Bool { FileManager.default.fileExists(atPath: file.path) }

    func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: Data())
    }

    func clear() { try? FileManager.default.removeItem(at: file) }
}

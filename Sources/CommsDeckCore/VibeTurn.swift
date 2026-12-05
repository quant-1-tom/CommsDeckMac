//
//  VibeTurn.swift
//  CommsDeckCore
//
//  One headless Vibe turn: `vibe --prompt` with the brief on stdin.
//
//  How the switches reach Vibe (checked against Vibe 3.2.1's source and
//  `vibe config schema`):
//  * A headless run denies every tool call that needs approval ("needs approval,
//    which a headless run cannot give" in Vibe's log). `bash`, `web_fetch` and
//    `web_search` default to `permission = "ask"`, and the `accept-edits` policy
//    only lifts `edit` and `write_file`, so shell commands (apart from Vibe's
//    read-only allowlist such as `git status`) and the web were always refused.
//  * Now each turn sets every switch tool's permission through Vibe's
//    environment config layer (`VIBE_TOOLS`, JSON): `always` when the switch is
//    on, `never` when it is off. That layer is per process, so turns with different
//    switches never share a file, and it sits above Vibe's user and project config.
//    The owner's global Vibe config is not touched.
//  * The approval policy is `ask`, which adds no grants of its own, so these
//    permissions decide. Auto-approve (a bypass) is never used and is switched off.
//  * `--enabled-tools` lists only the tools of switches that are on; in headless
//    mode that disables every other tool, so an off switch is blocked twice.
//  * `outside_workdir = deny` refuses paths outside the workspace and the folders
//    added with `--add-dir` (the Desktop when its switch is on), even for tools set
//    to `always`. MCP servers, connectors and Vibe's own subagents are off.
//  * Vibe's own `sudo` rule and its guardrails on some git options still ask, so
//    they stay refused in a headless turn.
//  * Even with `bash` set to `always`, Vibe's bash rules still ask (and a headless
//    turn then refuses with "Tool execution denied by approval callback") for:
//    - a recursive read such as `grep -rn x .`, when `sensitive_file_patterns` is
//      not empty ("dynamic sensitive-file read", core/tools/builtins/bash.py
//      `resolve_permission`). With the shell on that list protects nothing
//      (`python3 -c` reads any file), so an on shell switch sends it empty.
//    - any file redirection (`>`, `>>`) and any `$(...)`, `<(...)` or here-doc
//      ("shell syntax requiring approval", _shell_permission_analysis.py). This
//      rule has no setting, and the only way past it (auto-approve) also lifts
//      the denylist and `outside_workdir = deny`, so the turn rules tell Vibe to
//      write with `tee -a` or its file tools instead (`turnRules`).
//  * Vibe 3.2.1 has no separate `grep` tool ("matches no tool"; it searches
//    through `bash`), so the read switch offers only `read_file`.
//

import Foundation

extension VibeCLI {

    /// The switches Vibe can honour. It has no long-term memory switch.
    public static let supportedCapabilities: Set<AgentCapability> = [
        .readFiles, .editFiles, .runCommands, .githubAccess, .useWeb, .desktop,
    ]

    /// Vibe's built-in tool names, exactly as `vibe config schema` lists them
    /// under `tools` (all lowercase). Every name the app sends must be one of these.
    public static let builtinToolNames: Set<String> = [
        "ask_user_question", "bash", "bash_log_file", "bash_output", "bash_sessions", "bash_stdin",
        "edit", "git_bash", "git_bash_log_file", "git_bash_output", "git_bash_sessions", "git_bash_stdin",
        "grep", "powershell", "powershell_log_file", "powershell_output", "powershell_sessions",
        "powershell_stdin", "read_file", "skill", "task", "todo", "web_fetch", "web_search", "write_file",
    ]

    /// Vibe tools each switch turns on. GitHub access works through the shell.
    static func toolNames(for capability: AgentCapability) -> [String] {
        switch capability {
        case .readFiles: return ["read_file"]
        case .editFiles: return ["edit", "write_file"]
        case .runCommands: return ["bash"]
        case .useWeb: return ["web_search", "web_fetch"]
        case .githubAccess, .remember, .desktop, .subagents: return []
        }
    }

    /// Always available: a private to-do list, no access to anything.
    static let alwaysEnabledTools = ["todo"]

    /// Tools no switch turns on: Vibe's own subagents, skills, questions nobody can
    /// answer, and the shells and log readers the app has no switch for.
    static let alwaysDeniedTools = [
        "task", "skill", "ask_user_question", "bash_log_file",
        "git_bash", "git_bash_log_file", "git_bash_output", "git_bash_sessions", "git_bash_stdin",
        "powershell", "powershell_log_file", "powershell_output", "powershell_sessions", "powershell_stdin",
    ]

    /// Whether the switch is in effect. GitHub access brings shell commands.
    private static func grants(_ capability: AgentCapability, _ policy: AgentToolPolicy) -> Bool {
        capability == .runCommands ? policy.grantsShell : policy.isEnabled(capability)
    }

    /// Per-tool permission for one turn: `always` when its switch is on, `never` otherwise.
    public static func toolPermissions(for policy: AgentToolPolicy) -> [String: String] {
        var permissions: [String: String] = [:]
        for capability in AgentCapability.allCases {
            for tool in toolNames(for: capability) {
                permissions[tool] = grants(capability, policy) ? "always" : "never"
            }
        }
        for tool in alwaysDeniedTools { permissions[tool] = "never" }
        return permissions
    }

    /// The `--enabled-tools` list: only tools whose switch is on, plus `todo`.
    public static func enabledTools(for policy: AgentToolPolicy) -> [String] {
        var tools = alwaysEnabledTools
        for capability in AgentCapability.allCases where grants(capability, policy) {
            tools += toolNames(for: capability)
        }
        return tools
    }

    /// The per-tool settings sent as `VIBE_TOOLS`. With the shell on, `bash` also
    /// gets an empty `sensitive_file_patterns`, so a recursive `grep` is not refused.
    public static func toolSettings(for policy: AgentToolPolicy) -> [String: [String: Any]] {
        var tools: [String: [String: Any]] = toolPermissions(for: policy).mapValues { ["permission": $0] }
        if policy.grantsShell { tools["bash"]?["sensitive_file_patterns"] = [String]() }
        return tools
    }

    /// Shell advice added to the turn rules when the shell is on: what Vibe's
    /// built-in bash rules refuse in a headless turn whatever the switches say.
    public static let shellRules = """
    Vibe shell rules for this turn: shell commands run without asking, but Vibe itself refuses any \
    file redirection (`>` or `>>`) and any `$(...)`, `<(...)` or here-doc, because a headless turn \
    cannot approve them. Write files with `tee` instead, for example \
    `mkdir -p .commsdeck-notes && date -u "+- [%Y-%m-%dT%H:%M:%SZ] Did X" | tee -a .commsdeck-notes/NAME.md >/dev/null` or \
    `printf '%s\\n' "text" | tee -a FILE >/dev/null`, or use the file tools when they are on. \
    Redirecting to /dev/null (`2>/dev/null`) is fine.
    """

    /// The rules file for one turn: the app's rules, plus `shellRules` when the shell is on.
    public static func turnRules(_ rules: String, policy: AgentToolPolicy) -> String {
        policy.grantsShell ? rules + "\n\n" + shellRules : rules
    }

    /// The `VIBE_*` settings for one turn, read by Vibe's environment config layer.
    public static func configEnvironment(for policy: AgentToolPolicy) -> [String: String] {
        let tools = toolSettings(for: policy)
        let json = (try? JSONSerialization.data(withJSONObject: tools, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return [
            "VIBE_TOOLS": json,
            "VIBE_OUTSIDE_WORKDIR": "deny",
            "VIBE_BYPASS_TOOL_PERMISSIONS": "false",
            "VIBE_ENABLE_AUTO_APPROVE": "false",
            "VIBE_ENABLE_MCP": "false",
            "VIBE_ENABLE_CONNECTORS": "false",
            "VIBE_ENABLE_SUBAGENTS": "false",
        ]
    }

    /// Arguments for one headless turn, before `--max-tokens` and `--resume`.
    public static func turnArguments(workspace: URL, rulesFile: URL, outputDirectory: URL, seconds: Int,
                                     policy: AgentToolPolicy,
                                     desktop: URL = AgentToolPolicy.desktopFolder()) -> [String] {
        var arguments = [
            "--workdir", workspace.path, "--prompt", "--output", "text",
            "--system-prompt-file", rulesFile.path, "--output-dir", outputDirectory.path,
            "--time-limit", String(seconds),
            // Adds no grants: the per-turn tool permissions decide. Never a bypass.
            "--approval-policy", "ask",
        ]
        if policy.isEnabled(.desktop) { arguments += ["--add-dir", desktop.path] }
        for tool in enabledTools(for: policy) { arguments += ["--enabled-tools", tool] }
        return arguments
    }

    func runTurn(prompt: String, rules: String, workspace: URL, policy: AgentToolPolicy,
                 seconds: Int, tokens: Int?, sessionID: String? = nil,
                 cancellation: TurnCancellation? = nil) -> Result<SubagentTurnOutput, SubagentFailure> {
        guard isInstalled else { return .failure(SubagentFailure("The Vibe CLI is missing.")) }

        let files = FileManager.default
        let outputDirectory = files.temporaryDirectory.appendingPathComponent("commsdeck-vibe-\(UUID())", isDirectory: true)
        defer { try? files.removeItem(at: outputDirectory) }
        let rulesFile = outputDirectory.appendingPathComponent("rules.txt")
        do {
            try files.createDirectory(at: outputDirectory, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            try Self.turnRules(rules, policy: policy).write(to: rulesFile, atomically: false, encoding: .utf8)
        } catch {
            return .failure(SubagentFailure("Could not prepare the Vibe turn."))
        }

        var arguments = Self.turnArguments(workspace: workspace, rulesFile: rulesFile,
                                           outputDirectory: outputDirectory, seconds: seconds, policy: policy)
        if let tokens { arguments += ["--max-tokens", String(tokens)] }
        if let sessionID { arguments += ["--resume", sessionID] }

        var environment = policy.environment(gitHubBin: GitHubCLI.appOwned().home.appendingPathComponent("bin").path)
        for (key, value) in Self.configEnvironment(for: policy) { environment[key] = value }
        let output = run(arguments, timeout: TimeInterval(seconds) + 5, environment: environment,
                         input: prompt, workingDirectory: workspace, cancellation: cancellation)
        let exportFile = outputDirectory.appendingPathComponent("export.json")
        let report = (try? Data(contentsOf: exportFile)).flatMap { try? JSONDecoder().decode(VibeRunExport.self, from: $0) }
        if output.cancelled || cancellation?.isCancelled == true {
            return .failure(SubagentFailure("The Vibe turn was cancelled.", word: .cancelled))
        }
        if output.timedOut || report?.outcome == "deadline" {
            return .failure(SubagentFailure("Vibe reached its time budget.", word: .timeout))
        }
        if report?.outcome == "token_limit" {
            return .failure(SubagentFailure("Vibe reached its token budget."))
        }
        guard output.status == 0 else {
            // Vibe can print account setup instructions on failure. Keep raw errors out of notes.
            return .failure(SubagentFailure("Vibe exited with status \(output.status). Check the Vibe account and CLI installation."))
        }
        let reply = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else { return .failure(SubagentFailure("Vibe returned an empty reply.")) }
        return .success(SubagentTurnOutput(text: reply, sessionID: report?.session_id))
    }
}

private struct VibeRunExport: Decodable {
    let outcome: String
    let session_id: String?
}

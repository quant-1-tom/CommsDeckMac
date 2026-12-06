//
//  AgentTools.swift
//  CommsDeckCore
//
//  What an agent may do while it answers a note, as a short list of switches.
//
//  Design notes
//  ------------
//  * Every switch starts OFF. An agent with nothing switched on can only talk.
//  * A switch is enforced by the Grok CLI's permission rules (`--allow` / `--deny`),
//    which a probe showed are honoured even when the model reaches for a tool by
//    another name. `--deny '*'` blocks every tool. The matching tools are also
//    removed from the model's list (`--disallowed-tools`) as a second layer, but the
//    probe showed removal alone is not reliable, so the rules are what count.
//  * Where files can be read or changed is limited by an operating-system sandbox
//    (see `AgentSandbox`), not by these switches.
//  * Tools the app has no switch for (sub-agents, image and video generation, extra
//    MCP servers, goals) are always off.
//  * Switches are saved in `config/tools/<seat>.json`, never in `seats/`: any JSON
//    file in `seats/` counts as a configured agent.
//

import Foundation

// MARK: - Capabilities

/// One thing an agent can be allowed to do.
public enum AgentCapability: String, CaseIterable, Codable, Identifiable, Sendable {
    case readFiles
    case editFiles
    case runCommands
    case githubAccess
    case useWeb
    case remember
    case desktop
    case subagents

    public var id: String { rawValue }

    /// Short label for the switch.
    public var title: String {
        switch self {
        case .readFiles: return "Read files"
        case .editFiles: return "Create and edit files"
        case .runCommands: return "Run shell commands"
        case .githubAccess: return "Use GitHub with full access"
        case .useWeb: return "Search and fetch the web"
        case .remember: return "Remember across conversations"
        case .desktop: return "Read and edit files on the Desktop"
        case .subagents: return "Start sub-agents"
        }
    }

    /// One sentence on what the switch lets the agent do, including the catch.
    public var detail: String {
        switch self {
        case .readFiles:
            return "Open files on this Mac. Blocked: this app\u{2019}s own messages, SSH keys, keychains, browser data, Documents, Desktop and Downloads."
        case .editFiles:
            return "Create and change files in its own workspace folder only, without asking each time."
        case .runCommands:
            return "Run commands without asking. They can change files only in its workspace folder, but they can reach the internet."
        case .githubAccess:
            return "Let it use git and gh as you, with a GitHub credential the app brokers for it: read and change any repository your account can reach, push, open and merge pull requests, delete branches, and change settings. Your token and keychain are never put in its prompts, logs or environment. It also turns on shell commands and internet access. Nothing asks first."
        case .useWeb:
            return "Look things up online. What it searches for leaves this Mac."
        case .remember:
            return "Let the agent keep its own long-term notes between chats. They are stored in that agent's folder in the app."
        case .desktop:
            return "Open, create and change files in your Desktop folder, in addition to its workspace."
        case .subagents:
            return "Hand tasks to sub-agents, of its own kind or another, and use their answers before it replies."
        }
    }

    /// Whether switching it on deserves a warning colour.
    public var isHighImpact: Bool {
        self == .editFiles || self == .runCommands || self == .githubAccess || self == .desktop
    }

    /// Permission-rule prefixes the Grok CLI uses for this capability.
    fileprivate var ruleNames: [String] {
        switch self {
        case .readFiles: return ["Read", "Grep", "Glob"]
        case .editFiles: return ["Edit", "Write"]
        case .runCommands: return ["Bash"]
        // GitHub access works through the shell, so it adds no rules or removed tools of its own.
        case .githubAccess: return []
        case .useWeb: return ["WebFetch", "WebSearch"]
        case .remember: return []
        // The Desktop is an extra folder for the file tools, not a tool of its own.
        case .desktop: return []
        // Sub-agents are run by the app, not by a CLI tool.
        case .subagents: return []
        }
    }

    /// Tool names to take away from the model while the switch is off.
    fileprivate var toolNames: [String] {
        switch self {
        case .readFiles:
            return ["read_file", "list_dir", "grep", "ReadFile", "Grep"]
        case .editFiles:
            return ["write", "search_replace", "StrReplace", "Write", "Delete", "EditNotebook"]
        case .runCommands:
            return ["run_terminal_cmd", "run_terminal_command", "Shell", "Execute", "Await"]
        case .githubAccess:
            return []
        case .useWeb:
            return ["web_search", "web_fetch", "WebSearch", "WebFetch", "XSearch"]
        case .remember, .desktop, .subagents:
            return []
        }
    }
}

// MARK: - Switches

/// One switch on an agent's Accounts card. Each switch turns a group of capabilities on
/// or off together, so the card shows three switches instead of one per capability.
public enum AgentSwitch: String, CaseIterable, Identifiable, Sendable {
    case administrator
    case web
    case memory
    case subagents

    public var id: String { rawValue }

    /// The capabilities this switch turns on together.
    public var capabilities: Set<AgentCapability> {
        switch self {
        case .administrator: return [.readFiles, .editFiles, .desktop, .runCommands, .githubAccess]
        case .web: return [.useWeb]
        case .memory: return [.remember]
        case .subagents: return [.subagents]
        }
    }

    /// Short label for the switch.
    public var title: String {
        switch self {
        case .administrator: return "Administrator Mode"
        case .web: return "Web search"
        case .memory: return "Memory"
        case .subagents: return "Sub-agents"
        }
    }

    /// One sentence on what the switch lets the agent do, including the catch.
    public var detail: String {
        switch self {
        case .administrator:
            return "Read, create and change files in its workspace folder and on your Desktop, run shell commands, reach the internet, and use git and gh as you with an app-brokered GitHub credential: push, open and merge pull requests, delete branches. Nothing asks first. It cannot use sudo or your password. Still blocked: this app\u{2019}s own messages, SSH keys, keychains, browser data, Documents and Downloads."
        case .web:
            return "Look things up online. What it searches for leaves this Mac."
        case .memory:
            return "Let the agent keep its own long-term notes between chats. They are stored in that agent\u{2019}s folder in the app."
        case .subagents:
            return "Let it start Claude, Codex, Grok, Vibe or Devin as sub-agents, its own kind included, that work in the background and stay open until closed, and let others start it. Each sub-agent has a one-word name, only the tools both agents have on, and no sub-agents of its own. They are listed under their creator in the sidebar: click one to see its work or close it. Each turn uses that agent\u{2019}s account; at most \(Subagents.maxOpen) open per agent."
        }
    }

    /// Whether switching it on deserves a warning colour.
    public var isHighImpact: Bool {
        self == .administrator
    }
}

// MARK: - Policy

/// The switches that are on for one agent.
public struct AgentToolPolicy: Codable, Equatable, Sendable {

    /// Capabilities that are switched on.
    public var enabled: Set<AgentCapability>

    public init(enabled: Set<AgentCapability> = []) {
        self.enabled = enabled
    }

    /// Everything off.
    public static let allOff = AgentToolPolicy()

    public func isEnabled(_ capability: AgentCapability) -> Bool {
        enabled.contains(capability)
    }

    public mutating func set(_ capability: AgentCapability, to isOn: Bool) {
        if isOn {
            enabled.insert(capability)
        } else {
            enabled.remove(capability)
        }
    }

    /// Whether every capability of `toggle` is on.
    public func isOn(_ toggle: AgentSwitch) -> Bool {
        toggle.capabilities.isSubset(of: enabled)
    }

    /// Turns every capability of `toggle` on or off.
    public mutating func set(_ toggle: AgentSwitch, to isOn: Bool) {
        for capability in toggle.capabilities { set(capability, to: isOn) }
    }

    /// The same switches with every group all on or all off. A group that was only partly
    /// on, as saved by an older version with one switch per capability, is turned off,
    /// so a merged switch never gives an agent more than it had.
    /// What was in effect counts, so GitHub access, which always brought shell commands, keeps its switch.
    public func normalized() -> AgentToolPolicy {
        let inEffect = AgentToolPolicy(enabled: effective)
        var result = AgentToolPolicy.allOff
        for toggle in AgentSwitch.allCases where inEffect.isOn(toggle) {
            result.set(toggle, to: true)
        }
        return result
    }

    /// The Desktop folder is open to the file tools.
    public var grantsDesktop: Bool { enabled.contains(.desktop) }

    /// The Desktop folder of `home`.
    public static func desktopFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// Whether the agent can use any tool at all (memory is a setting, not a tool).
    public var allowsAnyTool: Bool {
        effective.contains { !$0.ruleNames.isEmpty }
    }

    /// GitHub full access is on.
    public var grantsGitHub: Bool { enabled.contains(.githubAccess) }

    /// Shell commands run: switched on directly, or through GitHub access (git and gh are shell commands).
    public var grantsShell: Bool { enabled.contains(.runCommands) || grantsGitHub }

    /// The switches that take effect. GitHub access adds shell commands here.
    var effective: Set<AgentCapability> {
        grantsShell ? enabled.union([.runCommands]) : enabled
    }

    // MARK: Fixed settings

    /// Tools no switch can turn on in this version.
    private static let alwaysRemovedTools = [
        "Task", "task", "spawn_subagent", "Agent",
        "GenerateImage", "GenerateVideo", "generate_image", "image_gen", "image_edit",
        "CallMcpTool", "FetchMcpResource", "GetMcpTools", "ListMcpResources", "use_tool", "search_tool",
        "CreateGoal", "UpdateGoal", "SwitchMode", "AskQuestion", "SendFeedback", "send_feedback",
    ]

    /// Permission rules that are always denied, whatever is switched on. `MCPTool` has
    /// no switch. The `Bash(…:*)` rules keep the privileged commands denied even when
    /// the shell is on (SEC-03); the names come from the shared list so Devin and Grok
    /// deny the same set.
    private static let alwaysDeniedRules =
        ["MCPTool"] + AgentSandbox.privilegedDenyRules(tool: "Bash")

    // MARK: CLI arguments

    /// Permission and tool arguments for one `grok -p` turn. Pure, so it is unit-checked.
    public func cliArguments() -> [String] {
        var arguments: [String] = []

        if !allowsAnyTool {
            // Nothing is on: one rule that matches every tool.
            arguments += ["--deny", "*"]
        } else {
            for capability in AgentCapability.allCases where !effective.contains(capability) {
                for rule in capability.ruleNames { arguments += ["--deny", rule] }
            }
            for rule in Self.alwaysDeniedRules { arguments += ["--deny", rule] }
            for capability in AgentCapability.allCases where effective.contains(capability) {
                for rule in capability.ruleNames { arguments += ["--allow", rule] }
            }
        }

        var removed: [String] = []
        for capability in AgentCapability.allCases where !effective.contains(capability) {
            removed += capability.toolNames
        }
        removed += Self.alwaysRemovedTools
        var seen = Set<String>()
        let unique = removed.filter { seen.insert($0).inserted }
        arguments += ["--disallowed-tools", unique.joined(separator: ",")]
        return arguments
    }

    /// Environment variables for one turn. Memory and workflows are off unless allowed.
    /// With GitHub access on, `gitHubBin` (the folder holding `gh`) goes first on `PATH`.
    ///
    /// The values go through `CredentialBroker` (SEC-04): no GitHub token variable and
    /// no gh keyring redirection survives, whatever a caller merged in first. This
    /// function never adds a credential: the only path that puts a scoped token under
    /// `GH_TOKEN` is `CredentialBroker.workerEnvironment`, which throws for a grant
    /// that is unknown, issued to another worker, revoked, rotated or expired.
    public func environment(gitHubBin: String? = nil) -> [String: String] {
        var values = [
            "GROK_MEMORY": isEnabled(.remember) ? "1" : "0",
            "GROK_WORKFLOWS": "0",
        ]
        if grantsGitHub, let gitHubBin {
            let base = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            values["PATH"] = gitHubBin + ":" + base
        }
        return CredentialBroker.scrubbed(values)
    }

    /// Plain-language list for the agent's briefing and for the app's preview.
    public func summaryLines() -> [String] {
        AgentCapability.allCases.map { "\($0.title): \(isEnabled($0) || effective.contains($0) ? "ON" : "OFF")" }
    }
}

// MARK: - Storage

/// Reads and writes each agent's switches under `<root>/config/tools/`.
public struct AgentToolStore: Sendable {

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    private var folder: URL {
        root.appendingPathComponent("config/tools", isDirectory: true)
    }

    /// Seat ids become file names, so only plain ones are accepted.
    static func isSafeSeatID(_ seat: String) -> Bool {
        guard !seat.isEmpty, seat.count <= 40 else { return false }
        return seat.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 97 && scalar.value <= 122) ||   // a-z
            (scalar.value >= 48 && scalar.value <= 57) ||    // 0-9
            scalar == "-" || scalar == "_"
        }
    }

    /// The saved switches for `seat`; everything off if nothing valid is saved.
    public func load(seat: String) -> AgentToolPolicy {
        let normalized = seat.lowercased()
        guard Self.isSafeSeatID(normalized),
              let data = try? Data(contentsOf: folder.appendingPathComponent("\(normalized).json")),
              let policy = try? JSONDecoder().decode(AgentToolPolicy.self, from: data) else {
            return .allOff
        }
        return policy.normalized()
    }

    /// Saves the switches for `seat`.
    public func save(_ policy: AgentToolPolicy, seat: String) throws {
        let normalized = seat.lowercased()
        guard Self.isSafeSeatID(normalized) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(policy).write(
            to: folder.appendingPathComponent("\(normalized).json"),
            options: .atomic
        )
    }
}

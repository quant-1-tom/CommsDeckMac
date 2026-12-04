//
//  AgentAccessChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the four switches on each agent's card, how older saved settings are read,
//  and what the Desktop part of the Files switch gives each agent.
//

import CommsDeckCore
import Foundation

/// The text of one `[permissions.<profile>.filesystem]` block in Codex's config.
private func block(_ config: String, profile: String) -> String {
    guard let start = config.range(of: "[permissions.\(profile).filesystem]"),
          let end = config.range(of: "[permissions.\(profile).network]", range: start.upperBound..<config.endIndex)
    else { return "" }
    return String(config[start.lowerBound..<end.lowerBound])
}

/// The argument after `flag`, if any.
private func argument(after flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

let agentAccessChecks: [Check] = [

    Check(name: "switches: every capability belongs to exactly one card switch, and all start off") {
        var seen: [AgentCapability] = []
        for toggle in AgentSwitch.allCases { seen += toggle.capabilities }
        try expectEqual(Set(seen), Set(AgentCapability.allCases), "every capability has a switch")
        try expectEqual(seen.count, AgentCapability.allCases.count, "no capability is in two switches")
        try expectEqual(AgentSwitch.allCases.count, 4, "four switches")
        for toggle in AgentSwitch.allCases {
            try expect(!AgentToolPolicy.allOff.isOn(toggle), "\(toggle) starts off")
        }
    },

    Check(name: "switches: Administrator Mode turns on files, the Desktop, shell and GitHub together, and off together") {
        var policy = AgentToolPolicy.allOff
        policy.set(AgentSwitch.administrator, to: true)
        try expectEqual(policy.enabled, [.readFiles, .editFiles, .desktop, .runCommands, .githubAccess], "group on")
        try expect(policy.grantsShell && policy.grantsGitHub && policy.grantsDesktop, "all granted")
        try expect(!policy.isEnabled(.useWeb) && !policy.isEnabled(.remember), "web and memory stay separate")
        policy.set(AgentSwitch.administrator, to: false)
        try expectEqual(policy, .allOff, "group off")
    },

    Check(name: "switches: a group saved partly on by an older version loads as off, never wider") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-switches-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentToolStore(root: root)
        try store.save(AgentToolPolicy(enabled: [.readFiles, .editFiles, .githubAccess, .useWeb, .remember]), seat: "grok")
        try expectEqual(store.load(seat: "grok").enabled, [.useWeb, .remember], "no Desktop before, so administrator loads off")
        try store.save(AgentToolPolicy(enabled: [.readFiles, .editFiles, .desktop, .githubAccess]), seat: "codex")
        try expect(store.load(seat: "codex").isOn(AgentSwitch.administrator), "GitHub access brought shell, so the whole group was in effect")
    },

    Check(name: "desktop: Claude and Grok get the Desktop as an extra folder only in Administrator Mode") {
        let desktop = URL(fileURLWithPath: "/Users/someone/Desktop")
        var admin = AgentToolPolicy.allOff
        admin.set(AgentSwitch.administrator, to: true)
        let claude = ClaudeCLI.replyArguments(rules: "r", policy: admin, desktop: desktop)
        try expectEqual(argument(after: "--add-dir", in: claude), desktop.path, "Claude: \(claude)")
        try expect(!ClaudeCLI.replyArguments(rules: "r", policy: .allOff, desktop: desktop).contains("--add-dir"), "Claude off")

        var request = GrokTurnRequest(prompt: "p", rules: "r", sessionID: "s", isNewSession: true,
                                      workspace: URL(fileURLWithPath: "/w"), policy: admin)
        request.desktop = desktop
        try expectEqual(argument(after: "--add-dir", in: request.cliArguments()), desktop.path, "Grok")
        request.policy = .allOff
        try expect(!request.cliArguments().contains("--add-dir"), "Grok off")
    },

    Check(name: "desktop: a resumed Grok turn never sends --add-dir with --resume, which the CLI refuses") {
        let desktop = URL(fileURLWithPath: "/Users/someone/Desktop")
        var admin = AgentToolPolicy.allOff
        admin.set(AgentSwitch.administrator, to: true)
        for policy in [admin, .allOff] {
            var request = GrokTurnRequest(prompt: "p", rules: "r", sessionID: "s", isNewSession: false,
                                          workspace: URL(fileURLWithPath: "/w"), policy: policy)
            request.desktop = desktop
            let resumed = request.cliArguments()
            try expectEqual(argument(after: "-r", in: resumed), "s", "resumes the session: \(resumed)")
            try expect(!resumed.contains("--add-dir"), "no --add-dir on resume: \(resumed)")
            try expectEqual(argument(after: "--cwd", in: resumed), "/w", "workspace still the working directory")
        }
        var fresh = GrokTurnRequest(prompt: "p", rules: "r", sessionID: "s", isNewSession: true,
                                    workspace: URL(fileURLWithPath: "/w"), policy: admin)
        fresh.desktop = desktop
        try expectEqual(argument(after: "--add-dir", in: fresh.cliArguments()), desktop.path, "a new session still gets the Desktop")
        try expect(!fresh.cliArguments().contains("-r"), "a new session does not resume")
    },

    Check(name: "desktop: Codex uses a profile where the Desktop is writable, and only with the Desktop on") {
        var admin = AgentToolPolicy.allOff
        admin.set(AgentSwitch.administrator, to: true)
        try expectEqual(admin.codexProfile, CodexSandbox.githubProfile + CodexSandbox.desktopSuffix, "administrator")
        try expectEqual(AgentToolPolicy(enabled: [.githubAccess]).codexProfile, CodexSandbox.githubProfile, "no Desktop, no Desktop profile")

        let config = CodexSandbox.configFile(appRoot: URL(fileURLWithPath: "/app"), home: URL(fileURLWithPath: "/Users/someone"))
        let open = block(config, profile: CodexSandbox.githubProfile + CodexSandbox.desktopSuffix)
        try expect(open.contains("\"~/Desktop\" = \"write\""), "Desktop writable: \(open)")
        try expect(!open.contains("\"~/Desktop\" = \"deny\""), "and not denied")
        try expect(open.contains("\"~/Documents\" = \"deny\""), "Documents still denied")
        let closed = block(config, profile: CodexSandbox.githubProfile)
        try expect(closed.contains("\"~/Desktop\" = \"deny\""), "plain profile still denies the Desktop")
        try expect(!config.contains("[permissions.\(CodexSandbox.readProfile)\(CodexSandbox.desktopSuffix).filesystem]"), "no read-only Desktop profile")
    },

    Check(name: "desktop: the briefing names the Desktop only when it is open") {
        var admin = AgentToolPolicy.allOff
        admin.set(AgentSwitch.administrator, to: true)
        let on = AgentBriefing(seat: "grok", otherAgents: [], policy: admin, workspacePath: "/w", homePath: "/Users/someone").statusBlock()
        try expect(on.contains("Desktop folder, /Users/someone/Desktop"), "on: \(on)")
        let off = AgentBriefing(seat: "grok", otherAgents: [], policy: AgentToolPolicy(enabled: [.githubAccess]), workspacePath: "/w", homePath: "/Users/someone").statusBlock()
        try expect(off.contains("Documents, Desktop and Downloads"), "off says blocked")
    },
]

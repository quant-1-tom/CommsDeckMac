//
//  AgentGitHubChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the agents' GitHub full-access switch: what it turns on for Grok and Codex,
//  that it changes nothing else, and that only its own Codex profile can read the keychain.
//

import CommsDeckCore
import Foundation

/// The text of one `[permissions.<profile>.filesystem]` block in Codex's config.
private func filesystemBlock(_ config: String, profile: String) -> String {
    guard let start = config.range(of: "[permissions.\(profile).filesystem]"),
          let end = config.range(of: "[permissions.\(profile).network]", range: start.upperBound..<config.endIndex)
    else { return "" }
    return String(config[start.lowerBound..<end.lowerBound])
}

let agentGitHubChecks: [Check] = [

    Check(name: "github access: Grok gets shell commands, and no shell tool is removed") {
        let args = AgentToolPolicy(enabled: [.githubAccess]).cliArguments()
        try expect(args.contains("--allow") && args.contains("Bash"), "Bash is allowed: \(args)")
        let removed = args.last ?? ""
        try expect(!removed.contains("run_terminal_cmd") && !removed.contains("Shell"), "shell tools stay: \(removed)")
        try expect(!args.contains("*"), "not everything is denied")
    },

    Check(name: "github access: switching it off does not take away a separately granted shell") {
        let policy = AgentToolPolicy(enabled: [.runCommands])
        let removed = policy.cliArguments().last ?? ""
        try expect(!removed.contains("run_terminal_cmd"), "Run shell commands keeps its shell: \(removed)")
        try expect(!AgentToolPolicy(enabled: [.readFiles]).grantsShell, "reading files alone is not shell")
    },

    Check(name: "github access: the summary shows shell commands on and GitHub on") {
        let lines = AgentToolPolicy(enabled: [.githubAccess]).summaryLines()
        try expect(lines.contains("Run shell commands: ON"), "shell shown on: \(lines)")
        try expect(lines.contains("Use GitHub with full access: ON"), "github shown on: \(lines)")
        let off = AgentToolPolicy.allOff.summaryLines()
        try expect(off.allSatisfy { $0.hasSuffix("OFF") }, "everything off when nothing is switched on")
    },

    Check(name: "github access: gh's folder goes first on PATH, only while it is on") {
        let on = AgentToolPolicy(enabled: [.githubAccess]).environment(gitHubBin: "/app/github/bin")
        try expect(on["PATH"]?.hasPrefix("/app/github/bin:") == true, "PATH starts with gh's folder: \(on["PATH"] ?? "none")")
        let off = AgentToolPolicy(enabled: [.runCommands]).environment(gitHubBin: "/app/github/bin")
        try expect(off["PATH"] == nil, "no PATH change without GitHub access")
        try expect(AgentToolPolicy(enabled: [.githubAccess]).environment()["PATH"] == nil, "no PATH without a folder")
    },

    Check(name: "github access: Codex uses its own profile, and only that profile can read the keychain") {
        let github = AgentToolPolicy(enabled: [.githubAccess])
        try expectEqual(github.codexProfile, CodexSandbox.githubProfile, "github profile")
        try expect(github.codexShellOn, "shell on for Codex")

        let shell = AgentToolPolicy(enabled: [.runCommands])
        try expectEqual(shell.codexProfile, CodexSandbox.networkWriteProfile, "shell keeps the network profile")

        let config = CodexSandbox.configFile(
            appRoot: URL(fileURLWithPath: "/Users/tester/Library/Application Support/CommsDeck"),
            home: URL(fileURLWithPath: "/Users/tester")
        )
        let githubBlock = filesystemBlock(config, profile: CodexSandbox.githubProfile)
        let shellBlock = filesystemBlock(config, profile: CodexSandbox.networkWriteProfile)
        let readBlock = filesystemBlock(config, profile: CodexSandbox.readProfile)
        try expect(!githubBlock.isEmpty && !shellBlock.isEmpty && !readBlock.isEmpty, "all three blocks are written")
        try expect(!githubBlock.contains("Keychains"), "github profile may read the keychain")
        try expect(shellBlock.contains("~/Library/Keychains"), "shell profile still denies the keychain")
        try expect(readBlock.contains("~/Library/Keychains"), "read profile still denies the keychain")
        try expect(githubBlock.contains("CommsDeck/codex/auth.json") || githubBlock.contains("codex/auth.json"),
                   "Codex's own sign-in file stays denied even with GitHub access")
        try expect(!githubBlock.contains("\"~/Library/Application Support/CommsDeck/github\" = \"deny\""),
                   "gh's home stays readable in the github profile, because gh's binary runs from there")
        try expect(githubBlock.contains("~/.ssh"), "SSH keys stay denied even with GitHub access")
        try expect(config.contains("[permissions.\(CodexSandbox.githubProfile).network]\nenabled = true"), "network on for the github profile")
    },

    Check(name: "github access: the setting is saved and read back for each agent") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-gh-switch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentToolStore(root: root)
        var policy = AgentToolPolicy.allOff
        policy.set(AgentSwitch.administrator, to: true)
        try store.save(policy, seat: "codex")
        let loaded = store.load(seat: "codex")
        try expect(loaded.grantsGitHub && loaded.grantsShell, "saved and loaded")
        try expect(!store.load(seat: "grok").grantsGitHub, "other agents stay off")
    },
]

//
//  CodexSandbox.swift
//  CommsDeckCore
//
//  The operating-system sandbox that Codex's shell commands run inside, written as
//  permission profiles in the app's own Codex `config.toml`.
//
//  What the probes of the real CLI showed (see the notes in the project)
//  -----------------------------------------------------------------------
//  * `:root` read with a `deny` list: reads outside the workspace work except for the
//    denied paths, which return "Operation not permitted".
//  * `.` = `write` under `:workspace_roots`: writes work in the workspace only; a
//    write outside it, or into a read-only profile, is refused.
//  * `network.enabled = false` blocks network from commands.
//  * Glob `deny` rules work only under `:workspace_roots`.
//
//  Three profiles are defined, and each turn picks one through `-c`:
//  read-only, write-in-workspace, and write-in-workspace with network.
//

import Foundation

public enum CodexSandbox {

    /// Commands may read, but not write or reach the network.
    public static let readProfile = "commsdeck-read"

    /// Commands may also write in the workspace folder.
    public static let writeProfile = "commsdeck-write"

    /// As `writeProfile`, and commands may reach the network.
    public static let networkWriteProfile = "commsdeck-write-net"

    /// As `networkWriteProfile`, and the keychain is readable, so `gh` can use the GitHub sign-in.
    public static let githubProfile = "commsdeck-github"

    /// The text of `config.toml` for the app's Codex home. Pure, so it is unit-checked.
    public static func configFile(appRoot: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        var lines = [
            "# Written by Comms Deck. Changes you make here are overwritten.",
            "default_permissions = \"\(readProfile)\"",
            "",
        ]
        let profiles: [(name: String, access: String, network: Bool, keychain: Bool)] = [
            (readProfile, "read", false, false),
            (writeProfile, "write", false, false),
            (networkWriteProfile, "write", true, false),
            (githubProfile, "write", true, true),
        ]
        for profile in profiles {
            let denied = AgentSandbox.deniedPaths(appRoot: appRoot, home: home, ownCLI: "codex", keychainAllowed: profile.keychain)
            let exact = denied.filter { !$0.contains("*") }
            let globs = denied.filter { $0.contains("*") }
            lines.append("[permissions.\(profile.name).filesystem]")
            lines.append("\":minimal\" = \"read\"")
            lines.append("\":root\" = \"read\"")
            for path in exact {
                lines.append("\(AgentSandbox.tomlString(path)) = \"deny\"")
            }
            lines.append("")
            lines.append("[permissions.\(profile.name).filesystem.\":workspace_roots\"]")
            lines.append("\".\" = \"\(profile.access)\"")
            for glob in globs {
                lines.append("\(AgentSandbox.tomlString(glob)) = \"deny\"")
            }
            lines.append("")
            lines.append("[permissions.\(profile.name).network]")
            lines.append("enabled = \(profile.network ? "true" : "false")")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Makes sure the Codex home has the current profiles. Throws if it cannot, in which
    /// case no turn should run, because without them commands would run unconfined.
    public static func install(appRoot: URL, codexHome: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let wanted = configFile(appRoot: appRoot, home: home)
        let file = codexHome.appendingPathComponent("config.toml")
        if let existing = try? String(contentsOf: file, encoding: .utf8), existing == wanted { return }
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        try wanted.write(to: file, atomically: true, encoding: .utf8)
    }
}

extension AgentToolPolicy {

    /// Whether commands (the shell tool) are available at all. Codex has no separate
    /// file-reading tool, so reading and editing both need the shell.
    public var codexShellOn: Bool {
        isEnabled(.readFiles) || isEnabled(.editFiles) || grantsShell
    }

    /// The permission profile for this turn.
    public var codexProfile: String {
        if grantsGitHub { return CodexSandbox.githubProfile }
        if grantsShell { return CodexSandbox.networkWriteProfile }
        if isEnabled(.editFiles) { return CodexSandbox.writeProfile }
        return CodexSandbox.readProfile
    }
}

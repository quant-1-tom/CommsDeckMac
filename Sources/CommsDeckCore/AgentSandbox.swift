//
//  AgentSandbox.swift
//  CommsDeckCore
//
//  The operating-system sandbox every Grok turn runs inside.
//
//  What a probe of the real CLI showed
//  -----------------------------------
//  * `strict` confines reads to the working folder but its file tools could not
//    write there at all, even with the write switch on, so it cannot be used.
//  * `workspace` lets Grok write only in its working folder, but read anywhere.
//  * A custom profile that extends `workspace` and adds a `deny` list keeps the
//    write confinement and blocks the listed paths for reads and writes alike. The
//    kernel enforces it, so it also covers anything a shell command does.
//
//  So the guarantees are: Grok can change files only in its workspace folder, and it
//  cannot read this app's own messages or the blocked list below. It is a block list,
//  not a promise that Grok sees nothing else, and the app says so.
//
//  Sessions keep the profile they were created with, so the name never changes.
//

import Foundation

public enum AgentSandbox {

    /// The profile name passed to `--sandbox` and stored with each session.
    public static let profileName = "commsdeck"

    /// Locations under the home folder that Grok may never read or write.
    public static let blockedHomePaths: [String] = [
        "~/.ssh", "~/.aws", "~/.gnupg", "~/.kube", "~/.docker", "~/.config/gcloud",
        "~/.netrc", "~/.npmrc", "~/.zsh_history", "~/.bash_history",
        "~/Library/Keychains", "~/Library/Cookies", "~/Library/Mail", "~/Library/Messages",
        "~/Library/Safari", "~/Library/Application Support/Google",
        "~/Library/Application Support/Firefox",
        "~/Documents", "~/Desktop", "~/Downloads",
    ]

    /// Secret-looking files anywhere. The credential names join the filename globs, so
    /// a sign-in file that lands inside a workspace is denied too.
    public static let blockedGlobs: [String] = ["**/.env", "**/*.pem", "**/*.key", "**/auth.json", "**/.credentials.json"]

    /// The folders of the app's own data that hold messages and settings.
    public static let protectedAppFolders = ["log", "inbox", "delivered", "seats", "config", "reasoning", "attachments", "subagents"]

    /// Each CLI's home folder under the app folder, with the files in it that hold its
    /// sign-in. A CLI's own home cannot be blocked whole: its binary lives there and the
    /// sandbox runs helper copies of it, so only these files are blocked for it. Every
    /// other CLI's home is blocked whole (the keys, not the file lists).
    ///
    /// The filenames are where each tool writes its sign-in on disk. Claude Code keeps
    /// its OAuth credentials in `.credentials.json` inside its config directory, which
    /// `ClaudeCLI` points at `config/claude` (`CLAUDE_CONFIG_DIR`). Vibe keeps its key in
    /// an env file in `VIBE_HOME` (the `_auth/status` answer calls this
    /// `vibe_home_env_file`). The Devin CLI keeps its token in `auth.json` under the
    /// XDG config folder `DevinCLI` redirects into its home. `gh` keeps its token in the
    /// macOS keychain (`GitHubCLI`), so its app folder holds no credential file; it is
    /// listed anyway so its home joins the other-CLI deny, and it keeps empty because
    /// the sandbox also has to run `github/bin/gh` from there.
    public static let cliSecretFiles: [String: [String]] = [
        "grok": ["auth.json", "unified-install-secret", "sign-in-page.json"],
        "codex": ["auth.json"],
        "claude": [".credentials.json"],
        "vibe": [".env"],
        "devin": ["auth.json"],
        "github": [],
    ]

    /// Paths to block for the agent whose CLI home is `ownCLI`: the app's message folders,
    /// every other CLI's home, the other seats' work folders under `agents/`, the agent's own
    /// sign-in files, then the fixed lists. `agents/` itself is never blocked, because the
    /// agent's own workspace lives under it.
    public static func deniedPaths(
        appRoot: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        ownCLI: String,
        keychainAllowed: Bool = false,
        desktopAllowed: Bool = false
    ) -> [String] {
        let otherCLIs = cliSecretFiles.keys.filter { $0 != ownCLI }.sorted()
        // The GitHub tool's binary is executed from its home (`github/bin/gh`), so the home
        // stays readable in the profile that may use GitHub — the same key that opens the
        // keychain, where that sign-in actually lives. Every other profile denies it whole.
        var blockedCLIs = otherCLIs
        if keychainAllowed { blockedCLIs.removeAll { $0 == "github" } }
        var paths = (protectedAppFolders + blockedCLIs).map { display(appRoot.appendingPathComponent($0).path, home: home) }
        // The other seats' folders under `agents/`: their workspaces and sub-agent runs.
        // Workspaces live under this tree, so only the other seats are named, never `agents/`.
        paths += Subagents.kinds.filter { $0 != ownCLI }.map {
            display(appRoot.appendingPathComponent("agents/\($0)").path, home: home)
        }
        let ownHome = appRoot.appendingPathComponent(ownCLI)
        paths += (cliSecretFiles[ownCLI] ?? []).map { display(ownHome.appendingPathComponent($0).path, home: home) }
        paths += blockedHomePaths.filter {
            !(keychainAllowed && $0 == "~/Library/Keychains") && !(desktopAllowed && $0 == "~/Desktop")
        }
        paths += blockedGlobs
        return paths
    }

    // MARK: Egress and privileged commands (SEC-03)

    /// The only hosts a shell command or web tool may reach while network access is on:
    /// the GitHub endpoints git and `gh` need, each provider CLI's own API host, and the
    /// package registries the CLIs install through. A deck-wide default; a host matches
    /// exactly, so subdomains must be listed. No provider proxies traffic through this
    /// list — `docs/THREAT_REGISTER.md` (X16) records what each provider actually
    /// enforces, and shell egress stays OFF where no rule can scope a host.
    public static let egressAllowlist: [String] = [
        "github.com", "api.github.com", "objects.githubusercontent.com",
        "raw.githubusercontent.com", "codeload.github.com",
        "api.openai.com", "chatgpt.com", "api.anthropic.com",
        "api.x.ai", "api.mistral.ai", "api.devin.ai", "app.devin.ai",
        "registry.npmjs.org", "registry.yarnpkg.com", "pypi.org", "files.pythonhosted.org",
    ]

    /// Command names that escalate privileges or change the system outside the
    /// workspace. A shell command may never start with one of these.
    public static let privilegedCommands: [String] = [
        "sudo", "su", "doas", "dsenableroot", "csrutil", "nvram",
        "kextload", "kextunload", "launchctl", "pmset",
        "shutdown", "reboot", "halt", "security", "spctl",
    ]

    /// Deny rules for the shell tool named `tool` (`Bash` for Grok, `exec` for Devin)
    /// that cover every privileged command. The pattern is `Tool(command:*)`, which a
    /// headless turn must refuse: deny always wins.
    public static func privilegedDenyRules(tool: String) -> [String] {
        privilegedCommands.map { "\(tool)(\($0):*)" }
    }

    /// `true` when `command` would start a privileged command. The line is split on the
    /// shell separators `;`, `&`, `|` and newlines; leading `NAME=value` assignments and
    /// the pass-through words `env`, `nohup`, `time`, `command` and `exec` are dropped;
    /// the first word of each remaining segment is compared by name, so `/usr/bin/sudo`,
    /// `VAR=1 sudo …` and `echo hi && sudo …` are all caught, and `sudon't` is not.
    ///
    /// Limits a static scan cannot close: a privileged command hidden inside `$(…)`,
    /// backticks, or handed to another command (`xargs sudo`) is not seen here. Where a
    /// provider CLI honours the deny rules this backs up, enforcement is the CLI's; the
    /// register records which providers that is.
    public static func isPrivilegedCommand(_ command: String) -> Bool {
        privilegedCommand(in: command) != nil
    }

    /// The privileged command `command` would start, or `nil`. The parsing is the one
    /// `isPrivilegedCommand` documents.
    public static func privilegedCommand(in command: String) -> String? {
        let names = Set(privilegedCommands)
        let passThrough: Set<String> = ["env", "nohup", "time", "command", "exec"]
        for segment in command.split(whereSeparator: { ";|&\n".contains($0) }) {
            let words = segment.split(whereSeparator: { $0 == " " || $0 == "\t" })
            for word in words {
                let name = String(word.split(separator: "/").last ?? word)
                if names.contains(name) { return name }
                // Skip an environment assignment or a pass-through word and look again.
                if passThrough.contains(name) { continue }
                if name.contains("="),
                   let equals = name.firstIndex(of: "="),
                   let first = name.first,
                   first.isLetter || first == "_",
                   name[name.startIndex..<equals].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                    continue
                }
                break
            }
        }
        return nil
    }

    /// The refusal for one shell command a worker would run, or `nil` when it may start.
    /// This gate is not called from the launch path: `DevinTurn.runTurn` checks the turn's
    /// rule set with `DevinTurn.configDenial` instead, so a privileged command and a
    /// non-allowlisted `https://` host are refused with no model call. The limits of the
    /// two scanners above apply: a command hidden in `$(…)`, a bare host, or an IP
    /// literal is not seen here.
    public static func shellDenial(for command: String) -> String? {
        if let name = privilegedCommand(in: command) {
            return "refused: \(name) is a privileged command"
        }
        if let host = blockedEgressHosts(in: command).first {
            return "refused: \(host) is not on the egress allow-list"
        }
        return nil
    }

    /// The hosts a command line names in `http(s)://…` web addresses that are not on
    /// `egressAllowlist`, deduplicated in order of appearance. Limits a static scan
    /// cannot close: a bare host without a scheme (`curl example.com`), an IP literal,
    /// and a name built at run time are not seen.
    public static func blockedEgressHosts(in command: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "https?://([A-Za-z0-9.-]+)") else { return [] }
        let range = NSRange(command.startIndex..., in: command)
        var blocked: [String] = []
        for match in regex.matches(in: command, range: range) {
            guard let host = Range(match.range(at: 1), in: command).map({ command[$0].lowercased() }),
                  !egressAllowlist.contains(host),
                  !blocked.contains(host) else { continue }
            blocked.append(host)
        }
        return blocked
    }

    /// `/Users/me/x` becomes `~/x` when it is under `home`, so the file stays readable and portable.
    static func display(_ path: String, home: URL) -> String {
        let homePath = home.standardizedFileURL.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }

    /// Quotes `text` as a TOML basic string.
    static func tomlString(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// The text of `sandbox.toml`. Pure, so it is unit-checked.
    public static func profileFile(appRoot: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        var lines = [
            "# Written by Comms Deck. Changes you make here are overwritten.",
            "[profiles.\(profileName)]",
            "extends = \"workspace\"",
            "deny = [",
        ]
        for path in deniedPaths(appRoot: appRoot, home: home, ownCLI: "grok") {
            lines.append("  \(tomlString(path)),")
        }
        lines.append("]")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Makes sure the Grok home has the current profile. Throws if it cannot, in which
    /// case no turn should run, because without the profile the CLI would refuse to start.
    public static func install(appRoot: URL, grokHome: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let wanted = profileFile(appRoot: appRoot, home: home)
        let file = grokHome.appendingPathComponent("sandbox.toml")
        if let existing = try? String(contentsOf: file, encoding: .utf8), existing == wanted { return }
        try FileManager.default.createDirectory(at: grokHome, withIntermediateDirectories: true)
        try wanted.write(to: file, atomically: true, encoding: .utf8)
    }
}

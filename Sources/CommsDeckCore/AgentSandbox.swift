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

    /// Secret-looking files anywhere.
    public static let blockedGlobs: [String] = ["**/.env", "**/*.pem", "**/*.key"]

    /// The folders of the app's own data that hold messages and settings.
    public static let protectedAppFolders = ["log", "inbox", "delivered", "seats", "config", "reasoning", "attachments", "subagents"]

    /// Each CLI's home folder under the app folder, with the files in it that hold its
    /// sign-in. A CLI's own home cannot be blocked whole: its binary lives there and the
    /// sandbox runs helper copies of it, so only these files are blocked for it.
    public static let cliSecretFiles: [String: [String]] = [
        "grok": ["auth.json", "unified-install-secret", "sign-in-page.json"],
        "codex": ["auth.json"],
    ]

    /// Paths to block for the agent whose CLI home is `ownCLI`: the app's message folders,
    /// every other CLI's home, the agent's own sign-in files, then the fixed lists.
    public static func deniedPaths(
        appRoot: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        ownCLI: String,
        keychainAllowed: Bool = false,
        desktopAllowed: Bool = false
    ) -> [String] {
        let otherCLIs = cliSecretFiles.keys.filter { $0 != ownCLI }.sorted()
        var paths = (protectedAppFolders + otherCLIs).map { display(appRoot.appendingPathComponent($0).path, home: home) }
        let ownHome = appRoot.appendingPathComponent(ownCLI)
        paths += (cliSecretFiles[ownCLI] ?? []).map { display(ownHome.appendingPathComponent($0).path, home: home) }
        paths += blockedHomePaths.filter {
            !(keychainAllowed && $0 == "~/Library/Keychains") && !(desktopAllowed && $0 == "~/Desktop")
        }
        paths += blockedGlobs
        return paths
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

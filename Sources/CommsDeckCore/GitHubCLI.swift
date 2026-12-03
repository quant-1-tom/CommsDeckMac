//
//  GitHubCLI.swift
//  CommsDeckCore
//
//  The GitHub command-line tool (`gh`) that Comms Deck signs in through. Like the Grok
//  and Codex tools, it keeps the credentials: it stores the token in the macOS keychain
//  and Comms Deck never reads or stores it. The app only asks `gh` for status, starts its
//  browser sign-in, and asks it to sign out.
//
//  The sign-in is the one for this Mac, not one private to the app: `gh` keeps its settings
//  in the usual place, so the card shows the same account you see in Terminal, and
//  signing out here signs out there. Anything that runs as you on this Mac, including a
//  shell command run by an agent, can use the same GitHub sign-in. The Accounts screen says so.
//

import Foundation

public struct GitHubCLI: AgentCLI {

    /// The tool's folder in the app. The binary is at `bin/gh` inside it.
    public let home: URL

    public init(home: URL) {
        self.home = home
    }

    /// The app-owned install: `~/Library/Application Support/CommsDeck/github`.
    /// `COMMS_DECK_GITHUB_HOME` overrides it, which is how the self-tests point at a fake CLI.
    public static func appOwned() -> GitHubCLI {
        if let override = ProcessInfo.processInfo.environment["COMMS_DECK_GITHUB_HOME"], !override.isEmpty {
            return GitHubCLI(home: URL(fileURLWithPath: override, isDirectory: true))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return GitHubCLI(home: support.appendingPathComponent("CommsDeck/github", isDirectory: true))
    }

    public var executableURL: URL {
        home.appendingPathComponent("bin/gh")
    }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    /// The browser sign-in. Every answer is given as a flag, so it never waits at a prompt.
    public var loginArguments: [String] {
        ["auth", "login", "--hostname", "github.com", "--git-protocol", "https", "--web", "--skip-ssh-key"]
    }

    public func makeProcess(arguments: [String], extraEnvironment: [String: String] = [:]) -> Process {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extraEnvironment { environment[key] = value }
        // Report only the stored sign-in, never a token that happens to be in the environment.
        for key in ["GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"] {
            environment.removeValue(forKey: key)
        }
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

    /// Asks `gh` whether an account is signed in. Never asks it to print the token.
    public func authStatus() -> GrokAuthStatus {
        guard isInstalled else { return .cliMissing }
        return Self.parseAuthStatus(run(["auth", "status", "--hostname", "github.com"], timeout: 25))
    }

    /// Signs out through `gh`, which removes the stored token.
    @discardableResult
    public func signOut() -> Bool {
        guard isInstalled else { return false }
        return run(["auth", "logout", "--hostname", "github.com"], timeout: 25).status == 0
    }

    /// Turns `gh auth status` output into a status. Pure, so it is unit-checked.
    ///
    /// Only the "Logged in to ..." line is used, so no token line can reach the screen.
    public static func parseAuthStatus(_ output: CommandOutput) -> GrokAuthStatus {
        if output.timedOut {
            return .unknown("Checking the GitHub account timed out.")
        }
        let printed = [output.stdout, output.stderr].joined(separator: "\n")
        let lines = printed.split(whereSeparator: \.isNewline)
            .map { TerminalText.stripANSI(String($0)).trimmingCharacters(in: .whitespaces) }
        if output.status == 0, let line = lines.first(where: { $0.contains("Logged in to") }) {
            return .signedIn(summary: summarize(line))
        }
        if printed.lowercased().contains("not logged in") {
            return .signedOut
        }
        let reason = lines.first(where: { !$0.isEmpty }) ?? "exit status \(output.status)"
        return .unknown("Could not check the GitHub account (\(String(reason.prefix(120)))).")
    }

    /// `✓ Logged in to github.com account octocat (keyring)` becomes `Logged in to github.com account octocat`.
    private static func summarize(_ line: String) -> String {
        var text = line
        while let first = text.unicodeScalars.first, !first.properties.isAlphabetic {
            text.removeFirst()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        if let open = text.range(of: " (", options: .backwards), text.hasSuffix(")") {
            text = String(text[..<open.lowerBound])
        }
        return String(text.prefix(120))
    }
}

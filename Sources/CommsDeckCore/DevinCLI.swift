//
//  DevinCLI.swift
//  CommsDeckCore
//
//  Talks to Cognition's Devin command-line tool. Sign-in is `devin auth login`.
//  On a terminal it asks how to sign in; the first choice is the browser, and
//  that is the only choice the app types. The manual token paste is not used,
//  because that would mean handing a credential to the tool from this app.
//
//  Status is `devin auth status` and sign-out is `devin auth logout`. The
//  summary is the account name. A line about the token is never shown.
//  `XDG_DATA_HOME` and `XDG_CONFIG_HOME` point at this app's folder, so the
//  credential file stays separate from a Devin sign-in made in Terminal, and
//  this app never reads it.
//

import Foundation

public struct DevinCLI: AgentCLI {

    public let home: URL

    public init(home: URL) {
        self.home = home
    }

    /// `COMMS_DECK_DEVIN_HOME` points the self-tests at a fake tool.
    public static func appOwned() -> DevinCLI {
        if let override = ProcessInfo.processInfo.environment["COMMS_DECK_DEVIN_HOME"], !override.isEmpty {
            return DevinCLI(home: URL(fileURLWithPath: override, isDirectory: true))
        }
        return DevinCLI(home: CLIInstall.supportFolder("devin"))
    }

    public var executableURL: URL {
        if let override = ProcessInfo.processInfo.environment["COMMS_DECK_DEVIN_HOME"], !override.isEmpty {
            return home.appendingPathComponent("bin/devin")
        }
        let installed = CLIInstall.executable(named: "devin")
        if FileManager.default.isExecutableFile(atPath: installed.path) { return installed }
        return home.appendingPathComponent("bin/devin")
    }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    public var loginArguments: [String] { ["auth", "login"] }

    public var loginNeedsTerminal: Bool { true }

    /// The menu opens on its first choice, "Log in with browser", so one enter picks it.
    /// No "1": if that alone confirms the choice, the enter after it lands on the
    /// waiting screen, where enter means "paste a token manually".
    public var loginKeystrokes: String? { "\r" }

    public func makeProcess(arguments: [String], extraEnvironment: [String: String]) -> Process {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extraEnvironment { environment[key] = value }
        environment["XDG_DATA_HOME"] = home.appendingPathComponent("share", isDirectory: true).path
        environment["XDG_CONFIG_HOME"] = home.appendingPathComponent("config", isDirectory: true).path
        environment["NO_COLOR"] = "1"
        environment["TERM"] = "xterm-256color"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

    public func authStatus() -> GrokAuthStatus {
        guard isInstalled else { return .cliMissing }
        return Self.parseAuthStatus(run(["auth", "status"], timeout: 25))
    }

    @discardableResult
    public func signOut() -> Bool {
        guard isInstalled else { return false }
        return run(["auth", "logout"], timeout: 25).status == 0
    }

    /// Turns `devin auth status` into a status. The account name is kept; a
    /// token, an expiry line, and any web address are not.
    public static func parseAuthStatus(_ output: CommandOutput) -> GrokAuthStatus {
        if output.timedOut {
            return .unknown("Checking the Devin account timed out.")
        }
        let printed = [output.stdout, output.stderr].joined(separator: "\n")
        let lowered = printed.lowercased()
        if lowered.contains("not logged in") || lowered.contains("not signed in") {
            return .signedOut
        }
        let lines = printed.split(whereSeparator: \.isNewline).map {
            TerminalText.stripANSI(String($0)).trimmingCharacters(in: .whitespaces)
        }
        if let user = lines.first(where: { $0.lowercased().hasPrefix("user:") }) {
            let name = user.drop(while: { $0 != ":" }).dropFirst().trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !name.lowercased().contains("token"), !name.contains("http") {
                return .signedIn(summary: "Signed in as \(String(name.prefix(80)))")
            }
        }
        if let logged = lines.first(where: { $0.lowercased().hasPrefix("logged in as") }) {
            var text = String(logged.dropFirst("Logged in as".count)).trimmingCharacters(in: .whitespaces)
            if let via = text.range(of: " via ", options: .caseInsensitive) {
                text = String(text[..<via.lowerBound])
            }
            if !text.isEmpty, !text.lowercased().contains("token"), !text.contains("http") {
                return .signedIn(summary: "Signed in as \(String(text.prefix(80)))")
            }
        }
        guard output.status == 0 else {
            let reason = lines.first { line in
                let lower = line.lowercased()
                return !line.isEmpty && !lower.contains("token") && !line.contains("http")
            }.map { String($0.prefix(120)) } ?? "exit status \(output.status)"
            return .unknown("Could not check the Devin account (\(reason)).")
        }
        if lowered.contains("logged in") {
            return .signedIn(summary: "Signed in to Devin")
        }
        return .unknown("The Devin CLI did not say who is signed in.")
    }
}

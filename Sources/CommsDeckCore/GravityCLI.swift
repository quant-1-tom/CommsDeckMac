//
//  GravityCLI.swift
//  CommsDeckCore
//
//  Talks to the Gravity command-line tool (`gravity`). Sign-in is
//  `gravity login --no-browser`: the tool prints a page and a code, then waits
//  while you approve them. It stores the session in the Mac keychain under
//  the service `gravity-cli`, which is the same entry Terminal uses, because
//  the tool has no way to keep a second keychain entry. This app never asks
//  it to print the token (`whoami --token` is never used).
//
//  `GRAVITY_CONFIG_DIR` is the app's folder, and `GRAVITY_API_TOKEN` and
//  `GRAVITY_DEV_TOKEN` are removed, so a token in the environment or in
//  `~/.gravity/.env` is not treated as the account.
//

import Foundation

public struct GravityCLI: AgentCLI {

    public let home: URL

    public init(home: URL) {
        self.home = home
    }

    /// `COMMS_DECK_GRAVITY_HOME` points the self-tests at a fake tool.
    public static func appOwned() -> GravityCLI {
        if let override = ProcessInfo.processInfo.environment["COMMS_DECK_GRAVITY_HOME"], !override.isEmpty {
            return GravityCLI(home: URL(fileURLWithPath: override, isDirectory: true))
        }
        return GravityCLI(home: CLIInstall.supportFolder("gravity"))
    }

    /// The official installer writes `agy` into `~/.local/bin`. An existing
    /// `gravity` binary is used only when `agy` is absent. With neither, the
    /// card shows `~/.local/bin/agy`. `COMMS_DECK_GRAVITY_HOME` still selects
    /// `bin/gravity` inside that folder for the self-tests.
    public var executableURL: URL {
        if let override = ProcessInfo.processInfo.environment["COMMS_DECK_GRAVITY_HOME"], !override.isEmpty {
            return home.appendingPathComponent("bin/gravity")
        }
        let agy = CLIInstall.executable(named: "agy")
        if FileManager.default.isExecutableFile(atPath: agy.path) { return agy }
        let gravity = CLIInstall.executable(named: "gravity")
        if FileManager.default.isExecutableFile(atPath: gravity.path) { return gravity }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy")
    }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    /// `agy` has no `login` subcommand and answers "unknown subcommand: login".
    /// It signs in when it is started with no arguments in a terminal, so the
    /// sign-in for `agy` passes nothing and runs in a terminal. An older
    /// `gravity` binary keeps `login --no-browser`.
    public var loginArguments: [String] { Self.loginArguments(for: executableURL) }

    public var loginNeedsTerminal: Bool { Self.isAgy(executableURL) }

    public static func loginArguments(for executable: URL) -> [String] {
        isAgy(executable) ? [] : ["login", "--no-browser"]
    }

    static func isAgy(_ executable: URL) -> Bool {
        executable.lastPathComponent == "agy"
    }

    public func makeProcess(arguments: [String], extraEnvironment: [String: String]) -> Process {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extraEnvironment { environment[key] = value }
        for key in ["GRAVITY_API_TOKEN", "GRAVITY_DEV_TOKEN"] {
            environment.removeValue(forKey: key)
        }
        environment["GRAVITY_CONFIG_DIR"] = home.path
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

    public func authStatus() -> GrokAuthStatus {
        guard isInstalled else { return .cliMissing }
        return Self.parseWhoami(run(["whoami"], timeout: 25))
    }

    @discardableResult
    public func signOut() -> Bool {
        guard isInstalled else { return false }
        return run(["logout"], timeout: 25).status == 0
    }

    /// Turns `gravity whoami` into a status. A line about the gateway token is
    /// never the summary, and `whoami --token` is never run.
    public static func parseWhoami(_ output: CommandOutput) -> GrokAuthStatus {
        if output.timedOut {
            return .unknown("Checking the Gravity account timed out.")
        }
        let printed = [output.stdout, output.stderr].joined(separator: "\n")
        let lowered = printed.lowercased()
        if lowered.contains("not signed in") || lowered.contains("not logged in") {
            return .signedOut
        }
        guard output.status == 0 else {
            let reason = safeLine(in: printed) ?? "exit status \(output.status)"
            return .unknown("Could not check the Gravity account (\(reason)).")
        }
        let lines = printed.split(whereSeparator: \.isNewline).map {
            TerminalText.stripANSI(String($0)).trimmingCharacters(in: .whitespaces)
        }
        guard let identity = lines.first(where: isIdentityLine) else {
            return .unknown("The Gravity CLI did not say who is signed in.")
        }
        return .signedIn(summary: summarize(identity))
    }

    private static func isIdentityLine(_ line: String) -> Bool {
        let lowered = line.lowercased()
        guard !line.isEmpty, !lowered.contains("token"), !lowered.contains("http") else { return false }
        return line.contains("@") || lowered.contains("signed in")
    }

    private static func summarize(_ line: String) -> String {
        var text = line
        while let first = text.unicodeScalars.first, !Character(first).isLetter && !Character(first).isNumber {
            text.removeFirst()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        return String(text.prefix(120))
    }

    private static func safeLine(in text: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .map { TerminalText.stripANSI(String($0)).trimmingCharacters(in: .whitespaces) }
            .first { line in
                let lowered = line.lowercased()
                return !line.isEmpty && !lowered.contains("token") && !lowered.contains("http")
            }
            .map { String($0.prefix(120)) }
    }
}

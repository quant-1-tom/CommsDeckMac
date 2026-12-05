//
//  VibeCLI.swift
//  CommsDeckCore
//
//  Talks to Mistral Vibe. Sign-in is `vibe --setup`: a wizard whose defaults are
//  browser sign-in at auth.mistral.ai. The app types only the enters that accept
//  those defaults; the tool then opens the browser itself. A page or code it prints
//  is shown too.
//
//  The account check and sign-out go through `vibe-acp`'s `_auth/status` and
//  `_auth/signOut`. They are ACP extension methods, so the name starts with an
//  underscore; without it Vibe answers "Method not found". `vibe-acp` only writes
//  to a pipe and quits at end of input, so these calls use `run(overPipes:)`.
//  Those answers name the credential source (keyring, Vibe's own file, or the
//  environment) and do not include the key. `VIBE_HOME` is the
//  app's folder, and `MISTRAL_API_KEY` is removed so a key in the environment
//  is not treated as this account.
//

import Foundation

public struct VibeCLI: AgentCLI {

    public let home: URL
    public let executableURL: URL

    public init(home: URL, executableURL: URL) {
        self.home = home
        self.executableURL = executableURL
    }

    /// `COMMS_DECK_VIBE_HOME` points the self-tests at a fake tool. Otherwise the
    /// binary is the `vibe` on this Mac, and its files live under Comms Deck.
    public static func appOwned() -> VibeCLI {
        if let override = ProcessInfo.processInfo.environment["COMMS_DECK_VIBE_HOME"], !override.isEmpty {
            let home = URL(fileURLWithPath: override, isDirectory: true)
            return VibeCLI(home: home, executableURL: home.appendingPathComponent("bin/vibe"))
        }
        return VibeCLI(home: CLIInstall.supportFolder("vibe"), executableURL: CLIInstall.executable(named: "vibe"))
    }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    /// `vibe-acp` is installed next to `vibe`. It is the tool that can say whether
    /// an account is signed in without printing the key.
    public var acpExecutableURL: URL {
        executableURL.deletingLastPathComponent().appendingPathComponent("vibe-acp")
    }

    public var loginArguments: [String] { ["--setup"] }

    public var loginNeedsTerminal: Bool { true }

    /// Welcome, theme, browser sign-in, then Mistral. Each enter accepts the default.
    public var loginKeystrokes: String? { "\r\r\r\r" }

    public func makeProcess(arguments: [String], extraEnvironment: [String: String]) -> Process {
        let acp = arguments.first == "--acp"
        let process = Process()
        process.executableURL = acp ? acpExecutableURL : executableURL
        process.arguments = acp ? Array(arguments.dropFirst()) : arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extraEnvironment { environment[key] = value }
        environment.removeValue(forKey: "MISTRAL_API_KEY")
        environment["VIBE_HOME"] = home.path
        environment["NO_COLOR"] = "1"
        environment["TERM"] = "xterm-256color"
        process.environment = environment
        let work = home.appendingPathComponent("work", isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        process.currentDirectoryURL = work
        process.standardInput = FileHandle.nullDevice
        return process
    }

    public func authStatus() -> GrokAuthStatus {
        guard isInstalled else { return .cliMissing }
        guard FileManager.default.isExecutableFile(atPath: acpExecutableURL.path) else {
            return .unknown("Vibe is installed, but vibe-acp is not, so the account cannot be checked.")
        }
        let output = run(
            ["--acp"],
            timeout: 20,
            input: Self.acpInput(method: "_auth/status", id: 2),
            stopWhenStdoutContains: "\"authenticated\"",
            overPipes: true
        )
        return Self.parseAuthStatus(output)
    }

    @discardableResult
    public func signOut() -> Bool {
        guard isInstalled, FileManager.default.isExecutableFile(atPath: acpExecutableURL.path) else { return false }
        let output = run(
            ["--acp"],
            timeout: 20,
            input: Self.acpInput(method: "_auth/signOut", id: 2),
            stopWhenStdoutContains: "\"id\":2",
            overPipes: true
        )
        let printed = (output.stdout + output.stderr).lowercased()
        return !printed.contains("failed to sign out") && !output.timedOut
    }

    /// The ACP messages that ask Vibe about the account. No key is sent. ACP has no
    /// `initialized` notification, so none is sent.
    static func acpInput(method: String, id: Int) -> String {
        [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{},"clientInfo":{"name":"comms-deck","version":"1"}}}"#,
            "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"\(method)\",\"params\":{}}",
            "",
        ].joined(separator: "\n")
    }

    /// Turns `_auth/status` into a status. The summary is one of a fixed set of
    /// sentences, so a key in the tool's answer cannot reach the screen.
    public static func parseAuthStatus(_ output: CommandOutput) -> GrokAuthStatus {
        if let report = authReport(in: output.stdout) {
            return status(from: report)
        }
        let printed = (output.stdout + "\n" + output.stderr).lowercased()
        if printed.contains("signed_out") || printed.contains("not signed in") || printed.contains("sign in to") {
            return .signedOut
        }
        if output.timedOut {
            return .unknown("Checking the Vibe account timed out.")
        }
        return .unknown("Vibe did not return an account status.")
    }

    private static func authReport(in text: String) -> (authenticated: Bool, authState: String)? {
        for line in text.split(whereSeparator: \.isNewline) {
            guard let data = String(line).data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = json["result"] as? [String: Any],
                  let authenticated = result["authenticated"] as? Bool
            else { continue }
            let state = result["authState"] as? String ?? ""
            return (authenticated, state)
        }
        return nil
    }

    private static func status(from report: (authenticated: Bool, authState: String)) -> GrokAuthStatus {
        switch report.authState {
        case "signed_out", "auth_not_required":
            return .signedOut
        case "os_keyring", "vibe_home_env_file", "cli_oidc":
            return report.authenticated ? .signedIn(summary: "Signed in to Vibe") : .signedOut
        case "process_env":
            return report.authenticated ? .signedIn(summary: "Signed in to Vibe through the environment") : .signedOut
        default:
            return report.authenticated ? .signedIn(summary: "Signed in to Vibe") : .signedOut
        }
    }
}

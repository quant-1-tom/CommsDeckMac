//
//  CodexCLI.swift
//  CommsDeckCore
//
//  Talks to the OpenAI Codex command-line tool that lives in the app's own support
//  folder, and runs its sign-in flow.
//
//  Design notes
//  ------------
//  * The CLI is installed under `~/Library/Application Support/CommsDeck/codex` and
//    always run with `CODEX_HOME` pointing there, so its sign-in, settings and
//    sessions stay separate from any Codex app or terminal install on this Mac.
//  * As with Grok, the app never reads or stores the sign-in token. It asks the CLI
//    (`codex login status`, `codex logout`) and only starts the sign-in flow.
//  * The installer is OpenAI's standalone script, run by hand (see the project notes).
//

import Foundation

/// The Codex command-line tool, installed for this app.
public struct CodexCLI: AgentCLI {

    /// The CLI's home folder (`CODEX_HOME`). The binary is at `bin/codex` inside it.
    public let home: URL

    public init(home: URL) {
        self.home = home
    }

    /// The app-owned install: `~/Library/Application Support/CommsDeck/codex`.
    /// `COMMS_DECK_CODEX_HOME` overrides it, which is how the self-tests point at a fake CLI.
    public static func appOwned() -> CodexCLI {
        if let override = ProcessInfo.processInfo.environment["COMMS_DECK_CODEX_HOME"], !override.isEmpty {
            return CodexCLI(home: URL(fileURLWithPath: override, isDirectory: true))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return CodexCLI(home: support.appendingPathComponent("CommsDeck/codex", isDirectory: true))
    }

    public var executableURL: URL {
        home.appendingPathComponent("bin/codex")
    }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    public func makeProcess(arguments: [String], extraEnvironment: [String: String] = [:]) -> Process {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extraEnvironment { environment[key] = value }
        environment["CODEX_HOME"] = home.path
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

    /// Asks the CLI whether an account is signed in.
    public func authStatus() -> GrokAuthStatus {
        guard isInstalled else { return .cliMissing }
        return Self.parseLoginStatus(run(["login", "status"], timeout: 25))
    }

    /// Signs out through the CLI, which removes its stored credentials.
    @discardableResult
    public func signOut() -> Bool {
        guard isInstalled else { return false }
        return run(["logout"], timeout: 25).status == 0
    }

    /// Turns `codex login status` output into a status. Pure, so it is unit-checked.
    ///
    /// The CLI may print to either stream, so both are read.
    public static func parseLoginStatus(_ output: CommandOutput) -> GrokAuthStatus {
        if output.timedOut {
            return .unknown("Checking the Codex account timed out.")
        }
        let printed = [output.stdout, output.stderr].joined(separator: "\n")
        if printed.lowercased().contains("not logged in") {
            return .signedOut
        }
        guard output.status == 0 else {
            let reason = firstLine(of: output.stderr) ?? firstLine(of: output.stdout) ?? "exit status \(output.status)"
            return .unknown("Could not check the Codex account (\(reason)).")
        }
        guard let line = firstLine(of: printed) else {
            return .unknown("The Codex CLI did not say who is signed in.")
        }
        return .signedIn(summary: String(TerminalText.stripANSI(line).prefix(120)))
    }

    private static func firstLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}

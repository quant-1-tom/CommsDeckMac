//
//  AgentCLI.swift
//  CommsDeckCore
//
//  What every agent's command-line tool must offer so the app can run it the same
//  way: find it, start a process for it, check and change its sign-in, and run a
//  short command to completion while following its output.
//

import Foundation

/// A command-line agent that lives in its own folder under the app's support folder.
public protocol AgentCLI: Sendable {

    /// The folder the CLI keeps its files in (its home, for example `CODEX_HOME`).
    var home: URL { get }

    /// Path of the executable.
    var executableURL: URL { get }

    /// Whether the executable exists and can be run.
    var isInstalled: Bool { get }

    /// The arguments that start a browser sign-in.
    var loginArguments: [String] { get }

    /// Whether sign-in has to run in Terminal. See the default in the extension.
    var signsInThroughTerminal: Bool { get }

    /// Whether the CLI can sign out. See the default in the extension.
    var canSignOut: Bool { get }

    /// Builds a configured, not yet started, `Process` for `arguments`.
    func makeProcess(arguments: [String], extraEnvironment: [String: String]) -> Process

    /// Asks the CLI who is signed in.
    func authStatus() -> GrokAuthStatus

    /// Signs out through the CLI. Returns `true` if the CLI reported success.
    @discardableResult
    func signOut() -> Bool
}

public extension AgentCLI {

    /// Grok and Codex both sign in with `login --device-auth`.
    var loginArguments: [String] { ["login", "--device-auth"] }

    /// True when sign-in is an interactive screen that has to run in Terminal, so the
    /// app opens Terminal with `loginArguments` instead of following the output itself.
    var signsInThroughTerminal: Bool { false }

    /// False when the CLI has no sign-out command, so the app does not offer one.
    var canSignOut: Bool { true }

    /// A process for `arguments` with no extra environment.
    func makeProcess(arguments: [String]) -> Process {
        makeProcess(arguments: arguments, extraEnvironment: [:])
    }

    /// Runs a short command to completion and returns what it printed.
    ///
    /// Output goes to temporary files rather than pipes. The CLI can leave a
    /// background helper running that inherits its output, and with a pipe
    /// that helper would keep this call waiting for output that never ends.
    ///
    /// Blocks the calling thread, so call it off the main thread.
    /// - Parameter onStdoutLines: When given, it is called on the calling thread with each
    ///   batch of complete stdout lines as they are written, about four times a second, so a
    ///   long command can be followed while it runs.
    public func run(
        _ arguments: [String],
        timeout: TimeInterval = 30,
        environment extraEnvironment: [String: String] = [:],
        input: String? = nil,
        workingDirectory: URL? = nil,
        onStdoutLines: (([String]) -> Void)? = nil
    ) -> CommandOutput {
        let temp = FileManager.default.temporaryDirectory
        let stamp = UUID().uuidString
        let outURL = temp.appendingPathComponent("commsdeck-cli-\(stamp).out")
        let errURL = temp.appendingPathComponent("commsdeck-cli-\(stamp).err")
        let inputURL = input.map { _ in temp.appendingPathComponent("commsdeck-cli-\(stamp).in") }
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
            if let inputURL { try? FileManager.default.removeItem(at: inputURL) }
        }

        guard let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL) else {
            return CommandOutput(status: -1, stdout: "", stderr: "Could not create temporary output files.")
        }
        defer {
            try? outHandle.close()
            try? errHandle.close()
        }

        let process = makeProcess(arguments: arguments, extraEnvironment: extraEnvironment)
        if let workingDirectory {
            try? FileManager.default.createDirectory(
                at: workingDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            process.currentDirectoryURL = workingDirectory
        }
        if let input, let inputURL {
            guard FileManager.default.createFile(
                atPath: inputURL.path, contents: Data(input.utf8), attributes: [.posixPermissions: 0o600]
            ) else {
                return CommandOutput(status: -1, stdout: "", stderr: "Could not create the command input.")
            }
            do {
                process.standardInput = try FileHandle(forReadingFrom: inputURL)
            } catch {
                return CommandOutput(status: -1, stdout: "", stderr: "Could not open the command input.")
            }
        }
        process.standardOutput = outHandle
        process.standardError = errHandle
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        do {
            try process.run()
        } catch {
            return CommandOutput(status: -1, stdout: "", stderr: "Could not start the command-line agent: \(error.localizedDescription)")
        }

        var tailer = OutputLineTailer(url: outURL)
        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while finished.wait(timeout: .now() + 0.25) == .timedOut {
            if let onStdoutLines {
                let lines = tailer.newLines()
                if !lines.isEmpty { onStdoutLines(lines) }
            }
            if Date() >= deadline {
                timedOut = true
                process.terminate()
                _ = finished.wait(timeout: .now() + 2)
                break
            }
        }
        if let onStdoutLines {
            let rest = tailer.newLines(final: true)
            if !rest.isEmpty { onStdoutLines(rest) }
        }

        let stdout = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        let stderr = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        return CommandOutput(
            status: process.isRunning ? -1 : process.terminationStatus,
            stdout: stdout,
            stderr: stderr,
            timedOut: timedOut
        )
    }
}

/// Text helpers for output from command-line tools.
public enum TerminalText {

    /// Removes terminal colour codes such as `ESC[94m`.
    public static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: #"\x{1B}\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
    }
}

/// Picks the line of a CLI's stderr that explains a failure. The CLIs print warnings and
/// notices before the real error, so the `Error:` line wins, then the last line that
/// mentions an error, then the last line.
public enum CLIErrorText {

    public static func reason(in stderr: String) -> String? {
        let lines = stderr.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Reading additional input from stdin") && !$0.hasPrefix("warning:") }
        return lines.last { $0.hasPrefix("Error:") }
            ?? lines.last { $0.localizedCaseInsensitiveContains("error") }
            ?? lines.last
    }
}

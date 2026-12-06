//
//  GitRunner.swift
//  CommsDeckCore
//
//  Runs `git` (and GitHub's `gh`) for the GitHub screen. Comms Deck never handles a
//  GitHub token: for commands that talk to github.com it only tells git to ask `gh`
//  for credentials (`gh auth git-credential`), the same helper `gh auth setup-git`
//  would install, but passed for that one command so the user's git settings are not
//  changed. Prompts are switched off so a command can never hang waiting for input,
//  and the environment is scrubbed through `CredentialBroker` (SEC-04): the token
//  variables and gh keyring redirection are stripped, so a credential only ever
//  reaches git through the helper's one command, never through the environment.
//

import Foundation

/// A failed git or gh command, with a message that is safe and readable to show.
public struct GitError: Error, LocalizedError, Equatable, Sendable {

    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }

    /// Builds a readable message from what a failed command printed. Hints are dropped,
    /// only the last few lines are kept, and any `user:password@` in a URL is removed.
    public static func from(_ output: CommandOutput) -> GitError {
        if output.timedOut {
            return GitError("The command took too long and was stopped.")
        }
        var text = output.stderr
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = output.stdout }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("hint:") }
        var message = lines.suffix(6).joined(separator: "\n")
        message = message.replacingOccurrences(of: #"://[^/@\s]+@"#, with: "://", options: .regularExpression)

        let lowered = message.lowercased()
        if lowered.contains("could not read username") || lowered.contains("authentication failed")
            || lowered.contains("terminal prompts disabled") || lowered.contains("could not read password") {
            return GitError("GitHub did not accept the sign-in. Open Accounts and sign in to GitHub, then try again.")
        }
        if message.isEmpty { message = "The command failed (exit status \(output.status))." }
        return GitError(String(message.prefix(600)))
    }
}

/// Runs a finished-in-time process with output captured in temporary files.
enum ProcessRunner {

    /// Blocks the calling thread, so call it off the main thread.
    static func run(_ process: Process, timeout: TimeInterval) -> CommandOutput {
        let temp = FileManager.default.temporaryDirectory
        let stamp = UUID().uuidString
        let outURL = temp.appendingPathComponent("commsdeck-git-\(stamp).out")
        let errURL = temp.appendingPathComponent("commsdeck-git-\(stamp).err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }
        guard let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL) else {
            return CommandOutput(status: -1, stdout: "", stderr: "Could not create temporary output files.")
        }
        defer {
            try? outHandle.close()
            try? errHandle.close()
        }

        process.standardOutput = outHandle
        process.standardError = errHandle
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return CommandOutput(status: -1, stdout: "", stderr: "Could not start the command: \(error.localizedDescription)")
        }

        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            _ = finished.wait(timeout: .now() + 2)
        }
        let stdout = (try? Data(contentsOf: outURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let stderr = (try? Data(contentsOf: errURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return CommandOutput(
            status: process.isRunning ? -1 : process.terminationStatus,
            stdout: stdout,
            stderr: stderr,
            timedOut: timedOut
        )
    }
}

public struct GitRunner: Sendable {

    /// The `git` program.
    public let git: URL

    /// GitHub's tool, used only as git's credential helper and for pull requests.
    public let gh: GitHubCLI?

    public init(git: URL = URL(fileURLWithPath: "/usr/bin/git"), gh: GitHubCLI? = GitHubCLI.appOwned()) {
        self.git = git
        self.gh = gh
    }

    public var isGitInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: git.path)
    }

    public var isGitHubToolInstalled: Bool {
        gh?.isInstalled ?? false
    }

    /// Arguments placed before the command. `network` adds the GitHub credential helper.
    func prefixArguments(network: Bool) -> [String] {
        var arguments = ["-c", "core.quotepath=off", "-c", "protocol.ext.allow=never", "-c", "color.ui=false"]
        if network, let gh, gh.isInstalled {
            let helper = "!" + Self.shellQuote(gh.executableURL.path) + " auth git-credential"
            // The empty value clears other helpers for github.com so only `gh` is asked.
            arguments += ["-c", "credential.https://github.com.helper=", "-c", "credential.https://github.com.helper=\(helper)"]
        }
        return arguments
    }

    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The environment for git: no prompts, no editor, and no tokens from the
    /// environment. The token variables and gh keyring redirection come off the
    /// broker's shared list (SEC-04), so this cannot drift from what workers get.
    func environment() -> [String: String] {
        var environment = CredentialBroker.scrubbed(ProcessInfo.processInfo.environment)
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GCM_INTERACTIVE"] = "never"
        environment["GIT_EDITOR"] = ":"
        environment["GIT_MERGE_AUTOEDIT"] = "no"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes"
        return environment
    }

    /// Runs one git command in `directory`. Blocks the calling thread.
    public func run(
        _ arguments: [String],
        in directory: URL,
        network: Bool = false,
        timeout: TimeInterval = 60
    ) -> CommandOutput {
        guard isGitInstalled else {
            return CommandOutput(
                status: -1, stdout: "",
                stderr: "Git is not installed. Install the Xcode command line tools by running xcode-select --install in Terminal."
            )
        }
        let process = Process()
        process.executableURL = git
        process.arguments = prefixArguments(network: network) + arguments
        process.currentDirectoryURL = directory
        process.environment = environment()
        process.standardInput = FileHandle.nullDevice
        return ProcessRunner.run(process, timeout: timeout)
    }

    /// Runs one `gh` command in `directory`. Blocks the calling thread.
    public func runGitHub(_ arguments: [String], in directory: URL, timeout: TimeInterval = 60) -> CommandOutput {
        guard let gh, gh.isInstalled else {
            return CommandOutput(
                status: -1, stdout: "",
                stderr: "GitHub's command-line tool is not installed. Run Set Up Comms Deck to install it."
            )
        }
        let process = gh.makeProcess(arguments: arguments)
        process.currentDirectoryURL = directory
        return ProcessRunner.run(process, timeout: timeout)
    }
}

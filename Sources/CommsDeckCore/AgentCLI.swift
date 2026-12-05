//
//  AgentCLI.swift
//  CommsDeckCore
//
//  What every agent's command-line tool must offer so the app can run it the same
//  way: find it, start a process for it, check and change its sign-in, and run a
//  short command to completion while following its output.
//

import Darwin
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

    /// True when sign-in is a terminal wizard. The app gives it a terminal and
    /// can type `loginKeystrokes`; it still never reads a token.
    var loginNeedsTerminal: Bool { get }

    /// Keystrokes for a terminal sign-in, such as the enters that accept the
    /// wizard's defaults. Nil when the tool needs none.
    var loginKeystrokes: String? { get }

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

    var loginNeedsTerminal: Bool { false }

    var loginKeystrokes: String? { nil }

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
    /// `overPipes` is for a server that talks JSON-RPC over stdio, such as an ACP agent:
    /// it may refuse to write to a file, and it quits at end of input before answering.
    /// Its stdin and stdout are then pipes, the input stays open until the command is
    /// stopped, and a background reader copies stdout into the same temporary file, so
    /// nothing here ever waits for a pipe to close.
    ///
    /// Blocks the calling thread, so call it off the main thread.
    /// - Parameter onStdoutLines: When given, it is called on the calling thread with each
    ///   batch of complete stdout lines as they are written, so a
    ///   long command can be followed while it runs.
    func run(
        _ arguments: [String],
        timeout: TimeInterval = 30,
        environment extraEnvironment: [String: String] = [:],
        input: String? = nil,
        workingDirectory: URL? = nil,
        cancellation: TurnCancellation? = nil,
        onStdoutLines: (([String]) -> Void)? = nil,
        stopWhenStdoutContains marker: String? = nil,
        overPipes: Bool = false
    ) -> CommandOutput {
        if cancellation?.isCancelled == true {
            return CommandOutput(status: -1, stdout: "", stderr: "", cancelled: true)
        }

        let temp = FileManager.default.temporaryDirectory
        let stamp = UUID().uuidString
        let outURL = temp.appendingPathComponent("commsdeck-cli-\(stamp).out")
        let errURL = temp.appendingPathComponent("commsdeck-cli-\(stamp).err")
        let inputURL = input.map { _ in temp.appendingPathComponent("commsdeck-cli-\(stamp).in") }
        guard let outHandle = openAgentTempFile(outURL) else {
            return CommandOutput(status: -1, stdout: "", stderr: "Could not create temporary command output.")
        }
        defer {
            try? outHandle.close()
            try? FileManager.default.removeItem(at: outURL)
        }
        guard let errHandle = openAgentTempFile(errURL) else {
            return CommandOutput(status: -1, stdout: "", stderr: "Could not create temporary command error output.")
        }
        defer {
            try? errHandle.close()
            try? FileManager.default.removeItem(at: errURL)
        }

        let process = makeProcess(arguments: arguments, extraEnvironment: extraEnvironment)
        if let workingDirectory {
            try? FileManager.default.createDirectory(
                at: workingDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            process.currentDirectoryURL = workingDirectory
        }
        var inputHandle: FileHandle?
        defer {
            if let inputHandle, let inputURL {
                try? inputHandle.close()
                try? FileManager.default.removeItem(at: inputURL)
            }
        }
        var inputPipe: Pipe?
        defer { try? inputPipe?.fileHandleForWriting.close() }
        if overPipes, let input {
            let pipe = Pipe()
            inputPipe = pipe
            do {
                try pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            } catch {
                return CommandOutput(status: -1, stdout: "", stderr: "Could not write the command input.")
            }
        } else if let input, let inputURL {
            guard let handle = openAgentTempFile(inputURL) else {
                return CommandOutput(status: -1, stdout: "", stderr: "Could not create the command input.")
            }
            inputHandle = handle
            do {
                try handle.write(contentsOf: Data(input.utf8))
                try handle.seek(toOffset: 0)
            } catch {
                return CommandOutput(status: -1, stdout: "", stderr: "Could not write the command input.")
            }
        }
        var outputPipe: Pipe?
        if overPipes {
            let pipe = Pipe()
            outputPipe = pipe
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    try? outHandle.write(contentsOf: data)
                }
            }
        }
        let pid: pid_t
        do {
            pid = try spawnAgent(
                process, input: inputPipe?.fileHandleForReading ?? inputHandle ?? (process.standardInput as? FileHandle),
                output: outputPipe?.fileHandleForWriting ?? outHandle, error: errHandle
            )
        } catch {
            outputPipe?.fileHandleForReading.readabilityHandler = nil
            return CommandOutput(status: -1, stdout: "", stderr: "Could not start the command-line agent: \(error.localizedDescription)")
        }
        // Only the child keeps these ends now: its exit closes stdout, and its stdin
        // stays open through the write end held above.
        try? outputPipe?.fileHandleForWriting.close()
        try? inputPipe?.fileHandleForReading.close()
        defer {
            if let outputPipe {
                outputPipe.fileHandleForReading.readabilityHandler = nil
                try? outputPipe.fileHandleForReading.close()
            }
        }

        var tailer = OutputLineTailer(url: outURL)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var timedOut = false
        var cancelled = false
        var status: Int32?
        while status == nil {
            if let onStdoutLines {
                let lines = tailer.newLines()
                if !lines.isEmpty { onStdoutLines(lines) }
            }
            if let marker, let sofar = try? String(contentsOf: outURL, encoding: .utf8), sofar.contains(marker) {
                status = stopAgent(pid)
                break
            }
            cancelled = cancellation?.isCancelled == true
            timedOut = !cancelled && ProcessInfo.processInfo.systemUptime >= deadline
            if cancelled || timedOut {
                status = stopAgent(pid)
                break
            }
            status = agentStatus(pid)
            if status == nil { Thread.sleep(forTimeInterval: 0.1) }
        }
        if outputPipe != nil {
            // Let the reader copy what was written just before the command ended.
            Thread.sleep(forTimeInterval: 0.15)
        }
        if let onStdoutLines {
            let rest = tailer.newLines(final: true)
            if !rest.isEmpty { onStdoutLines(rest) }
        }

        let stdout = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        let stderr = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        return CommandOutput(
            status: status ?? -1,
            stdout: stdout,
            stderr: stderr,
            timedOut: timedOut,
            cancelled: cancelled
        )
    }

    /// Removes regular CLI temp files left behind for more than an hour.
    static func sweepStaleTempFiles() {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let entries = try? files.contentsOfDirectory(
            at: files.temporaryDirectory, includingPropertiesForKeys: Array(keys)
        ) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        for entry in entries where entry.lastPathComponent.hasPrefix("commsdeck-cli-") {
            guard let values = try? entry.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified < cutoff else { continue }
            try? files.removeItem(at: entry)
        }
    }
}

/// Finds a command the owner installed, and the app's private folder for its files.
enum CLIInstall {

    static func supportFolder(_ name: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("CommsDeck/\(name)", isDirectory: true)
    }

    /// The first executable `name` on the usual paths. The returned path may not exist;
    /// the caller uses that to say where it was expected.
    static func executable(named name: String) -> URL {
        let user = FileManager.default.homeDirectoryForCurrentUser
        let standard = [
            user.appendingPathComponent(".local/bin/\(name)"),
            URL(fileURLWithPath: "/opt/homebrew/bin/\(name)"),
            URL(fileURLWithPath: "/usr/local/bin/\(name)"),
        ]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = standard + path.split(separator: ":").filter { $0.hasPrefix("/") }.map {
            URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent(name)
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) } ?? standard[0]
    }
}

/// Creates a private file without following links or replacing an existing file.
private func openAgentTempFile(_ url: URL) -> FileHandle? {
    let descriptor = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { return nil }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
}

/// Starts the configured CLI in a new process group before it can run any code.
private func spawnAgent(_ process: Process, input: FileHandle?, output: FileHandle, error: FileHandle) throws -> pid_t {
    guard let executable = process.executableURL else { throw POSIXError(.ENOENT) }

    func check(_ code: Int32) throws {
        if code != 0 { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    }

    var attributes: posix_spawnattr_t?
    try check(posix_spawnattr_init(&attributes))
    defer { posix_spawnattr_destroy(&attributes) }
    let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT
    try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
    try check(posix_spawnattr_setpgroup(&attributes, 0))

    var signals = sigset_t()
    sigemptyset(&signals)
    try check(posix_spawnattr_setsigmask(&attributes, &signals))
    sigaddset(&signals, SIGTERM)
    try check(posix_spawnattr_setsigdefault(&attributes, &signals))

    var actions: posix_spawn_file_actions_t?
    try check(posix_spawn_file_actions_init(&actions))
    defer { posix_spawn_file_actions_destroy(&actions) }
    if let directory = process.currentDirectoryURL {
        try check(posix_spawn_file_actions_addchdir_np(&actions, directory.path))
    }
    if let input, input === FileHandle.nullDevice || input.fileDescriptor < 0 {
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
    } else if let input {
        try check(posix_spawn_file_actions_adddup2(&actions, input.fileDescriptor, STDIN_FILENO))
    } else {
        try check(posix_spawn_file_actions_addinherit_np(&actions, STDIN_FILENO))
    }
    try check(posix_spawn_file_actions_adddup2(&actions, output.fileDescriptor, STDOUT_FILENO))
    try check(posix_spawn_file_actions_adddup2(&actions, error.fileDescriptor, STDERR_FILENO))

    let environment = process.environment ?? ProcessInfo.processInfo.environment
    var argv = ([executable.path] + (process.arguments ?? [])).map { strdup($0) }
    var envp = environment.map { strdup("\($0.key)=\($0.value)") }
    defer {
        for pointer in argv { free(pointer) }
        for pointer in envp { free(pointer) }
    }
    guard argv.allSatisfy({ $0 != nil }), envp.allSatisfy({ $0 != nil }) else { throw POSIXError(.ENOMEM) }
    argv.append(nil)
    envp.append(nil)

    var pid: pid_t = 0
    try check(posix_spawn(&pid, executable.path, &actions, &attributes, &argv, &envp))
    return pid
}

/// Reaps the CLI when it exits and returns its exit code or signal number.
private func agentStatus(_ pid: pid_t, options: Int32 = WNOHANG) -> Int32? {
    var status: Int32 = 0
    var result: pid_t
    repeat {
        result = waitpid(pid, &status, options)
    } while result == -1 && errno == EINTR
    if result == 0 { return nil }
    guard result == pid else { return -1 }
    let signal = status & 0x7f
    return signal == 0 ? (status >> 8) & 0xff : signal
}

/// Gives the whole group time to exit before sending SIGKILL.
private func stopAgent(_ pid: pid_t) -> Int32 {
    kill(-pid, SIGTERM)
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    var status = agentStatus(pid)
    while kill(-pid, 0) == 0 || errno == EPERM {
        if ProcessInfo.processInfo.systemUptime >= deadline {
            kill(-pid, SIGKILL)
            break
        }
        Thread.sleep(forTimeInterval: 0.05)
        if status == nil { status = agentStatus(pid) }
    }
    return status ?? agentStatus(pid, options: 0) ?? -1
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

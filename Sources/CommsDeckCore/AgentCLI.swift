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
    /// Both output streams use bounded, nonblocking pipes. When `overPipes` is set,
    /// the stdin writer starts after spawn and keeps stdin open until shutdown.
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
        run(
            arguments, timeout: timeout, environment: extraEnvironment, input: input,
            workingDirectory: workingDirectory, cancellation: cancellation, onStdoutLines: onStdoutLines,
            stopWhenStdoutContains: marker, overPipes: overPipes, forceStartTimeSignals: false
        )
    }

    // The self-check can exercise the fallback without changing host-wide behavior.
    package func run(
        _ arguments: [String],
        timeout: TimeInterval = 30,
        environment extraEnvironment: [String: String] = [:],
        input: String? = nil,
        workingDirectory: URL? = nil,
        cancellation: TurnCancellation? = nil,
        onStdoutLines: (([String]) -> Void)? = nil,
        stopWhenStdoutContains marker: String? = nil,
        overPipes: Bool = false,
        forceStartTimeSignals: Bool
    ) -> CommandOutput {
        if cancellation?.isCancelled == true {
            return CommandOutput(status: -1, stdout: "", stderr: "", cancelled: true)
        }

        let duration = Self.supervisedDuration(timeout)
        let deadline = ProcessInfo.processInfo.systemUptime + duration
        let stdout = AgentOutputStream()
        let stderr = AgentOutputStream()
        guard stdout.configure(), stderr.configure() else {
            return CommandOutput(status: -1, stdout: "", stderr: "Could not configure command output pipes.")
        }

        let process = makeProcess(arguments: arguments, extraEnvironment: extraEnvironment)
        if let workingDirectory {
            try? FileManager.default.createDirectory(
                at: workingDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            process.currentDirectoryURL = workingDirectory
        }
        let inputURL = input.map { _ in
            FileManager.default.temporaryDirectory.appendingPathComponent("commsdeck-cli-\(UUID()).in")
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
        var stdinWriter: AgentStdinPipeWriter?
        defer { stdinWriter?.stop() }
        if overPipes, let input {
            let pipe = Pipe()
            inputPipe = pipe
            let fd = pipe.fileHandleForWriting.fileDescriptor
            guard fcntl(fd, F_SETNOSIGPIPE, 1) != -1,
                  fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else {
                return CommandOutput(status: -1, stdout: "", stderr: "Could not configure the command input pipe.")
            }
            stdinWriter = AgentStdinPipeWriter(payload: Data(input.utf8), descriptor: fd)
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
        // An inherited pipe endpoint identifies this turn even after reparenting.
        let lineage = Pipe()
        try? lineage.fileHandleForWriting.close()
        let lineageFD = lineage.fileHandleForReading.fileDescriptor
        guard let lineageHandle = AgentProcessTree.pipeHandle(getpid(), lineageFD) else {
            return CommandOutput(status: -1, stdout: "", stderr: "Could not arm command process tracking.")
        }
        let spawn: (pid: pid_t, tracksResponsibility: Bool)
        do {
            spawn = try spawnAgent(
                process, input: inputPipe?.fileHandleForReading ?? inputHandle ?? (process.standardInput as? FileHandle),
                output: stdout.pipe.fileHandleForWriting, error: stderr.pipe.fileHandleForWriting,
                lineageFD: lineageFD
            )
        } catch {
            return CommandOutput(status: -1, stdout: "", stderr: "Could not start the command-line agent: \(error.localizedDescription)")
        }
        let pid = spawn.pid
        try? stdout.pipe.fileHandleForWriting.close()
        try? stderr.pipe.fileHandleForWriting.close()
        try? inputPipe?.fileHandleForReading.close()
        stdinWriter?.start()

        var streams = [pollfd(), pollfd()]
        // Keep the endpoint alive until cleanup so its kernel identity cannot be recycled.
        defer { try? lineage.fileHandleForReading.close() }
        var tree = AgentProcessTree(
            root: pid, lineageHandle: lineageHandle, tracksResponsibility: spawn.tracksResponsibility,
            forceStartTimeSignals: forceStartTimeSignals
        )
        var cancelled = false
        var timedOut = false
        while true {
            tree.refresh()
            stdout.drain(onLines: onStdoutLines)
            stderr.drain()
            cancelled = cancellation?.isCancelled == true
            timedOut = !cancelled && ProcessInfo.processInfo.systemUptime >= deadline
            if cancelled || timedOut || stdout.failure != nil || stderr.failure != nil { break }
            if agentExited(pid) || (marker.map { stdout.contains($0) } ?? false) { break }
            streams[0] = stdout.pollDescriptor
            streams[1] = stderr.pollDescriptor
            _ = poll(&streams, nfds_t(streams.count), 20)
        }

        // Hold the leader PID until after the final group signal.
        tree.discoverOrphans()
        tree.signal(SIGTERM)
        let graceDeadline = ProcessInfo.processInfo.systemUptime + 0.25
        while tree.hasLiveMembers && ProcessInfo.processInfo.systemUptime < graceDeadline {
            stdout.drain(onLines: onStdoutLines)
            stderr.drain()
            Thread.sleep(forTimeInterval: 0.01)
            tree.refresh()
        }
        tree.discoverOrphans()
        tree.signal(SIGKILL)
        let drainDeadline = ProcessInfo.processInfo.systemUptime + 0.25
        while true {
            stdout.drain(onLines: onStdoutLines)
            stderr.drain()
            if agentExited(pid) && !tree.hasLiveMembers && stdout.done && stderr.done { break }
            if ProcessInfo.processInfo.systemUptime >= drainDeadline { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let descendantsStillRunning = tree.hasLiveMembers
        let status = agentStatus(pid)
        if status == nil {
            DispatchQueue.global().async { _ = agentStatus(pid, options: 0) }
        }
        stdout.finish(onLines: onStdoutLines)
        stderr.finish()
        let failure = stdout.failure ?? stderr.failure
            ?? (status == nil || descendantsStillRunning || !stdout.done || !stderr.done
                ? "Command shutdown did not finish." : nil)
        return CommandOutput(
            status: failure == nil ? (status ?? -1) : -1,
            stdout: failure == nil ? stdout.text : "",
            stderr: failure ?? stderr.text,
            timedOut: timedOut,
            cancelled: cancelled
        )
    }

    // The Settings value labelled "No limit" is also subject to this safety ceiling.
    package static func supervisedDuration(_ timeout: TimeInterval) -> TimeInterval {
        timeout.isNaN ? 0 : min(max(0, timeout), 60 * 60)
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

/// Sends input after spawn while the caller supervises the command.
private final class AgentStdinPipeWriter {
    private static let chunkBytes = 16 * 1024
    private let payload: Data
    private let descriptor: Int32
    private let stopping = DispatchSemaphore(value: 0)
    private let finished = DispatchGroup()

    init(payload: Data, descriptor: Int32) {
        self.payload = payload
        self.descriptor = descriptor
    }

    func start() {
        DispatchQueue.global(qos: .userInitiated).async(group: finished) { [self] in
            payload.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                var offset = 0
                while offset < bytes.count && stopping.wait(timeout: .now()) == .timedOut {
                    let count = min(Self.chunkBytes, bytes.count - offset)
                    let written = Darwin.write(descriptor, base.advanced(by: offset), count)
                    if written > 0 {
                        offset += written
                    } else if written == -1 && errno == EINTR {
                        continue
                    } else if written == -1 && errno == EAGAIN {
                        // Allow the reader to make room, or wake early when the command stops.
                        if stopping.wait(timeout: .now() + .milliseconds(10)) == .success { return }
                    } else {
                        // A closed reader returns EPIPE because this descriptor suppresses SIGPIPE.
                        return
                    }
                }
            }
        }
    }

    func stop() {
        stopping.signal()
        finished.wait()
    }
}

/// Starts the configured CLI in a new process group before it can run any code.
private func spawnAgent(
    _ process: Process, input: FileHandle?, output: FileHandle, error: FileHandle, lineageFD: Int32
) throws -> (pid: pid_t, tracksResponsibility: Bool) {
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
    let tracksResponsibility = AgentProcessTree.armResponsibility(&attributes)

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

    let inheritedFD = AgentProcessTree.lineageFD
    if lineageFD == inheritedFD {
        try check(posix_spawn_file_actions_addinherit_np(&actions, inheritedFD))
    } else {
        try check(posix_spawn_file_actions_adddup2(&actions, lineageFD, inheritedFD))
    }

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
    return (pid, tracksResponsibility)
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

private final class AgentOutputStream {
    private static let limit = 16 * 1024 * 1024
    let pipe = Pipe()
    private var data = Data()
    private var lineStart = 0
    private var eof = false
    private(set) var failure: String?
    var done: Bool { eof || failure != nil }
    var text: String { String(data: data, encoding: .utf8) ?? "" }
    var pollDescriptor: pollfd {
        pollfd(fd: done ? -1 : pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
    }

    func configure() -> Bool {
        fcntl(pipe.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) != -1
    }

    func contains(_ marker: String) -> Bool {
        marker.isEmpty || data.range(of: Data(marker.utf8)) != nil
    }

    func drain(onLines: (([String]) -> Void)? = nil) {
        guard !done else { return }
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        var lines: [String] = []
        // Give the other stream and the supervisor a turn during a flood.
        for _ in 0..<8 {
            let count = read(pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
            if count == 0 { eof = true; break }
            if count < 0 {
                if errno == EINTR { continue }
                if errno != EAGAIN && errno != EWOULDBLOCK {
                    failure = "Could not read command output."
                }
                break
            }
            guard count <= Self.limit - data.count else {
                failure = "Command output exceeded the 16 MiB stream limit."
                break
            }
            let start = data.count
            data.append(contentsOf: buffer.prefix(count))
            guard onLines != nil else { continue }
            for index in 0..<count where buffer[index] == 0x0A {
                let end = start + index
                guard let line = String(data: data[lineStart..<end], encoding: .utf8) else {
                    failure = "Command output was not valid UTF-8."
                    break
                }
                lines.append(line)
                lineStart = end + 1
            }
            if failure != nil { break }
        }
        if !lines.isEmpty { onLines?(lines) }
    }

    func finish(onLines: (([String]) -> Void)? = nil) {
        guard failure == nil else { return }
        guard String(data: data, encoding: .utf8) != nil else {
            failure = "Command output was not valid UTF-8."
            return
        }
        if let onLines, lineStart < data.count,
           let line = String(data: data[lineStart...], encoding: .utf8) {
            onLines([line])
        }
    }
}

private func agentExited(_ pid: pid_t) -> Bool {
    var info = siginfo_t()
    let result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
    return result == 0 ? info.si_pid == pid : errno == ECHILD
}

/// Keeps observed descendants after they change process group or session.
private struct AgentProcessTree {
    static let lineageFD: Int32 = 3

    // Layout of XNU's proc_uniqidentifierinfo.
    private struct ProcessUniqueIdentifier {
        var executableUUID = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var uniqueID: UInt64 = 0
        var parentUniqueID: UInt64 = 0
        var pidVersion: Int32 = 0
        var originalParentPIDVersion: Int32 = 0
        var reserved1: UInt64 = 0
        var reserved2: UInt64 = 0
    }

    private typealias SignalWithAuditToken = @convention(c) (UnsafeMutablePointer<audit_token_t>, Int32) -> Int32
    private typealias SetDisclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t

    private static func resolve<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    // macOS 13 can track responsibility without the audit-token signal API.
    private static let signalWithAuditToken = resolve("proc_signal_with_audittoken", as: SignalWithAuditToken.self)
    private static let setDisclaim = resolve("responsibility_spawnattrs_setdisclaim", as: SetDisclaim.self)
    private static let responsiblePID = resolve("responsibility_get_pid_responsible_for_pid", as: ResponsiblePID.self)

    static func armResponsibility(_ attributes: inout posix_spawnattr_t?) -> Bool {
        guard responsiblePID != nil, let setDisclaim else { return false }
        // Make the CLI its own responsible process at spawn. Forks inherit that
        // association even after setsid, reparenting, and closing all descriptors.
        return setDisclaim(&attributes, 1) == 0
    }

    let root: pid_t
    let lineageHandle: UInt64
    let tracksResponsibility: Bool
    private var descendants: [pid_t: proc_bsdinfo] = [:]
    private let forceStartTimeSignals: Bool
    private var pipeOnlyOrphanIDs = Set<pid_t>()

    init(root: pid_t, lineageHandle: UInt64, tracksResponsibility: Bool, forceStartTimeSignals: Bool) {
        self.root = root
        self.lineageHandle = lineageHandle
        self.tracksResponsibility = tracksResponsibility
        self.forceStartTimeSignals = forceStartTimeSignals
    }

    mutating func refresh() {
        descendants = descendants.filter { Self.matches($0.key, $0.value) }
        pipeOnlyOrphanIDs.formIntersection(descendants.keys)
        var parents = [root] + Array(descendants.keys)
        var visited = Set<pid_t>()
        while let parent = parents.popLast() {
            guard visited.insert(parent).inserted else { continue }
            for pid in Self.processes({ proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(parent), $0, $1) }) {
                guard descendants[pid] == nil,
                      let member = Self.info(pid), member.pbi_ppid == UInt32(parent),
                      parent == root || descendants[parent].map({ Self.matches(parent, $0) }) == true
                else { continue }
                descendants[pid] = member
                parents.append(pid)
            }
        }
    }

    mutating func discoverOrphans() {
        refresh()
        for pid in Self.processes({ proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0, $1) })
        where pid != root && pid != getpid() && descendants[pid] == nil {
            guard let member = Self.info(pid) else { continue }
            let matchesResponsibility = tracksResponsibility && Self.responsiblePID?(pid) == root
            if matchesResponsibility || Self.pipeHandle(pid, Self.lineageFD) == lineageHandle,
               Self.matches(pid, member) {
                descendants[pid] = member
                if !matchesResponsibility { pipeOnlyOrphanIDs.insert(pid) }
            }
        }
        refresh()
    }

    static func pipeHandle(_ pid: pid_t, _ fd: Int32) -> UInt64? {
        var info = pipe_fdinfo()
        let size = Int32(MemoryLayout<pipe_fdinfo>.size)
        guard proc_pidfdinfo(pid, fd, PROC_PIDFDPIPEINFO, &info, size) == size,
              info.pipeinfo.pipe_handle != 0 else { return nil }
        return info.pipeinfo.pipe_handle
    }

    private static func auditToken(_ pid: pid_t, matching identity: proc_bsdinfo) -> audit_token_t? {
        guard matches(pid, identity) else { return nil }
        // XNU's PROC_PIDUNIQIDENTIFIERINFO includes the PID version used by audit tokens.
        // Query libproc directly so no Mach task-port access is needed.
        let uniqueIdentifierFlavor: Int32 = 17
        var identifier = ProcessUniqueIdentifier()
        let size = Int32(MemoryLayout<ProcessUniqueIdentifier>.size)
        guard proc_pidinfo(pid, uniqueIdentifierFlavor, 0, &identifier, size) == size,
              matches(pid, identity) else { return nil }
        var token = audit_token_t()
        token.val.5 = UInt32(pid)
        token.val.7 = UInt32(bitPattern: identifier.pidVersion)
        return token
    }

    var hasLiveMembers: Bool {
        if Self.processes({ proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(root), $0, $1) })
            .contains(where: { Self.info($0).map { $0.pbi_status != UInt32(SZOMB) } ?? false }) {
            return true
        }
        return descendants.contains { Self.matches($0.key, $0.value) }
    }

    func signal(_ signal: Int32) {
        kill(-root, signal)
        if getpgid(root) != root { kill(root, signal) }
        for (pid, identity) in descendants where getpgid(pid) != root {
            if !forceStartTimeSignals, let send = Self.signalWithAuditToken {
                // Exec can change the PID version. Capture it at delivery time and let
                // the kernel reject it if the process identity changes before delivery.
                if var token = Self.auditToken(pid, matching: identity) { _ = send(&token, signal) }
            } else if !pipeOnlyOrphanIDs.contains(pid), Self.matches(pid, identity) {
                // The start-time check and kill are separate operations on macOS 13.
                kill(pid, signal)
            }
        }
    }

    private static func processes(_ list: (UnsafeMutableRawPointer?, Int32) -> Int32) -> [pid_t] {
        let stride = MemoryLayout<pid_t>.stride
        var pids = [pid_t](repeating: 0, count: max(32, Int(list(nil, 0)) / stride + 32))
        while true {
            let bytes = pids.withUnsafeMutableBytes { list($0.baseAddress, Int32($0.count)) }
            guard bytes > 0 else { return [] }
            if Int(bytes) < pids.count * stride {
                return pids.prefix(Int(bytes) / stride).filter { $0 > 0 }
            }
            pids.append(contentsOf: [pid_t](repeating: 0, count: pids.count))
        }
    }

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func matches(_ pid: pid_t, _ identity: proc_bsdinfo) -> Bool {
        guard let current = info(pid) else { return false }
        return current.pbi_status != UInt32(SZOMB)
            && current.pbi_start_tvsec == identity.pbi_start_tvsec
            && current.pbi_start_tvusec == identity.pbi_start_tvusec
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

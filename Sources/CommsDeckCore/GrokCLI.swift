//
//  GrokCLI.swift
//  CommsDeckCore
//
//  Talks to the Grok Build command-line tool that lives inside the app's own
//  support folder, and runs its sign-in flow.
//
//  Design notes
//  ------------
//  * The CLI is installed under `~/Library/Application Support/CommsDeck/grok`
//    and always run with `GROK_HOME` pointing there. Its credentials, settings,
//    and sessions stay separate from any other Grok or Cursor tooling on the Mac.
//  * The app never reads, copies, or stores the sign-in token. It asks the CLI
//    instead (`grok whoami`, `grok logout`), so the CLI remains the only thing
//    that touches credentials.
//  * Sign-in uses `grok login --device-auth`. The CLI prints a one-time sign-in
//    link and then waits; when you finish in the browser it exits with status 0.
//    The link carries a login challenge, so it is held in memory only, shown to
//    the person who asked for it, and never written to a log or an error message.
//

import Darwin
import Foundation

// MARK: - Running Commands

/// What a finished command printed and how it ended.
public struct CommandOutput: Equatable, Sendable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
    /// True if the command was stopped for running past its time limit.
    public var timedOut: Bool
    /// True if the command was stopped because someone cancelled the turn.
    public var cancelled: Bool

    public init(status: Int32, stdout: String, stderr: String, timedOut: Bool = false, cancelled: Bool = false) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.cancelled = cancelled
    }
}

/// The signed-in state of the Grok CLI.
public enum GrokAuthStatus: Equatable, Sendable {
    /// The CLI is not installed where the app expects it.
    case cliMissing
    /// The CLI is installed and has no account.
    case signedOut
    /// The CLI has an account. `summary` is the first line `grok whoami` printed.
    case signedIn(summary: String)
    /// The check itself failed (offline, timed out, unexpected output). The message is safe to show.
    case unknown(String)
}

/// Locates and runs the app's private copy of the Grok CLI.
public struct GrokCLI: AgentCLI {

    /// The CLI's home folder (`GROK_HOME`). The binary is at `bin/grok` inside it.
    public let home: URL

    public init(home: URL) {
        self.home = home
    }

    /// The app-owned install: `~/Library/Application Support/CommsDeck/grok`.
    /// `COMMS_DECK_GROK_HOME` overrides it, which is how the self-tests point at a fake CLI.
    public static func appOwned() -> GrokCLI {
        if let override = ProcessInfo.processInfo.environment["COMMS_DECK_GROK_HOME"], !override.isEmpty {
            return GrokCLI(home: URL(fileURLWithPath: override, isDirectory: true))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return GrokCLI(home: support.appendingPathComponent("CommsDeck/grok", isDirectory: true))
    }

    /// Path of the `grok` executable.
    public var executableURL: URL {
        home.appendingPathComponent("bin/grok")
    }

    /// Whether the executable exists and can be run.
    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    /// Builds a configured, not yet started, `Process` for `arguments`.
    public func makeProcess(arguments: [String], extraEnvironment: [String: String] = [:]) -> Process {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extraEnvironment { environment[key] = value }
        environment["GROK_HOME"] = home.path
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

// MARK: - Account

    /// Asks the CLI who is signed in.
    ///
    /// Blocks while the CLI runs, so call it off the main thread.
    public func authStatus() -> GrokAuthStatus {
        guard isInstalled else { return .cliMissing }
        return Self.parseWhoami(run(["whoami"], timeout: 25))
    }

    /// Signs out through the CLI, which clears its cached credentials.
    /// Returns `true` if the CLI reported success.
    @discardableResult
    public func signOut() -> Bool {
        guard isInstalled else { return false }
        return run(["logout"], timeout: 25).status == 0
    }

    /// Turns `grok whoami` output into a status. Pure, so it is unit-checked.
    ///
    /// While signed out the CLI prints `Not logged in` and still exits 0, so the
    /// text, not the exit code, decides between signed in and signed out.
    public static func parseWhoami(_ output: CommandOutput) -> GrokAuthStatus {
        if output.timedOut {
            return .unknown("Checking the Grok account timed out.")
        }
        let printed = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = printed.lowercased()
        if lowered.contains("not logged in") || lowered.contains("not signed in") {
            return .signedOut
        }
        guard output.status == 0 else {
            let reason = firstLine(of: output.stderr) ?? "exit status \(output.status)"
            return .unknown("Could not check the Grok account (\(reason)).")
        }
        guard let line = firstLine(of: printed) else {
            return .unknown("The Grok CLI did not say who is signed in.")
        }
        return .signedIn(summary: String(line.prefix(120)))
    }

    private static func firstLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}

// MARK: - Sign-In Session

/// Where a sign-in attempt is.
public enum GrokLoginState: Equatable, Sendable {
    /// Nothing has been started.
    case idle
    /// The CLI is starting and has not produced a sign-in link yet.
    case starting
    /// The sign-in link is ready. Open it in a browser and finish there.
    case awaitingBrowser(URL, code: String?)
    /// The CLI finished; the app is confirming that an account is now signed in.
    case verifying
    /// Signed in. `summary` is what `grok whoami` reported.
    case signedIn(summary: String)
    /// Sign-in did not complete. The message is safe to show and never contains the sign-in link.
    case failed(String)
    /// The person cancelled.
    case cancelled

    /// True while a login process or its verification is running.
    public var isInProgress: Bool {
        switch self {
        case .starting, .awaitingBrowser, .verifying: return true
        case .idle, .signedIn, .failed, .cancelled: return false
        }
    }
}

/// Runs `grok login --device-auth`, reports progress, and confirms the result with `grok whoami`.
///
/// Create one per attempt. All state changes are serialized on a private queue and
/// reported through `onChange`, which may be called on any thread. Do not read
/// `state` from inside `onChange`; the value passed in is the current state.
public final class GrokLoginSession: @unchecked Sendable {

    private let cli: any AgentCLI
    private let timeout: TimeInterval
    private let onChange: @Sendable (GrokLoginState) -> Void
    private let queue = DispatchQueue(label: "commsdeck.grok-login")

    // Everything below is touched only on `queue`.
    private var currentState: GrokLoginState = .idle
    private var process: Process?
    private var lineBuffer = Data()
    private var failureHint: String?
    private var wasCancelled = false
    private var timedOut = false
    /// A one-time code that arrived before the link. Some CLIs print it first.
    private var pendingCode: String?
    /// The terminal sign-in is reading from, closed when the attempt ends.
    private var terminalReader: FileHandle?
    /// Turns a full-screen tool's drawing into lines. Set only for a terminal sign-in.
    private var screenLines: TerminalLineReader?
    /// When the terminal tool last drew something, so keystrokes wait for a still screen.
    private var lastTerminalOutput = Date()

    /// The size the sign-in terminal reports. A full-screen tool draws nothing in a 0×0
    /// terminal, and a wide one keeps a long link on one row.
    static let terminalRows: UInt16 = 50
    static let terminalColumns: UInt16 = 220
    /// How long the screen must be still before the next keystroke is typed. Wizards animate
    /// and start slowly, and a key typed before a screen is ready is lost.
    static let quietBeforeKeystroke: TimeInterval = 0.8

    /// - Parameters:
    ///   - cli: The CLI to run.
    ///   - timeout: How long to wait for the person to finish in the browser, in seconds.
    ///   - onChange: Called each time the state changes.
    public init(cli: any AgentCLI, timeout: TimeInterval = 600, onChange: @escaping @Sendable (GrokLoginState) -> Void) {
        self.cli = cli
        self.timeout = timeout
        self.onChange = onChange
    }

    /// The current state.
    public var state: GrokLoginState {
        queue.sync { currentState }
    }

    /// Starts signing in. Does nothing if an attempt is already in progress.
    public func start() {
        queue.async { [self] in
            guard !currentState.isInProgress else { return }
            guard cli.isInstalled else {
                transition(to: .failed("The command-line tool is not installed at \(cli.executableURL.path)."))
                return
            }

            wasCancelled = false
            timedOut = false
            failureHint = nil
            pendingCode = nil
            lineBuffer = Data()
            screenLines = nil
            transition(to: .starting)

            let process = cli.makeProcess(arguments: cli.loginArguments)
            if cli.loginNeedsTerminal {
                startTerminal(process)
                return
            }
            // One pipe for both streams: the link arrives on stderr, errors may use either.
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil  // end of output; stop the handler spinning
                    return
                }
                self?.queue.async { self?.consume(data) }
            }
            process.terminationHandler = { [weak self] finished in
                let status = finished.terminationStatus
                // Give the output handler a moment to deliver the final lines.
                self?.queue.asyncAfter(deadline: .now() + 0.15) {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    self?.finished(status: status)
                }
            }

            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                transition(to: .failed("Could not start the command-line tool: \(error.localizedDescription)"))
                return
            }
            self.process = process

            // Stop waiting if nobody finishes in the browser.
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, self.process === process, process.isRunning else { return }
                self.timedOut = true
                process.terminate()
            }
        }
    }

    /// Cancels an attempt that is waiting for the browser.
    public func cancel() {
        queue.async { [self] in
            guard let process, process.isRunning else { return }
            wasCancelled = true
            process.terminate()
            // If it ignores the polite request, end it.
            let pid = process.processIdentifier
            queue.asyncAfter(deadline: .now() + 3) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    /// Vibe and Devin sign in through a terminal wizard. A pipe is not a terminal, so the
    /// tool would stop before it printed a page. The keystrokes only accept the tool's own
    /// defaults or its browser choice; nothing here is a password or a token.
    private func startTerminal(_ process: Process) {
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else {
            transition(to: .failed("Could not open a terminal for sign-in."))
            return
        }
        guard grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master) else {
            close(master)
            transition(to: .failed("Could not open a terminal for sign-in."))
            return
        }
        let slave = open(name, O_RDWR | O_NOCTTY)
        guard slave >= 0 else {
            close(master)
            transition(to: .failed("Could not open a terminal for sign-in."))
            return
        }
        var settings = termios()
        if tcgetattr(slave, &settings) == 0 {
            settings.c_iflag |= tcflag_t(ICRNL)
            settings.c_lflag |= tcflag_t(ICANON)
            settings.c_lflag &= ~tcflag_t(ECHO | ECHOE | ECHOK | ECHONL)
            tcsetattr(slave, TCSANOW, &settings)
        }
        // A new terminal reports 0×0, and full-screen tools such as Vibe's draw nothing in it.
        var size = winsize(ws_row: Self.terminalRows, ws_col: Self.terminalColumns, ws_xpixel: 0, ws_ypixel: 0)
        _ = withUnsafeMutablePointer(to: &size) { ioctl(slave, Self.setWindowSizeRequest, $0) }
        screenLines = TerminalLineReader()
        lastTerminalOutput = Date()
        let slaveHandle = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        process.standardInput = slaveHandle
        process.standardOutput = slaveHandle
        process.standardError = slaveHandle
        let reader = FileHandle(fileDescriptor: master, closeOnDealloc: false)
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.queue.async { self?.consume(data) }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            self?.queue.asyncAfter(deadline: .now() + 0.15) {
                self?.finished(status: status)
            }
        }
        do {
            try process.run()
        } catch {
            reader.readabilityHandler = nil
            close(master)
            transition(to: .failed("Could not start the command-line tool: \(error.localizedDescription)"))
            return
        }
        self.process = process
        terminalReader = reader
        armTimeout(process)
        writeKeystrokes(cli.loginKeystrokes ?? "", master: master)
    }

    private func armTimeout(_ process: Process) {
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.process === process, process.isRunning else { return }
            self.timedOut = true
            process.terminate()
        }
    }

    /// `TIOCSWINSZ`, which Swift does not import: `_IOW('t', 103, struct winsize)`.
    static let setWindowSizeRequest = UInt(0x8008_7467)

    /// Types one key each time the screen has been still for `quietBeforeKeystroke`.
    /// A fixed schedule typed the keys while the tool was still starting or animating,
    /// and the tool dropped them.
    private func writeKeystrokes(_ text: String, master: Int32) {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty, let attempt = process else { return }
        var index = 0
        func tick() {
            guard index < bytes.count, self.process === attempt, attempt.isRunning else { return }
            if case .awaitingBrowser = self.currentState { return }
            if Date().timeIntervalSince(self.lastTerminalOutput) >= Self.quietBeforeKeystroke {
                var byte = bytes[index]
                _ = Darwin.write(master, &byte, 1)
                index += 1
                // Let the screen answer this key before the next one.
                self.lastTerminalOutput = Date()
            }
            self.queue.asyncAfter(deadline: .now() + 0.1, execute: tick)
        }
        queue.asyncAfter(deadline: .now() + 0.1, execute: tick)
    }

    private func closeTerminal() {
        terminalReader?.readabilityHandler = nil
        if let reader = terminalReader {
            try? reader.close()
        }
        terminalReader = nil
    }

    // MARK: Private (queue only)

    private func transition(to newState: GrokLoginState) {
        currentState = newState
        onChange(newState)
    }

    /// Splits CLI output into lines and reacts to each.
    private func consume(_ data: Data) {
        if screenLines != nil {
            lastTerminalOutput = Date()
            for line in screenLines!.feed(data) { handle(line: line) }
            return
        }
        lineBuffer.append(data)
        while let newline = lineBuffer.firstIndex(of: 0x0A) {
            let lineData = lineBuffer[lineBuffer.startIndex..<newline]
            lineBuffer.removeSubrange(lineBuffer.startIndex...newline)
            handle(line: String(decoding: lineData, as: UTF8.self))
        }
    }

    private func handle(line: String) {
        let trimmed = TerminalText.stripANSI(line).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let link = Self.firstHTTPSURL(in: trimmed) {
            if case .starting = currentState {
                let code = pendingCode ?? Self.userCode(in: link) ?? Self.oneTimeCode(in: trimmed)
                transition(to: .awaitingBrowser(link, code: code))
            }
            return  // never keep a line that holds the link
        }

        // Some CLIs print a one-time code after the link, others before it.
        if let code = Self.oneTimeCode(in: trimmed) {
            if case .awaitingBrowser(let link, nil) = currentState {
                transition(to: .awaitingBrowser(link, code: code))
                return
            }
            if case .starting = currentState {
                pendingCode = code
                return
            }
        }

        // Remember lines that look like a reason, so a failure can say why.
        let lowered = trimmed.lowercased()
        if ["error", "failed", "denied", "expired", "invalid"].contains(where: lowered.contains) {
            failureHint = String(trimmed.prefix(200))
        }
    }

    private func finished(status: Int32) {
        process = nil
        closeTerminal()
        if wasCancelled {
            transition(to: .cancelled)
        } else if timedOut {
            transition(to: .failed("Sign-in timed out. Try again."))
        } else if status == 0 {
            transition(to: .verifying)
            // Confirm with the CLI rather than trusting the exit code alone.
            DispatchQueue.global().async { [self] in
                let status = cli.authStatus()
                queue.async { [self] in
                    if case .signedIn(let summary) = status {
                        transition(to: .signedIn(summary: summary))
                    } else if case .unknown(let reason) = status {
                        transition(to: .failed(reason))
                    } else {
                        transition(to: .failed("Sign-in finished, but the command-line tool still shows no account."))
                    }
                }
            }
        } else {
            transition(to: .failed(failureHint ?? "Sign-in did not complete (exit status \(status))."))
        }
    }

    /// A one-time device code such as `GQOJ-1EWOS`: a line that is only the code, or a
    /// line about a "one-time code" such as `! One-time code (GQOJ-1EWOS) copied to clipboard`.
    public static func oneTimeCode(in line: String) -> String? {
        let candidate = line.trimmingCharacters(in: .whitespaces)
        let codePattern = #"[A-Z0-9]{4,}-[A-Z0-9]{4,}"#
        if candidate.range(of: "^" + codePattern + "$", options: .regularExpression) != nil {
            return candidate
        }
        let lowered = candidate.lowercased()
        let mentionsCode = lowered.contains("one-time code")
            || lowered.contains("this code")
            || lowered.contains("user code")
        if mentionsCode, let range = candidate.range(of: codePattern, options: .regularExpression) {
            return String(candidate[range])
        }
        return nil
    }

    /// A `user_code` on a sign-in link, when the tool put the one-time code there.
    public static func userCode(in url: URL) -> String? {
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "user_code" || $0.name == "user-code" })?
            .value,
              value.range(of: #"^[A-Za-z0-9]{4,}-[A-Za-z0-9]{4,}$"#, options: .regularExpression) != nil
        else { return nil }
        return value
    }

    /// Finds the first `https://` link in a line. Other schemes are ignored, so
    /// the app can only ever be asked to open a web page.
    public static func firstHTTPSURL(in line: String) -> URL? {
        guard let range = line.range(of: #"https://[^\s"'<>]+"#, options: .regularExpression),
              let url = URL(string: String(line[range])),
              url.scheme == "https",
              url.host != nil else {
            return nil
        }
        return url
    }
}

/// Reads whole lines as they are appended to a file. A line is handed over only once its
/// newline has been written, so a half-written line is never split or decoded early.
struct OutputLineTailer {

let url: URL
private var offset: UInt64 = 0
private var pending = Data()

init(url: URL) {
    self.url = url
}

/// Complete lines written since the last call. With `final`, a last line without a newline is included.
mutating func newLines(final: Bool = false) -> [String] {
    if let handle = try? FileHandle(forReadingFrom: url) {
        try? handle.seek(toOffset: offset)
        let chunk = handle.readDataToEndOfFile()
        try? handle.close()
        offset += UInt64(chunk.count)
        pending.append(chunk)
    }
    var lines: [String] = []
    while let newline = pending.firstIndex(of: 0x0A) {
        lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
        pending.removeSubrange(pending.startIndex...newline)
    }
    if final, !pending.isEmpty {
        lines.append(String(decoding: pending, as: UTF8.self))
        pending.removeAll()
    }
    return lines
}
}

import Darwin
import Foundation

/// Reads Grok's plan usage from the app-owned CLI.
public struct GrokUsageSource: AccountUsageSource {
    public let seat = "grok"
    private let cli: GrokCLI

    public init(cli: GrokCLI) {
        self.cli = cli
    }

    public func fetch(now: Date) -> AccountUsage {
        guard cli.isInstalled else {
            return AccountUsage(seat: seat, state: .notInstalled, fetched: now)
        }
        let output = cli.run(["usage", "--json"], timeout: 20)
        if output.timedOut {
            return AccountUsage(seat: seat, state: .failed, detail: "Reading Grok usage timed out.", fetched: now)
        }
        let usage = Self.parse(data: Data(output.stdout.utf8), now: now)
        if usage.state == .failed, Self.isSignedOut(output.stderr) {
            return AccountUsage(seat: seat, state: .signedOut, fetched: now)
        }
        return usage
    }

    private struct Report: Decodable {
        struct PayAsYouGo: Decodable {
            let mode: String?
            let usedCents: Int?

            var detail: String {
                let spend = usedCents.map {
                    String(format: "$%.2f used", locale: Locale(identifier: "en_US_POSIX"), Double($0) / 100)
                }
                let parts = [mode, spend].compactMap { $0 }
                return parts.isEmpty ? "Pay as you go" : "Pay as you go: \(parts.joined(separator: ", "))"
            }
        }

        let status: String?
        let plan: String?
        let period: String?
        let usedPercent: Double?
        let resetsAt: String?
        let payAsYouGo: PayAsYouGo?
    }

    /// Interprets Grok's JSON or its signed-out message.
    public static func parse(data: Data, now: Date) -> AccountUsage {
        let seat = "grok"
        let report = try? JSONDecoder().decode(Report.self, from: data)
        switch report?.status {
        case "ok":
            let windows: [UsageWindow] = report?.usedPercent.map { percent in
                let label = report?.period?.capitalized ?? "Usage"
                let resetsAt = report?.resetsAt.flatMap { value -> Date? in
                    let formatter = ISO8601DateFormatter()
                    if let date = formatter.date(from: value) { return date }
                    formatter.formatOptions.insert(.withFractionalSeconds)
                    return formatter.date(from: value)
                }
                return [UsageWindow(label: label, usedPercent: percent, resetsAt: resetsAt)]
            } ?? []
            return AccountUsage(seat: seat, state: .ok, plan: report?.plan, windows: windows,
                                detail: report?.payAsYouGo?.detail, fetched: now)
        case "managedByTeam":
            return AccountUsage(seat: seat, state: .unsupported, detail: "This account's usage is managed by its team.", fetched: now)
        case "apiKey":
            return AccountUsage(seat: seat, state: .unsupported, detail: "API key sign-in does not report plan usage.", fetched: now)
        case "noBillingData":
            return AccountUsage(seat: seat, state: .unsupported, detail: "Grok has no billing data for this account.", fetched: now)
        default:
            if isSignedOut(String(decoding: data, as: UTF8.self)) {
                return AccountUsage(seat: seat, state: .signedOut, fetched: now)
            }
            return AccountUsage(seat: seat, state: .failed, detail: "Grok returned unrecognized usage data.", fetched: now)
        }
    }

    private static func isSignedOut(_ text: String) -> Bool {
        let message = TerminalText.stripANSI(text).lowercased()
        return ["signed out", "not logged in", "not signed in", "signedout"].contains { message.contains($0) }
    }
}

// MARK: - Vibe

/// Reads Vibe's monthly Vibe Code allowance through `vibe-acp`. The `vibe` CLI has
/// no usage command, but `vibe-acp`'s `_account/read` extension returns the plan
/// and the budget Mistral's billing API reports (`/v1/billing/budget`, documented
/// as a 0...100 percentage of the period's allowance). It needs a session, so the
/// exchange is: initialize, `_auth/status`, `session/new`, `_account/read`. No
/// model turn runs and the empty session writes no history. The answer also holds
/// a preview of the API key; it is never decoded, shown, or kept.
public struct VibeUsageSource: AccountUsageSource {
    public let seat = "vibe"
    private let cli: VibeCLI

    public init(cli: VibeCLI) {
        self.cli = cli
    }

    public func fetch(now: Date) -> AccountUsage {
        guard cli.isInstalled else {
            return AccountUsage(seat: seat, state: .notInstalled, fetched: now)
        }
        guard FileManager.default.isExecutableFile(atPath: cli.acpExecutableURL.path) else {
            return Self.unavailable(now: now, reason: "vibe-acp is not installed, so the account cannot be read.")
        }
        do {
            let exchange = try VibeUsageRPC.readAccount(cli: cli)
            if let auth = exchange.auth, case .signedOut = VibeCLI.parseAuthStatus(
                CommandOutput(status: 0, stdout: String(decoding: auth, as: UTF8.self), stderr: "")) {
                return AccountUsage(seat: seat, state: .signedOut, fetched: now)
            }
            guard let account = exchange.account else {
                return AccountUsage(seat: seat, state: .failed, detail: "Vibe did not start a session to read usage.", fetched: now)
            }
            return Self.parse(rpcResult: account, now: now)
        } catch {
            return AccountUsage(seat: seat, state: .failed, detail: error.localizedDescription, fetched: now)
        }
    }

    private struct RPCResponse: Decodable {
        struct Account: Decodable {
            struct Plan: Decodable {
                let name: String?
                let title: String?
            }

            struct Budget: Decodable {
                let usagePercentage: Double?
                let resetAt: String?
                let paygEnabled: Bool?
            }

            let status: String?
            let plan: Plan?
            let budget: Budget?
        }

        struct Failure: Decodable {
            let message: String?
        }

        let result: Account?
        let error: Failure?
    }

    /// Interprets the JSON-RPC answer to `_account/read`.
    public static func parse(rpcResult: Data, now: Date) -> AccountUsage {
        let seat = "vibe"
        guard let response = try? JSONDecoder().decode(RPCResponse.self, from: rpcResult) else {
            return AccountUsage(seat: seat, state: .failed, detail: "Vibe returned unrecognized usage data.", fetched: now)
        }
        if response.error != nil {
            return AccountUsage(seat: seat, state: .failed, detail: "Vibe could not read the account.", fetched: now)
        }
        guard let account = response.result else {
            return AccountUsage(seat: seat, state: .failed, detail: "Vibe returned unrecognized usage data.", fetched: now)
        }
        let plan = account.plan.flatMap { plan -> String? in
            if let title = plan.title, !title.isEmpty { return title }
            return plan.name.map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
        }
        switch account.status {
        case "ready":
            guard let budget = account.budget, let used = budget.usagePercentage else {
                var usage = unavailable(now: now, reason: "Vibe reports no Vibe Code budget for this account.")
                usage.plan = plan
                return usage
            }
            let resetsAt = budget.resetAt.flatMap { value -> Date? in
                let formatter = ISO8601DateFormatter()
                if let date = formatter.date(from: value) { return date }
                formatter.formatOptions.insert(.withFractionalSeconds)
                return formatter.date(from: value)
            }
            return AccountUsage(seat: seat, state: .ok, plan: plan,
                                windows: [UsageWindow(label: "Monthly", usedPercent: used, resetsAt: resetsAt)],
                                detail: budget.paygEnabled == true ? "Pay as you go past the allowance" : nil,
                                fetched: now)
        case "missing_key", "unauthorized":
            return AccountUsage(seat: seat, state: .signedOut, fetched: now)
        case "unavailable":
            var usage = unavailable(now: now, reason: "Vibe's active model is not a Mistral model.")
            usage.plan = plan
            return usage
        default:
            return AccountUsage(seat: seat, state: .failed, detail: "Vibe returned unrecognized usage data.", fetched: now)
        }
    }

    /// What the panel shows when Vibe reports no plan usage for this account.
    public static func unavailable(now: Date, reason: String = "Vibe reports no plan usage to read.") -> AccountUsage {
        AccountUsage(seat: "vibe", state: .unsupported, detail: "Usage unavailable — \(reason)", fetched: now)
    }
}

private enum VibeUsageRPC {
    struct Exchange {
        /// The `_auth/status` answer line, if Vibe gave one.
        var auth: Data?
        /// The `_account/read` answer line; nil when no session could be started.
        var account: Data?
    }

    /// Runs the account exchange under a single deadline. No key is sent.
    static func readAccount(cli: VibeCLI) throws -> Exchange {
        let deadline = ProcessInfo.processInfo.systemUptime + 25
        let process = cli.makeProcess(arguments: ["--acp"], extraEnvironment: [:])
        let work = process.currentDirectoryURL ?? cli.home
        let input = Pipe()
        let output = Pipe()
        // Keep a read end open in the parent to avoid SIGPIPE if Vibe exits during a write.
        process.standardInput = input.fileHandleForReading
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw VibeFailure.io }
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }

        var pending = Data()
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading.fileDescriptor
        func call(_ line: String, id: Int) throws -> Data {
            do {
                try writer.write(contentsOf: Data((line + "\n").utf8))
                return try CodexUsageRPC.response(id: id, from: reader, pending: &pending, deadline: deadline)
            } catch let failure as CodexUsageRPC.Failure {
                throw VibeFailure(failure)
            } catch {
                throw VibeFailure.io
            }
        }

        let initialize = VibeCLI.acpInput(method: "_auth/status", id: 2)
            .split(separator: "\n").map(String.init)
        _ = try call(initialize[0], id: 1)
        let auth = try call(initialize[1], id: 2)
        if case .signedOut = VibeCLI.parseAuthStatus(CommandOutput(status: 0, stdout: String(decoding: auth, as: UTF8.self), stderr: "")) {
            return Exchange(auth: auth, account: nil)
        }

        let newSession: [String: Any] = [
            "jsonrpc": "2.0", "id": 3, "method": "session/new",
            "params": ["cwd": work.path, "mcpServers": [Any]()],
        ]
        let sessionLine = String(decoding: try JSONSerialization.data(withJSONObject: newSession), as: UTF8.self)
        let session = try call(sessionLine, id: 3)
        guard let message = (try? JSONSerialization.jsonObject(with: session)) as? [String: Any],
              let result = message["result"] as? [String: Any],
              let sessionID = result["sessionId"] as? String, !sessionID.isEmpty else {
            return Exchange(auth: auth, account: nil)
        }

        let read: [String: Any] = [
            "jsonrpc": "2.0", "id": 4, "method": "_account/read", "params": ["sessionId": sessionID],
        ]
        let readLine = String(decoding: try JSONSerialization.data(withJSONObject: read), as: UTF8.self)
        return Exchange(auth: auth, account: try call(readLine, id: 4))
    }

    private enum VibeFailure: LocalizedError {
        case timedOut, closed, io

        init(_ failure: CodexUsageRPC.Failure) {
            switch failure {
            case .timedOut: self = .timedOut
            case .closed: self = .closed
            case .io: self = .io
            }
        }

        var errorDescription: String? {
            switch self {
            case .timedOut: return "Reading Vibe usage timed out."
            case .closed: return "Vibe closed its usage connection before replying."
            case .io: return "Could not communicate with vibe-acp."
            }
        }
    }
}

/// Reads Codex's plan limits from the app-server or a recent rollout.
public struct CodexUsageSource: AccountUsageSource {
    public let seat = "codex"
    private let cli: CodexCLI

    public init(cli: CodexCLI) {
        self.cli = cli
    }

    public func fetch(now: Date) -> AccountUsage {
        guard cli.isInstalled else {
            return AccountUsage(seat: seat, state: .notInstalled, fetched: now)
        }
        let usage: AccountUsage
        do {
            let process = cli.makeProcess(arguments: ["app-server", "--listen", "stdio://"])
            let response = try CodexUsageRPC.readLimits(from: process)
            usage = Self.parse(rpcResult: response, now: now)
        } catch {
            usage = AccountUsage(seat: seat, state: .failed, detail: error.localizedDescription, fetched: now)
        }
        if usage.state == .failed, let fallback = recentRollout(now: now) {
            return fallback
        }
        return usage
    }

    private struct Limits: Decodable {
        struct Window: Decodable {
            let usedPercent: Double?
            let windowDurationMins: Int?
            let windowMinutes: Int?
            let resetsAt: Double?

            var usage: UsageWindow? {
                guard let usedPercent else { return nil }
                let label = (windowDurationMins ?? windowMinutes).map(UsageWindow.label(minutes:)) ?? "Usage"
                return UsageWindow(label: label, usedPercent: usedPercent,
                                   resetsAt: resetsAt.map(Date.init(timeIntervalSince1970:)))
            }
        }

        let primary: Window?
        let secondary: Window?
        let planType: String?

        var windows: [UsageWindow] { [primary?.usage, secondary?.usage].compactMap { $0 } }
    }

    private struct RPCResponse: Decodable {
        struct Result: Decodable {
            let rateLimits: Limits?
            let rateLimitsByLimitId: [String: Limits]?
        }

        struct Failure: Decodable {
            let message: String
        }

        let result: Result?
        let error: Failure?
    }

    /// Interprets a JSON-RPC response containing Codex's rate limits.
    public static func parse(rpcResult: Data, now: Date = Date()) -> AccountUsage {
        let seat = "codex"
        let response = try? JSONDecoder().decode(RPCResponse.self, from: rpcResult)
        if let message = response?.error?.message {
            let lower = message.lowercased()
            let signedOut = ["auth", "login", "log in", "sign in", "sign-in", "signed in", "signed out"].contains { lower.contains($0) }
            return AccountUsage(seat: seat, state: signedOut ? .signedOut : .failed, detail: message, fetched: now)
        }
        if let limits = response?.result?.rateLimitsByLimitId?["codex"] ?? response?.result?.rateLimits {
            return AccountUsage(seat: seat, state: .ok, plan: limits.planType.map { $0.prefix(1).uppercased() + $0.dropFirst() },
                                windows: limits.windows, fetched: now)
        }
        return AccountUsage(seat: seat, state: .failed, detail: "Codex returned unrecognized usage data.", fetched: now)
    }

    private struct RolloutEvent: Decodable {
        struct Payload: Decodable {
            let type: String?
            let rateLimits: Limits?
        }

        let type: String
        let payload: Payload
    }

    /// Reads usage from a Codex token-count event.
    public static func parseRollout(line: String, now: Date = Date()) -> AccountUsage? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let event = try? decoder.decode(RolloutEvent.self, from: Data(line.utf8)),
              event.type == "event_msg", event.payload.type == "token_count",
              let limits = event.payload.rateLimits else { return nil }
        return AccountUsage(seat: "codex", state: .ok, plan: limits.planType.map { $0.prefix(1).uppercased() + $0.dropFirst() }, windows: limits.windows,
                            detail: "From the last Codex turn", fetched: now)
    }

    private func recentRollout(now: Date) -> AccountUsage? {
        let sessions = cli.home.appendingPathComponent("sessions", isDirectory: true)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let files = FileManager.default.enumerator(at: sessions, includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles]) else { return nil }
        var newest: URL?
        var newestDate = now.addingTimeInterval(-7 * 24 * 60 * 60)
        for case let file as URL in files {
            guard file.pathComponents.count == sessions.pathComponents.count + 4,
                  file.lastPathComponent.hasPrefix("rollout-"), file.pathExtension == "jsonl",
                  let attributes = try? file.resourceValues(forKeys: keys),
                  attributes.isRegularFile == true, let modified = attributes.contentModificationDate,
                  modified >= newestDate else { continue }
            newest = file
            newestDate = modified
        }
        guard let newest, let contents = try? String(contentsOf: newest, encoding: .utf8) else { return nil }
        for line in contents.split(separator: "\n").reversed() {
            if let usage = Self.parseRollout(line: String(line), now: now) { return usage }
        }
        return nil
    }
}

private enum CodexUsageRPC {
    fileprivate enum Failure: LocalizedError {
        case timedOut, closed, io

        var errorDescription: String? {
            switch self {
            case .timedOut: return "Reading Codex usage timed out."
            case .closed: return "Codex closed its usage connection before replying."
            case .io: return "Could not communicate with the Codex app-server."
            }
        }
    }

    /// Exchanges the handshake and limit request under a single deadline.
    static func readLimits(from process: Process) throws -> Data {
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        let input = Pipe()
        let output = Pipe()
        // Keep a read end open in the parent to avoid SIGPIPE if Codex exits during a write.
        process.standardInput = input.fileHandleForReading
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
        }

        var pending = Data()
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading.fileDescriptor
        let initialize = #"{"id":0,"method":"initialize","params":{"clientInfo":{"name":"comms-deck","version":"1"}}}"#
        try writer.write(contentsOf: Data((initialize + "\n").utf8))
        let initialized = try response(id: 0, from: reader, pending: &pending, deadline: deadline)
        let message = try JSONSerialization.jsonObject(with: initialized) as? [String: Any]
        if message?["error"] is [String: Any] { return initialized }

        let requests = [
            #"{"method":"initialized"}"#,
            #"{"id":1,"method":"account/rateLimits/read"}"#,
        ]
        try writer.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))
        return try response(id: 1, from: reader, pending: &pending, deadline: deadline)
    }

    fileprivate static func response(id: Int, from descriptor: Int32, pending: inout Data, deadline: TimeInterval) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw Failure.timedOut }
            if let newline = pending.firstIndex(of: 10) {
                let line = Data(pending[..<newline])
                pending.removeSubrange(...newline)
                if let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                   message["id"] as? Int == id,
                   message["result"] != nil || message["error"] != nil {
                    return line
                }
                continue
            }
            var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&event, 1, Int32((remaining * 1000).rounded(.up)))
            if ready == 0 { throw Failure.timedOut }
            if ready < 0 {
                if errno == EINTR { continue }
                throw Failure.io
            }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count == 0 { throw Failure.closed }
            if count < 0 {
                if errno == EINTR { continue }
                throw Failure.io
            }
            pending.append(contentsOf: buffer.prefix(count))
        }
    }
}

// MARK: - Claude

/// Claude Code's own `/usage`, run headless. It is answered locally from the account's
/// limits, with no model call and no cost. The answer is text, so it is read line by line:
///
///     Current session: 13% used · resets Dec 4 at 5:20am (America/Los_Angeles)
///     Current week (all models): 10% used · resets Dec 10 at 6pm (America/Los_Angeles)
public struct ClaudeUsageSource: AccountUsageSource {
    public let seat = "claude"
    public let cli: ClaudeCLI

    public init(cli: ClaudeCLI) {
        self.cli = cli
    }

    public func fetch(now: Date) -> AccountUsage {
        guard cli.isInstalled else { return AccountUsage(seat: seat, state: .notInstalled, fetched: now) }
        let output = cli.run(["-p", "/usage", "--output-format", "stream-json", "--verbose"], timeout: 30)
        if output.timedOut {
            return AccountUsage(seat: seat, state: .failed, detail: "Claude Code took too long to answer.", fetched: now)
        }
        let result = output.stdout.split(whereSeparator: \.isNewline).lazy.compactMap { line -> String? in
            guard let data = line.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  object["type"] as? String == "result" else { return nil }
            return object["result"] as? String
        }.first
        guard let result else {
            let lowered = (output.stdout + output.stderr).lowercased()
            if lowered.contains("login") || lowered.contains("log in") || lowered.contains("not logged") {
                return AccountUsage(seat: seat, state: .signedOut, fetched: now)
            }
            return AccountUsage(seat: seat, state: .failed, detail: "Claude Code did not answer /usage.", fetched: now)
        }
        return Self.parse(usageText: result, now: now)
    }

    /// Reads the text of `/usage`. Pure.
    public static func parse(usageText: String, now: Date) -> AccountUsage {
        var windows: [UsageWindow] = []
        let pattern = #"^\s*Current ([^:]+):\s*([0-9]+(?:\.[0-9]+)?)%\s*used(?:\s*·\s*resets\s+(.+?)\s*\(([^)]+)\))?\s*$"#
        let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        let ns = usageText as NSString
        for match in regex?.matches(in: usageText, range: NSRange(location: 0, length: ns.length)) ?? [] {
            func group(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : ns.substring(with: range)
            }
            guard let what = group(1), let used = group(2).flatMap(Double.init) else { continue }
            let resets = group(3).flatMap { text in group(4).flatMap { zone in resetDate(text, zone: zone, now: now) } }
            windows.append(UsageWindow(label: label(for: what), usedPercent: used, resetsAt: resets))
        }
        guard !windows.isEmpty else {
            if usageText.lowercased().contains("api key") || usageText.lowercased().contains("api usage") {
                return AccountUsage(seat: "claude", state: .unsupported,
                                    detail: "Signed in with an API key, which has no plan limits to show.", fetched: now)
            }
            return AccountUsage(seat: "claude", state: .failed, detail: "Could not read Claude Code’s /usage answer.", fetched: now)
        }
        return AccountUsage(seat: "claude", state: .ok, windows: windows, fetched: now)
    }

    /// "session" is the 5-hour window; "week (all models)" is the weekly one.
    static func label(for what: String) -> String {
        let lowered = what.lowercased()
        if lowered == "session" { return "5 hours" }
        if lowered.hasPrefix("week") {
            let qualifier = what.range(of: #"\(([^)]+)\)"#, options: .regularExpression).map { String(what[$0].dropFirst().dropLast()) }
            guard let qualifier, qualifier.lowercased() != "all models" else { return "Weekly" }
            return "Weekly (\(qualifier))"
        }
        return what.prefix(1).uppercased() + what.dropFirst()
    }

    /// "Dec 4 at 5:20am" or "Dec 10 at 6pm" in `zone`, in the year that puts it nearest after now.
    static func resetDate(_ text: String, zone: String, now: Date) -> Date? {
        guard let timeZone = TimeZone(identifier: zone) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let year = calendar.component(.year, from: now)
        let cleaned = text.replacingOccurrences(of: " at ", with: " ")
        for format in ["MMM d h:mma yyyy", "MMM d ha yyyy", "MMM d yyyy"] {
            formatter.dateFormat = format
            for candidateYear in [year, year + 1] {
                if let date = formatter.date(from: "\(cleaned) \(candidateYear)"), date > now.addingTimeInterval(-86_400) {
                    return date
                }
            }
        }
        return nil
    }
}

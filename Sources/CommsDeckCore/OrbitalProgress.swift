import Foundation

/// Limits for a single crew brief.
public struct OrbitalTurnBudget: Equatable, Sendable {
    public static let grace: TimeInterval = 30
    public let seconds: Int
    public let tokens: Int

    public init(brief: String) {
        var seconds = 600
        var tokens = 250_000
        for line in brief.split(whereSeparator: \.isNewline) {
            let fields = line.lowercased().split(separator: ":", maxSplits: 1)
            guard fields.count == 2,
                  let value = Int(fields[1].trimmingCharacters(in: .whitespaces)), value > 0 else { continue }
            switch fields[0].trimmingCharacters(in: .whitespaces) {
            case "time budget seconds": seconds = value
            case "token budget": tokens = value
            default: break
            }
        }
        self.seconds = seconds
        self.tokens = tokens
    }
}

public struct OrbitalBudgetWatch: Sendable {
    public enum Action: Equatable { case wrapUp, cancel }
    private var wrapUpAt: TimeInterval?
    private var cancelled = false
    public init() {}

    public mutating func update(elapsed: TimeInterval, tokens: Int?, budget: OrbitalTurnBudget) -> Action? {
        guard !cancelled else { return nil }
        if let wrapUpAt {
            guard elapsed - wrapUpAt >= OrbitalTurnBudget.grace else { return nil }
            cancelled = true
            return .cancel
        }
        guard elapsed >= TimeInterval(budget.seconds) || (tokens ?? 0) >= budget.tokens else { return nil }
        wrapUpAt = elapsed
        return .wrapUp
    }
}

public struct OrbitalProgress: Sendable {
    public private(set) var activity = "started brief"
    public private(set) var updated = Date()
    public private(set) var warning: String?
    public private(set) var tokens: Int?
    public private(set) var wrappingUp = false
    public let budget: OrbitalTurnBudget

    private enum Repetition: Equatable, Sendable {
        case command(String), read(String)
    }

    private struct Tool: Sendable {
        var label = "used a tool"
        var repetition: Repetition?
        var build: String?
    }

    private var previous: Repetition?
    private var repeats = 0
    private var failedBuild: String?
    private var failures = 0
    private var tools: [String: Tool] = [:]
    private var messageUsage: [String: Int] = [:]

    public init(budget: OrbitalTurnBudget) { self.budget = budget }

    public func activityLine(now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(updated)))
        let age = seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m"
        return "\(age) ago: \(activity)"
    }

    mutating func discardToolHistory() {
        previous = nil
        failedBuild = nil
        tools.removeAll()
        messageUsage.removeAll()
    }

    mutating func recordWrapUp(delivered: Bool) {
        wrappingUp = true
        mark(delivered ? "wrap-up notice posted" : "wrap-up notice could not be written")
    }

    private mutating func mark(_ label: String) {
        activity = label
        updated = Date()
    }

    public mutating func apply(_ line: String, seat: String) {
        guard let event = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch seat {
        case "codex": applyCodex(event, type: type)
        case "claude": applyClaude(event, type: type)
        case "grok": applyGrok(event, type: type, line: line)
        default: break
        }
    }

    private mutating func begin(_ tool: Tool, id: String?) {
        if let id {
            guard tools[id] == nil else { return }
            tools[id] = tool
        }
        if let key = tool.repetition {
            repeats = previous == key ? repeats + 1 : 1
        } else {
            repeats = 0
        }
        previous = tool.repetition
        refreshWarning()
        mark(tool.label)
    }

    private mutating func complete(id: String?, failed: Bool, fallback: Tool? = nil) {
        let tracked = id.flatMap { tools.removeValue(forKey: $0) }
        guard let tool = tracked ?? fallback else { return }
        if tracked == nil { begin(tool, id: nil) }
        if let build = tool.build {
            failures = failed ? (build == failedBuild ? failures + 1 : 1) : 0
            failedBuild = failed ? build : nil
        }
        refreshWarning()
        mark(failed ? "\(tool.label) failed" : tool.label)
    }

    private mutating func refreshWarning() {
        if failures >= 3 {
            warning = "Loop warning: same build failed \(failures) times"
        } else if repeats >= 4, let previous {
            switch previous {
            case .read: warning = "Loop warning: same file read \(repeats) times in a row"
            case .command: warning = "Loop warning: same command run \(repeats) times in a row"
            }
        } else {
            warning = nil
        }
    }

    private static func tool(name: String, input: [String: Any]) -> Tool {
        let path = (input["file_path"] ?? input["target_file"] ?? input["path"]) as? String
        switch name.lowercased() {
        case "read", "read_file", "readfile":
            if let path { return fileTool(path, verb: "read", repetition: .read(path)) }
        case "edit", "write", "strreplace", "search_replace", "apply_patch", "multiedit", "write_file":
            if let path { return fileTool(path, verb: "edited") }
        case "bash", "shell", "execute", "run_terminal_command", "run_terminal_cmd":
            if let command = input["command"] as? String { return commandTool(command) }
        default: break
        }
        return Tool()
    }

    private static func fileTool(_ path: String, verb: String, repetition: Repetition? = nil) -> Tool {
        let name = (path as NSString).lastPathComponent
        return Tool(label: "\(verb) \(GrokTurnProgress.redact(String(name.prefix(100))))", repetition: repetition)
    }

    private static func commandTool(_ raw: String) -> Tool {
        var command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let marker = command.range(of: " -lc "), command.hasPrefix("/bin/") {
            command = String(command[marker.upperBound...])
            if let first = command.first, first == command.last, first == "'" || first == "\"" {
                command = String(command.dropFirst().dropLast())
            }
        }
        let words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        let executable = words.first.map { ($0 as NSString).lastPathComponent } ?? ""
        if words.count == 2, ["cat", "head", "tail", "less"].contains(executable),
           !words[1].hasPrefix("-"), words[1].rangeOfCharacter(from: CharacterSet(charactersIn: "|;&<>")) == nil {
            let path = words[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return fileTool(path, verb: "read", repetition: .read(path))
        }
        let build = command.range(of: #"(?:^|&&\s*|;\s*)(?:\S+=\S+\s+)*(?:\S+/)?(?:swift\s+build|xcodebuild|make|ninja|cargo\s+build|cmake\s+--build|npm\s+run\s+build)\b"#,
                                  options: .regularExpression) == nil ? nil : command
        return Tool(label: build == nil ? "ran a command" : "ran a build", repetition: .command(command), build: build)
    }

    private mutating func applyCodex(_ event: [String: Any], type: String) {
        if type == "turn.completed" {
            tokens = Self.tokenCount(event["usage"], keys: ["input_tokens", "output_tokens"]) ?? tokens
            return
        }
        guard ["item.started", "item.updated", "item.completed"].contains(type),
              let item = event["item"] as? [String: Any] else { return }
        let id = item["id"] as? String
        switch item["type"] as? String {
        case "command_execution":
            guard let command = item["command"] as? String else { return }
            let tool = Self.commandTool(command)
            if type == "item.completed" {
                let failed = item["status"] as? String == "failed" || (item["exit_code"] as? Int ?? 0) != 0
                complete(id: id, failed: failed, fallback: tool)
            } else if type == "item.started" {
                begin(tool, id: id)
            }
        case "file_change" where type == "item.completed":
            let changes = item["changes"] as? [[String: Any]]
            complete(id: id, failed: item["status"] as? String == "failed",
                     fallback: Self.tool(name: "edit", input: changes?.first ?? [:]))
        case "agent_message": mark("wrote a reply")
        case "reasoning": mark("reasoned")
        case "mcp_tool_call", "web_search":
            if type == "item.started" { begin(Tool(), id: id) }
            if type == "item.completed" { complete(id: id, failed: false, fallback: Tool()) }
        default: break
        }
    }

    private mutating func applyClaude(_ event: [String: Any], type: String) {
        if type == "result" {
            tokens = Self.tokenCount(event["usage"], keys: Self.claudeTokenKeys) ?? tokens
        }
        if type == "stream_event", let stream = event["event"] as? [String: Any],
           let delta = stream["delta"] as? [String: Any] {
            switch delta["type"] as? String {
            case "text_delta": mark("writing a reply")
            case "thinking_delta": mark("reasoning")
            default: break
            }
        }
        guard type == "assistant" || type == "user", let message = event["message"] as? [String: Any] else { return }
        if type == "assistant", let id = message["id"] as? String,
           let usage = Self.tokenCount(message["usage"], keys: Self.claudeTokenKeys) {
            messageUsage[id] = usage
            tokens = Self.sum(messageUsage.values)
        }
        for block in message["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "tool_use":
                begin(Self.tool(name: block["name"] as? String ?? "", input: block["input"] as? [String: Any] ?? [:]),
                      id: block["id"] as? String)
            case "tool_result":
                complete(id: block["tool_use_id"] as? String, failed: block["is_error"] as? Bool == true)
            case "thinking": mark("reasoned")
            case "text": mark("wrote a reply")
            default: break
            }
        }
    }

    private mutating func applyGrok(_ event: [String: Any], type: String, line: String) {
        switch type {
        case "tool_call":
            begin(Self.tool(name: (event["toolName"] ?? event["title"]) as? String ?? "",
                            input: event["rawInput"] as? [String: Any] ?? [:]),
                  id: event["toolCallId"] as? String)
        case "tool_call_update":
            let status = event["status"] as? String
            if status == "completed" || status == "failed" {
                let exitCode = (event["exitCode"] ?? event["exit_code"]) as? Int ?? 0
                complete(id: event["toolCallId"] as? String, failed: status == "failed" || exitCode != 0)
            }
        case "thought": mark("reasoning")
        case "text": mark("writing a reply")
        case "usage":
            if let usage = ContextUsage.fromGrok(lines: [line])?.usedTokens {
                tokens = Self.sum([tokens ?? 0, usage])
            }
        default: break
        }
    }

    private static let claudeTokenKeys = ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]

    private static func tokenCount(_ value: Any?, keys: [String]) -> Int? {
        guard let fields = value as? [String: Any] else { return nil }
        let counts = keys.compactMap { fields[$0] as? Int }.filter { $0 >= 0 }
        return counts.isEmpty ? nil : sum(counts)
    }

    private static func sum(_ counts: some Sequence<Int>) -> Int {
        counts.reduce(0) { total, count in
            let (value, overflow) = total.addingReportingOverflow(count)
            return overflow ? Int.max : value
        }
    }
}

/// Keeps one turn's event stream and wall-clock timer synchronized.
final class OrbitalTurnMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var progress: OrbitalProgress
    private var watch = OrbitalBudgetWatch()
    private var finished = false
    private let started = ProcessInfo.processInfo.systemUptime
    private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    private let notice: URL
    private let cancellation: TurnCancellation

    init(budget: OrbitalTurnBudget, notice: URL, cancellation: TurnCancellation) {
        self.progress = OrbitalProgress(budget: budget)
        self.notice = notice
        self.cancellation = cancellation
        timer.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
    }

    func snapshot() -> OrbitalProgress {
        lock.withLock { progress }
    }

    func apply(_ lines: [String], seat: String) {
        lock.withLock {
            // The brief's own notice checks should never count as repeated work.
            for line in lines where !line.contains(notice.lastPathComponent) {
                progress.apply(line, seat: seat)
            }
        }
    }

    func finish() {
        timer.cancel()
        lock.withLock {
            finished = true
            progress.discardToolHistory()
            try? FileManager.default.removeItem(at: notice)
        }
    }

    private func tick() {
        lock.withLock {
            guard !finished, !cancellation.isCancelled else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            switch watch.update(elapsed: elapsed, tokens: progress.tokens, budget: progress.budget) {
            case .wrapUp:
                let message = "Your brief budget is exhausted. Stop tool work, write a short final report with findings and unfinished work, and end this turn now."
                let written = (try? message.write(to: notice, atomically: true, encoding: .utf8)) != nil
                progress.recordWrapUp(delivered: written)
            case .cancel: cancellation.cancel()
            case nil: break
            }
        }
    }
}

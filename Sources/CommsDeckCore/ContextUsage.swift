import Foundation

/// A reading of an agent's context after a model response.
public struct ContextUsage: Codable, Equatable, Sendable {
    public var seat: String
    public var usedTokens: Int
    public var windowTokens: Int?
    public var model: String?
    public var updated: Date

    public init(seat: String, usedTokens: Int, windowTokens: Int?, model: String?, updated: Date) {
        self.seat = seat
        self.usedTokens = usedTokens
        self.windowTokens = windowTokens
        self.model = model
        self.updated = updated
    }

    /// The share of the window in use. It can exceed one.
    public var fraction: Double? {
        guard let windowTokens, windowTokens > 0 else { return nil }
        return Double(usedTokens) / Double(windowTokens)
    }
}

/// Keeps one context reading per seat.
public struct ContextUsageStore: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public func load(seat: String) -> ContextUsage? {
        guard let url = file(for: seat),
              let data = try? Data(contentsOf: url),
              let usage = try? JSONDecoder().decode(ContextUsage.self, from: data),
              usage.seat == seat.lowercased() else { return nil }
        return usage
    }

    public func save(_ usage: ContextUsage) throws {
        guard let url = file(for: usage.seat) else { throw CocoaError(.fileWriteInvalidFileName) }
        var record = usage
        record.seat = usage.seat.lowercased()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: url, options: .atomic)
    }

    public func clear(seat: String) {
        guard let url = file(for: seat) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func file(for seat: String) -> URL? {
        let normalized = seat.lowercased()
        guard AgentToolStore.isSafeSeatID(normalized) else { return nil }
        return root.appendingPathComponent("config/context/\(normalized).json")
    }
}

public extension ContextUsage {
    /// Reads the last assistant message and its model's window.
    static func fromClaude(lines: [String], now: Date = Date()) -> ContextUsage? {
        var message: [String: Any]?
        var models: [String: [String: Any]] = [:]
        for line in lines {
            guard let event = object(line) else { continue }
            switch event["type"] as? String {
            case "assistant": message = event["message"] as? [String: Any]
            case "result": models = event["modelUsage"] as? [String: [String: Any]] ?? [:]
            default: break
            }
        }
        guard let usage = message?["usage"] as? [String: Any] else { return nil }
        let counts = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
            .compactMap { count(usage[$0]) }
        guard !counts.isEmpty else { return nil }
        var total = 0
        for tokens in counts {
            let (sum, overflow) = total.addingReportingOverflow(tokens)
            guard !overflow else { return nil }
            total = sum
        }
        let model = message?["model"] as? String
        let window = model.flatMap { positiveCount(models[$0]?["contextWindow"]) }
            ?? models.values.compactMap { positiveCount($0["contextWindow"]) }.max()
        return ContextUsage(seat: "claude", usedTokens: total, windowTokens: window, model: model, updated: now)
    }

    /// Reads the last Codex token count with usage.
    static func fromCodexRollout(lines: [String], now: Date = Date()) -> ContextUsage? {
        for line in lines.reversed() {
            guard let event = object(line), event["type"] as? String == "event_msg",
                  let payload = event["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let last = info["last_token_usage"] as? [String: Any],
                  let total = count(last["total_tokens"]) else { continue }
            let model = info["model"] as? String ?? payload["model"] as? String
            return ContextUsage(seat: "codex", usedTokens: total, windowTokens: positiveCount(info["model_context_window"]),
                                model: model, updated: now)
        }
        return nil
    }

    /// Reads Grok's last per-response total and any reported window.
    static func fromGrok(lines: [String], now: Date = Date()) -> ContextUsage? {
        var total: Int?
        var window: Int?
        var model: String?
        for line in lines {
            guard let event = object(line), let type = event["type"] as? String else { continue }
            let data = event["data"] as? [String: Any]
            let usage = event["usage"] as? [String: Any] ?? data?["usage"] as? [String: Any]
            let fields: [[String: Any]] = [usage, data, event].compactMap { $0 }
            window = fields.lazy.compactMap { contextWindow($0) }.first ?? window
            if type == "usage" {
                total = fields.lazy.compactMap { count($0["total_tokens"]) ?? count($0["totalTokens"]) }.first
                model = fields.lazy.compactMap { $0["model"] as? String }.first
            }
        }
        guard let total else { return nil }
        return ContextUsage(seat: "grok", usedTokens: total, windowTokens: window, model: model, updated: now)
    }

    private static func object(_ line: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }

    private static func count(_ value: Any?) -> Int? {
        let tokens = (value as? Int) ?? (value as? String).flatMap(Int.init)
        guard let tokens, tokens >= 0 else { return nil }
        return tokens
    }

    private static func positiveCount(_ value: Any?) -> Int? {
        guard let tokens = count(value), tokens > 0 else { return nil }
        return tokens
    }

    private static func contextWindow(_ fields: [String: Any]) -> Int? {
        let keys = ["contextwindow", "modelcontextwindow", "contextwindowtokens", "contextwindowsize",
                    "contextlimit", "modelcontextlimit", "contexttokenlimit", "maxcontexttokens"]
        for key in fields.keys.sorted() {
            if keys.contains(key.lowercased().filter(\.isLetter)), let tokens = positiveCount(fields[key]) {
                return tokens
            }
        }
        return nil
    }
}

//
//  GrokTurn.swift
//  CommsDeckCore
//
//  Runs one headless Grok turn (`grok -p`) and reads what came back.
//
//  Findings from probing the real CLI that shaped this file
//  ---------------------------------------------------------
//  * `-s <uuid>` starts a session with that id; `-r <uuid>` resumes it and Grok
//    remembers the earlier turns.
//  * A session keeps the sandbox profile it was created with and cannot be resumed
//    under a different one. The app therefore always uses its own profile (see
//    `AgentSandbox`), from the first turn.
//  * `--output-format streaming-json` prints one JSON object per line: `text` chunks
//    (in `data`), `tool_call` / `tool_call_update`, and a final `end` event.
//  * A headless turn cannot ask for approval, so a tool that is not pre-approved is refused.
//

import Foundation

// MARK: - Session

/// The conversation id the app keeps for one agent, saved in `config/sessions/<seat>.json`.
public struct GrokSessionStore: Sendable {

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The `--sandbox` setting every Grok turn uses. Grok runs without its file sandbox:
    /// the sandbox made its own sign-in file unreadable, so Grok could not start.
    public static let sandboxSetting = "disabled"

    private struct Record: Codable {
        var sessionID: String
        var sandbox: String
    }

    private func file(for seat: String) -> URL? {
        let normalized = seat.lowercased()
        guard AgentToolStore.isSafeSeatID(normalized) else { return nil }
        return root.appendingPathComponent("config/sessions/\(normalized).json")
    }

    /// The saved session id, if there is one made under the current sandbox profile.
    public func load(seat: String) -> String? {
        guard let url = file(for: seat),
              let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.sandbox == Self.sandboxSetting,
              UUID(uuidString: record.sessionID) != nil else {
            return nil
        }
        return record.sessionID
    }

    public func save(sessionID: String, seat: String) throws {
        guard let url = file(for: seat) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Record(sessionID: sessionID, sandbox: Self.sandboxSetting))
        try data.write(to: url, options: .atomic)
    }

    /// Forgets the saved conversation, so the next turn starts a new one.
    public func clear(seat: String) {
        if let url = file(for: seat) { try? FileManager.default.removeItem(at: url) }
    }
}

// MARK: - Request

/// Everything needed to run one turn.
public struct GrokTurnRequest: Sendable {
    public var prompt: String
    public var rules: String
    public var sessionID: String
    /// True when `sessionID` does not exist yet and should be created.
    public var isNewSession: Bool
    public var workspace: URL
    public var policy: AgentToolPolicy
    /// The Desktop folder, added as a second folder when the Desktop is allowed.
    public var desktop: URL = AgentToolPolicy.desktopFolder()

    public init(
        prompt: String,
        rules: String,
        sessionID: String,
        isNewSession: Bool,
        workspace: URL,
        policy: AgentToolPolicy
    ) {
        self.prompt = prompt
        self.rules = rules
        self.sessionID = sessionID
        self.isNewSession = isNewSession
        self.workspace = workspace
        self.policy = policy
    }

    /// The command-line arguments. Pure, so it is unit-checked.
    public func cliArguments() -> [String] {
        var arguments = [
            "-p", prompt,
            "--output-format", "streaming-json",
            isNewSession ? "-s" : "-r", sessionID,
            "--cwd", workspace.path,
            "--no-auto-update",
            "--sandbox", GrokSessionStore.sandboxSetting,
            "--rules", rules,
        ]
        // The CLI refuses `--add-dir` with `-r`: a resumed session keeps the folders it was
        // created with (`grok help`), so the Desktop is only added when the session starts.
        if isNewSession && policy.grantsDesktop && policy.allowsAnyTool {
            arguments += ["--add-dir", desktop.path]
        }
        arguments += policy.cliArguments()
        return arguments
    }
}

// MARK: - Output

/// What `grok -p --output-format streaming-json` printed.
public struct GrokTurnOutput: Equatable, Sendable {
    /// Grok's answer: the text after its last tool use (or all text if it used none).
    public var reply: String
    public var sessionID: String?
    public var stopReason: String?
    /// Whether the closing `end` event arrived.
    public var sawEnd: Bool
    /// How many tool calls Grok started.
    public var toolCalls: Int
    /// True when Grok used tools and wrote nothing after the last one, so `reply` is only
    /// what it said before them (often just its plan), not an answer.
    public var noFinalAnswer: Bool = false
}

public enum GrokTurnParser {

    /// Reads the streaming output. Lines that are not JSON are ignored. Pure.
    public static func parse(_ stdout: String) -> GrokTurnOutput {
        var allText = ""
        var textAfterTools = ""
        var toolCalls = 0
        var sessionID: String?
        var stopReason: String?
        var sawEnd = false

        for line in stdout.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let type = object["type"] as? String else { continue }
            switch type {
            case "text":
                if let chunk = object["data"] as? String {
                    allText += chunk
                    textAfterTools += chunk
                }
            case "tool_call":
                toolCalls += 1
                textAfterTools = ""
            case "tool_call_update":
                textAfterTools = ""
            case "end":
                sawEnd = true
                sessionID = object["sessionId"] as? String
                stopReason = object["stopReason"] as? String
            default:
                break
            }
        }

        let chosen = textAfterTools.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = allText.trimmingCharacters(in: .whitespacesAndNewlines)
        return GrokTurnOutput(
            reply: chosen.isEmpty ? fallback : chosen,
            sessionID: sessionID,
            stopReason: stopReason,
            sawEnd: sawEnd,
            toolCalls: toolCalls,
            noFinalAnswer: chosen.isEmpty && toolCalls > 0
        )
    }

    /// First line of `text`, trimmed to `limit` characters, with any web link hidden.
    /// Used for error messages, which must never carry a sign-in link.
    public static func safeLine(_ text: String, limit: Int = 200) -> String? {
        guard let first = text.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty }) else { return nil }
        let words = first.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            word.lowercased().contains("http://") || word.lowercased().contains("https://") ? "[link hidden]" : String(word)
        }
        let joined = words.joined(separator: " ")
        return joined.count > limit ? String(joined.prefix(limit)) + "…" : joined
    }
}

// MARK: - Running

/// How a turn ended.
public enum GrokTurnResult: Equatable, Sendable {
    /// `trace` holds the reasoning and steps behind the reply, with `seconds` left at 0 for the caller to fill in.
    case reply(text: String, sessionID: String, trace: GrokTurnTrace)
    /// `mentionsSession` is true when the CLI complained about the session itself,
    /// which is the cue to start a fresh conversation.
    case failed(message: String, mentionsSession: Bool)
}

public extension GrokCLI {

    /// Runs one turn to completion. Blocks, so call it off the main thread.
    /// - Parameter onProgress: Called as the turn's output arrives, with what Grok is doing now.
    ///   It runs on the calling thread, about four times a second while output is arriving.
    func runTurn(
        _ request: GrokTurnRequest,
        timeout: TimeInterval = 300,
        cancellation: TurnCancellation? = nil,
        onOutput: (([String]) -> Void)? = nil,
        onProgress: ((GrokTurnProgress) -> Void)? = nil
    ) -> GrokTurnResult {
        runTurn(request, timeout: timeout, cancellation: cancellation, onProgress: onProgress, onOutput: onOutput, onContextUsage: nil)
    }

    internal func runTurn(
        _ request: GrokTurnRequest,
        timeout: TimeInterval,
        cancellation: TurnCancellation? = nil,
        onProgress: ((GrokTurnProgress) -> Void)?,
        onOutput: (([String]) -> Void)? = nil,
        onContextUsage: ((ContextUsage?) -> Void)?
    ) -> GrokTurnResult {
        guard isInstalled else {
            return .failed(message: "The Grok CLI is not installed.", mentionsSession: false)
        }
        var progress = GrokTurnProgress()
        let output = run(
            request.cliArguments(),
            timeout: timeout,
            environment: request.policy.environment(gitHubBin: GitHubCLI.appOwned().home.appendingPathComponent("bin").path),
            cancellation: cancellation,
            onStdoutLines: onProgress != nil || onOutput != nil ? { lines in
                onOutput?(lines)
                if let onProgress {
                    progress.apply(lines: lines)
                    onProgress(progress)
                }
            } : nil
        )
        let result = Self.interpret(output, request: request, timeout: timeout)
        if case .reply = result, let onContextUsage {
            let lines = output.stdout.split(whereSeparator: \.isNewline).map(String.init)
            onContextUsage(ContextUsage.fromGrok(lines: lines))
        }
        return result
    }

    /// Turns a finished command into a result. Pure, so it is unit-checked.
    static func interpret(_ output: CommandOutput, request: GrokTurnRequest, timeout: TimeInterval) -> GrokTurnResult {
        if output.timedOut {
            return .failed(message: "Grok took longer than \(Int(timeout / 60)) minutes, so the turn was stopped.", mentionsSession: false)
        }
        let parsed = GrokTurnParser.parse(output.stdout)
        let errorLine = CLIErrorText.reason(in: output.stderr).flatMap { GrokTurnParser.safeLine($0) }

        guard parsed.sawEnd else {
            let detail = errorLine ?? "exit status \(output.status)"
            let mentionsSession = output.stderr.lowercased().contains("session")
            return .failed(message: "Grok did not finish (\(detail)).", mentionsSession: mentionsSession)
        }
        guard !parsed.reply.isEmpty else {
            let why = parsed.stopReason.map { " (it stopped with: \($0))" } ?? ""
            return .failed(message: "Grok finished without writing a reply\(why).", mentionsSession: false)
        }
        // Say so when Grok stopped before answering, rather than pass its plan off as the answer.
        let text = parsed.noFinalAnswer
            ? parsed.reply + "\n\n[Comms Deck: Grok used \(parsed.toolCalls) tool\(parsed.toolCalls == 1 ? "" : "s") and stopped\(parsed.stopReason.map { " (\($0))" } ?? "") before writing a final answer. The text above is only what it said before using them.]"
            : parsed.reply
        return .reply(
            text: text,
            sessionID: parsed.sessionID ?? request.sessionID,
            trace: GrokTurnTrace.from(stdout: output.stdout)
        )
    }
}

// MARK: - Progress

/// What Grok is doing during a turn, read from the streamed output as it arrives.
///
/// The reasoning is shown as a short tail, only while the turn runs, and is never stored.
/// Links are hidden, as they are in error messages.
public struct GrokTurnProgress: Equatable, Sendable {

    /// The newest part of Grok's reasoning, as one short line. Empty until it starts thinking.
    public private(set) var reasoning = ""

    /// What Grok is doing with a tool right now, for example "Reading hello.txt".
    public private(set) var activity: String?

    /// How many tool steps have started this turn.
    public private(set) var toolSteps = 0

    /// True once the answer text has started arriving.
    public private(set) var isWritingReply = false

    private var reasoningBuffer = ""

    public init() {}

    /// Adds a piece of reasoning, as the Grok stream does. Used by the Codex adapter too.
    public mutating func addReasoning(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        reasoningBuffer = String((reasoningBuffer + chunk).suffix(600))
        reasoning = Self.tail(of: reasoningBuffer)
    }

    /// Records that a tool step started, with a short description of it.
    public mutating func addStep(activity: String) {
        toolSteps += 1
        isWritingReply = false
        reasoningBuffer += " "
        self.activity = Self.redact(activity)
    }

    /// Records that the answer text has started to arrive.
    public mutating func markWritingReply() {
        isWritingReply = true
    }

    /// Applies a batch of streamed lines, oldest first. Lines that are not JSON are ignored.
    public mutating func apply(lines: [String]) {
        for line in lines { apply(line: line) }
    }

    mutating func apply(line: String) {
        guard let data = line.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = object["type"] as? String else { return }
        switch type {
        case "thought":
            guard let chunk = object["data"] as? String, !chunk.isEmpty else { return }
            reasoningBuffer = String((reasoningBuffer + chunk).suffix(600))
            reasoning = Self.tail(of: reasoningBuffer)
        case "tool_call":
            toolSteps += 1
            isWritingReply = false
            reasoningBuffer += " "
            let name = (object["toolName"] as? String) ?? (object["title"] as? String) ?? "tool"
            activity = Self.describe(tool: name, input: object["rawInput"] as? [String: Any])
        case "text":
            if let chunk = object["data"] as? String, !chunk.isEmpty {
                isWritingReply = true
            }
        default:
            break
        }
    }

    /// The last `limit` characters of `text` on one line, with a leading ellipsis when cut.
    static func tail(of text: String, limit: Int = 140) -> String {
        let flat = redact(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard flat.count > limit else { return flat }
        return "\u{2026}" + String(flat.suffix(limit))
    }

    /// A short, human description of one tool step. Pure, so it is unit-checked.
    public static func describe(tool: String, input: [String: Any]?) -> String {
        func value(_ keys: String...) -> String? {
            for key in keys {
                if let text = input?[key] as? String, !text.isEmpty { return text }
            }
            return nil
        }
        func fileName(_ path: String) -> String {
            (path as NSString).lastPathComponent
        }

        let label: String
        switch tool.lowercased() {
        case "read_file", "readfile", "read":
            label = "Reading " + fileName(value("target_file", "file_path", "path") ?? "a file")
        case "write":
            label = "Writing " + fileName(value("file_path", "target_file", "path") ?? "a file")
        case "search_replace", "strreplace", "editnotebook", "edit":
            label = "Editing " + fileName(value("file_path", "target_file", "path") ?? "a file")
        case "delete":
            label = "Deleting " + fileName(value("target_file", "file_path", "path") ?? "a file")
        case "run_terminal_command", "run_terminal_cmd", "shell", "execute", "bash":
            label = "Running " + (value("command") ?? "a command")
        case "grep":
            label = "Searching files for " + (value("pattern", "query") ?? "text")
        case "glob":
            label = "Finding files matching " + (value("glob_pattern", "pattern") ?? "")
        case "list_dir":
            label = "Listing " + fileName(value("target_directory", "path") ?? "a folder")
        case "web_search", "websearch":
            label = "Searching the web for " + (value("search_term", "query") ?? "")
        case "web_fetch", "webfetch":
            label = "Reading " + (URL(string: value("url") ?? "")?.host ?? "a web page")
        default:
            label = "Using " + tool
        }
        return cut(redact(label), limit: 90)
    }

    /// Replaces any word that holds a web link, so a sign-in link can never show here.
    public static func redact(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            let lowered = word.lowercased()
            return (lowered.contains("http://") || lowered.contains("https://")) ? "[link]" : String(word)
        }.joined(separator: " ")
    }

    private static func cut(_ text: String, limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "\u{2026}" : text
    }
}

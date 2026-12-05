//
//  CodexTurn.swift
//  CommsDeckCore
//
//  Runs one headless Codex turn (`codex exec --json`) and reads what came back.
//
//  Findings from probing the real CLI that shaped this file
//  ---------------------------------------------------------
//  * `codex exec --json` prints one JSON event per line on stdout: `thread.started`
//    (with the conversation id), `item.started` / `item.completed` for messages,
//    reasoning and commands, then `turn.completed` or `turn.failed`.
//  * `codex exec resume <id> <prompt>` continues that conversation.
//  * Tools are switched with `-c features.<name>=false`. With the shell tool off,
//    only `request_user_input` remains, so it is left as the only one a turn cannot use.
//  * Settings are passed per turn with `-c`, so a switch applies from the next message.
//

import Foundation

// MARK: - Session

/// The conversation id the app keeps for Codex, saved in `config/sessions/codex.json`.
public struct CodexSessionStore: Sendable {

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    private struct Record: Codable {
        var threadID: String
    }

    private var file: URL {
        root.appendingPathComponent("config/sessions/codex.json")
    }

    /// The saved conversation id, if there is a valid one.
    public func load() -> String? {
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              UUID(uuidString: record.threadID) != nil else {
            return nil
        }
        return record.threadID
    }

    public func save(threadID: String) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Record(threadID: threadID)).write(to: file, options: .atomic)
    }

    /// Forgets the saved conversation, so the next turn starts a new one.
    public func clear() {
        try? FileManager.default.removeItem(at: file)
    }
}

// MARK: - Request

/// Everything needed to run one Codex turn.
public struct CodexTurnRequest: Sendable {
    public var prompt: String
    /// The standing rules, passed as developer instructions.
    public var rules: String
    /// The conversation to continue, or `nil` to start a new one.
    public var threadID: String?
    public var workspace: URL
    public var policy: AgentToolPolicy
    /// Run without saving the conversation to disk (`--ephemeral`), for a sub-agent turn.
    public var ephemeral: Bool
    public var fullAccess: Bool

    public init(prompt: String, rules: String, threadID: String?, workspace: URL, policy: AgentToolPolicy,
                ephemeral: Bool = false, fullAccess: Bool = false) {
        self.prompt = prompt
        self.rules = rules
        self.threadID = threadID
        self.workspace = workspace
        self.policy = policy
        self.ephemeral = ephemeral
        self.fullAccess = fullAccess
    }

    /// The `-c` overrides for this turn: the switches, the sandbox profile and the rules.
    /// Pure, so it is unit-checked.
    public func configOverrides() -> [String] {
        var overrides = ["approval_policy=\"never\""]
        if !fullAccess {
            overrides.append("default_permissions=\"\(policy.codexProfile)\"")
        }
        overrides += [
            "web_search=\"\(policy.isEnabled(.useWeb) ? "live" : "disabled")\"",
            "developer_instructions=\(AgentSandbox.tomlString(rules))",
            "features.memories=\(policy.isEnabled(.remember))",
            // Tools with no switch in the app are always off.
            "features.multi_agent=false",
            "features.goals=false",
            "features.view_image=false",
            "features.apps=false",
            "features.plugins=false",
            "features.browser_use=false",
            "features.computer_use=false",
            "features.image_generation=false",
            "features.hooks=false",
        ]
        if !policy.codexShellOn {
            overrides += ["features.shell_tool=false", "features.unified_exec=false"]
        }
        return overrides
    }

    /// The command-line arguments. Pure, so it is unit-checked.
    public func cliArguments() -> [String] {
        var arguments = ["exec", "--json", "--skip-git-repo-check", "-C", workspace.path]
        if ephemeral { arguments.append("--ephemeral") }
        if fullAccess { arguments.append("--dangerously-bypass-approvals-and-sandbox") }
        for override in configOverrides() {
            arguments += ["-c", override]
        }
        if let threadID {
            arguments += ["resume", threadID, prompt]
        } else {
            arguments.append(prompt)
        }
        return arguments
    }
}

// MARK: - Output

/// What `codex exec --json` printed, read in one pass.
public struct CodexTurnOutput: Equatable, Sendable {
    /// Codex's answer: its last message.
    public var reply = ""
    public var threadID: String?
    /// Whether `turn.completed` arrived.
    public var sawCompleted = false
    /// Why the turn failed, if it did.
    public var failureMessage: String?
    /// Reasoning items, in order.
    public var reasoningParts: [String] = []
    /// Command steps, in order.
    public var steps: [TurnStep] = []

    /// The reply's trace, with links hidden. `seconds` is filled in by the caller.
    public func trace(seconds: Double = 0) -> GrokTurnTrace {
        let joined = GrokTurnTrace.redactLinks(reasoningParts.joined(separator: "\n\n"))
        let isCut = joined.count > GrokTurnTrace.maxReasoningCharacters
        let kept = isCut ? String(joined.prefix(GrokTurnTrace.maxReasoningCharacters)) : joined
        let redactedSteps = steps.map { step in
            TurnStep(
                label: GrokTurnTrace.redactLinks(step.label),
                outcome: step.outcome,
                detail: step.detail.map(GrokTurnTrace.redactLinks)
            )
        }
        return GrokTurnTrace(reasoning: kept, isReasoningCut: isCut, steps: redactedSteps, seconds: seconds)
    }
}

public enum CodexTurnParser {

    /// Reads the JSON Lines output. Lines that are not JSON are ignored. Pure.
    public static func parse(_ stdout: String) -> CodexTurnOutput {
        var output = CodexTurnOutput()
        var stepIDs: [String?] = []
        var lastError: String?
        var lastMessage: String?

        for line in stdout.split(whereSeparator: \.isNewline) {
            guard let object = jsonObject(line), let type = object["type"] as? String else { continue }
            switch type {
            case "thread.started":
                output.threadID = object["thread_id"] as? String

            case "item.started", "item.completed":
                guard let item = object["item"] as? [String: Any], let itemType = item["type"] as? String else { continue }
                let completed = type == "item.completed"
                let itemID = item["id"] as? String
                switch itemType {
                case "agent_message":
                    if completed, let text = item["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        lastMessage = text
                    }
                case "reasoning":
                    if completed, let text = reasoningText(item), !text.isEmpty {
                        output.reasoningParts.append(text)
                    }
                case "command_execution":
                    let label = commandLabel(item["command"] as? String)
                    if !completed {
                        output.steps.append(TurnStep(label: label))
                        stepIDs.append(itemID)
                    } else {
                        let failed = commandFailed(item)
                        let step = TurnStep(
                            label: label,
                            outcome: failed ? "failed" : "completed",
                            detail: failed ? failureDetail(item) : nil
                        )
                        if let id = itemID, let index = stepIDs.lastIndex(where: { $0 == id }) {
                            output.steps[index] = step
                        } else {
                            output.steps.append(step)
                            stepIDs.append(itemID)
                        }
                    }
                default:
                    break
                }

            case "turn.completed":
                output.sawCompleted = true

            case "turn.failed":
                output.failureMessage = errorMessage(object["error"]) ?? lastError

            case "error":
                // Reconnection notices arrive as errors too, so only keep the newest
                // and use it only if the turn never completes.
                lastError = errorMessage(object) ?? lastError

            default:
                break
            }
        }

        output.reply = (lastMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if output.failureMessage == nil, !output.sawCompleted { output.failureMessage = lastError }
        return output
    }

    /// What a command step is called, with the shell wrapper removed. Pure.
    public static func commandLabel(_ command: String?) -> String {
        guard var text = command?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return "Running a command"
        }
        if let range = text.range(of: #"^(/bin/)?(ba|z)?sh -l?c\s+"#, options: .regularExpression) {
            text.removeSubrange(range)
            if text.count >= 2, let first = text.first, first == "'" || first == "\"", text.last == first {
                text = String(text.dropFirst().dropLast())
            }
        }
        let flat = GrokTurnProgress.redact(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        let cut = flat.count > 90 ? String(flat.prefix(90)) + "\u{2026}" : flat
        return "Running " + cut
    }

    fileprivate static func jsonObject(_ line: Substring) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    fileprivate static func reasoningText(_ item: [String: Any]) -> String? {
        if let text = item["text"] as? String, !text.isEmpty { return text }
        if let summary = item["summary"] as? [[String: Any]] {
            let parts = summary.compactMap { $0["text"] as? String }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }
        if let summary = item["summary"] as? [String], !summary.isEmpty {
            return summary.joined(separator: "\n")
        }
        return nil
    }

    private static func commandFailed(_ item: [String: Any]) -> Bool {
        if let status = item["status"] as? String, status == "failed" || status == "declined" { return true }
        if let code = item["exit_code"] as? Int, code != 0 { return true }
        return false
    }

    private static func failureDetail(_ item: [String: Any]) -> String {
        if let code = item["exit_code"] as? Int {
            return "Exited with code \(code)."
        }
        return "The command did not run."
    }

    private static func errorMessage(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty { return GrokTurnTrace.redactLinks(text) }
        if let dict = value as? [String: Any], let text = dict["message"] as? String, !text.isEmpty {
            return GrokTurnTrace.redactLinks(text)
        }
        return nil
    }
}

// MARK: - Running

/// How a Codex turn ended.
public enum CodexTurnResult: Equatable, Sendable {
    /// `threadID` is nil if Codex did not say which conversation it used.
    case reply(text: String, threadID: String?, trace: GrokTurnTrace)
    /// `mentionsSession` is true when the failure is about the saved conversation.
    case failed(message: String, mentionsSession: Bool)
}

public extension CodexCLI {

    /// Runs one turn to completion. Blocks, so call it off the main thread.
    /// - Parameter onProgress: Called as the turn's output arrives, with what Codex is doing.
    func runTurn(
        _ request: CodexTurnRequest,
        timeout: TimeInterval = 300,
        cancellation: TurnCancellation? = nil,
        onOutput: (([String]) -> Void)? = nil,
        onProgress: ((GrokTurnProgress) -> Void)? = nil
    ) -> CodexTurnResult {
        guard isInstalled else {
            return .failed(message: "The Codex CLI is not installed.", mentionsSession: false)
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
                    for line in lines { CodexTurnParser.applyProgress(line: line, to: &progress) }
                    onProgress(progress)
                }
            } : nil
        )
        return Self.interpret(output, request: request, timeout: timeout)
    }

    /// Turns a finished command into a result. Pure, so it is unit-checked.
    static func interpret(_ output: CommandOutput, request: CodexTurnRequest, timeout: TimeInterval) -> CodexTurnResult {
        if output.timedOut {
            return .failed(message: "Codex took longer than \(Int(timeout / 60)) minutes, so the turn was stopped.", mentionsSession: false)
        }
        let parsed = CodexTurnParser.parse(output.stdout)
        guard parsed.sawCompleted else {
            let detail = parsed.failureMessage.flatMap { GrokTurnParser.safeLine($0) }
                ?? CLIErrorText.reason(in: output.stderr).flatMap { GrokTurnParser.safeLine($0) }
                ?? "exit status \(output.status)"
            let mentionsSession = ((parsed.failureMessage ?? "") + output.stderr).lowercased().contains("session")
            return .failed(message: "Codex did not finish (\(detail)).", mentionsSession: mentionsSession)
        }
        guard !parsed.reply.isEmpty else {
            return .failed(message: "Codex finished without writing a reply.", mentionsSession: false)
        }
        return .reply(text: parsed.reply, threadID: parsed.threadID, trace: parsed.trace())
    }
}

// MARK: - Progress

public extension CodexTurnParser {

    /// Feeds one streamed line into the live view of a turn. Lines that are not JSON are ignored.
    static func applyProgress(line: String, to progress: inout GrokTurnProgress) {
        guard let object = jsonObject(Substring(line)), let type = object["type"] as? String else { return }
        guard type == "item.started" || type == "item.completed",
              let item = object["item"] as? [String: Any],
              let itemType = item["type"] as? String else { return }
        switch (itemType, type) {
        case ("command_execution", "item.started"):
            progress.addStep(activity: commandLabel(item["command"] as? String))
        case ("reasoning", "item.completed"):
            if let text = reasoningText(item) { progress.addReasoning(text) }
        case ("agent_message", "item.completed"):
            progress.markWritingReply()
        default:
            break
        }
    }
}

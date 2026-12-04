//
//  Subagents.swift
//  CommsDeckCore
//
//  An agent can hand a task to a sub-agent, of its own kind or another, and use the
//  answer before it replies. It ends its reply with one block per task:
//
//      [[subagent: codex]]
//      the task
//
//  The app runs those tasks at the same time, each as a fresh one-off turn of that agent,
//  then gives the results back to the caller in the same conversation, and the caller
//  writes its real reply. Nothing a sub-agent says is posted to the feed.
//
//  Rules
//  -----
//  * Both the caller and the sub-agent's agent need the Sub-agents switch on.
//  * A sub-agent gets only the tools both of them have on, never memory, and never
//    sub-agents of its own: one level only. Its turn starts fresh.
//  * It works in an empty folder of its own, `agents/subagent-runs/<runID>/`, removed when
//    it finishes, never in the target agent's workspace, so a caller cannot reach files
//    that were only given to the target (attachments, for example) through it.
//  * Claude Code (`--no-session-persistence`) and Codex (`--ephemeral`) keep no session for
//    it. The Grok CLI has no such option, so Grok keeps its own record of the turn; the
//    app never resumes it.
//  * At most `maxCallsPerTurn` sub-agents per reply, across all rounds.
//  * Each run is recorded in `subagents/<id>.json`, so the sidebar can list it under the
//    agent that started it. Finished runs are kept for a short while, then pruned.
//
//  The CLIs' own sub-agent tools stay off (see `AgentToolPolicy`): going through the app
//  keeps the tool limits, the count, and the sidebar in one place for every agent.
//

import Foundation

// MARK: - Calls in a reply

/// One task handed to a sub-agent.
public struct SubagentCall: Equatable, Sendable {
    public var target: String
    public var task: String

    public init(target: String, task: String) {
        self.target = target
        self.task = task
    }
}

/// What came back from one sub-agent.
public struct SubagentResult: Equatable, Sendable {
    public var call: SubagentCall
    public var text: String
    public var succeeded: Bool

    public init(call: SubagentCall, text: String, succeeded: Bool) {
        self.call = call
        self.text = text
        self.succeeded = succeeded
    }
}

public enum Subagents {

    /// Most sub-agents one reply may start, across all rounds.
    public static let maxCallsPerTurn = 3

    /// A sub-agent's answer longer than this is cut before it goes back to the caller.
    public static let maxResultCharacters = 20_000

    /// Finished runs stay in the sidebar this long.
    public static let finishedRunLifetime: TimeInterval = 10 * 60

    private static let anyTagPattern = #"\[\[\s*(subagent|to)\s*:\s*([A-Za-z0-9_-]+)\s*\]\]"#

    /// Takes the `[[subagent: seat]]` blocks out of `text`. A block runs to the next
    /// `[[subagent: …]]` or `[[to: …]]` tag, so notes to other agents are left in place.
    public static func extract(from text: String) -> (text: String, calls: [SubagentCall]) {
        guard let regex = try? NSRegularExpression(pattern: anyTagPattern, options: [.caseInsensitive]) else {
            return (text, [])
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard matches.contains(where: { ns.substring(with: $0.range(at: 1)).lowercased() == "subagent" }) else {
            return (text, [])
        }
        var kept = ""
        var cursor = 0
        var calls: [SubagentCall] = []
        for (index, match) in matches.enumerated() {
            guard ns.substring(with: match.range(at: 1)).lowercased() == "subagent" else { continue }
            let bodyStart = match.range.location + match.range.length
            let bodyEnd = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            kept += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = bodyEnd
            let seat = ns.substring(with: match.range(at: 2)).lowercased()
            let task = ns.substring(with: NSRange(location: bodyStart, length: bodyEnd - bodyStart))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !task.isEmpty { calls.append(SubagentCall(target: seat, task: task)) }
        }
        kept += ns.substring(from: cursor)
        return (kept.trimmingCharacters(in: .whitespacesAndNewlines), calls)
    }

    /// What a sub-agent may use: what both agents have on, without memory or sub-agents.
    public static func policy(caller: AgentToolPolicy, target: AgentToolPolicy) -> AgentToolPolicy {
        AgentToolPolicy(enabled: caller.enabled.intersection(target.enabled).subtracting([.subagents, .remember]))
            .normalized()
    }

    /// The message that gives the caller its sub-agents' results.
    public static func resultsPrompt(_ results: [SubagentResult], callsLeft: Int) -> String {
        var lines = ["[Comms Deck] Your sub-agents have finished. Their results are below, in the order you asked."]
        lines.append(callsLeft > 0
            ? "Now write your reply. You may start \(callsLeft) more sub-agent\(callsLeft == 1 ? "" : "s") this turn if you really need to."
            : "Now write your reply. You cannot start more sub-agents this turn.")
        lines.append("")
        for (index, result) in results.enumerated() {
            let name = Seats.descriptor(for: result.call.target).displayName
            lines.append("--- Sub-agent \(index + 1): \(name) (`\(result.call.target)`)\(result.succeeded ? "" : ", failed") ---")
            lines.append("Task: \(result.call.task)")
            lines.append("Result:")
            lines.append(result.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Runs the sub-agents a reply asks for, gives the caller the results, and repeats while
    /// the caller asks for more and the limit allows. Returns the caller's final text.
    ///
    /// - Parameters:
    ///   - continueTurn: Sends a message to the caller in the same conversation and returns
    ///     its answer, or `nil` if that failed.
    public static func resolve(
        reply: String,
        caller: String,
        callerPolicy: AgentToolPolicy,
        hub: SubagentHub?,
        continueTurn: (String) -> String?
    ) -> String {
        guard let hub, callerPolicy.isEnabled(.subagents) else { return reply }
        var text = reply
        var used = 0
        while true {
            let extracted = extract(from: text)
            guard !extracted.calls.isEmpty else { return text }
            let room = maxCallsPerTurn - used
            guard room > 0 else {
                return extracted.text + "\n\n[Comms Deck: \(extracted.calls.count) further sub-agent request\(extracted.calls.count == 1 ? " was" : "s were") not run. The limit is \(maxCallsPerTurn) a reply.]"
            }
            let running = Array(extracted.calls.prefix(room))
            var results = hub.run(running, caller: caller, callerPolicy: callerPolicy)
            for skipped in extracted.calls.dropFirst(room) {
                results.append(SubagentResult(call: skipped, text: "Not run: the limit is \(maxCallsPerTurn) sub-agents a reply.", succeeded: false))
            }
            used += running.count
            guard let next = continueTurn(resultsPrompt(results, callsLeft: maxCallsPerTurn - used)) else {
                // The caller could not be asked again: post what it said, with the results attached.
                return [extracted.text, resultsPrompt(results, callsLeft: 0)]
                    .filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
            text = next
        }
    }
}

// MARK: - Running sub-agents

/// An agent that can take a one-off task as a sub-agent. Each dispatcher conforms.
public protocol SubagentExecutor: AnyObject, Sendable {
    var seatID: String { get }
    /// Runs one fresh, one-off turn in `workspace`, an empty folder made for it.
    /// Returns the answer, or why there is none.
    func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL) -> Result<String, SubagentFailure>
}

/// Why a sub-agent produced no answer.
public struct SubagentFailure: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// Knows every agent that can run as a sub-agent, and runs a batch of tasks at once.
public final class SubagentHub: @unchecked Sendable {

    private let root: URL
    private let lock = NSLock()
    private var executors: [String: SubagentExecutor] = [:]

    public init(root: URL) {
        self.root = root
    }

    public func register(_ executor: SubagentExecutor) {
        lock.lock(); defer { lock.unlock() }
        executors[executor.seatID] = executor
    }

    private func executor(for seat: String) -> SubagentExecutor? {
        lock.lock(); defer { lock.unlock() }
        return executors[seat]
    }

    /// The empty folder one sub-agent run works in. Removed when the run ends.
    public static func scratchFolder(root: URL, runID: String) -> URL {
        root.appendingPathComponent("agents/subagent-runs", isDirectory: true)
            .appendingPathComponent(runID, isDirectory: true)
    }

    /// Runs `calls` at the same time and returns their results in the same order.
    public func run(_ calls: [SubagentCall], caller: String, callerPolicy: AgentToolPolicy) -> [SubagentResult] {
        let store = SubagentRunStore(root: root)
        let tools = AgentToolStore(root: root)
        var results = [SubagentResult?](repeating: nil, count: calls.count)
        let resultsLock = NSLock()
        let group = DispatchGroup()

        for (index, call) in calls.enumerated() {
            let record = { (result: SubagentResult) in
                resultsLock.lock(); results[index] = result; resultsLock.unlock()
            }
            guard let executor = executor(for: call.target) else {
                record(SubagentResult(call: call, text: "There is no agent `\(call.target)` that can run as a sub-agent.", succeeded: false))
                continue
            }
            let targetPolicy = tools.load(seat: call.target)
            guard targetPolicy.isEnabled(.subagents) else {
                let name = Seats.descriptor(for: call.target).displayName
                record(SubagentResult(call: call, text: "Not run: \(name) has the Sub-agents switch off. The owner can turn it on in Accounts.", succeeded: false))
                continue
            }
            let policy = Subagents.policy(caller: callerPolicy, target: targetPolicy)
            var run = store.start(parent: caller, target: call.target, task: call.task)
            let scratch = Self.scratchFolder(root: root, runID: run.id)
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    try? FileManager.default.removeItem(at: scratch)
                    group.leave()
                }
                try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let outcome = executor.runSubagentTurn(task: call.task, caller: caller, policy: policy, workspace: scratch)
                switch outcome {
                case .success(let text):
                    let cut = text.count > Subagents.maxResultCharacters
                        ? String(text.prefix(Subagents.maxResultCharacters)) + "\n[Result cut: it was longer than \(Subagents.maxResultCharacters) characters.]"
                        : text
                    record(SubagentResult(call: call, text: cut, succeeded: true))
                    run.finish(succeeded: true, summary: text)
                case .failure(let failure):
                    record(SubagentResult(call: call, text: "Failed: \(failure.message)", succeeded: false))
                    run.finish(succeeded: false, summary: failure.message)
                }
                store.save(run)
            }
        }
        group.wait()
        return results.enumerated().map { index, result in
            result ?? SubagentResult(call: calls[index], text: "No result.", succeeded: false)
        }
    }
}

// MARK: - Run records

/// One sub-agent run, for the sidebar.
public struct SubagentRun: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case running, succeeded, failed
    }

    public let id: String
    public let parent: String
    public let target: String
    public let task: String
    public var status: Status
    public let started: TimeInterval
    public var finished: TimeInterval?
    /// The first line of the answer or the failure, shortened.
    public var summary: String?

    public init(id: String, parent: String, target: String, task: String, status: Status,
                started: TimeInterval, finished: TimeInterval? = nil, summary: String? = nil) {
        self.id = id
        self.parent = parent
        self.target = target
        self.task = task
        self.status = status
        self.started = started
        self.finished = finished
        self.summary = summary
    }

    mutating func finish(succeeded: Bool, summary text: String, now: Date = Date()) {
        status = succeeded ? .succeeded : .failed
        finished = now.timeIntervalSince1970
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        summary = line.count > 160 ? String(line.prefix(160)) + "…" : line
    }
}

/// Run records in `subagents/` under the app folder. Listed in `AgentSandbox.protectedAppFolders`
/// and `AppReset.removedItems`.
public struct SubagentRunStore: Sendable {

    public static let folderName = "subagents"

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    private var folder: URL {
        root.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    /// Records a run that is starting, and returns it.
    public func start(parent: String, target: String, task: String, now: Date = Date()) -> SubagentRun {
        let firstLine = task.split(whereSeparator: \.isNewline).first.map(String.init) ?? task
        let run = SubagentRun(
            id: Mailbox.makeID(now: now),
            parent: parent,
            target: target,
            task: firstLine.count > 160 ? String(firstLine.prefix(160)) + "…" : firstLine,
            status: .running,
            started: now.timeIntervalSince1970
        )
        save(run)
        return run
    }

    public func save(_ run: SubagentRun) {
        guard TurnTraceStore.isSafeNoteID(run.id) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try? encoder.encode(run).write(to: folder.appendingPathComponent("\(run.id).json"), options: .atomic)
    }

    /// Runs to show, oldest first: running ones, and finished ones younger than `finishedRunLifetime`.
    /// Older finished runs are removed. A run still marked running long after any turn could
    /// last (the app quit during it) is shown as failed and then pruned like the others.
    public func visibleRuns(now: Date = Date(), staleAfter: TimeInterval = 2 * 60 * 60) -> [SubagentRun] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        let nowValue = now.timeIntervalSince1970
        var runs: [SubagentRun] = []
        for file in files where file.pathExtension == "json" {
            guard TurnTraceStore.isSafeNoteID(file.deletingPathExtension().lastPathComponent),
                  let data = try? Data(contentsOf: file),
                  var run = try? decoder.decode(SubagentRun.self, from: data) else { continue }
            if run.status == .running, nowValue - run.started > staleAfter {
                run.status = .failed
                run.finished = nowValue   // shown as failed for a while, then pruned
                run.summary = "Stopped before it finished."
                save(run)
            }
            if let finished = run.finished, nowValue - finished > Subagents.finishedRunLifetime {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            runs.append(run)
        }
        return runs.sorted { $0.id < $1.id }
    }
}

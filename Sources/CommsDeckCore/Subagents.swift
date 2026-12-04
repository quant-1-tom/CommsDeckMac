//
//  Subagents.swift
//  CommsDeckCore
//
//  An agent can start sub-agents, of its own kind or another, that work in the background
//  and stay open until they are closed. The agent that started them stays free for notes.
//
//  An agent writes, on a line of its own at the end of its reply:
//
//      [[subagent: codex as Audit turns 8]]    start Codex as a sub-agent named Audit, with 8 turns
//      the task
//
//      [[subagent: Audit]]                     give Audit more work (it remembers its earlier tasks)
//      the follow-up
//
//      [[subagent: Audit turns 12]]            change Audit's turn budget (a task under it is optional)
//
//      [[close: Audit]]                        close Audit
//
//  A tag counts only at the start of a line and outside ``` code blocks, so an example
//  written in a sentence or a code sample is never run.
//
//  When a sub-agent finishes a task, its result waits for the agent that started it and
//  wakes it; that agent then answers whoever its sub-agent was working for.
//
//  Rules
//  -----
//  * Both agents need the Sub-agents switch on, checked again before every turn.
//  * A sub-agent gets only the tools both agents have on, never memory, never sub-agents of
//    its own. It works in its own folder, `agents/subagent-runs/<id>/`, never the target
//    agent's workspace, and keeps its own conversation so follow-ups have context.
//  * Each sub-agent has a turn budget: `defaultTurns`, which its creator may set anywhere
//    from 1 to `maxTurns`. A task is refused once the budget is used. At most `maxOpen` open
//    sub-agents per agent. So, without the owner, an agent's sub-agents can run at most
//    `maxOpen * maxTurns` turns.
//  * Names are one word, unique among the agent's open sub-agents, and never a seat id.
//  * Closing (by the owner in the sidebar, or by its creator) removes the record, its
//    transcript, its folder and any result still waiting. A result that arrives after
//    closing is dropped. The CLI may keep its own log of the conversation.
//
//  Everything is kept in `subagents/` (blocked for agents, cleared by Start over).
//

import Foundation

// MARK: - Commands in a reply

/// One instruction about sub-agents, taken out of a reply.
public enum SubagentCommand: Equatable, Sendable {
    /// Start `target` as a new sub-agent called `name` (or a name made from the task).
    case start(target: String, name: String?, turns: Int?, task: String)
    /// Give the sub-agent `name` a task, a new budget, or both.
    case message(name: String, turns: Int?, task: String?)
    /// Close the sub-agent `name`.
    case close(name: String)
}

public enum Subagents {

    /// Turns a new sub-agent gets unless its creator says otherwise.
    public static let defaultTurns = 5
    /// The most turns a creator can give one sub-agent.
    public static let maxTurns = 30
    /// Most open sub-agents one agent can have.
    public static let maxOpen = 5
    /// A sub-agent's answer longer than this is cut before it goes back to its creator.
    public static let maxResultCharacters = 20_000
    /// The agents that can work as sub-agents, for any creator, its own kind included.
    public static let kinds = ["claude", "codex", "grok"]

    private static let tagPattern = #"\[\[\s*(subagent|close|to)\s*:\s*([^\]\n]*?)\s*\]\]"#

    /// Where tags may start: at the start of a line (after spaces), outside ``` blocks.
    /// Used for sub-agent tags here and for notes to agents in `AgentNotes`.
    public static func tagMatches(_ regex: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
        let ns = text as NSString
        var fenced: [NSRange] = []
        var openFence: Int?
        var lineStart = 0
        while lineStart < ns.length {
            let line = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            if ns.substring(with: line).trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if let start = openFence {
                    fenced.append(NSRange(location: start, length: NSMaxRange(line) - start))
                    openFence = nil
                } else {
                    openFence = line.location
                }
            }
            lineStart = NSMaxRange(line)
        }
        if let start = openFence { fenced.append(NSRange(location: start, length: ns.length - start)) }

        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).filter { match in
            if fenced.contains(where: { NSLocationInRange(match.range.location, $0) }) { return false }
            let line = ns.lineRange(for: NSRange(location: match.range.location, length: 0))
            let before = ns.substring(with: NSRange(location: line.location, length: match.range.location - line.location))
            return before.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    /// Takes the sub-agent and close blocks out of `text`. A block runs to the next tag of
    /// any kind, so notes to other agents (`[[to: …]]`) are left in place.
    public static func extract(from text: String) -> (text: String, commands: [SubagentCommand], problems: [String]) {
        guard let regex = try? NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive]) else {
            return (text, [], [])
        }
        let ns = text as NSString
        let matches = tagMatches(regex, in: text)
        var kept = ""
        var cursor = 0
        var commands: [SubagentCommand] = []
        var problems: [String] = []
        for (index, match) in matches.enumerated() {
            let kind = ns.substring(with: match.range(at: 1)).lowercased()
            guard kind != "to" else { continue }
            let bodyStart = NSMaxRange(match.range)
            let bodyEnd = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            kept += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = bodyEnd
            let header = ns.substring(with: match.range(at: 2))
            let body = ns.substring(with: NSRange(location: bodyStart, length: bodyEnd - bodyStart))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let command = parse(kind: kind, header: header, body: body) {
                commands.append(command)
            } else {
                problems.append("Could not read “[[\(kind): \(header)]]”.")
            }
        }
        kept += ns.substring(from: cursor)
        return (kept.trimmingCharacters(in: .whitespacesAndNewlines), commands, problems)
    }

    /// Reads one tag: `codex as Audit turns 8`, `Audit`, `Audit turns 12`, or a close.
    static func parse(kind: String, header: String, body: String) -> SubagentCommand? {
        let words = header.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return nil }
        if kind == "close" {
            return words.count == 1 ? .close(name: first) : nil
        }
        var name: String?
        var turns: Int?
        var index = 1
        while index < words.count {
            let word = words[index].lowercased()
            guard index + 1 < words.count else { return nil }
            if word == "as" {
                name = words[index + 1]
            } else if word == "turns", let value = Int(words[index + 1]) {
                turns = value
            } else {
                return nil
            }
            index += 2
        }
        let task = body.isEmpty ? nil : body
        if Seats.known.contains(first.lowercased()) && first.lowercased() != Seats.owner {
            guard let task else { return nil }
            return .start(target: first.lowercased(), name: name, turns: turns, task: task)
        }
        guard name == nil, task != nil || turns != nil else { return nil }
        return .message(name: first, turns: turns, task: task)
    }

    /// What a sub-agent may use: what both agents have on, without memory or sub-agents.
    public static func policy(caller: AgentToolPolicy, target: AgentToolPolicy) -> AgentToolPolicy {
        AgentToolPolicy(enabled: caller.enabled.intersection(target.enabled).subtracting([.subagents, .remember]))
            .normalized()
    }

    /// A one-word name: letters and digits, starting with a letter, at most 20 characters.
    public static func isValidName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, CharacterSet.letters.contains(first), name.count <= 20 else { return false }
        return name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
            && !Seats.known.contains(name.lowercased())
    }

    /// A name made from the task's first long word, for a creator that gave none.
    static func suggestedName(for task: String) -> String {
        let word = task.split(whereSeparator: { !$0.isLetter }).first { $0.count >= 4 }.map(String.init) ?? "Helper"
        let trimmed = String(word.prefix(20))
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst().lowercased()
    }
}

// MARK: - Running sub-agents

/// What one sub-agent turn produced.
public struct SubagentTurnOutput: Equatable, Sendable {
    public var text: String
    /// The conversation to continue next time.
    public var sessionID: String?
    public init(text: String, sessionID: String?) {
        self.text = text
        self.sessionID = sessionID
    }
}

/// Why a sub-agent produced no answer.
public struct SubagentFailure: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// An agent that can work as a sub-agent. Each dispatcher conforms.
public protocol SubagentExecutor: AnyObject, Sendable {
    var seatID: String { get }
    /// One turn in `workspace`, continuing `sessionID` when given.
    func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL,
                         sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure>
}

/// Starts, runs, and closes sub-agents for every agent.
public final class SubagentHub: @unchecked Sendable {

    public let store: SubagentStore
    private let root: URL
    private let lock = NSLock()
    private var executors: [String: SubagentExecutor] = [:]
    /// Runs the work. Tests pass one that runs at once.
    private let schedule: (@escaping () -> Void) -> Void

    public init(root: URL, schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.global(qos: .userInitiated).async(execute: $0) }) {
        self.root = root
        self.store = SubagentStore(root: root)
        self.schedule = schedule
    }

    public func register(_ executor: SubagentExecutor) {
        lock.lock(); defer { lock.unlock() }
        executors[executor.seatID] = executor
    }

    /// Seats with a registered executor, in alphabetical order.
    public var registeredSeats: [String] {
        lock.lock(); defer { lock.unlock() }
        return executors.keys.sorted()
    }

    private func executor(for seat: String) -> SubagentExecutor? {
        lock.lock(); defer { lock.unlock() }
        return executors[seat]
    }

    /// Takes the sub-agent blocks out of a reply and acts on them. Returns the reply without
    /// them, plus one line per thing that could not be done, for the reply. `hops` is the
    /// hop count of the note being answered, carried to the reply a result leads to.
    public func handle(reply: String, caller: String, callerPolicy: AgentToolPolicy, replyTo: String, hops: Int = 0) -> (text: String, notices: [String]) {
        let extracted = Subagents.extract(from: reply)
        guard !extracted.commands.isEmpty || !extracted.problems.isEmpty else { return (reply, []) }
        guard callerPolicy.isEnabled(.subagents) else {
            return (extracted.text, ["Sub-agents are off for \(Seats.descriptor(for: caller).displayName), so nothing was started."])
        }
        var notices = extracted.problems
        for command in extracted.commands {
            if let problem = apply(command, caller: caller, replyTo: replyTo, hops: hops) { notices.append(problem) }
        }
        return (extracted.text, notices)
    }

    /// Acts on one command. Every check and change to the record happens in one locked step
    /// in the store, so a close from the sidebar cannot interleave with it.
    func apply(_ command: SubagentCommand, caller: String, replyTo: String, hops: Int) -> String? {
        switch command {
        case .start(let target, let name, let turns, let task):
            guard executor(for: target) != nil else { return "There is no agent “\(target)” that can work as a sub-agent." }
            switch store.create(parent: caller, target: target, name: name, fallbackName: Subagents.suggestedName(for: task),
                                turns: turns, task: task, replyTo: replyTo, hops: hops) {
            case .failure(let failure): return failure.message
            case .success(let accepted): launch(accepted); return nil
            }
        case .message(let name, let turns, let task):
            switch store.accept(parent: caller, name: name, turns: turns, task: task, replyTo: replyTo, hops: hops) {
            case .failure(let failure): return failure.message
            case .success(let accepted): if let accepted { launch(accepted) }; return nil
            }
        case .close(let name):
            return store.close(parent: caller, name: name) ? nil : "You have no open sub-agent called \(name)."
        }
    }

    /// Runs an accepted task in the background. Nothing runs if the sub-agent was closed, or
    /// given another task, before the work starts; the result is kept only if it is still current.
    private func launch(_ accepted: AcceptedTask) {
        let agent = accepted.agent
        guard let executor = executor(for: agent.target) else {
            store.finish(id: agent.id, token: accepted.token, task: accepted.task,
                         outcome: .failure(SubagentFailure("\(Seats.descriptor(for: agent.target).displayName) is not available.")))
            return
        }
        schedule { [store, root] in
            guard store.isCurrent(id: agent.id, token: accepted.token) else { return }
            let tools = AgentToolStore(root: root)
            let callerPolicy = tools.load(seat: agent.parent)
            let targetPolicy = tools.load(seat: agent.target)
            let outcome: Result<SubagentTurnOutput, SubagentFailure>
            if !callerPolicy.isEnabled(.subagents) || !targetPolicy.isEnabled(.subagents) {
                let off = callerPolicy.isEnabled(.subagents) ? agent.target : agent.parent
                outcome = .failure(SubagentFailure("\(Seats.descriptor(for: off).displayName) has the Sub-agents switch off."))
            } else {
                let folder = store.workFolder(id: agent.id)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                outcome = executor.runSubagentTurn(
                    task: accepted.task, caller: agent.parent,
                    policy: Subagents.policy(caller: callerPolicy, target: targetPolicy),
                    workspace: folder, sessionID: agent.sessionID
                )
            }
            store.finish(id: agent.id, token: accepted.token, task: accepted.task, outcome: outcome)
        }
    }

    /// Acts on the sub-agent blocks in an agent's reply, and returns the text to post: the
    /// reply without the blocks, with anything that could not be done noted at the end.
    public static func reply(_ text: String, hub: SubagentHub?, caller: String, callerPolicy: AgentToolPolicy,
                             replyTo: String, hops: Int = 0) -> String {
        guard let hub else { return text }
        let handled = hub.handle(reply: text, caller: caller, callerPolicy: callerPolicy, replyTo: replyTo, hops: hops)
        guard !handled.notices.isEmpty else { return handled.text }
        let notice = "[Comms Deck: " + handled.notices.joined(separator: " ") + "]"
        return handled.text.isEmpty ? notice : handled.text + "\n\n" + notice
    }

    /// Closes a sub-agent, for the owner's ✕ in the sidebar.
    public func close(id: String) {
        store.close(id: id)
    }
}

// MARK: - Results for the creator

/// A batch of results an agent is answering in one turn. All are for the same recipient.
/// Acknowledge it once the reply is posted; until then the results stay on disk.
public struct SubagentResultBatch: Sendable {
    public let parent: String
    public let results: [SubagentResult]
    let files: [URL]

    public var isEmpty: Bool { results.isEmpty }
    /// Who the answer goes to.
    public var replyTo: String? { results.first?.replyTo }
    /// The hop count to answer with, as if the original note were being answered.
    public var hops: Int { results.map(\.hops).max() ?? 0 }
}

extension SubagentHub {
    /// The results to answer now: those for `recipient` when a note from them is being
    /// answered anyway, otherwise those for whoever the oldest waiting result is for.
    /// Results for anyone else wait for their own turn.
    public func batch(for parent: String, answering recipient: String?) -> SubagentResultBatch {
        store.batch(for: parent, answering: recipient)
    }

    /// The reply was posted: the batch's results are done.
    public func acknowledge(_ batch: SubagentResultBatch) {
        store.acknowledge(batch)
    }

    /// The turn failed. The results stay for another try, up to `SubagentStore.maxAttempts`;
    /// those that ran out are removed and returned, so the caller can say they were lost.
    @discardableResult
    public func turnFailed(_ batch: SubagentResultBatch) -> [SubagentResult] {
        store.recordFailure(batch)
    }

    /// What an agent answers in one turn: who to, which results, and the hop count to use.
    public struct Turn: Sendable {
        public let target: String
        public let batch: SubagentResultBatch
        public let hops: Int
        public var results: [SubagentResult] { batch.results }
    }

    /// Picks the recipient and the results for a turn. Notes being answered decide the
    /// recipient, and only results for that recipient join them; with no notes, the oldest
    /// waiting result decides. Nil when there is nobody to answer.
    public static func turn(notes: [Note], seat: String, hub: SubagentHub?) -> Turn? {
        let noteTarget = AgentBriefing.replyTarget(for: notes, excluding: seat)
        let batch = hub?.batch(for: seat, answering: noteTarget) ?? SubagentResultBatch(parent: seat, results: [], files: [])
        guard let target = noteTarget ?? batch.replyTo else { return nil }
        let noteHops = notes.isEmpty ? 0 : AgentNotes.incomingHops(in: notes, excluding: seat)
        return Turn(target: target, batch: batch, hops: batch.isEmpty ? noteHops : max(noteHops, batch.hops))
    }

    /// After a failed turn: keeps the results for another try and returns the notice to send
    /// the recipient, or nil when there is nothing to say (no notes, nothing lost yet).
    public static func failureNotice(agentName: String, message: String, notes: [Note], turn: Turn, hub: SubagentHub?) -> String? {
        let lost = hub?.turnFailed(turn.batch) ?? []
        var parts: [String] = []
        if !notes.isEmpty {
            parts.append("Your note reached \(agentName), but \(agentName) could not answer it. \(message)")
        }
        if !lost.isEmpty {
            let names = lost.map(\.name).joined(separator: ", ")
            parts.append("Results from \(agentName)’s sub-agents (\(names)) were dropped after \(SubagentStore.maxAttempts) failed tries.")
        }
        return parts.isEmpty ? nil : "[Comms Deck] " + parts.joined(separator: " ")
    }
}

// MARK: - Records

/// One open sub-agent.
public struct Subagent: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case working, idle, failed
    }

    public let id: String
    /// The agent that started it.
    public let parent: String
    /// Which agent it is.
    public let target: String
    /// Its one-word name, unique among the parent's open sub-agents.
    public let name: String
    public var status: Status
    public var turnLimit: Int
    public var turnsUsed: Int
    /// The conversation it continues.
    public var sessionID: String?
    /// Who the parent answers when a result arrives (whoever asked for the current work).
    public var replyTo: String
    /// The hop count of the note that asked for the current work.
    public var hops: Int
    public var currentTask: String?
    /// Identifies the task in progress, so a stale run cannot record a result.
    public var token: String?
    public let created: TimeInterval
    /// When the current task was accepted, in seconds since 1970.
    public var started: TimeInterval?

    public var turnsLeft: Int { max(turnLimit - turnsUsed, 0) }
}

/// A task accepted for a sub-agent, ready to run.
struct AcceptedTask {
    let agent: Subagent
    let task: String
    let token: String
}

/// One task and its result, for the transcript.
public struct SubagentExchange: Codable, Equatable, Sendable {
    public let task: String
    public let result: String
    public let succeeded: Bool
    public let time: TimeInterval
}

/// A finished task waiting for the parent.
public struct SubagentResult: Codable, Equatable, Sendable {
    public let subagentID: String
    public let name: String
    public let target: String
    public let task: String
    public let result: String
    public let succeeded: Bool
    public let turnsLeft: Int
    public let turnLimit: Int
    public let replyTo: String
    public let hops: Int
    /// Turns of the parent that failed while answering it.
    public var attempts: Int
}

/// Sub-agents on disk, under `subagents/` in the app folder. Every change goes through one
/// lock, so starting a task, recording a result and closing never interleave.
public struct SubagentStore: Sendable {

    public static let folderName = "subagents"
    /// A result is given up after the parent fails to answer it this many times.
    public static let maxAttempts = 3
    private static let lock = NSLock()

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    private var folder: URL { root.appendingPathComponent(Self.folderName, isDirectory: true) }
    private var agentsFolder: URL { folder.appendingPathComponent("open", isDirectory: true) }
    private func recordFile(_ id: String) -> URL { agentsFolder.appendingPathComponent("\(id).json") }
    private func transcriptFile(_ id: String) -> URL { agentsFolder.appendingPathComponent("\(id).transcript.json") }
    private func resultsFolder(_ parent: String) -> URL {
        folder.appendingPathComponent("results", isDirectory: true).appendingPathComponent(parent, isDirectory: true)
    }

    /// The folder a sub-agent works in. Removed when it closes.
    public func workFolder(id: String) -> URL {
        root.appendingPathComponent("agents/subagent-runs", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }

    // MARK: Reading

    /// Every open sub-agent, oldest first.
    public func all() -> [Subagent] {
        let files = (try? FileManager.default.contentsOfDirectory(at: agentsFolder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".transcript.json") }
            .compactMap { try? decoder.decode(Subagent.self, from: Data(contentsOf: $0)) }
            .sorted { $0.id < $1.id }
    }

    public func open(parent: String) -> [Subagent] {
        all().filter { $0.parent == parent }
    }

    public func find(parent: String, name: String) -> Subagent? {
        open(parent: parent).first { $0.name.lowercased() == name.lowercased() }
    }

    public func get(id: String) -> Subagent? {
        guard TurnTraceStore.isSafeNoteID(id), let data = try? Data(contentsOf: recordFile(id)) else { return nil }
        return try? JSONDecoder().decode(Subagent.self, from: data)
    }

    public func transcript(id: String) -> [SubagentExchange] {
        guard TurnTraceStore.isSafeNoteID(id), let data = try? Data(contentsOf: transcriptFile(id)) else { return [] }
        return (try? JSONDecoder().decode([SubagentExchange].self, from: data)) ?? []
    }

    /// Whether results are waiting for `parent`.
    public func hasResults(for parent: String) -> Bool {
        !resultFiles(parent).isEmpty
    }

    /// Whether `token` is still the task in progress for `id`.
    func isCurrent(id: String, token: String) -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let agent = get(id: id) else { return false }
        return agent.status == .working && agent.token == token
    }

    // MARK: Starting and giving work

    /// Creates a sub-agent and accepts its first task, in one locked step.
    func create(parent: String, target: String, name: String?, fallbackName: String, turns: Int?, task: String,
                replyTo: String, hops: Int, now: Date = Date()) -> Result<AcceptedTask, SubagentFailure> {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let open = open(parent: parent)
        guard open.count < Subagents.maxOpen else {
            return .failure(SubagentFailure("Not started: \(Subagents.maxOpen) sub-agents are already open. Close one first."))
        }
        let taken = Set(open.map { $0.name.lowercased() })
        var chosen = name ?? fallbackName
        guard Subagents.isValidName(chosen) else {
            return .failure(SubagentFailure("Not started: “\(chosen)” is not a one-word name (letters and digits, not a seat id)."))
        }
        if name != nil {
            if taken.contains(chosen.lowercased()) {
                return .failure(SubagentFailure("Not started: you already have a sub-agent called \(chosen)."))
            }
        } else {
            var counter = 2
            let base = chosen
            while taken.contains(chosen.lowercased()) { chosen = "\(base)\(counter)"; counter += 1 }
        }
        let token = UUID().uuidString
        let agent = Subagent(
            id: Mailbox.makeID(now: now), parent: parent, target: target, name: chosen, status: .working,
            turnLimit: min(max(turns ?? Subagents.defaultTurns, 1), Subagents.maxTurns), turnsUsed: 1,
            sessionID: nil, replyTo: replyTo, hops: hops, currentTask: task, token: token,
            created: now.timeIntervalSince1970, started: now.timeIntervalSince1970
        )
        write(agent)
        return .success(AcceptedTask(agent: agent, task: task, token: token))
    }

    /// Changes a sub-agent's budget and/or accepts a task for it, in one locked step.
    /// Returns nil when there was only a budget change.
    func accept(parent: String, name: String, turns: Int?, task: String?, replyTo: String, hops: Int) -> Result<AcceptedTask?, SubagentFailure> {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard var agent = find(parent: parent, name: name) else {
            return .failure(SubagentFailure("You have no open sub-agent called \(name)."))
        }
        if let turns {
            agent.turnLimit = min(max(turns, agent.turnsUsed, 1), Subagents.maxTurns)
        }
        guard let task else {
            write(agent)
            return .success(nil)
        }
        guard agent.status != .working else {
            write(agent)
            return .failure(SubagentFailure("\(agent.name) is still working. Wait for its result."))
        }
        guard agent.turnsUsed < agent.turnLimit else {
            write(agent)
            return .failure(SubagentFailure("\(agent.name) has used all \(agent.turnLimit) turns. Raise its budget (up to \(Subagents.maxTurns)) or close it."))
        }
        let token = UUID().uuidString
        agent.status = .working
        agent.turnsUsed += 1
        agent.currentTask = task
        agent.started = Date().timeIntervalSince1970
        agent.replyTo = replyTo
        agent.hops = hops
        agent.token = token
        write(agent)
        return .success(AcceptedTask(agent: agent, task: task, token: token))
    }

    private func write(_ agent: Subagent) {
        guard TurnTraceStore.isSafeNoteID(agent.id) else { return }
        try? FileManager.default.createDirectory(at: agentsFolder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(agent).write(to: recordFile(agent.id), options: .atomic)
    }

    // MARK: Finishing

    /// Records a finished task: first the result for the parent, then the transcript, then
    /// the record. Does nothing if the sub-agent was closed or the task is no longer current.
    func finish(id: String, token: String, task: String, outcome: Result<SubagentTurnOutput, SubagentFailure>, now: Date = Date()) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard var agent = get(id: id), agent.status == .working, agent.token == token else { return }
        let text: String
        let succeeded: Bool
        switch outcome {
        case .success(let output):
            text = output.text.count > Subagents.maxResultCharacters
                ? String(output.text.prefix(Subagents.maxResultCharacters)) + "\n[Result cut: it was longer than \(Subagents.maxResultCharacters) characters.]"
                : output.text
            succeeded = true
            if let session = output.sessionID { agent.sessionID = session }
        case .failure(let failure):
            text = "Failed: \(failure.message)"
            succeeded = false
        }

        let result = SubagentResult(
            subagentID: id, name: agent.name, target: agent.target, task: task, result: text, succeeded: succeeded,
            turnsLeft: agent.turnsLeft, turnLimit: agent.turnLimit, replyTo: agent.replyTo, hops: agent.hops, attempts: 0
        )
        let results = resultsFolder(agent.parent)
        try? FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        try? JSONEncoder().encode(result).write(to: results.appendingPathComponent("\(Mailbox.makeID(now: now)).json"), options: .atomic)

        var exchanges = transcript(id: id)
        exchanges.append(SubagentExchange(task: task, result: text, succeeded: succeeded, time: now.timeIntervalSince1970))
        try? JSONEncoder().encode(exchanges).write(to: transcriptFile(id), options: .atomic)

        agent.status = succeeded ? .idle : .failed
        agent.currentTask = nil
        agent.started = nil
        agent.token = nil
        write(agent)
    }

    // MARK: Results

    func batch(for parent: String, answering recipient: String?) -> SubagentResultBatch {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let decoder = JSONDecoder()
        let waiting = resultFiles(parent).compactMap { file -> (URL, SubagentResult)? in
            guard let data = try? Data(contentsOf: file), let result = try? decoder.decode(SubagentResult.self, from: data) else { return nil }
            return (file, result)
        }
        guard let recipient = recipient ?? waiting.first?.1.replyTo else {
            return SubagentResultBatch(parent: parent, results: [], files: [])
        }
        let chosen = waiting.filter { $0.1.replyTo == recipient }
        return SubagentResultBatch(parent: parent, results: chosen.map(\.1), files: chosen.map(\.0))
    }

    func acknowledge(_ batch: SubagentResultBatch) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        for file in batch.files { try? FileManager.default.removeItem(at: file) }
    }

    func recordFailure(_ batch: SubagentResultBatch) -> [SubagentResult] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var dropped: [SubagentResult] = []
        for (file, result) in zip(batch.files, batch.results) {
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            var updated = result
            updated.attempts += 1
            if updated.attempts >= Self.maxAttempts {
                try? FileManager.default.removeItem(at: file)
                dropped.append(updated)
            } else {
                try? JSONEncoder().encode(updated).write(to: file, options: .atomic)
            }
        }
        return dropped
    }

    // MARK: Closing

    /// Closes the parent's sub-agent called `name`. Returns whether there was one.
    func close(parent: String, name: String) -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let agent = find(parent: parent, name: name) else { return false }
        remove(agent)
        return true
    }

    /// Closes a sub-agent: its record, transcript, folder and waiting results.
    func close(id: String) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let agent = get(id: id) else { return }
        remove(agent)
    }

    private func remove(_ agent: Subagent) {
        try? FileManager.default.removeItem(at: recordFile(agent.id))
        try? FileManager.default.removeItem(at: transcriptFile(agent.id))
        try? FileManager.default.removeItem(at: workFolder(id: agent.id))
        for file in resultFiles(agent.parent) {
            if let data = try? Data(contentsOf: file),
               let result = try? JSONDecoder().decode(SubagentResult.self, from: data),
               result.subagentID == agent.id {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// A sub-agent left working when the app quit is marked failed, so it can be used again.
    public func recoverInterrupted() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        for var agent in all() where agent.status == .working {
            agent.status = .failed
            agent.currentTask = nil
            agent.started = nil
            agent.token = nil
            write(agent)
        }
    }

    private func resultFiles(_ parent: String) -> [URL] {
        guard AgentToolStore.isSafeSeatID(parent) else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: resultsFolder(parent), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

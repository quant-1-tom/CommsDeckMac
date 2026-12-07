//
//  Subagents.swift
//  CommsDeckCore
//
//  An agent can start sub-agents, of its own kind or another, that work in the background.
//  The agent that started them stays free for notes. A live agent stays while it is working,
//  failed, pinned, or blocked on a child that is. Once it is idle and clear of unfinished
//  work, it leaves the live crew 60 seconds later. Close is separate and deletes its history.
//
//  An agent writes, on a line of its own at the end of its reply:
//
//      [[subagent: codex as Audit]]            start Codex as a sub-agent named Audit
//      the task
//
//      [[subagent: Audit]]                     give Audit more work (it remembers its earlier tasks)
//      the follow-up
//
//      [[close: Audit]]                        close Audit
//
//  A tag counts only at the start of a line and outside ``` code blocks, so an example
//  written in a sentence or a code sample is never run.
//
//  The tree
//  --------
//  Sub-agents hang off the pilot role, not a seat:
//  * Orbitals (level 1, `parent = "pilot"`) are started by whichever seat is pilot. Their
//    results wait in `results/pilot/` for the pilot's next turn.
//  * Suborbitals (level 2, `parent = "sub:<orbitalID>"`) are started by an orbital, with plain
//    names. Suborbitals cannot start agents. Their results wait in `results/sub-<orbitalID>/`.
//  * An orbital that starts suborbitals records an interim result (it does not wake the
//    pilot). Once it is free and none of its suborbitals is working, `pump` wakes it once with
//    their results.
//  * The pilot can close a suborbital by path (Audit/Lint). Work goes through its orbital.
//  * Open-agent limits come from the owner's OrbitBudget.
//
//  Legacy: records whose `parent` is a seat id behave as before (results to that seat, which
//  answers whoever asked) until `SubagentStore.migrateLegacy()` turns them into orbitals.
//
//  Rules
//  -----
//  * Both agents need the Sub-agents switch on, checked again before every turn.
//  * A sub-agent gets only the tools both agents have on, never memory, never sub-agents of
//    its own. It works in its own folder, `agents/subagent-runs/<id>/`, never the target
//    agent's workspace, and keeps its own conversation so follow-ups have context.
//  * At most maxOpen legacy sub-agents may be open per agent.
//  * Names are one word, unique among the agent's open sub-agents, and never a seat id.
//  * Closing (by the owner in the sidebar, or by its creator) removes the record, its
//    transcript, its folder and any result still waiting, pinned or not. A result that
//    arrives after closing is dropped. Expiry does not do that: the retired record, its
//    transcript, its latest and last successful outcomes, and its work folder stay.
//  * Pinning is stored on the record, so it survives restart and a pilot handover.
//
//  Everything is kept in `subagents/` (blocked for agents, cleared by Start over).
//

import Foundation

// MARK: - Commands in a reply

/// One instruction about sub-agents, taken out of a reply.
public enum SubagentCommand: Equatable, Sendable {
    /// Start `target` as a new sub-agent called `name` (or a name made from the task).
    case start(target: String, name: String?, turns: Int?, task: String)
    /// Give the sub-agent `name` a task. A legacy turns-only command is a no-op.
    case message(name: String, turns: Int?, task: String?)
    /// Close the sub-agent `name`.
    case close(name: String)
}

public enum Subagents {

    /// The pilot role's id. Kept local so this file does not depend on `Seats.pilot`.
    static let pilotRole = "pilot"

    /// Legacy: most open sub-agents one seat can have.
    public static let maxOpen = 5
    /// A sub-agent's answer longer than this is cut before it goes back to its creator.
    public static let maxResultCharacters = 40_000
    /// The agents that can work as sub-agents, for any creator, its own kind included.
    public static let kinds = ["claude", "codex", "grok", "vibe", "devin"]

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
        if Seats.known.contains(first.lowercased()) && first.lowercased() != Seats.owner && first.lowercased() != pilotRole {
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

    /// What an orbital may use: what the pilot and its agent both have on, never memory.
    /// It keeps Sub-agents only when both have it on.
    public static func orbitalPolicy(pilot: AgentToolPolicy, target: AgentToolPolicy) -> AgentToolPolicy {
        AgentToolPolicy(enabled: pilot.enabled.intersection(target.enabled).subtracting([.remember])).normalized()
    }

    /// What a suborbital may use: its orbital's tools that its own agent also has on, without
    /// memory or sub-agents.
    public static func suborbitalPolicy(orbital: AgentToolPolicy, target: AgentToolPolicy) -> AgentToolPolicy {
        policy(caller: orbital, target: target)
    }

    /// The task that wakes an orbital with its suborbitals' results. WP3 may replace the
    /// wording with `AgentBriefing.orbitalWakeSection`.
    /// The first line of a wake task; RUN-05 counts consecutive wakes by it.
    public static let wakeTaskHeader = "Your suborbitals finished:"

    public static func wakeTask(results: [SubagentResult]) -> String {
        var lines = [wakeTaskHeader, ""]
        lines.append(contentsOf: resultBlocks(results))
        lines.append("Answer the pilot with the combined result. Give more work or close suborbitals as needed.")
        return lines.joined(separator: "\n")
    }

    /// Suborbital results that were waiting when the pilot gave their orbital a new task.
    public static func foldedResultsSection(_ results: [SubagentResult]) -> String {
        var lines = ["Your suborbitals also finished, oldest first:", ""]
        lines.append(contentsOf: resultBlocks(results))
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resultBlocks(_ results: [SubagentResult]) -> [String] {
        var lines: [String] = []
        for result in results {
            let kind = Seats.descriptor(for: result.target).displayName
            lines.append("--- \(result.name) (\(kind))\(result.succeeded ? "" : ", failed") ---")
            lines.append("Task: \(result.task)")
            lines.append("Result:")
            lines.append(result.result)
            lines.append("")
        }
        return lines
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
    /// Captured before orchestration adds notices or truncates the text.
    var reportWord: ResultWord?

    public init(text: String, sessionID: String?) {
        self.text = text
        self.sessionID = sessionID
        self.reportWord = ResultWord.parse(text)
    }
}

/// Why a sub-agent produced no answer.
public struct SubagentFailure: Error, Equatable, Sendable {
    public var message: String
    /// Set by the runner when it knows why the turn ended (timeout or cancel).
    public var word: ResultWord?
    public init(_ message: String, word: ResultWord? = nil) {
        self.message = message
        self.word = word
    }
}

/// What a sub-agent turn is for, so the executor can pick the rules and prompt.
public enum SubagentRole: Equatable, Sendable {
    /// An orbital working for the pilot. `canLaunch` says whether it may start suborbitals.
    case orbital(pilotSeat: String, canLaunch: Bool, kinds: [String], suborbitalLimit: Int)
    /// A suborbital working for the orbital at `orbitalPath`, which is a `orbitalKind` agent.
    case suborbital(orbitalPath: String, orbitalKind: String)

    /// The seat named as the caller by the older executor API.
    public var legacyCaller: String {
        switch self {
        case .orbital(let pilotSeat, _, _, _): return pilotSeat
        case .suborbital(_, let orbitalKind): return orbitalKind
        }
    }
}

/// Everything an executor needs for one sub-agent turn.
public struct SubagentTurnRequest: Sendable {
    public let role: SubagentRole
    /// "Audit", or "Audit/Lint" for a suborbital.
    public let name: String
    public let task: String
    public let policy: AgentToolPolicy
    public let workspace: URL
    public let sessionID: String?
    /// Cancelled when the agent is closed or stopped; the runner stops the CLI's process group.
    public let cancellation: TurnCancellation?
    var fullAccess = false
    var onOutput: (([String]) -> Void)? {
        guard let monitor else { return nil }
        return { lines in monitor.apply(lines, seat: seat) }
    }
    private var monitor: OrbitalTurnMonitor? = nil
    private var seat = ""

    public init(role: SubagentRole, name: String, task: String, policy: AgentToolPolicy, workspace: URL,
                sessionID: String?, cancellation: TurnCancellation? = nil) {
        self.role = role
        self.name = name
        self.task = task
        self.policy = policy
        self.workspace = workspace
        self.sessionID = sessionID
        self.cancellation = cancellation
    }

    init(role: SubagentRole, name: String, task: String, policy: AgentToolPolicy, workspace: URL,
         sessionID: String?, cancellation: TurnCancellation,
         monitor: OrbitalTurnMonitor, seat: String, fullAccess: Bool = false) {
        self.role = role
        self.name = name
        self.task = task
        self.policy = policy
        self.workspace = workspace
        self.sessionID = sessionID
        self.cancellation = cancellation
        self.monitor = monitor
        self.seat = seat
        self.fullAccess = fullAccess
    }
}

/// An agent that can work as a sub-agent. Each dispatcher conforms.
///
/// The hub calls `runSubagentTurn(_:)` for the Pilot's crew. The default below passes
/// the request to the older `runSubagentTurn(task:caller:…)`, with the pilot seat (for
/// an orbital) or the orbital's kind (for a suborbital) as the caller.
public protocol SubagentExecutor: AnyObject, Sendable {
    var seatID: String { get }
    /// One turn for an orbital or suborbital, in `request.workspace`.
    func runSubagentTurn(_ request: SubagentTurnRequest) -> Result<SubagentTurnOutput, SubagentFailure>
    /// The older form: one turn in `workspace`, continuing `sessionID` when given.
    func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL,
                         sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure>
}

extension SubagentExecutor {
    /// Bridge to the older form, so executors that only have it keep working.
    public func runSubagentTurn(_ request: SubagentTurnRequest) -> Result<SubagentTurnOutput, SubagentFailure> {
        runSubagentTurn(task: request.task, caller: request.role.legacyCaller, policy: request.policy,
                        workspace: request.workspace, sessionID: request.sessionID)
    }

    /// For executors written against the new form only.
    public func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL,
                                sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure> {
        .failure(SubagentFailure("\(Seats.descriptor(for: seatID).displayName) cannot work as a sub-agent."))
    }
}

/// Who wrote the reply whose tags are being applied.
public enum SubagentCaller: Equatable, Sendable {
    /// The seat that is pilot. Its tags act on orbitals, and on suborbitals by path.
    case pilot(seat: String)
    /// An orbital, by id. Its tags act on its own suborbitals.
    case orbital(id: String)
}

/// Starts, runs, wakes and closes sub-agents: the pilot's crew, and legacy seat sub-agents.
public final class SubagentHub: @unchecked Sendable {

    public let store: SubagentStore
    private let root: URL
    private let lock = NSLock()
    private var executors: [String: SubagentExecutor] = [:]
    /// One stop token per running agent, so close and the stop button end its process.
    private let running = TurnCancellationRegistry()
    private var monitors: [String: OrbitalTurnMonitor] = [:]

    public func progress(id: String) -> OrbitalProgress? {
        lock.withLock { monitors[id] }?.snapshot()
    }

    func crewProgress() -> [String: OrbitalProgress] {
        let agents = store.all()
        return Dictionary(uniqueKeysWithValues: agents.compactMap { agent in
            progress(id: agent.id).map { (agent.id, $0) }
        })
    }

    public func pruneProgress() {
        let active = Set(store.all().map(\.id))
        lock.withLock {
            monitors = monitors.filter { active.contains($0.key) || running.activeKeys.contains($0.key) }
        }
    }
    /// Runs the work. Tests pass one that runs at once.
    private let schedule: (@escaping () -> Void) -> Void

    /// Every start, follow-up and close goes through this broker (SEC-07). A command runs
    /// only with a permit it issued; on deny the command is not applied.
    public let actionBroker: ActionPolicyBroker

    /// RUN-05: depth, turn and task budgets, concurrency and feedback rounds for the crew.
    /// Every crew start and follow-up is admitted by `DelegationBounds.admit` first.
    public let bounds: DelegationBounds
    /// Holds the count and the create or accept together, so two starts cannot both
    /// pass the same last slot. Never held while a turn runs.
    private let admission = NSLock()

    /// `budget` replaces the owner's saved crew budget, for checks.
    public init(root: URL, budget: OrbitBudget? = nil,
                actionBroker: ActionPolicyBroker = ActionPolicyBroker(),
                bounds: DelegationBounds = .standard,
                schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.global(qos: .userInitiated).async(execute: $0) }) {
        self.root = root
        self.actionBroker = actionBroker
        self.bounds = bounds
        self.store = SubagentStore(root: root, budget: budget)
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

    // MARK: Legacy seat callers

    /// Legacy: takes the sub-agent blocks out of a seat's reply and acts on them. Returns the
    /// reply without them, plus one line per thing that could not be done. `hops` is the hop
    /// count of the note being answered, carried to the reply a result leads to.
    public func handle(reply: String, caller: String, callerPolicy: AgentToolPolicy, replyTo: String, hops: Int = 0) -> (text: String, notices: [String]) {
        let extracted = Subagents.extract(from: reply)
        guard !extracted.commands.isEmpty || !extracted.problems.isEmpty else { return (reply, []) }
        let off = "Sub-agents are off for \(Seats.descriptor(for: caller).displayName), so nothing was started."
        var notices = extracted.problems
        for command in extracted.commands {
            switch gated(command, actor: caller, policy: callerPolicy, { apply(command, caller: caller, replyTo: replyTo, hops: hops) }) {
            case .denied: return (extracted.text, [off])
            case .ran(let problem, _): if let problem { notices.append(problem) }
            }
        }
        return (extracted.text, notices)
    }

    /// Legacy: acts on one command for a seat. Every check and change to the record happens in
    /// one locked step in the store, so a close from the sidebar cannot interleave with it.
    func apply(_ command: SubagentCommand, caller: String, replyTo: String, hops: Int) -> String? {
        switch command {
        case .start(let target, let name, _, let task):
            guard executor(for: target) != nil else { return "There is no agent “\(target)” that can work as a sub-agent." }
            switch store.create(parent: caller, target: target, name: name, fallbackName: Subagents.suggestedName(for: task),
                                task: task, replyTo: replyTo, hops: hops) {
            case .failure(let failure): return failure.message
            case .success(let accepted):
                let request = flightRequest(command, requester: Seats.descriptor(for: caller).displayName, requestedAt: Date())
                launch(accepted, request: request)
                return nil
            }
        case .message(let name, _, let task):
            switch store.accept(parent: caller, name: name, task: task, replyTo: replyTo, hops: hops) {
            case .failure(let failure): return failure.message
            case .success(let accepted): if let accepted { launch(accepted) }; return nil
            }
        case .close(let name):
            return store.close(parent: caller, name: name) ? nil : "You have no open sub-agent called \(name)."
        }
    }

    // MARK: The pilot's crew

    /// Takes the orbital blocks out of a reply by the pilot or an orbital and acts on them.
    /// Returns the reply without them, plus one line per thing to report. A suborbital's tags
    /// are only removed: suborbitals cannot start agents.
    public func handle(reply: String, caller: SubagentCaller, callerPolicy: AgentToolPolicy) -> (text: String, notices: [String]) {
        let extracted = Subagents.extract(from: reply)
        guard !extracted.commands.isEmpty || !extracted.problems.isEmpty else { return (reply, []) }
        let requester: String
        var refusal: String?
        /// Told when the broker denies a command: no permit, so nothing ran.
        let off: String
        switch caller {
        case .pilot(let seat):
            requester = "Pilot (\(Seats.descriptor(for: seat).displayName))"
            off = "Sub-agents are off for \(Seats.descriptor(for: seat).displayName), so nothing was started."
        case .orbital(let id):
            let orbital = store.get(id: id)
            requester = orbital?.path ?? "Closed orbital"
            off = "Sub-agents are off for \(orbital?.name ?? requester), so nothing was started."
            if let orbital {
                if orbital.parentRef != .pilot {
                    refusal = "Suborbitals cannot start agents."
                }
            } else {
                refusal = "You were closed, so nothing was started."
            }
        }
        let requestedAt = Date()
        for problem in extracted.problems where problem.hasPrefix("Could not read “[[subagent:") {
            store.flightLog.append(FlightLogEntry(id: UUID().uuidString, requester: requester,
                                                  destination: "Unrecognized request", task: "", requestedAt: requestedAt,
                                                  status: .declined, detail: FlightLogStore.safeText(problem)))
        }
        var notices = extracted.problems
        for command in extracted.commands {
            let request = flightRequest(command, requester: requester, requestedAt: requestedAt)
            let notice: String?
            if let refusal {
                notice = refusal
            } else {
                switch gated(command, actor: requester, policy: callerPolicy, { apply(command, caller: caller, request: request) }) {
                case .denied:
                    refusal = off
                    notice = off
                case .ran(let problem, _):
                    notice = problem
                }
            }
            if let notice {
                notices.append(notice)
                if var request {
                    request.status = .declined
                    request.detail = FlightLogStore.safeText(notice)
                    store.flightLog.append(request)
                }
            }
        }
        return (extracted.text, refusal.map { [$0] } ?? notices)
    }

    /// The policy action a sub-agent command is.
    static func policyAction(for command: SubagentCommand) -> PolicyAction {
        switch command {
        case .start: return .startSubagent
        case .message: return .followUpSubagent
        case .close: return .closeSubagent
        }
    }

    /// Runs `body` only if the broker issues and verifies a permit for `command`.
    private func gated(_ command: SubagentCommand, actor: String, policy: AgentToolPolicy,
                       _ body: () -> String?) -> ActionGateOutcome<String?> {
        let (grant, inheritance) = policy.brokerGrant
        return actionBroker.run(actor: actor, rawAction: Self.policyAction(for: command).rawValue,
                                grant: grant, inheritance: inheritance) { _ in body() }
    }

    private func flightRequest(_ command: SubagentCommand, requester: String, requestedAt: Date) -> FlightLogEntry? {
        let destination: String
        let task: String
        switch command {
        case .start(let target, let name, _, let brief):
            let kind = Seats.descriptor(for: target).displayName
            destination = name.map { "\($0) (\(kind))" } ?? kind
            task = brief
        case .message(let name, _, .some(let brief)):
            destination = name
            task = brief
        default:
            return nil
        }
        return FlightLogEntry(id: UUID().uuidString, requester: requester,
                              destination: FlightLogStore.safeText(destination), task: FlightLogStore.safeText(task),
                              requestedAt: requestedAt, status: .accepted)
    }

    /// Acts on one command from the pilot or an orbital.
    func apply(_ command: SubagentCommand, caller: SubagentCaller, request: FlightLogEntry? = nil) -> String? {
        switch command {
        case .start(let target, let name, _, let task):
            let noun: String
            if case .pilot = caller { noun = "an orbital" } else { noun = "a suborbital" }
            guard target != Subagents.pilotRole, executor(for: target) != nil else {
                return "There is no agent “\(target)” that can work as \(noun)."
            }
            let fallback = Subagents.suggestedName(for: task)
            let created: Result<AcceptedTask, SubagentFailure> = admission.withLock {
                let level: Int
                if case .pilot = caller { level = 1 } else { level = 2 }
                if let refusal = bounds.admit(.start(level: level), usage: usage(caller: caller, target: nil)) {
                    return .failure(SubagentFailure(refusal.message))
                }
                switch caller {
                case .pilot(let seat):
                    return store.createOrbital(pilotSeat: seat, target: target, name: name, fallbackName: fallback, task: task)
                case .orbital(let id):
                    return store.createSuborbital(orbitalID: id, target: target, name: name, fallbackName: fallback, task: task)
                }
            }
            switch created {
            case .failure(let failure): return failure.message
            case .success(let accepted): launch(accepted, request: request); return nil
            }

        case .message(let name, _, let task):
            var accepted: Result<AcceptedTask?, SubagentFailure>
            admission.lock()
            switch caller {
            case .pilot(let seat):
                if name.contains("/") {
                    admission.unlock()
                    guard let node = store.node(path: name), node.level == 2 else { return "You have no suborbital called \(name)." }
                    guard task == nil else {
                        let orbitalName = node.path.split(separator: "/").first.map(String.init) ?? "its orbital"
                        return "Give \(node.name) work through \(orbitalName): use its path to close it."
                    }
                    return nil
                }
                if let refusal = followUpRefusal(caller: caller, parent: SubagentStore.pilotQueue, name: name, task: task) {
                    accepted = .failure(refusal)
                } else {
                    accepted = store.accept(parent: SubagentStore.pilotQueue, name: name, task: task,
                                            replyTo: Seats.owner, hops: 0, requestedBy: seat)
                }
            case .orbital(let id):
                guard !name.contains("/") else { admission.unlock(); return "Name your suborbitals without a path: “\(name)”." }
                guard let orbital = store.get(id: id) else { admission.unlock(); return "You were closed." }
                let parent = SubagentStore.parentValue(forOrbital: id)
                if let refusal = followUpRefusal(caller: caller, parent: parent, name: name, task: task) {
                    accepted = .failure(refusal)
                } else {
                    accepted = store.accept(parent: parent, name: name, task: task,
                                            replyTo: Seats.owner, hops: 0, requestedBy: orbital.target)
                }
            }
            admission.unlock()
            switch accepted {
            case .failure(let failure): return failure.message
            case .success(let task): if let task { launch(task, request: request) }; return nil
            }

        case .close(let name):
            let found: Subagent?
            let missing: String
            switch caller {
            case .pilot:
                found = name.contains("/") ? store.node(path: name) : store.find(parent: SubagentStore.pilotQueue, name: name)
                missing = name.contains("/") ? "You have no suborbital called \(name)." : "You have no open orbital called \(name)."
            case .orbital(let id):
                found = name.contains("/") ? nil : store.find(parent: SubagentStore.parentValue(forOrbital: id), name: name)
                missing = "You have no open suborbital called \(name)."
            }
            guard let node = found else { return missing }
            let closed = close(id: node.id)
            return closed.children > 0
                ? "Closed \(node.name) (and \(closed.children) suborbital\(closed.children == 1 ? "" : "s"))."
                : nil
        }
    }

    // MARK: Delegation bounds (RUN-05)

    /// The bounds refusal for a follow-up, or nil. A missing or still-working agent is left
    /// to the store, which gives its own message; a close-style follow-up (no task) is free.
    private func followUpRefusal(caller: SubagentCaller, parent: String, name: String, task: String?) -> SubagentFailure? {
        guard task != nil, let agent = store.find(parent: parent, name: name), agent.status != .working else { return nil }
        return bounds.admit(.followUp, usage: usage(caller: caller, target: agent)).map { SubagentFailure($0.message) }
    }

    /// The counts a start (`target` nil) or a follow-up is judged against.
    func usage(caller: SubagentCaller, target: Subagent?) -> DelegationUsage {
        let everyone = store.all()
        var usage = DelegationUsage(working: everyone.filter { $0.isInTree && $0.status == .working }.count)
        if let target { usage.agentTurns = turns(of: target) }
        switch caller {
        case .pilot:
            if let target { usage.treeTasks = treeTasks(orbital: target, in: everyone) }
        case .orbital(let id):
            if let orbital = everyone.first(where: { $0.id == id }) {
                usage.callerTurns = turns(of: orbital)
                usage.treeTasks = treeTasks(orbital: orbital, in: everyone)
                usage.callerFeedbackRounds = feedbackRounds(of: orbital)
            }
        }
        return usage
    }

    /// Turns an agent has finished, plus the one it is running.
    private func turns(of agent: Subagent) -> Int {
        store.transcript(id: agent.id).count + (agent.status == .working ? 1 : 0)
    }

    /// Turns in an orbital's tree: its own and its open suborbitals'.
    private func treeTasks(orbital: Subagent, in everyone: [Subagent]) -> Int {
        let childParent = SubagentStore.parentValue(forOrbital: orbital.id)
        return everyone.filter { $0.parent == childParent }.reduce(turns(of: orbital)) { $0 + turns(of: $1) }
    }

    /// Consecutive wake turns, newest back, counting the one it is in. A pilot task resets it.
    private func feedbackRounds(of orbital: Subagent) -> Int {
        var rounds = 0
        if orbital.status == .working {
            guard orbital.currentTask?.hasPrefix(Subagents.wakeTaskHeader) == true else { return 0 }
            rounds = 1
        }
        for exchange in store.transcript(id: orbital.id).reversed() {
            guard exchange.task.hasPrefix(Subagents.wakeTaskHeader) else { break }
            rounds += 1
        }
        return rounds
    }

    /// The pilot changed to `seat` under `epoch`. The crew is adopted as it is: every
    /// agent keeps the seat that gave its task, and every board task that already has a
    /// holder keeps it. Returns the adopted crew counts.
    @discardableResult
    public func switchPilot(to seat: String, epoch: Int, now: Date = Date()) -> SubagentTreeCounts {
        let counts = store.adopt(epoch: epoch, now: now)
        _ = try? CommsTaskStore(root: root).update { DelegationOwnership.afterPilotSwitch($0) }
        return counts
    }

    /// Wakes an orbital with its suborbitals' results if it is free and none is still working,
    /// after every finish and close.
    public func pump(orbitalID: String) {
        if let accepted = store.pump(orbitalID: orbitalID) {
            launch(accepted)
        }
    }

    // MARK: Running

    /// Runs an accepted task in the background. Nothing runs if the sub-agent was closed, or
    /// given another task, before the work starts; the result is kept only if it is still current.
    /// An orbital's own tags are applied while it is still working, so the suborbitals it starts
    /// are counted before its result is recorded.
    private func launch(_ accepted: AcceptedTask, request: FlightLogEntry? = nil) {
        if let request { store.recordFlight(request, accepted: accepted) }
        let agent = accepted.agent
        guard let executor = executor(for: agent.target) else {
            store.finish(accepted, outcome: .failure(SubagentFailure("\(Seats.descriptor(for: agent.target).displayName) is not available.")))
            afterFinish(agent)
            return
        }
        schedule { [self] in
            guard store.isCurrent(id: agent.id, token: accepted.token) else { return }
            let cancellation = running.begin(agent.id)
            guard store.isCurrent(id: agent.id, token: accepted.token) else {
                running.end(agent.id)
                return
            }
            var outcome: Result<SubagentTurnOutput, SubagentFailure>
            switch turnSetup(for: agent) {
            case .failure(let failure):
                outcome = .failure(failure)
            case .success(let setup):
                var policy = setup.policy
                let pageWorker: Bool
                if case .orbital(let parentID) = agent.parentRef,
                   let parent = store.get(id: parentID), let source = PageSource.standing(parent) {
                    pageWorker = source != .socialMedia
                } else {
                    pageWorker = false
                }
                if pageWorker {
                    // Shell and GitHub can also reach the network.
                    policy.enabled.subtract([.useWeb, .runCommands, .githubAccess])
                }
                let folder = store.workFolder(id: agent.id)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let current = store.get(id: agent.id) ?? agent
                if case .legacySeat(let caller) = agent.parentRef {
                    outcome = executor.runSubagentTurn(task: accepted.task, caller: caller, policy: setup.policy,
                                                       workspace: folder, sessionID: current.sessionID)
                } else {
                    let fullAccess = !pageWorker && agent.target == CodexDispatcher.seat && CodexFullAccess(root: root).load()
                    if agent.target == CodexDispatcher.seat {
                        do {
                            guard try store.recordCodexLaunch(id: agent.id, token: accepted.token, fullAccess: fullAccess) else {
                                running.end(agent.id)
                                return
                            }
                        } catch {
                            running.end(agent.id)
                            store.finish(accepted, outcome: .failure(SubagentFailure("Could not record Codex’s launch permissions.")))
                            afterFinish(agent)
                            return
                        }
                    }
                    let monitor = OrbitalTurnMonitor()
                    lock.withLock { monitors[agent.id] = monitor }
                    store.flightLog.update(id: accepted.token, status: .launched)
                    outcome = executor.runSubagentTurn(SubagentTurnRequest(
                        role: setup.role, name: agent.path, task: accepted.task, policy: policy, workspace: folder,
                        sessionID: current.sessionID, cancellation: cancellation,
                        monitor: monitor, seat: agent.target, fullAccess: fullAccess
                    ))
                    monitor.finish()
                    if store.get(id: agent.id) == nil {
                        lock.withLock { _ = monitors.removeValue(forKey: agent.id) }
                    }
                }
                if cancellation.isCancelled, case .failure(let failure) = outcome {
                    outcome = .failure(SubagentFailure(failure.message, word: .cancelled))
                }
                if case .success(var output) = outcome, store.isCurrent(id: agent.id, token: accepted.token) {
                    applyOwnTags(&output, agent: agent, policy: policy)
                    outcome = .success(output)
                }
            }
            running.end(agent.id)
            store.finish(accepted, outcome: outcome)
            afterFinish(agent)
        }
    }

    /// After a finish: an orbital may now be free to read its suborbitals' results.
    private func afterFinish(_ agent: Subagent) {
        switch agent.parentRef {
        case .pilot: pump(orbitalID: agent.id)
        case .orbital(let orbitalID): pump(orbitalID: orbitalID)
        case .legacySeat: break
        }
    }

    /// The policy and role for one turn, worked out now so switch changes apply at once.
    private func turnSetup(for agent: Subagent) -> Result<(policy: AgentToolPolicy, role: SubagentRole), SubagentFailure> {
        let tools = AgentToolStore(root: root)
        func switchOff(_ seat: String) -> SubagentFailure {
            SubagentFailure("\(Seats.descriptor(for: seat).displayName) has the Sub-agents switch off.")
        }
        let targetPolicy = tools.load(seat: agent.target)
        switch agent.parentRef {
        case .legacySeat(let seat):
            let callerPolicy = tools.load(seat: seat)
            guard callerPolicy.isEnabled(.subagents) else { return .failure(switchOff(seat)) }
            guard targetPolicy.isEnabled(.subagents) else { return .failure(switchOff(agent.target)) }
            return .success((Subagents.policy(caller: callerPolicy, target: targetPolicy),
                             .orbital(pilotSeat: seat, canLaunch: false, kinds: [], suborbitalLimit: 0)))
        case .pilot:
            // The accepted task retains its requesting seat's permissions across a handover.
            // A Pilot follow-up records the incoming seat as the new requester.
            let pilotSeat = PilotStore(root: root).currentSeat() ?? agent.requestedBy
            let pilotPolicy = tools.load(seat: agent.requestedBy)
            guard pilotPolicy.isEnabled(.subagents) else { return .failure(switchOff(agent.requestedBy)) }
            guard targetPolicy.isEnabled(.subagents) else { return .failure(switchOff(agent.target)) }
            let policy = Subagents.orbitalPolicy(pilot: pilotPolicy, target: targetPolicy)
            let limit = store.budget.maxSuborbitalsPerOrbital
            return .success((policy, .orbital(pilotSeat: pilotSeat, canLaunch: policy.isEnabled(.subagents) && limit > 0,
                                              kinds: registeredSeats, suborbitalLimit: limit)))
        case .orbital(let orbitalID):
            guard let orbital = store.get(id: orbitalID) else { return .failure(SubagentFailure("Its orbital was closed.")) }
            let orbitalPolicy = Subagents.orbitalPolicy(pilot: tools.load(seat: orbital.requestedBy),
                                                        target: tools.load(seat: orbital.target))
            guard orbitalPolicy.isEnabled(.subagents) else {
                return .failure(SubagentFailure("\(orbital.name) can no longer start suborbitals: the Sub-agents switch is off."))
            }
            guard targetPolicy.isEnabled(.subagents) else { return .failure(switchOff(agent.target)) }
            return .success((Subagents.suborbitalPolicy(orbital: orbitalPolicy, target: targetPolicy),
                             .suborbital(orbitalPath: orbital.path, orbitalKind: orbital.target)))
        }
    }

    /// Applies an orbital's tags (it starts suborbitals while still working) and strips a
    /// suborbital's, adding what could not be done to the text.
    private func applyOwnTags(_ output: inout SubagentTurnOutput, agent: Subagent, policy: AgentToolPolicy) {
        let handled: (text: String, notices: [String])
        switch agent.parentRef {
        case .legacySeat:
            return
        case .pilot:
            handled = handle(reply: output.text, caller: .orbital(id: agent.id), callerPolicy: policy)
        case .orbital:
            let extracted = Subagents.extract(from: output.text)
            guard !extracted.commands.isEmpty || !extracted.problems.isEmpty else { return }
            handled = (extracted.text, ["Suborbitals cannot start agents."])
        }
        output.reportWord = ResultWord.parse(handled.text) ?? output.reportWord
        output.text = Self.withNotices(handled)
    }

    /// Legacy: acts on the sub-agent blocks in a seat's reply, and returns the text to post:
    /// the reply without the blocks, with anything that could not be done noted at the end.
    public static func reply(_ text: String, hub: SubagentHub?, caller: String, callerPolicy: AgentToolPolicy,
                             replyTo: String, hops: Int = 0) -> String {
        guard let hub else { return text }
        let handled = hub.handle(reply: text, caller: caller, callerPolicy: callerPolicy, replyTo: replyTo, hops: hops)
        return withNotices(handled)
    }

    /// Acts on the orbital blocks in the pilot's (or an orbital's) reply, and returns the text
    /// to post, with anything to report noted at the end.
    public static func reply(_ text: String, hub: SubagentHub?, caller: SubagentCaller, callerPolicy: AgentToolPolicy) -> String {
        guard let hub else {
            let extracted = Subagents.extract(from: text)
            guard !extracted.commands.isEmpty || !extracted.problems.isEmpty else { return text }
            return withNotices((extracted.text, ["Orbital dispatch is unavailable."]))
        }
        return withNotices(hub.handle(reply: text, caller: caller, callerPolicy: callerPolicy))
    }

    private static func withNotices(_ handled: (text: String, notices: [String])) -> String {
        guard !handled.notices.isEmpty else { return handled.text }
        let notice = "[Comms Deck: " + handled.notices.joined(separator: " ") + "]"
        return handled.text.isEmpty ? notice : handled.text + "\n\n" + notice
    }

    /// Pins or unpins a live agent. A pinned agent stays in the crew; close still removes it.
    @discardableResult
    public func setPinned(id: String, pinned: Bool, now: Date = Date()) -> Bool {
        store.setPinned(id: id, pinned: pinned, now: now)
    }

    /// Stops the running turn of one agent without closing it. Its result is recorded as CANCELLED.
    public func cancel(id: String) {
        running.cancel(id)
    }

    /// Whether the agent has a turn running that `cancel(id:)` can stop.
    public func isRunning(id: String) -> Bool {
        running.activeKeys.contains(id)
    }

    /// Closes a sub-agent and its suborbitals, for the owner's ✕ and `[[close:]]`. A closed
    /// suborbital's orbital may then be free to wake. Close deletes history; expiry does not.
    @discardableResult
    public func close(id: String) -> (closed: [Subagent], children: Int) {
        let closed = store.closeCascade(id: id)
        for agent in closed.closed { running.cancel(agent.id) }
        lock.withLock {
            for agent in closed.closed { monitors.removeValue(forKey: agent.id) }
        }
        for agent in closed.closed {
            if case .orbital(let orbitalID) = agent.parentRef, !closed.closed.contains(where: { $0.id == orbitalID }) {
                pump(orbitalID: orbitalID)
            }
        }
        return closed
    }

    // MARK: The pilot's queue

    /// Takes every result waiting for the pilot for `seat`'s turn. See `SubagentStore.claimBatch`.
    public func claimBatch(by seat: String) -> SubagentResultBatch {
        store.claimBatch(queue: SubagentStore.pilotQueue, by: seat)
    }

    /// Returns claimed results to the pilot's queue: one seat's, or all at launch.
    public func releaseClaims(seat: String?) {
        store.releaseClaims(seat: seat)
    }

    /// Whether a result should wake the pilot.
    public var hasWakingResults: Bool {
        store.hasWakingResults(queue: SubagentStore.pilotQueue)
    }
}

// MARK: - Results for the creator

extension SubagentHub {
    /// The results to answer now: those for `recipient` when a note from them is being
    /// answered anyway, otherwise those for whoever the oldest waiting result is for.
    /// Results for anyone else wait for their own turn.
    public func batch(for parent: String, answering recipient: String?) -> SubagentResultBatch {
        store.batch(for: parent, answering: recipient)
    }

    /// The reply was posted: the batch's results are done. Agents that were only waiting on
    /// these reports become eligible at `now`.
    public func acknowledge(_ batch: SubagentResultBatch, now: Date = Date()) {
        store.acknowledge(batch, now: now)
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

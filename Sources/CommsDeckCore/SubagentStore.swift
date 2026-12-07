//
//  SubagentStore.swift
//  CommsDeckCore
//
//  Sub-agent records, transcripts and result queues on disk, under `subagents/`.
//
//  Layout:
//      subagents/open/<id>.json                 one record per live orbital or suborbital
//      subagents/open/<id>.transcript.json      its tasks and results
//      subagents/retired/<id>.json              left the live crew; record, transcript and workspace stay
//      subagents/retired/<id>.transcript.json
//      subagents/closed-memory/<id>.json        brief metadata only, for repository step notes
//      subagents/results/pilot/                 results for the pilot (orbitals, bubbled, interrupted)
//      subagents/results/pilot/.claimed/<seat>/ results a pilot turn has taken, until acknowledged
//      subagents/results/sub-<orbitalID>/       suborbital results waiting for their orbital
//      subagents/results/<seat>/                legacy results for a seat, until migrated
//
//  Every change goes through one lock, so starting a task, recording a result, claiming,
//  closing, and deciding who may leave the live crew never interleave.
//

import Foundation

// MARK: - Records

/// Where a sub-agent hangs in the tree, read from its `parent` field.
public enum SubagentParent: Hashable, Sendable {
    /// An orbital: it works for whichever seat is pilot.
    case pilot
    /// A suborbital of the orbital with this id.
    case orbital(String)
    /// A record from before the pilot model, started by this seat.
    case legacySeat(String)
}

/// The newest result, or the newest one that succeeded.
public struct SubagentOutcome: Codable, Equatable, Sendable {
    public var text: String
    public var succeeded: Bool
    public var time: TimeInterval

    public init(text: String, succeeded: Bool, time: TimeInterval) {
        self.text = text
        self.succeeded = succeeded
        self.time = time
    }
}

/// One sub-agent: an orbital, a suborbital, or a legacy record. Live ones sit in `open/`;
/// an expired one moves to `retired/` with this same record.
public struct Subagent: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case working, idle, failed
    }

    public let id: String
    /// `"pilot"` for an orbital, `"sub:<orbitalID>"` for a suborbital, or a seat id (legacy).
    public var parent: String
    /// Which agent it is.
    public let target: String
    /// Its one-word name, unique among its siblings.
    public var name: String
    public var status: Status
    /// The conversation it continues.
    public var sessionID: String?
    /// Who the parent answers when a result arrives. Always the owner in the tree.
    public var replyTo: String
    /// The hop count of the note that asked for the current work. Always 0 in the tree.
    public var hops: Int
    public var currentTask: String?
    /// Identifies the task in progress, so a stale run cannot record a result.
    public var token: String?
    public let created: TimeInterval
    /// When the current task was accepted, in seconds since 1970.
    public var started: TimeInterval?
    /// 1 for an orbital (and legacy records), 2 for a suborbital.
    public var level: Int
    /// The seat that gave the current task: the pilot seat, or the orbital's target.
    public var requestedBy: String
    /// The pilot epoch it was last adopted under.
    public var adoptedEpoch: Int
    /// The first 300 characters of its last result.
    public var lastResultPreview: String?
    /// "Audit", or "Audit/Lint" for a suborbital.
    public var path: String
    /// Stays in the live crew. Kept across restart and pilot handover.
    public var pinned: Bool
    /// Whether the latest launch used Codex full access.
    public var fullAccess = false
    /// When it became idle, unpinned, and free of unfinished dependencies.
    /// The expiry clock starts here, not at `created`. Nil while it is not eligible.
    public var eligibleSince: TimeInterval?
    /// Its newest result, successful or not.
    public var latestOutcome: SubagentOutcome?
    /// Its newest successful result. Kept when a later task fails.
    public var lastSuccessfulOutcome: SubagentOutcome?

    /// Its place in the tree.
    public var parentRef: SubagentParent { Self.parentKind(parent) }

    /// The queue its results go to: `pilot`, `sub-<orbitalID>`, or a legacy seat.
    public var resultQueue: String {
        switch parentRef {
        case .pilot: return SubagentStore.pilotQueue
        case .orbital(let orbitalID): return SubagentStore.queueKey(forOrbital: orbitalID)
        case .legacySeat(let seat): return seat
        }
    }

    /// Whether it is part of the pilot's tree (not a legacy record).
    public var isInTree: Bool {
        if case .legacySeat = parentRef { return false }
        return true
    }

    public init(id: String, parent: String, target: String, name: String, status: Status,
                sessionID: String?, replyTo: String, hops: Int, currentTask: String?, token: String?,
                created: TimeInterval, started: TimeInterval?, level: Int = 1, requestedBy: String? = nil,
                adoptedEpoch: Int = 0, lastResultPreview: String? = nil, path: String? = nil,
                pinned: Bool = false, eligibleSince: TimeInterval? = nil,
                latestOutcome: SubagentOutcome? = nil, lastSuccessfulOutcome: SubagentOutcome? = nil) {
        self.id = id
        self.parent = parent
        self.target = target
        self.name = name
        self.status = status
        self.sessionID = sessionID
        self.replyTo = replyTo
        self.hops = hops
        self.currentTask = currentTask
        self.token = token
        self.created = created
        self.started = started
        self.level = level
        self.requestedBy = requestedBy ?? parent
        self.adoptedEpoch = adoptedEpoch
        self.lastResultPreview = lastResultPreview
        self.path = path ?? name
        self.pinned = pinned
        self.eligibleSince = eligibleSince
        self.latestOutcome = latestOutcome
        self.lastSuccessfulOutcome = lastSuccessfulOutcome
    }

    private enum CodingKeys: String, CodingKey {
        case id, parent, target, name, status, sessionID, replyTo, hops, currentTask, token
        case created, started, level, requestedBy, adoptedEpoch, lastResultPreview, path
        case pinned, eligibleSince, latestOutcome, lastSuccessfulOutcome, fullAccess
    }

    /// Records from before the tree have no level, requester, epoch, preview or path.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        parent = try c.decode(String.self, forKey: .parent)
        target = try c.decode(String.self, forKey: .target)
        name = try c.decode(String.self, forKey: .name)
        status = try c.decode(Status.self, forKey: .status)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
        replyTo = try c.decode(String.self, forKey: .replyTo)
        hops = try c.decode(Int.self, forKey: .hops)
        currentTask = try c.decodeIfPresent(String.self, forKey: .currentTask)
        token = try c.decodeIfPresent(String.self, forKey: .token)
        created = try c.decode(TimeInterval.self, forKey: .created)
        started = try c.decodeIfPresent(TimeInterval.self, forKey: .started)
        level = try c.decodeIfPresent(Int.self, forKey: .level) ?? 1
        requestedBy = try c.decodeIfPresent(String.self, forKey: .requestedBy) ?? parent
        adoptedEpoch = try c.decodeIfPresent(Int.self, forKey: .adoptedEpoch) ?? 0
        lastResultPreview = try c.decodeIfPresent(String.self, forKey: .lastResultPreview)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? name
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        fullAccess = try c.decodeIfPresent(Bool.self, forKey: .fullAccess) ?? false
        eligibleSince = try c.decodeIfPresent(TimeInterval.self, forKey: .eligibleSince)
        latestOutcome = try c.decodeIfPresent(SubagentOutcome.self, forKey: .latestOutcome)
        lastSuccessfulOutcome = try c.decodeIfPresent(SubagentOutcome.self, forKey: .lastSuccessfulOutcome)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(parent, forKey: .parent)
        try c.encode(target, forKey: .target)
        try c.encode(name, forKey: .name)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(sessionID, forKey: .sessionID)
        try c.encode(replyTo, forKey: .replyTo)
        try c.encode(hops, forKey: .hops)
        try c.encodeIfPresent(currentTask, forKey: .currentTask)
        try c.encodeIfPresent(token, forKey: .token)
        try c.encode(created, forKey: .created)
        try c.encodeIfPresent(started, forKey: .started)
        try c.encode(level, forKey: .level)
        try c.encode(requestedBy, forKey: .requestedBy)
        try c.encode(adoptedEpoch, forKey: .adoptedEpoch)
        try c.encodeIfPresent(lastResultPreview, forKey: .lastResultPreview)
        try c.encode(path, forKey: .path)
        try c.encode(pinned, forKey: .pinned)
        if fullAccess { try c.encode(fullAccess, forKey: .fullAccess) }
        try c.encodeIfPresent(eligibleSince, forKey: .eligibleSince)
        try c.encodeIfPresent(latestOutcome, forKey: .latestOutcome)
        try c.encodeIfPresent(lastSuccessfulOutcome, forKey: .lastSuccessfulOutcome)
    }
}

/// An orbital with its suborbitals, for the status tree, the sidebar and the Warp Core.
public struct OrbitNode: Identifiable, Equatable, Sendable {
    public let agent: Subagent
    /// Empty for suborbitals.
    public let children: [OrbitNode]
    public var id: String { agent.id }

    public init(agent: Subagent, children: [OrbitNode]) {
        self.agent = agent
        self.children = children
    }
}

/// A task accepted for a sub-agent, ready to run.
struct AcceptedTask {
    let agent: Subagent
    let task: String
    let token: String
    /// Names of the suborbitals whose results this task carries (a wake, or folded into a new task).
    var wokenBy: [String]? = nil
}

/// One task and its result, for the transcript.
public struct SubagentExchange: Codable, Equatable, Sendable {
    public let task: String
    public let result: String
    public let succeeded: Bool
    public let time: TimeInterval
    /// Set when the task carried suborbital results: "Woken with results from Lint, Fmt".
    public let wokenBy: [String]?
    /// What the result became for the level above. Nil in old transcripts.
    public let kind: SubagentResultKind?
    public let started: TimeInterval?
    public let report: ResultWord?
    public let taskID: String?

    public init(task: String, result: String, succeeded: Bool, time: TimeInterval,
                wokenBy: [String]? = nil, kind: SubagentResultKind? = nil,
                started: TimeInterval? = nil, report: ResultWord? = nil, taskID: String? = nil) {
        self.task = task
        self.result = result
        self.succeeded = succeeded
        self.time = time
        self.wokenBy = wokenBy
        self.kind = kind
        self.started = started
        self.report = report
        self.taskID = taskID
    }
}

/// What a result means for whoever reads it.
public enum SubagentResultKind: String, Codable, Sendable {
    /// An answer for whoever is above.
    case final
    /// The orbital started suborbitals; it will report again.
    case interim
    /// The app quit mid-task.
    case interrupted
    /// A suborbital result passed up because its orbital could not take it.
    case bubbled
}

/// A finished task waiting in a queue.
public struct SubagentResult: Codable, Equatable, Sendable {
    public let subagentID: String
    public var name: String
    public let target: String
    public let task: String
    public var result: String
    public let succeeded: Bool
    public var replyTo: String
    public var hops: Int
    /// Turns of the reader that failed while answering it.
    public var attempts: Int
    /// 1 for an orbital's result, 2 for a suborbital's.
    public var level: Int
    /// "Audit" or "Audit/Lint".
    public var path: String
    /// Whether it should start a turn of its reader. False for interim results.
    public var wakes: Bool
    public var kind: SubagentResultKind
    /// PASSED, FAILED, TIMEOUT or CANCELLED. The runner's word for a timeout or cancel; nil if the agent gave none.
    public var word: ResultWord?

    init(subagentID: String, name: String, target: String, task: String, result: String, succeeded: Bool,
         replyTo: String, hops: Int, attempts: Int = 0,
         level: Int = 1, path: String? = nil, wakes: Bool = true, kind: SubagentResultKind = .final,
         word: ResultWord? = nil) {
        self.word = word
        self.subagentID = subagentID
        self.name = name
        self.target = target
        self.task = task
        self.result = result
        self.succeeded = succeeded
        self.replyTo = replyTo
        self.hops = hops
        self.attempts = attempts
        self.level = level
        self.path = path ?? name
        self.wakes = wakes
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case subagentID, name, target, task, result, succeeded, replyTo, hops, attempts
        case level, path, wakes, kind, word
    }

    /// Results from before the tree are final, waking, level-1 results.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subagentID = try c.decode(String.self, forKey: .subagentID)
        name = try c.decode(String.self, forKey: .name)
        target = try c.decode(String.self, forKey: .target)
        task = try c.decode(String.self, forKey: .task)
        result = try c.decode(String.self, forKey: .result)
        succeeded = try c.decode(Bool.self, forKey: .succeeded)
        replyTo = try c.decode(String.self, forKey: .replyTo)
        hops = try c.decode(Int.self, forKey: .hops)
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        level = try c.decodeIfPresent(Int.self, forKey: .level) ?? 1
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? name
        wakes = try c.decodeIfPresent(Bool.self, forKey: .wakes) ?? true
        kind = try c.decodeIfPresent(SubagentResultKind.self, forKey: .kind) ?? .final
        word = try c.decodeIfPresent(ResultWord.self, forKey: .word)
    }
}

/// A batch of results a reader is answering in one turn. Acknowledge it once the reply is
/// posted; until then the results stay on disk (in the queue, or claimed).
public struct SubagentResultBatch: Sendable {
    /// The queue the results came from: a seat (legacy), `pilot`, or `sub-<orbitalID>`.
    public let parent: String
    public let results: [SubagentResult]
    let files: [URL]
    /// The seat that claimed the files, for a batch from `claimBatch`.
    public let claimedBy: String?

    init(parent: String, results: [SubagentResult], files: [URL], claimedBy: String? = nil) {
        self.parent = parent
        self.results = results
        self.files = files
        self.claimedBy = claimedBy
    }

    public var isEmpty: Bool { results.isEmpty }
    /// Who the answer goes to.
    public var replyTo: String? { results.first?.replyTo }
    /// The hop count to answer with, as if the original note were being answered.
    public var hops: Int { results.map(\.hops).max() ?? 0 }
    /// Whether any result in it should wake its reader (interim results alone do not).
    public var wakes: Bool { results.contains { $0.wakes } }
}

/// What `migrateLegacy` did.
public struct SubagentMigrationReport: Equatable, Sendable {
    public struct Rename: Equatable, Sendable {
        public let seat: String
        public let from: String
        public let to: String

        public init(seat: String, from: String, to: String) {
            self.seat = seat
            self.from = from
            self.to = to
        }
    }
    public let orbitals: Int
    public let renamed: [Rename]
    public let resultsMoved: Int
    public var isEmpty: Bool { orbitals == 0 && resultsMoved == 0 }
}

/// What `pump` found for an orbital.
// MARK: - Store

/// Sub-agents on disk, under `subagents/` in the app folder. Every change goes through one
/// lock, so starting a task, recording a result, claiming and closing never interleave.
public struct SubagentStore: Sendable {

    public static let folderName = "subagents"
    /// A result is given up after its reader fails to answer it this many times.
    public static let maxAttempts = 3
    /// How long an eligible agent stays in the live crew. The clock starts when it becomes
    /// eligible (idle, unpinned, no unfinished dependency), not when it was created.
    public static let expiryGrace: TimeInterval = 60
    /// The pilot role's `parent` value and result queue.
    public static let pilotQueue = "pilot"
    /// A suborbital's `parent` is this prefix plus its orbital's id.
    public static let orbitalParentPrefix = "sub:"
    private static let lock = NSLock()

    public let root: URL
    private let injectedBudget: OrbitBudget?

    /// `budget` replaces the owner's saved budget, for checks.
    public init(root: URL, budget: OrbitBudget? = nil) {
        self.root = root
        self.injectedBudget = budget
    }

    /// The owner's limits, read fresh so a change in Settings applies at once.
    public var budget: OrbitBudget { injectedBudget ?? OrbitBudgetStore(root: root).load() }

    /// The result queue of an orbital's suborbitals.
    public static func queueKey(forOrbital id: String) -> String { "sub-\(id)" }

    /// The `parent` value of an orbital's suborbitals.
    public static func parentValue(forOrbital id: String) -> String { orbitalParentPrefix + id }

    /// Letters, digits, `-` and `_`, so a queue key is always one safe folder name.
    public static func isSafeQueueKey(_ key: String) -> Bool {
        guard !key.isEmpty, key.count <= 80, !key.hasPrefix("-") else { return false }
        return key.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 48 && scalar.value <= 57) || scalar == "-" || scalar == "_"
        }
    }

    private var folder: URL { root.appendingPathComponent(Self.folderName, isDirectory: true) }
    private var agentsFolder: URL { folder.appendingPathComponent("open", isDirectory: true) }
    private var retiredFolder: URL { folder.appendingPathComponent("retired", isDirectory: true) }
    private var closedMemoryFolder: URL { folder.appendingPathComponent("closed-memory", isDirectory: true) }
    private var resultsRoot: URL { folder.appendingPathComponent("results", isDirectory: true) }
    private func recordFile(_ id: String) -> URL { agentsFolder.appendingPathComponent("\(id).json") }
    private func transcriptFile(_ id: String) -> URL { agentsFolder.appendingPathComponent("\(id).transcript.json") }
    private func retiredRecordFile(_ id: String) -> URL { retiredFolder.appendingPathComponent("\(id).json") }
    private func retiredTranscriptFile(_ id: String) -> URL { retiredFolder.appendingPathComponent("\(id).transcript.json") }
    private func resultsFolder(_ queue: String) -> URL {
        resultsRoot.appendingPathComponent(queue, isDirectory: true)
    }
    private func claimedFolder(_ queue: String) -> URL {
        resultsFolder(queue).appendingPathComponent(".claimed", isDirectory: true)
    }

    /// The folder a sub-agent works in. Removed when it is closed. Expiry leaves it in place.
    public func workFolder(id: String) -> URL {
        root.appendingPathComponent("agents/subagent-runs", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }

    // MARK: Reading

    /// Every open sub-agent, oldest first.
    public func all() -> [Subagent] {
        records(in: agentsFolder)
    }

    private func records(in directory: URL) -> [Subagent] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".transcript.json") }
            .compactMap { try? decoder.decode(Subagent.self, from: Data(contentsOf: $0)) }
            .sorted { $0.id < $1.id }
    }

    /// Open sub-agents with this `parent` value: a seat, `pilot`, or `sub:<orbitalID>`.
    public func open(parent: String) -> [Subagent] {
        all().filter { $0.parent == parent }
    }

    public func find(parent: String, name: String) -> Subagent? {
        open(parent: parent).first { $0.name.lowercased() == name.lowercased() }
    }

    /// The live record. Retired agents are not live, so this is nil after expiry or close.
    public func get(id: String) -> Subagent? {
        guard TurnTraceStore.isSafeNoteID(id), let data = try? Data(contentsOf: recordFile(id)) else { return nil }
        return try? JSONDecoder().decode(Subagent.self, from: data)
    }

    /// The record kept after the agent left the live crew. Close does not write one.
    public func retired(id: String) -> Subagent? {
        guard TurnTraceStore.isSafeNoteID(id), let data = try? Data(contentsOf: retiredRecordFile(id)) else { return nil }
        return try? JSONDecoder().decode(Subagent.self, from: data)
    }

    public func transcript(id: String) -> [SubagentExchange] {
        guard TurnTraceStore.isSafeNoteID(id) else { return [] }
        let open = transcriptFile(id)
        let file = FileManager.default.fileExists(atPath: open.path) ? open : retiredTranscriptFile(id)
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([SubagentExchange].self, from: data)) ?? []
    }

    /// Current, expired and closed briefs for attributing repository step notes.
    public func memoryRuns(tasks: [CommsTask]) -> [OrbitalMemoryRun] {
        Self.lock.withLock {
            let open = all().filter(\.isInTree).flatMap { memoryRuns(for: $0, closed: false, tasks: tasks) }
            let retired = records(in: retiredFolder).filter(\.isInTree).flatMap { memoryRuns(for: $0, closed: true, tasks: tasks) }
            let decoder = JSONDecoder()
            let archived = (try? FileManager.default.contentsOfDirectory(at: closedMemoryFolder, includingPropertiesForKeys: nil)) ?? []
            let closed = archived.filter { $0.pathExtension == "json" }.flatMap { file in
                (try? decoder.decode([OrbitalMemoryRun].self, from: Data(contentsOf: file))) ?? []
            }
            return open + retired + closed
        }
    }

    private func memoryRuns(for agent: Subagent, closed: Bool, tasks: [CommsTask],
                            closedAt: TimeInterval? = nil) -> [OrbitalMemoryRun] {
        let exchanges = transcript(id: agent.id)
        var runs: [OrbitalMemoryRun] = []
        var nextReport: ResultWord?
        var nextSucceeded: Bool?
        for index in exchanges.indices.reversed() {
            let exchange = exchanges[index]
            let previousEnd = index > 0 ? exchanges[index - 1].time : agent.created
            let started = exchange.started ?? min(previousEnd, exchange.time)
            let interim = exchange.kind == .interim
            if !interim {
                nextReport = exchange.report ?? (exchange.succeeded ? ResultWord.parse(exchange.result) : nil)
                nextSucceeded = exchange.succeeded
            }
            let taskID = exchange.taskID ?? OrbitalMemoryRun.taskID(for: exchange.task, path: agent.path, tasks: tasks)
            runs.append(OrbitalMemoryRun(path: agent.path, seat: agent.target, started: started,
                                         ended: interim ? nil : exchange.time,
                                         closed: closed, report: nextReport, taskID: taskID,
                                         succeeded: interim ? nil : nextSucceeded))
        }
        if agent.status == .working || runs.isEmpty {
            let taskID = OrbitalMemoryRun.taskID(for: agent.currentTask ?? "", path: agent.path, tasks: tasks)
            let outcome = agent.latestOutcome
            let ended: TimeInterval? = closedAt ?? outcome?.time ?? (agent.status == .failed ? agent.created : nil)
            runs.append(OrbitalMemoryRun(path: agent.path, seat: agent.target, started: agent.started ?? agent.created,
                                         ended: agent.status == .working ? closedAt : ended,
                                         closed: closed,
                                         report: agent.status == .working ? nil : outcome.flatMap { ResultWord.parse($0.text) },
                                         taskID: taskID,
                                         succeeded: agent.status == .working ? nil : outcome?.succeeded))
        }
        return runs
    }

    /// The open orbitals, oldest first.
    public func orbitals() -> [Subagent] {
        open(parent: Self.pilotQueue)
    }

    /// An orbital's open suborbitals, oldest first.
    public func children(of orbitalID: String) -> [Subagent] {
        open(parent: Self.parentValue(forOrbital: orbitalID))
    }

    /// The pilot's crew: each orbital with its suborbitals. Legacy records are left out.
    public func tree() -> [OrbitNode] {
        let everyone = all()
        return everyone.filter { $0.parentRef == .pilot }.map { orbital in
            let children = everyone.filter { $0.parentRef == .orbital(orbital.id) }
            return OrbitNode(agent: orbital, children: children.map { OrbitNode(agent: $0, children: []) })
        }
    }

    /// How many orbitals and suborbitals are open.
    public func counts() -> SubagentTreeCounts {
        Self.counts(in: all())
    }

    private static func counts(in agents: [Subagent]) -> SubagentTreeCounts {
        var orbitals = 0
        var suborbitals = 0
        for agent in agents {
            switch agent.parentRef {
            case .pilot: orbitals += 1
            case .orbital: suborbitals += 1
            case .legacySeat: break
            }
        }
        return SubagentTreeCounts(orbitals: orbitals, suborbitals: suborbitals)
    }

    /// An orbital by name ("Audit") or a suborbital by path ("Audit/Lint"), ignoring case.
    public func node(path: String) -> Subagent? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, !first.isEmpty, parts.count <= 2,
              let orbital = find(parent: Self.pilotQueue, name: first) else { return nil }
        guard parts.count == 2 else { return orbital }
        return find(parent: Self.parentValue(forOrbital: orbital.id), name: parts[1])
    }

    /// Whether results are waiting in this queue (a seat, `pilot`, or `sub-<id>`), claimed ones not counted.
    public func hasResults(for queue: String) -> Bool {
        !resultFiles(queue).isEmpty
    }

    /// Whether a result in this queue should wake its reader. Interim results do not.
    public func hasWakingResults(queue: String) -> Bool {
        resultFiles(queue).contains { decodeResult($0)?.wakes == true }
    }

    func wakingResultIDs(queue: String) -> Set<String> {
        Set(resultFiles(queue).compactMap { file in
            decodeResult(file)?.wakes == true ? file.lastPathComponent : nil
        })
    }

    /// The results waiting in a queue, oldest first, without taking them.
    public func waitingResults(queue: String) -> [SubagentResult] {
        resultFiles(queue).compactMap(decodeResult)
    }

    /// Whether `token` is still the task in progress for `id`.
    func isCurrent(id: String, token: String) -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let agent = get(id: id) else { return false }
        return agent.status == .working && agent.token == token
    }

    /// Records the launch mode for a still-current Codex task before starting its CLI.
    func recordCodexLaunch(id: String, token: String, fullAccess: Bool) throws -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard var agent = get(id: id), agent.status == .working, agent.token == token else { return false }
        if agent.fullAccess != fullAccess {
            agent.fullAccess = fullAccess
            try JSONEncoder().encode(agent).write(to: recordFile(id), options: .atomic)
        }
        return true
    }

    // MARK: Starting and giving work

    /// Creates a legacy sub-agent for a seat and accepts its first task, in one locked step.
    func create(parent: String, target: String, name: String?, fallbackName: String, task: String,
                replyTo: String, hops: Int, now: Date = Date()) -> Result<AcceptedTask, SubagentFailure> {
        Self.lock.lock(); defer { Self.lock.unlock() }
        _ = retireExpired(now: now)
        let siblings = open(parent: parent)
        guard siblings.count < Subagents.maxOpen else {
            return .failure(SubagentFailure("Not started: \(Subagents.maxOpen) sub-agents are already open. Close one first."))
        }
        let created = insert(parent: parent, level: 1, requestedBy: parent, pathPrefix: nil, siblings: siblings, noun: "a sub-agent",
                             target: target, name: name, fallbackName: fallbackName,
                             task: task, replyTo: replyTo, hops: hops, now: now)
        stampEligibility(now: now)
        return created
    }

    /// Creates an orbital for the pilot and accepts its first task, in one locked step.
    func createOrbital(pilotSeat: String, target: String, name: String?, fallbackName: String,
                       task: String, now: Date = Date()) -> Result<AcceptedTask, SubagentFailure> {
        Self.lock.lock(); defer { Self.lock.unlock() }
        _ = retireExpired(now: now)
        let budget = self.budget
        let siblings = open(parent: Self.pilotQueue)
        guard siblings.count < budget.maxOrbitals else {
            return .failure(SubagentFailure("Not started: \(siblings.count) orbitals are open and the most is \(budget.maxOrbitals). Close one first."))
        }
        let created = insert(parent: Self.pilotQueue, level: 1, requestedBy: pilotSeat, pathPrefix: nil, siblings: siblings,
                             noun: "an orbital", target: target, name: name, fallbackName: fallbackName,
                             task: task, replyTo: Seats.owner, hops: 0, now: now)
        stampEligibility(now: now)
        return created
    }

    /// Creates a suborbital for an orbital and accepts its first task, in one locked step.
    /// Refused below level 1, and past the per-orbital and crew-wide caps.
    func createSuborbital(orbitalID: String, target: String, name: String?, fallbackName: String,
                          task: String, now: Date = Date()) -> Result<AcceptedTask, SubagentFailure> {
        Self.lock.lock(); defer { Self.lock.unlock() }
        _ = retireExpired(now: now)
        guard let orbital = get(id: orbitalID) else {
            return .failure(SubagentFailure("Not started: the orbital is closed."))
        }
        guard orbital.parentRef == .pilot, orbital.level == 1 else {
            return .failure(SubagentFailure("Suborbitals cannot start agents."))
        }
        let budget = self.budget
        let everyone = all()
        let siblings = everyone.filter { $0.parent == Self.parentValue(forOrbital: orbitalID) }
        guard siblings.count < budget.maxSuborbitalsPerOrbital else {
            return .failure(SubagentFailure("Not started: you already have \(siblings.count) suborbitals open, the most for one orbital. Close one first."))
        }
        let total = Self.counts(in: everyone).suborbitals
        guard total < budget.maxSuborbitalsTotal else {
            return .failure(SubagentFailure("Not started: the crew already has \(total) suborbitals open, the most allowed. Close one first."))
        }
        let created = insert(parent: Self.parentValue(forOrbital: orbitalID), level: 2, requestedBy: orbital.target,
                             pathPrefix: orbital.name, siblings: siblings, noun: "a suborbital", target: target, name: name,
                             fallbackName: fallbackName,
                             task: task, replyTo: Seats.owner, hops: 0, now: now)
        stampEligibility(now: now)
        return created
    }

    /// Picks the name and writes the new record. Call inside the lock.
    private func insert(parent: String, level: Int, requestedBy: String, pathPrefix: String?, siblings: [Subagent],
                        noun: String, target: String, name: String?, fallbackName: String, task: String,
                        replyTo: String, hops: Int, now: Date) -> Result<AcceptedTask, SubagentFailure> {
        let taken = Set(siblings.map { $0.name.lowercased() })
        var chosen = name ?? fallbackName
        guard Subagents.isValidName(chosen) else {
            return .failure(SubagentFailure("Not started: “\(chosen)” is not a one-word name (letters and digits, not a seat id)."))
        }
        if name != nil {
            if taken.contains(chosen.lowercased()) {
                return .failure(SubagentFailure("Not started: you already have \(noun) called \(chosen)."))
            }
        } else {
            var counter = 2
            let base = chosen
            while taken.contains(chosen.lowercased()) { chosen = "\(base)\(counter)"; counter += 1 }
        }
        let token = UUID().uuidString
        let agent = Subagent(
            id: Mailbox.makeID(now: now), parent: parent, target: target, name: chosen, status: .working,
            sessionID: nil, replyTo: replyTo, hops: hops, currentTask: task,
            token: token, created: now.timeIntervalSince1970, started: now.timeIntervalSince1970,
            level: level, requestedBy: requestedBy, path: pathPrefix.map { "\($0)/\(chosen)" } ?? chosen
        )
        write(agent)
        return .success(AcceptedTask(agent: agent, task: task, token: token))
    }

    /// Accepts work in one locked step and folds in any pending child results for an orbital.
    func accept(parent: String, name: String, task: String?, replyTo: String, hops: Int,
                requestedBy: String? = nil, now: Date = Date()) -> Result<AcceptedTask?, SubagentFailure> {
        Self.lock.lock(); defer { Self.lock.unlock() }
        _ = retireExpired(now: now)
        guard var agent = find(parent: parent, name: name) else {
            let noun: String
            switch Subagent.parentKind(parent) {
            case .pilot: noun = "orbital"
            case .orbital: noun = "suborbital"
            case .legacySeat: noun = "sub-agent"
            }
            return .failure(SubagentFailure("You have no open \(noun) called \(name)."))
        }
        guard let task else { return .success(nil) }
        guard agent.status != .working else {
            return .failure(SubagentFailure("\(agent.name) is still working. Wait for its result."))
        }
        var fullTask = task
        var wokenBy: [String]?
        if agent.parentRef == .pilot {
            let queue = Self.queueKey(forOrbital: agent.id)
            let waiting = resultFiles(queue).compactMap { file in decodeResult(file).map { (file, $0) } }
            if !waiting.isEmpty {
                fullTask += "\n\n" + Subagents.foldedResultsSection(waiting.map(\.1))
                wokenBy = waiting.map(\.1.name)
                for (file, _) in waiting { try? FileManager.default.removeItem(at: file) }
            }
        }
        let token = UUID().uuidString
        agent.status = .working
        agent.currentTask = fullTask
        agent.started = now.timeIntervalSince1970
        agent.replyTo = replyTo
        agent.hops = hops
        agent.token = token
        if let requestedBy { agent.requestedBy = requestedBy }
        agent.eligibleSince = nil
        write(agent)
        stampEligibility(now: now)
        return .success(AcceptedTask(agent: agent, task: fullTask, token: token, wokenBy: wokenBy))
    }

    private func write(_ agent: Subagent) {
        guard TurnTraceStore.isSafeNoteID(agent.id) else { return }
        try? FileManager.default.createDirectory(at: agentsFolder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(agent).write(to: recordFile(agent.id), options: .atomic)
    }

    private func memoryTaskID(for brief: String, agent: Subagent) -> String? {
        guard agent.isInTree else { return nil }
        return OrbitalMemoryRun.taskID(for: brief, path: agent.path, tasks: CommsTaskStore(root: root).load())
    }

    // MARK: Finishing

    public var flightLog: FlightLogStore { FlightLogStore(root: root) }

    func recordFlight(_ request: FlightLogEntry, accepted: AcceptedTask) {
        Self.lock.withLock {
            let current = get(id: accepted.agent.id)?.token == accepted.token
            flightLog.append(FlightLogEntry(
                id: accepted.token, requester: request.requester,
                destination: "\(accepted.agent.path) (\(Seats.descriptor(for: accepted.agent.target).displayName))",
                task: request.task, requestedAt: request.requestedAt,
                status: current ? .accepted : .cancelled,
                detail: current ? nil : "The agent was closed before launch."
            ))
            // A successful orbital launch begins work on its linked board task: the linked
            // To do item moves to Doing with no model call. A launch that did not happen
            // (the agent was closed first) changes nothing, and the task is never completed
            // here — that stays the pilot's decision.
            if current, accepted.agent.parentRef == .pilot,
               let taskID = memoryTaskID(for: accepted.task, agent: accepted.agent) {
                _ = try? CommsTaskStore(root: root).update { tasks in
                    CommsTaskBoard.starting(taskID, in: tasks, updated: Mailbox.timestamp(for: Date()))
                }
            }
        }
    }

    private func finishFlight(_ agent: Subagent, status: FlightLogEntry.Status, detail: String?, now: Date) {
        guard agent.isInTree, let token = agent.token, let started = agent.started else { return }
        flightLog.update(id: token, status: status, detail: detail) {
            let name = OrbitalMemoryRun.notesName(for: agent.path) + ".md"
            let folders = [workFolder(id: agent.id)]
                + RepositoryStore(root: root).load().paths.map { URL(fileURLWithPath: $0) }
            let start = Date(timeIntervalSince1970: floor(started))
            var steps: [String] = []
            for folder in folders {
                let file = folder.appendingPathComponent(AgentBriefing.orbitalNotesFolder).appendingPathComponent(name)
                guard let document = MemoryDocument(file: file), let text = document.read() else { continue }
                // Timestamped lines (older notes) stay on their own window; the app now
                // writes plain lines, so they fall back to the file's capture time.
                let captured = document.modified.map { $0 >= start && $0 <= now } ?? false
                steps += OrbitalNoteLine.parse(text).filter { step in
                    step.timestamp.map { $0 >= start && $0 <= now } ?? captured
                }.map { String(FlightLogStore.safeText($0.text).prefix(500)) }
            }
            return Array(steps.suffix(30))
        }
    }

    /// Records a finished task: first the result for the level above, then the transcript,
    /// then the record. Does nothing if the sub-agent was closed or the task is no longer
    /// current. An orbital that has working suborbitals, or suborbital results waiting,
    /// records an interim result that does not wake the pilot; it will report again.
    func finish(_ accepted: AcceptedTask, outcome: Result<SubagentTurnOutput, SubagentFailure>, now: Date = Date()) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        _ = retireExpired(now: now)
        let id = accepted.agent.id
        guard var agent = get(id: id), agent.status == .working, agent.token == accepted.token else { return }
        let text: String
        let succeeded: Bool
        var runnerWord: ResultWord?
        var reportWord: ResultWord?
        switch outcome {
        case .success(let output):
            text = output.text.count > Subagents.maxResultCharacters
                ? String(output.text.prefix(Subagents.maxResultCharacters)) + "\n[Result cut: it was longer than \(Subagents.maxResultCharacters) characters.]"
                : output.text
            succeeded = true
            reportWord = output.reportWord
            if let session = output.sessionID { agent.sessionID = session }
        case .failure(let failure):
            text = "Failed: \(failure.message)"
            succeeded = false
            runnerWord = failure.word
        }
        let word = ResultWord.resolve(text: text, succeeded: succeeded, runner: runnerWord)
        finishFlight(agent, status: .init(report: succeeded ? reportWord : (runnerWord ?? .failed)),
                     detail: succeeded ? nil : text, now: now)

        var kind = SubagentResultKind.final
        if agent.parentRef == .pilot {
            let waitsOnChildren = children(of: id).contains { $0.status == .working }
                || !resultFiles(Self.queueKey(forOrbital: id)).isEmpty
            if waitsOnChildren { kind = .interim }
        }
        let taskID = memoryTaskID(for: accepted.task, agent: agent)
        if agent.parentRef == .pilot, kind == .final, let taskID {
            // Deterministic board update from the recorded result: the outcome or blocker
            // lands on the linked assignment without closing it. Interim results and
            // suborbital reports never touch the board; their parent orbital answers for it.
            let preview = String(text.prefix(300))
            _ = try? CommsTaskStore(root: root).update { tasks in
                CommsTaskBoard.applyingResult(
                    word, succeeded: succeeded, final: true, to: taskID, in: tasks,
                    updated: Mailbox.timestamp(for: now),
                    outcome: preview.isEmpty ? "\(agent.path) reported \(word?.rawValue ?? "completion")." : preview,
                    blockers: "Result from \(agent.path): \(String(text.prefix(200)))"
                )
            }
        }
        let result = SubagentResult(
            subagentID: id, name: agent.name, target: agent.target, task: accepted.task, result: text,
            succeeded: succeeded, replyTo: agent.replyTo,
            hops: agent.hops, level: agent.level, path: agent.path, wakes: kind != .interim, kind: kind,
            word: word
        )
        writeResult(result, queue: agent.resultQueue, now: now)

        var exchanges = transcript(id: id)
        exchanges.append(SubagentExchange(task: accepted.task, result: text, succeeded: succeeded,
                                          time: now.timeIntervalSince1970, wokenBy: accepted.wokenBy,
                                          kind: agent.isInTree ? kind : nil, started: agent.started,
                                          report: runnerWord ?? reportWord, taskID: taskID))
        try? JSONEncoder().encode(exchanges).write(to: transcriptFile(id), options: .atomic)

        agent.status = succeeded ? .idle : .failed
        agent.currentTask = nil
        agent.started = nil
        agent.token = nil
        agent.lastResultPreview = String(text.prefix(300))
        let recorded = SubagentOutcome(text: text, succeeded: succeeded, time: now.timeIntervalSince1970)
        agent.latestOutcome = recorded
        if succeeded { agent.lastSuccessfulOutcome = recorded }
        agent.eligibleSince = nil
        write(agent)
        stampEligibility(now: now)
    }

    /// Wakes an orbital with its suborbitals' results, once it is free and none of them is
    /// still working. One locked step.
    func pump(orbitalID: String, now: Date = Date()) -> AcceptedTask? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        _ = retireExpired(now: now)
        guard var orbital = get(id: orbitalID), orbital.parentRef == .pilot, orbital.status != .working,
              !children(of: orbitalID).contains(where: { $0.status == .working }) else { return nil }
        let queue = Self.queueKey(forOrbital: orbitalID)
        let waiting = resultFiles(queue).compactMap { file in decodeResult(file).map { (file, $0) } }
        guard !waiting.isEmpty else { return nil }

        let results = waiting.map(\.1)
        let task = Subagents.wakeTask(results: results)
        for (file, _) in waiting { try? FileManager.default.removeItem(at: file) }
        let token = UUID().uuidString
        orbital.status = .working
        orbital.currentTask = task
        orbital.started = now.timeIntervalSince1970
        orbital.token = token
        orbital.eligibleSince = nil
        write(orbital)
        stampEligibility(now: now)
        return AcceptedTask(agent: orbital, task: task, token: token, wokenBy: results.map(\.name))
    }

    /// Moves a suborbital's result up to the pilot, with a line saying why. Call inside the lock.
    private func bubble(_ result: SubagentResult, file: URL, line: String, now: Date) {
        var up = result
        up.kind = .bubbled
        up.wakes = true
        up.replyTo = Seats.owner
        up.hops = 0
        up.attempts = 0
        up.result = line + "\n" + result.result
        writeResult(up, queue: Self.pilotQueue, now: now)
        try? FileManager.default.removeItem(at: file)
    }

    private func writeResult(_ result: SubagentResult, queue: String, now: Date) {
        guard Self.isSafeQueueKey(queue) else { return }
        let results = resultsFolder(queue)
        try? FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        try? JSONEncoder().encode(result).write(to: results.appendingPathComponent("\(Mailbox.makeID(now: now)).json"), options: .atomic)
    }

    // MARK: Results

    /// Legacy: the results for a seat, picked by who they are for. Not claimed.
    func batch(for parent: String, answering recipient: String?) -> SubagentResultBatch {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let waiting = resultFiles(parent).compactMap { file in decodeResult(file).map { (file, $0) } }
        guard let recipient = recipient ?? waiting.first?.1.replyTo else {
            return SubagentResultBatch(parent: parent, results: [], files: [])
        }
        let chosen = waiting.filter { $0.1.replyTo == recipient }
        return SubagentResultBatch(parent: parent, results: chosen.map(\.1), files: chosen.map(\.0))
    }

    /// Takes every result in `queue` (waking and interim) for `seat`'s turn by renaming it into
    /// `<queue>/.claimed/<seat>/`. A rename is atomic, so two claimants never share a file.
    public func claimBatch(queue: String, by seat: String, now: Date = Date()) -> SubagentResultBatch {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard Self.isSafeQueueKey(seat) else { return SubagentResultBatch(parent: queue, results: [], files: [], claimedBy: seat) }
        let claimed = claimedFolder(queue).appendingPathComponent(seat, isDirectory: true)
        var results: [SubagentResult] = []
        var files: [URL] = []
        for file in resultFiles(queue) {
            guard let result = decodeResult(file) else { continue }
            try? FileManager.default.createDirectory(at: claimed, withIntermediateDirectories: true)
            let destination = claimed.appendingPathComponent(file.lastPathComponent)
            guard (try? FileManager.default.moveItem(at: file, to: destination)) != nil else { continue }
            results.append(result)
            files.append(destination)
        }
        stampEligibility(now: now)
        return SubagentResultBatch(parent: queue, results: results, files: files, claimedBy: seat)
    }

    /// Puts claimed results back in their queues: one seat's, or everyone's when nil (at launch).
    public func releaseClaims(seat: String?, now: Date = Date()) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let fm = FileManager.default
        let queues = (try? fm.contentsOfDirectory(at: resultsRoot, includingPropertiesForKeys: nil)) ?? []
        for queueFolder in queues {
            let claimedRoot = queueFolder.appendingPathComponent(".claimed", isDirectory: true)
            let seats = (try? fm.contentsOfDirectory(at: claimedRoot, includingPropertiesForKeys: nil)) ?? []
            for seatFolder in seats where seat == nil || seatFolder.lastPathComponent == seat {
                let files = (try? fm.contentsOfDirectory(at: seatFolder, includingPropertiesForKeys: nil)) ?? []
                for file in files where file.pathExtension == "json" {
                    try? fm.moveItem(at: file, to: queueFolder.appendingPathComponent(file.lastPathComponent))
                }
                if (try? fm.contentsOfDirectory(atPath: seatFolder.path).isEmpty) == true {
                    try? fm.removeItem(at: seatFolder)
                }
            }
        }
        stampEligibility(now: now)
    }

    func acknowledge(_ batch: SubagentResultBatch, now: Date = Date()) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        _ = retireExpired(now: now)
        for file in batch.files { try? FileManager.default.removeItem(at: file) }
        stampEligibility(now: now)
    }

    /// A turn answering the batch failed: each result counts one more try. Those that ran out
    /// are removed and returned. A claimed batch goes back to its queue for the next turn.
    func recordFailure(_ batch: SubagentResultBatch, now: Date = Date()) -> [SubagentResult] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var dropped: [SubagentResult] = []
        for (file, result) in zip(batch.files, batch.results) {
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            var updated = result
            updated.attempts += 1
            if updated.attempts >= Self.maxAttempts {
                try? FileManager.default.removeItem(at: file)
                dropped.append(updated)
            } else if batch.claimedBy != nil, Self.isSafeQueueKey(batch.parent) {
                let back = resultsFolder(batch.parent).appendingPathComponent(file.lastPathComponent)
                try? FileManager.default.createDirectory(at: resultsFolder(batch.parent), withIntermediateDirectories: true)
                if (try? JSONEncoder().encode(updated).write(to: back, options: .atomic)) != nil {
                    try? FileManager.default.removeItem(at: file)
                }
            } else {
                try? JSONEncoder().encode(updated).write(to: file, options: .atomic)
            }
        }
        stampEligibility(now: now)
        return dropped
    }

    // MARK: Closing

    /// Closes the parent's sub-agent called `name`, with its suborbitals. Returns whether there was one.
    func close(parent: String, name: String) -> Bool {
        guard let agent = find(parent: parent, name: name) else { return false }
        return !closeCascade(id: agent.id).closed.isEmpty
    }

    /// Closes a sub-agent, for the owner's ✕: see `closeCascade`.
    func close(id: String) {
        _ = closeCascade(id: id)
    }

    /// Closes a sub-agent and, for an orbital, its suborbitals first: records, transcripts,
    /// folders and every result they left (queued, bubbled or claimed). Running work is not
    /// stopped; its result is dropped when it arrives. One locked step.
    @discardableResult
    public func closeCascade(id: String) -> (closed: [Subagent], children: Int) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let agent = get(id: id) else { return ([], 0) }
        let kids = agent.parentRef == .pilot ? children(of: id) : []
        var closed: [Subagent] = []
        let tasks = CommsTaskStore(root: root).load()
        let closedAt = Date().timeIntervalSince1970
        for item in kids + [agent] where item.isInTree {
            finishFlight(item, status: .cancelled, detail: "The agent was closed.", now: Date(timeIntervalSince1970: closedAt))
            let runs = memoryRuns(for: item, closed: true, tasks: tasks, closedAt: closedAt)
            try? FileManager.default.createDirectory(at: closedMemoryFolder, withIntermediateDirectories: true)
            let file = closedMemoryFolder.appendingPathComponent("\(item.id).json")
            try? JSONEncoder().encode(runs).write(to: file, options: .atomic)
        }
        for kid in kids {
            removeRecord(kid)
            closed.append(kid)
        }
        removeRecord(agent)
        closed.append(agent)
        let ids = Set(closed.map(\.id))
        if agent.parentRef == .pilot {
            try? FileManager.default.removeItem(at: resultsFolder(Self.queueKey(forOrbital: id)))
        }
        removeResults(ids: ids, queue: agent.resultQueue)
        stampEligibility(now: Date())
        return (closed, kids.count)
    }

    private func removeRecord(_ agent: Subagent) {
        try? FileManager.default.removeItem(at: recordFile(agent.id))
        try? FileManager.default.removeItem(at: transcriptFile(agent.id))
        try? FileManager.default.removeItem(at: workFolder(id: agent.id))
    }

    /// Removes results from these sub-agents in a queue and in its claimed folders.
    private func removeResults(ids: Set<String>, queue: String) {
        guard Self.isSafeQueueKey(queue) else { return }
        var files = resultFiles(queue)
        let claimedRoot = claimedFolder(queue)
        for seatFolder in (try? FileManager.default.contentsOfDirectory(at: claimedRoot, includingPropertiesForKeys: nil)) ?? [] {
            files += ((try? FileManager.default.contentsOfDirectory(at: seatFolder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }
        }
        for file in files where decodeResult(file).map({ ids.contains($0.subagentID) }) == true {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: Launch and the pilot

    /// After a restart: each node left working is marked failed. In the tree it also leaves an
    /// `.interrupted` result for the level above. Orbitals stay parked, so suborbital results
    /// that would have woken them go to the pilot instead (`.bubbled`). Legacy records are only
    /// marked failed, as before.
    public func recoverInterrupted(now: Date = Date()) {
        releaseClaims(seat: nil, now: now)
        Self.lock.lock(); defer { Self.lock.unlock() }
        let everyone = all()
        for var agent in everyone where agent.status == .working {
            finishFlight(agent, status: .interrupted, detail: "The app quit before the turn finished.", now: now)
            if agent.isInTree {
                let result = SubagentResult(
                    subagentID: agent.id, name: agent.name, target: agent.target, task: agent.currentTask ?? "",
                    result: "Interrupted when the app quit. Its work may be half done; give it the task again if needed.",
                    succeeded: false, replyTo: Seats.owner,
                    hops: 0, level: agent.level, path: agent.path, wakes: true, kind: .interrupted
                )
                writeResult(result, queue: agent.resultQueue, now: now)
                var exchanges = transcript(id: agent.id)
                exchanges.append(SubagentExchange(task: agent.currentTask ?? "", result: result.result, succeeded: false,
                                                  time: now.timeIntervalSince1970, kind: .interrupted,
                                                  started: agent.started,
                                                  taskID: memoryTaskID(for: result.task, agent: agent)))
                try? JSONEncoder().encode(exchanges).write(to: transcriptFile(agent.id), options: .atomic)
            }
            agent.status = .failed
            agent.currentTask = nil
            agent.started = nil
            agent.token = nil
            write(agent)
        }
        for orbital in everyone where orbital.parentRef == .pilot {
            let queue = Self.queueKey(forOrbital: orbital.id)
            for file in resultFiles(queue) {
                guard let result = decodeResult(file) else { continue }
                bubble(result, file: file,
                       line: "[Comms Deck: \(orbital.name) was parked when the app restarted, so \(result.name)’s result comes to you.]",
                       now: now)
            }
        }
        flightLog.recoverInterrupted()
        _ = retireExpired(now: now)
    }

    /// Marks every open node as adopted under `epoch` and returns the tree's size. For a new pilot.
    @discardableResult
    public func adopt(epoch: Int, now: Date = Date()) -> SubagentTreeCounts {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let everyone = all()
        for var agent in everyone where agent.isInTree && agent.adoptedEpoch < epoch {
            agent.adoptedEpoch = epoch
            write(agent)
        }
        stampEligibility(now: now)
        return Self.counts(in: all())
    }

    /// Migration steps 1–2: open legacy sub-agents become orbitals (names that clash get a
    /// number), and legacy results move to the pilot's queue as final, waking results.
    /// Runs again safely: a second run finds nothing to do. Never closes anything, even
    /// past `maxOrbitals`; new starts are refused until the count is under the cap.
    @discardableResult
    public func migrateLegacy(now: Date = Date()) -> SubagentMigrationReport {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let everyone = all()
        var taken = Set(everyone.filter { $0.parentRef == .pilot }.map { $0.name.lowercased() })
        var renamed: [SubagentMigrationReport.Rename] = []
        var newNames: [String: String] = [:]
        var migrated = 0
        for var agent in everyone {
            guard case .legacySeat(let seat) = agent.parentRef else { continue }
            var chosen = agent.name
            var counter = 2
            while taken.contains(chosen.lowercased()) { chosen = "\(agent.name)\(counter)"; counter += 1 }
            taken.insert(chosen.lowercased())
            if chosen != agent.name {
                renamed.append(.init(seat: seat, from: agent.name, to: chosen))
                newNames[agent.id] = chosen
            }
            agent.parent = Self.pilotQueue
            agent.level = 1
            agent.requestedBy = seat
            agent.name = chosen
            agent.path = chosen
            agent.replyTo = Seats.owner
            agent.hops = 0
            write(agent)
            migrated += 1
        }

        var moved = 0
        let queues = (try? FileManager.default.contentsOfDirectory(at: resultsRoot, includingPropertiesForKeys: nil)) ?? []
        for queueFolder in queues {
            let queue = queueFolder.lastPathComponent
            guard queue != Self.pilotQueue, !queue.hasPrefix("sub-"), !queue.hasPrefix(".") else { continue }
            for file in resultFiles(queue) {
                guard var result = decodeResult(file) else { continue }
                if let name = newNames[result.subagentID] {
                    result.name = name
                    result.path = name
                }
                result.replyTo = Seats.owner
                result.hops = 0
                result.kind = .final
                result.wakes = true
                result.level = 1
                let pilotFolder = resultsFolder(Self.pilotQueue)
                try? FileManager.default.createDirectory(at: pilotFolder, withIntermediateDirectories: true)
                var destination = pilotFolder.appendingPathComponent(file.lastPathComponent)
                if FileManager.default.fileExists(atPath: destination.path) {
                    destination = pilotFolder.appendingPathComponent("\(Mailbox.makeID(now: now)).json")
                }
                if (try? JSONEncoder().encode(result).write(to: destination, options: .atomic)) != nil {
                    try? FileManager.default.removeItem(at: file)
                    moved += 1
                }
            }
            try? FileManager.default.removeItem(at: queueFolder.appendingPathComponent(".claimed"))
            if ((try? FileManager.default.contentsOfDirectory(atPath: queueFolder.path)) ?? []).isEmpty {
                try? FileManager.default.removeItem(at: queueFolder)
            }
        }
        stampEligibility(now: now)
        return SubagentMigrationReport(orbitals: migrated, renamed: renamed, resultsMoved: moved)
    }

    // MARK: Expiry and pinning

    /// Idle, unpinned, and with no unfinished dependency.
    ///
    /// A report that is still queued or claimed is unfinished, including an interim result and a
    /// child report that has not been folded into a turn or acknowledged. A live child blocks its
    /// parent while that child is working, failed, pinned, or itself waiting on a dependency.
    /// A child that is only inside its own grace period does not block the parent. Failed agents
    /// stay until they are closed. The grace clock is not part of this decision.
    public static func isExpiryEligible(
        agent: Subagent,
        liveChildren: [Subagent],
        pendingReportIDs: Set<String>
    ) -> Bool {
        if agent.pinned || agent.status != .idle || pendingReportIDs.contains(agent.id) { return false }
        return liveChildren.allSatisfy { child in
            isExpiryEligible(agent: child, liveChildren: [], pendingReportIDs: pendingReportIDs)
        }
    }

    /// Pins or unpins a live agent. Pinning cancels its clock. Unpinning starts the clock only
    /// once the agent is otherwise eligible. Close still removes a pinned agent.
    @discardableResult
    public func setPinned(id: String, pinned: Bool, now: Date = Date()) -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard var agent = get(id: id) else { return false }
        agent.pinned = pinned
        if pinned { agent.eligibleSince = nil }
        write(agent)
        _ = retireExpired(now: now)
        return true
    }

    /// Moves every live agent whose grace has elapsed into `retired/`. Call under no other lock.
    /// Work acceptance and result delivery run the same decision on `lock` before they commit.
    @discardableResult
    public func expire(now: Date = Date()) -> [Subagent] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return retireExpired(now: now)
    }

    /// Updates clocks, then retires agents whose grace has elapsed. Call inside the lock.
    /// Children go first. A parent that becomes eligible only because a child just left
    /// starts its clock at `now` and stays for this pass.
    @discardableResult
    private func retireExpired(now: Date) -> [Subagent] {
        stampEligibility(now: now)
        let due = all().filter { agent in
            guard let since = agent.eligibleSince else { return false }
            return now.timeIntervalSince1970 - since >= Self.expiryGrace
        }.sorted { lhs, rhs in
            if lhs.level != rhs.level { return lhs.level > rhs.level }
            return lhs.id < rhs.id
        }
        for agent in due { retire(agent) }
        if !due.isEmpty { stampEligibility(now: now) }
        return due
    }

    /// Sets or clears `eligibleSince` without moving the clock of an agent that is still eligible.
    /// Call inside the lock.
    private func stampEligibility(now: Date) {
        let agents = all()
        let pending = pendingReportIDs()
        let stamp = now.timeIntervalSince1970
        for var agent in agents {
            let children = agents.filter { $0.parentRef == .orbital(agent.id) }
            let eligible = Self.isExpiryEligible(agent: agent, liveChildren: children, pendingReportIDs: pending)
            if eligible {
                if agent.eligibleSince == nil {
                    agent.eligibleSince = stamp
                    write(agent)
                }
            } else if agent.eligibleSince != nil {
                agent.eligibleSince = nil
                write(agent)
            }
        }
    }

    /// Authors of results still queued or claimed. Folding or acknowledging a result drops its id.
    private func pendingReportIDs() -> Set<String> {
        var ids = Set<String>()
        let fm = FileManager.default
        let queues = (try? fm.contentsOfDirectory(at: resultsRoot, includingPropertiesForKeys: nil)) ?? []
        for queueFolder in queues {
            let queue = queueFolder.lastPathComponent
            guard !queue.hasPrefix("."), Self.isSafeQueueKey(queue) else { continue }
            for file in resultFiles(queue) {
                if let id = decodeResult(file)?.subagentID { ids.insert(id) }
            }
            let claimedRoot = queueFolder.appendingPathComponent(".claimed", isDirectory: true)
            let seats = (try? fm.contentsOfDirectory(at: claimedRoot, includingPropertiesForKeys: nil)) ?? []
            for seatFolder in seats {
                let files = (try? fm.contentsOfDirectory(at: seatFolder, includingPropertiesForKeys: nil)) ?? []
                for file in files where file.pathExtension == "json" {
                    if let id = decodeResult(file)?.subagentID { ids.insert(id) }
                }
            }
        }
        return ids
    }

    /// Leaves the live crew. The record, transcript and work folder stay.
    private func retire(_ agent: Subagent) {
        guard TurnTraceStore.isSafeNoteID(agent.id) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: retiredFolder, withIntermediateDirectories: true)
        let recordDest = retiredRecordFile(agent.id)
        if fm.fileExists(atPath: recordDest.path) { try? fm.removeItem(at: recordDest) }
        try? JSONEncoder().encode(agent).write(to: recordDest, options: .atomic)
        let transcriptSource = transcriptFile(agent.id)
        let transcriptDest = retiredTranscriptFile(agent.id)
        if fm.fileExists(atPath: transcriptSource.path) {
            if fm.fileExists(atPath: transcriptDest.path) { try? fm.removeItem(at: transcriptDest) }
            try? fm.moveItem(at: transcriptSource, to: transcriptDest)
        }
        try? fm.removeItem(at: recordFile(agent.id))
    }

    // MARK: Files

    private func resultFiles(_ queue: String) -> [URL] {
        guard Self.isSafeQueueKey(queue) else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: resultsFolder(queue), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func decodeResult(_ file: URL) -> SubagentResult? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(SubagentResult.self, from: data)
    }
}

extension Subagent {
    /// The tree position a `parent` value stands for.
    static func parentKind(_ parent: String) -> SubagentParent {
        if parent == SubagentStore.pilotQueue { return .pilot }
        if parent.hasPrefix(SubagentStore.orbitalParentPrefix) {
            return .orbital(String(parent.dropFirst(SubagentStore.orbitalParentPrefix.count)))
        }
        return .legacySeat(parent)
    }
}

// MARK: - Lasting page orbitals

extension SubagentStore {

    /// The open orbital called `name`, created idle and pinned if it is missing. Nothing is
    /// launched: the orbital waits until the pilot gives it work through the usual crew path.
    /// Pinning keeps it in the crew, so changing page or expiry never removes it; only an
    /// explicit close does. Returns nil when the name is invalid or the orbital budget is full.
    @discardableResult
    public func ensureStandingOrbital(name: String, target: String, pilotSeat: String?,
                                      now: Date = Date()) -> Subagent? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let siblings = open(parent: Self.pilotQueue)
        if var existing = siblings.first(where: { $0.name.lowercased() == name.lowercased() }) {
            if !existing.pinned {
                existing.pinned = true
                existing.eligibleSince = nil
                write(existing)
            }
            return existing
        }
        guard Subagents.isValidName(name), siblings.count < budget.maxOrbitals else { return nil }
        let agent = Subagent(
            id: Mailbox.makeID(now: now), parent: Self.pilotQueue, target: target, name: name, status: .idle,
            sessionID: nil, replyTo: Seats.owner, hops: 0, currentTask: nil, token: nil,
            created: now.timeIntervalSince1970, started: nil, level: 1,
            requestedBy: pilotSeat ?? Seats.owner, path: name, pinned: true
        )
        write(agent)
        return agent
    }

    /// Moves an idle orbital to another seat. A working one keeps its seat until it finishes.
    /// The conversation is seat-specific, so it starts fresh on the new seat.
    @discardableResult
    public func retarget(id: String, to target: String) -> Subagent? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let agent = get(id: id) else { return nil }
        guard agent.target != target else { return agent }
        guard agent.status != .working,
              let data = try? JSONEncoder().encode(agent),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        object["target"] = target
        object.removeValue(forKey: "sessionID")
        guard let moved = try? JSONSerialization.data(withJSONObject: object),
              let updated = try? JSONDecoder().decode(Subagent.self, from: moved),
              updated.target == target else { return nil }
        write(updated)
        return updated
    }
}

//
//  EventStore.swift
//  CommsDeckCore
//
//  DATA-02 — SQLite transactional event store.
//
//  One SQLite file (system libsqlite3, WAL mode) holds three tables that follow the
//  records in DATA-01's `docs/TASK_LIFECYCLE.md`:
//
//  * `task_snapshot` — the current state of one task execution, keyed by task ID,
//    with a revision that must advance by exactly one on every write.
//  * `task_event`    — the append-only history; each event has a unique event ID.
//  * `outbox`        — outbound notifications written with the event that caused
//    them; each row has a unique message ID and is delivered later.
//
//  `commit(_:)` writes a snapshot, its event and its outbox rows in one
//  `BEGIN IMMEDIATE … COMMIT`. Any failure (a duplicate ID, a stale revision, a
//  fault injected by a self-check) rolls the whole transaction back, so the
//  previous rows are left exactly as they were.
//
//  The schema version is stored in `PRAGMA user_version` and in the `meta` table
//  and is checked every time the store opens; an unknown version or an unrecognised
//  database is refused rather than altered. `integrity_check` and `foreign_key_check`
//  run on every open and anything but `["ok"]` is refused. The folder is set to exactly
//  0700 and the database file and its `-wal` and `-shm` sidecars to 0600; a failed
//  chmod refuses the open.
//
//  DATA-03 adds leases, heartbeats and durable acknowledgements (schema version 2;
//  a version 1 file gains the three new tables in one transaction on open):
//
//  * `execution_attempt` — one row per claim, with a new attempt ID and a fencing
//    generation that goes up by one with each claim of the same task.
//  * `execution_lease`   — the live lease. Its primary key is the task ID, so the
//    schema itself allows one lease per execution. `claim` checks the snapshot is
//    `queued` and writes the attempt, the lease, the `leased` snapshot and its event
//    in one `BEGIN IMMEDIATE`, so of any number of concurrent claims exactly one wins.
//  * `outbox_ack`        — durable receipts keyed by outbox message ID. An outbox row
//    exists only once its commit has happened, so an ack always follows the commit; a
//    redelivered ack is reported as a duplicate and changes nothing.
//
//  Lease time comes from the clock given to `init` (tests inject one), never from the
//  caller. A heartbeat extends only the current, unexpired lease (matching attempt and
//  generation) and is not a state transition: no revision, event or outbox row.
//  `admitStart` commits `running` and records start admission on the attempt before any
//  launch. On expiry, an attempt with no recorded start admission is proof of no start,
//  so the task goes back to `queued` and can be claimed again; an attempt whose start was
//  admitted goes to `uncertainty`. Either way outbox and acknowledgement rows are kept.
//  A `commit` that carries a lease token is fenced: it is refused unless that token is
//  the current, unexpired lease.
//
//  DATA-04 adds retry policy and command receipts in schema version 3.
//

import Darwin
import Foundation
import SQLite3

/// Why the event store refused an operation.
public enum EventStoreError: Error, Equatable, CustomStringConvertible {
    /// SQLite could not open the file.
    case openFailed(String)
    /// The file's schema version is not one this build understands.
    case unsupportedSchemaVersion(Int)
    /// The file holds tables but no schema version: it is not an event store.
    case unrecognisedDatabase
    /// WAL mode could not be turned on.
    case walUnavailable(String)
    /// An ID that must be unique already exists (`table` names where).
    case duplicateID(table: String, id: String)
    /// The snapshot revision is not the stored revision plus one.
    case staleRevision(taskID: String, expected: Int, found: Int)
    /// An event or outbox row does not belong to the snapshot's task or event.
    case mismatchedRecord(String)
    /// A self-check asked the transaction to fail at this point.
    case injectedFault(EventStoreFault)
    /// `PRAGMA integrity_check` / `foreign_key_check` on open did not return exactly `["ok"]`.
    case integrityFailed([String])
    /// The folder, file or a sidecar could not be set to its owner-only mode.
    case protectionFailed(String)
    /// The store was used after `close()`.
    case closed
    /// Any other SQLite error, with its code and message.
    case sqlite(code: Int32, message: String)
    /// No snapshot exists for this task.
    case unknownTask(String)
    /// The task is not in a state this operation accepts (for example a claim of a `running` task).
    case notClaimable(taskID: String, state: String)
    /// Another live, unexpired lease holds the task.
    case leaseHeld(taskID: String, generation: Int)
    /// The token is not the task's current lease (superseded attempt or generation, or no lease).
    case staleLease(taskID: String, generation: Int)
    /// The token is the current lease but it has expired; only reconciliation may act on it now.
    case leaseExpired(taskID: String, generation: Int)
    /// A lease duration that is not positive.
    case invalidLeaseDuration(TimeInterval)
    /// No outbox row has this message ID.
    case unknownMessage(String)
    case idempotencyConflict(String)
    case illegalTransition(taskID: String, from: String, to: String)
    case retryRefused(taskID: String, reason: RetryRefusal)

    public var description: String {
        switch self {
        case .openFailed(let message): return "openFailed: \(message)"
        case .unsupportedSchemaVersion(let version): return "unsupportedSchemaVersion: \(version)"
        case .unrecognisedDatabase: return "unrecognisedDatabase"
        case .walUnavailable(let mode): return "walUnavailable: journal_mode=\(mode)"
        case .duplicateID(let table, let id): return "duplicateID: \(table) \(id)"
        case .staleRevision(let taskID, let expected, let found):
            return "staleRevision: \(taskID) expected \(expected), found \(found)"
        case .mismatchedRecord(let message): return "mismatchedRecord: \(message)"
        case .injectedFault(let fault): return "injectedFault: \(fault)"
        case .integrityFailed(let lines): return "integrityFailed: \(lines.joined(separator: "; "))"
        case .protectionFailed(let message): return "protectionFailed: \(message)"
        case .closed: return "closed"
        case .sqlite(let code, let message): return "sqlite \(code): \(message)"
        case .unknownTask(let taskID): return "unknownTask: \(taskID)"
        case .notClaimable(let taskID, let state): return "notClaimable: \(taskID) is \(state)"
        case .leaseHeld(let taskID, let generation): return "leaseHeld: \(taskID) generation \(generation)"
        case .staleLease(let taskID, let generation): return "staleLease: \(taskID) generation \(generation)"
        case .leaseExpired(let taskID, let generation): return "leaseExpired: \(taskID) generation \(generation)"
        case .invalidLeaseDuration(let duration): return "invalidLeaseDuration: \(duration)"
        case .idempotencyConflict(let id): return "idempotency_conflict: \(id)"
        case .illegalTransition(let taskID, let from, let to): return "illegal_transition: \(taskID) \(from) -> \(to)"
        case .retryRefused(let taskID, let reason): return "guard_failed: \(taskID) \(reason.rawValue)"
        case .unknownMessage(let messageID): return "unknownMessage: \(messageID)"
        }
    }
}

/// Transaction boundaries where self-checks can interrupt a write.
public enum EventStoreFault: String, Equatable, Sendable {
    case afterSnapshot
    case afterEvent
    case afterOutbox
    /// Inside `claim`, after the attempt and lease rows are written and before the snapshot.
    case afterLease
    case beforeCommit
    case afterCommit
}

/// The current state of one task execution.
public struct TaskSnapshotRecord: Codable, Equatable, Sendable {
    public var taskID: String
    /// Starts at 1 and goes up by exactly one with each committed write.
    public var revision: Int
    /// A lifecycle state name such as `queued` (DATA-01).
    public var state: String
    /// Opaque JSON or text for the rest of the snapshot.
    public var body: String
    public var updatedAt: Date

    public init(taskID: String, revision: Int, state: String, body: String, updatedAt: Date) {
        self.taskID = taskID
        self.revision = revision
        self.state = state
        self.body = body
        self.updatedAt = updatedAt
    }
}

/// One event in a task's history.
public struct TaskEventRecord: Codable, Equatable, Sendable {
    public var eventID: String
    public var taskID: String
    public var kind: String
    public var body: String
    public var recordedAt: Date

    public init(eventID: String, taskID: String, kind: String, body: String, recordedAt: Date) {
        self.eventID = eventID
        self.taskID = taskID
        self.kind = kind
        self.body = body
        self.recordedAt = recordedAt
    }
}

/// One outbound notification, written with the event that caused it.
public struct OutboxRecord: Codable, Equatable, Sendable {
    public var messageID: String
    public var eventID: String
    public var destination: String
    public var body: String
    public var createdAt: Date

    public init(messageID: String, eventID: String, destination: String, body: String, createdAt: Date) {
        self.messageID = messageID
        self.eventID = eventID
        self.destination = destination
        self.body = body
        self.createdAt = createdAt
    }
}

/// What one transaction writes: a snapshot, the event behind it, and its outbox rows.
public struct EventStoreCommit: Codable, Equatable, Sendable {
    public var snapshot: TaskSnapshotRecord
    public var event: TaskEventRecord
    public var outbox: [OutboxRecord]

    public init(snapshot: TaskSnapshotRecord, event: TaskEventRecord, outbox: [OutboxRecord] = []) {
        self.snapshot = snapshot
        self.event = event
        self.outbox = outbox
    }
}

public enum RetryClassification: String, Codable, Sendable {
    case nonIdempotent
    /// The caller verified the external idempotency guarantee for the operation key.
    case idempotent
}

public enum RetryRefusal: String, Sendable {
    case invalidPolicy
    case unsafeRepetition
    case budgetExhausted
    case beforeEligibility
    case deadlinePassed
}

/// Configure once when creating a queued execution. Delay is the minimum time before retry.
public struct TaskRetryPolicy: Codable, Equatable, Sendable {
    public let classification: RetryClassification
    public let operationKey: String?
    public internal(set) var remainingBudget: Int
    public let delay: TimeInterval
    public let deadline: Date?
    public internal(set) var eligibleAt: Date?

    public init(classification: RetryClassification, operationKey: String? = nil,
                remainingBudget: Int, delay: TimeInterval, deadline: Date? = nil) {
        self.classification = classification
        self.operationKey = operationKey
        self.remainingBudget = remainingBudget
        self.delay = delay
        self.deadline = deadline
    }
}

private struct CommandContent: Encodable {
    let batch: EventStoreCommit
    let lease: LeaseToken?
    let retryPolicy: TaskRetryPolicy?
}

/// What a worker holds after a winning claim and must present to heartbeat, admit a
/// start, release, or make a fenced commit.
public struct LeaseToken: Codable, Equatable, Sendable {
    public var taskID: String
    public var attemptID: String
    /// The fencing generation: 1 for the task's first claim, plus one for each later claim.
    public var generation: Int

    public init(taskID: String, attemptID: String, generation: Int) {
        self.taskID = taskID
        self.attemptID = attemptID
        self.generation = generation
    }
}

/// The task's live lease row (present until release or reconciliation).
public struct LeaseRecord: Equatable, Sendable {
    public var token: LeaseToken
    public var holder: String
    public var expiresAt: Date
    public var heartbeatAt: Date
}

/// How an attempt ended.
public enum AttemptOutcome: String, Equatable, Sendable {
    /// The worker released the lease before any start was admitted; the task is `queued`.
    case released
    /// The lease expired with no start admitted (proof of no start); the task is `queued`.
    case expiredNoStart = "expired-no-start"
    /// The lease expired after start admission with the effect unresolved; the task is `uncertainty`.
    case uncertain
    /// The lease expired after the task had already left `leased`/`running`; its state is kept.
    case expired
    case review, complete, failed, paused, cancelled, timeout
}

/// One claim of a task.
public struct AttemptRecord: Equatable, Sendable {
    public var attemptID: String
    public var taskID: String
    public var generation: Int
    public var holder: String
    public var claimedAt: Date
    /// Set when `admitStart` committed `running` for this attempt.
    public var startAdmittedAt: Date?
    public var closedAt: Date?
    public var outcome: AttemptOutcome?
}

/// A durable receipt for one outbox message.
public struct OutboxAcknowledgement: Equatable, Sendable {
    public var messageID: String
    public var receipt: String
    public var acknowledgedAt: Date
}

/// The answer to `acknowledge`: a new receipt, or a redelivery of one already stored.
public enum AcknowledgeResult: Equatable, Sendable {
    case recorded(OutboxAcknowledgement)
    /// The message was already acknowledged; the stored receipt is returned unchanged.
    case duplicate(OutboxAcknowledgement)
}

/// What reconciliation did with one expired lease.
public struct LeaseReconciliation: Equatable, Sendable {
    public var token: LeaseToken
    public var outcome: AttemptOutcome
    /// The task's state after reconciliation.
    public var state: String

    public init(token: LeaseToken, outcome: AttemptOutcome, state: String) {
        self.token = token
        self.outcome = outcome
        self.state = state
    }
}

/// Row counts, for checks and diagnostics.
public struct EventStoreCounts: Equatable, Sendable {
    public var snapshots: Int
    public var events: Int
    public var outbox: Int
    public var attempts: Int
    public var leases: Int
    public var acknowledgements: Int

    public init(snapshots: Int, events: Int, outbox: Int, attempts: Int = 0, leases: Int = 0, acknowledgements: Int = 0) {
        self.snapshots = snapshots
        self.events = events
        self.outbox = outbox
        self.attempts = attempts
        self.leases = leases
        self.acknowledgements = acknowledgements
    }
}

/// A SQLite-backed store that commits task snapshots, events and outbox rows together.
/// Every call is serialised by a lock; one instance owns one connection.
public final class EventStore: @unchecked Sendable {

    /// The schema version this build writes and accepts.
    public static let schemaVersion = 4

    /// The database file name inside the store's folder.
    public static let fileName = "events.sqlite3"

    /// The folder holding the database.
    public let folder: URL

    /// The database file.
    public var file: URL { folder.appendingPathComponent(Self.fileName) }

    /// The `-wal` and `-shm` sidecars SQLite keeps beside the file in WAL mode.
    public var sidecars: [URL] {
        ["-wal", "-shm"].map { folder.appendingPathComponent(Self.fileName + $0) }
    }

    private var db: OpaquePointer?
    private let lock = NSLock()
    /// The trusted clock for lease expiry, heartbeats and acknowledgement times.
    private let clock: @Sendable () -> Date
    private let faultHook: (@Sendable (EventStoreFault) throws -> Void)?

    /// Opens (or creates) the store in `folder`. The folder is made or tightened to
    /// 0700 and the file to 0600; WAL mode is required; the schema version is checked.
    /// `clock` supplies the time for every lease guard; self-checks inject one.
    public convenience init(folder: URL, clock: @escaping @Sendable () -> Date = { Date() }) throws {
        try self.init(folder: folder, clock: clock, faultHook: nil)
    }

    /// The hook runs under the store lock. The post-commit hook is for process
    /// termination tests and runs after SQLite has made the write durable.
    @_spi(SelfTest)
    public init(folder: URL, clock: @escaping @Sendable () -> Date,
                faultHook: (@Sendable (EventStoreFault) throws -> Void)?) throws {
        self.clock = clock
        self.faultHook = faultHook
        try LocalStateProtection.ensureFolder(folder, tighten: true)
        // The store folder itself must be a real folder owned by this user. Links above
        // it (such as /var -> /private/var) are resolved, because SQLITE_OPEN_NOFOLLOW
        // refuses a link anywhere in the path.
        var info = Darwin.stat()
        guard lstat(folder.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else {
            throw EventStoreError.openFailed("\(folder.lastPathComponent) is not a folder owned by this user")
        }
        // realpath, not `resolvingSymlinksInPath`, which strips `/private` and so puts the link back.
        guard let real = Darwin.realpath(folder.path, nil) else {
            throw EventStoreError.openFailed("\(folder.lastPathComponent): errno \(errno)")
        }
        self.folder = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        free(real)
        // Repair the folder before the file is made: an owner-only 0500 folder would
        // otherwise refuse the file and the WAL sidecars.
        try Self.protectFolder(self.folder)
        try Self.prepareFile(file)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
        let status = sqlite3_open_v2(file.path, &handle, flags, nil)
        guard status == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(status)"
            if let handle { sqlite3_close_v2(handle) }
            throw EventStoreError.openFailed(message)
        }
        db = handle
        do {
            sqlite3_extended_result_codes(handle, 1)
            sqlite3_busy_timeout(handle, 5_000)
            let mode = try queryText("PRAGMA journal_mode=WAL;") ?? ""
            guard mode.lowercased() == "wal" else { throw EventStoreError.walUnavailable(mode) }
            try execute("PRAGMA synchronous=FULL;")
            try execute("PRAGMA foreign_keys=ON;")
            try checkOrCreateSchema()
            // Refuse a damaged file rather than write on top of it.
            let integrity = try integrityLines()
            guard integrity == ["ok"] else { throw EventStoreError.integrityFailed(integrity) }
            try protectFiles()
        } catch {
            sqlite3_close_v2(handle)
            db = nil
            throw error
        }
    }

    deinit {
        if let db { sqlite3_close_v2(db) }
    }

    /// Closes the connection. Later calls throw `EventStoreError.closed`.
    public func close() {
        lock.lock(); defer { lock.unlock() }
        if let db { sqlite3_close_v2(db) }
        db = nil
        try? protectFiles()
    }

    // MARK: - Writing

    /// Commits `batch` in one transaction: the snapshot (new at revision 1, or the stored
    /// revision plus one), the event and every outbox row. Any error rolls everything back.
    /// `fault` makes the transaction fail at that point; it is for self-checks.
    /// With `lease`, the write is fenced: it is refused (`staleLease` / `leaseExpired`)
    /// unless the token is the task's current, unexpired lease. Without it the write is a
    /// supervisor write and is not fenced.
    ///
    /// Replaying a committed command returns its original snapshot, even after its lease expires.
    /// The caller attests to quiescence and known effects when committing a settled attempt outcome.
    @discardableResult
    public func commit(_ batch: EventStoreCommit, lease: LeaseToken? = nil, fault: EventStoreFault? = nil,
                       commandID: String? = nil, retryPolicy: TaskRetryPolicy? = nil) throws -> TaskSnapshotRecord {
        lock.lock(); defer { lock.unlock() }
        let taskID = batch.snapshot.taskID
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try execute("BEGIN IMMEDIATE;")
        do {
            var commandContent: String?
            if let commandID {
                commandContent = try encoder.encode(CommandContent(batch: batch, lease: lease, retryPolicy: retryPolicy))
                    .base64EncodedString()
                let existing = try rows("SELECT content, decision FROM command_receipt WHERE command_id = ?1;",
                                        [.text(commandID)]) { ($0.text(0), $0.text(1)) }.first
                if let (content, decision) = existing {
                    guard content == commandContent else { throw EventStoreError.idempotencyConflict(commandID) }
                    let snapshot = try JSONDecoder().decode(TaskSnapshotRecord.self, from: Data(decision.utf8))
                    try execute("COMMIT;")
                    return snapshot
                }
            }
            guard batch.event.taskID == taskID else {
                throw EventStoreError.mismatchedRecord("event \(batch.event.eventID) is for \(batch.event.taskID), not \(taskID)")
            }
            for row in batch.outbox where row.eventID != batch.event.eventID {
                throw EventStoreError.mismatchedRecord("outbox \(row.messageID) is for \(row.eventID), not \(batch.event.eventID)")
            }
            if let lease, lease.taskID != taskID {
                throw EventStoreError.mismatchedRecord("lease is for \(lease.taskID), not \(taskID)")
            }
            let now = clock()
            if let lease { _ = try requireLiveLease(lease, now: now) }
            let current = try snapshotRow(taskID)
            let expected = (current?.revision ?? 0) + 1
            guard batch.snapshot.revision == expected else {
                throw EventStoreError.staleRevision(taskID: taskID, expected: expected, found: batch.snapshot.revision)
            }
            let next = batch.snapshot.state
            try applyRetryTransition(taskID, from: current?.state, to: next, now: now)
            try writeBatch(batch, fault: fault, now: now)
            if let retryPolicy {
                guard current == nil, next == "queued", retryPolicy.remainingBudget >= 0,
                      retryPolicy.delay.isFinite, retryPolicy.delay >= 0, retryPolicy.eligibleAt == nil,
                      retryPolicy.deadline?.timeIntervalSince1970.isFinite ?? true,
                      retryPolicy.classification != .idempotent || Self.hasOperationKey(retryPolicy) else {
                    throw EventStoreError.retryRefused(taskID: taskID, reason: .invalidPolicy)
                }
                try saveRetryPolicy(taskID, retryPolicy)
            }
            if current?.state != next, let live = try leaseRow(taskID), !Self.leasedStates.contains(next),
               let outcome = next == "uncertainty" ? .uncertain : AttemptOutcome(rawValue: next) {
                try closeAttempt(live.token, outcome: outcome, now: now)
            }
            if let commandID, let commandContent {
                let decision = try encoder.encode(batch.snapshot)
                try run("INSERT INTO command_receipt (command_id, content, decision) VALUES (?1, ?2, ?3);",
                        table: "command_receipt", id: commandID,
                        [.text(commandID), .text(commandContent), .text(String(decoding: decision, as: UTF8.self))])
            }
            try commitMutation()
            return batch.snapshot
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func applyRetryTransition(_ taskID: String, from: String?, to: String, now: Date) throws {
        let policy = try retryPolicyRow(taskID)
        if let from {
            let allowed: Set<String>?
            switch from {
            case "complete", "cancelled": allowed = []
            case "failed", "timeout": allowed = ["retry"]
            case "retry": allowed = ["queued", "paused", "cancelled", "timeout"]
            case "paused": allowed = ["queued", "cancelled"]
            case "uncertainty": allowed = ["review", "complete", "failed", "paused", "cancelled", "timeout"]
            case "running": allowed = ["running", "review", "complete", "failed", "paused", "cancelled", "timeout", "uncertainty"]
            case "queued" where policy != nil: allowed = ["queued", "paused", "cancelled", "timeout"]
            case "leased" where policy != nil: allowed = ["leased", "paused", "cancelled", "timeout", "uncertainty"]
            case "review" where policy != nil: allowed = ["review", "complete", "failed", "cancelled"]
            default: allowed = nil
            }
            if allowed?.contains(to) == false {
                throw EventStoreError.illegalTransition(taskID: taskID, from: from, to: to)
            }
        }
        if to == "retry" {
            guard from == "failed" || from == "timeout" else {
                throw EventStoreError.illegalTransition(taskID: taskID, from: from ?? "", to: to)
            }
            var retry = try requireRetryPolicy(taskID, policy)
            let eligibleAt = now.addingTimeInterval(retry.delay)
            guard eligibleAt.timeIntervalSince1970.isFinite, retry.deadline.map({ eligibleAt < $0 }) ?? true else {
                throw EventStoreError.retryRefused(taskID: taskID, reason: .deadlinePassed)
            }
            retry.eligibleAt = eligibleAt
            try saveRetryPolicy(taskID, retry)
        } else if to == "queued", from == "retry" || from == "paused" {
            try checkDispatch(taskID, policy: policy, now: now, repeating: from == "retry")
        } else if Self.leasedStates.contains(to), from != to, policy != nil {
            // Managed executions enter these states through claim/admitStart.
            throw EventStoreError.illegalTransition(taskID: taskID, from: from ?? "", to: to)
        } else if to == "paused", from == "running" || from == "uncertainty" || (from == "retry" && policy?.eligibleAt == nil) {
            // A pause after a possible start must preserve the repeat-dispatch guard,
            // including for legacy executions that have no attempt or retry policy.
            var paused = policy ?? TaskRetryPolicy(classification: .nonIdempotent, remainingBudget: 0, delay: 0)
            if paused.eligibleAt == nil {
                let eligibleAt = now.addingTimeInterval(paused.delay)
                guard eligibleAt.timeIntervalSince1970.isFinite else {
                    throw EventStoreError.retryRefused(taskID: taskID, reason: .invalidPolicy)
                }
                paused.eligibleAt = eligibleAt
                try saveRetryPolicy(taskID, paused)
            }
        }
    }

    private static func hasOperationKey(_ policy: TaskRetryPolicy) -> Bool {
        !(policy.operationKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func requireRetryPolicy(_ taskID: String, _ policy: TaskRetryPolicy?) throws -> TaskRetryPolicy {
        guard let policy, policy.classification == .idempotent, Self.hasOperationKey(policy) else {
            throw EventStoreError.retryRefused(taskID: taskID, reason: .unsafeRepetition)
        }
        guard policy.remainingBudget > 0 else {
            throw EventStoreError.retryRefused(taskID: taskID, reason: .budgetExhausted)
        }
        return policy
    }

    /// Check at requeue, claim and start so an intervening delay cannot bypass the deadline.
    private func checkDispatch(_ taskID: String, policy: TaskRetryPolicy?, now: Date, repeating: Bool = false) throws {
        if let deadline = policy?.deadline, now >= deadline {
            throw EventStoreError.retryRefused(taskID: taskID, reason: .deadlinePassed)
        }
        let started = try rows("""
            SELECT 1 FROM execution_attempt WHERE task_id = ?1 AND start_admitted_at IS NOT NULL LIMIT 1;
            """, [.text(taskID)]) { $0.int(0) }.first != nil
        if repeating || started || policy?.eligibleAt != nil {
            let policy = try requireRetryPolicy(taskID, policy)
            guard let eligibleAt = policy.eligibleAt, now >= eligibleAt else {
                throw EventStoreError.retryRefused(taskID: taskID, reason: .beforeEligibility)
            }
        }
    }

    /// Writes one batch inside an open transaction. Call with the lock held.
    private func writeBatch(_ batch: EventStoreCommit, fault: EventStoreFault? = nil, now: Date) throws {
        do {
            let taskID = batch.snapshot.taskID
            let current = try snapshotRow(taskID)
            let expected = (current?.revision ?? 0) + 1
            guard batch.snapshot.revision == expected else {
                throw EventStoreError.staleRevision(taskID: taskID, expected: expected, found: batch.snapshot.revision)
            }
            let s = batch.snapshot
            try run("""
                INSERT INTO task_snapshot (task_id, revision, state, body, updated_at) VALUES (?1, ?2, ?3, ?4, ?5)
                ON CONFLICT(task_id) DO UPDATE SET revision = ?2, state = ?3, body = ?4, updated_at = ?5;
                """, table: "task_snapshot", id: s.taskID,
                [.text(s.taskID), .int(s.revision), .text(s.state), .text(s.body), .real(s.updatedAt.timeIntervalSince1970)])
            if fault == .afterSnapshot { throw EventStoreError.injectedFault(.afterSnapshot) }

            let e = batch.event
            try run("""
                INSERT INTO task_event (event_id, task_id, revision, kind, body, recorded_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6);
                """, table: "task_event", id: e.eventID,
                [.text(e.eventID), .text(e.taskID), .int(s.revision), .text(e.kind), .text(e.body),
                 .real(e.recordedAt.timeIntervalSince1970)])
            if fault == .afterEvent { throw EventStoreError.injectedFault(.afterEvent) }

            var outgoing = batch.outbox
            if s.state == "uncertainty", current?.state != "uncertainty" {
                outgoing.append(OutboxRecord(messageID: "review-requested-\(e.eventID)", eventID: e.eventID,
                                             destination: "review", body: "{\"taskID\":\(Self.jsonString(taskID))}",
                                             createdAt: now))
            }
            for row in outgoing {
                try run("""
                    INSERT INTO outbox (message_id, event_id, destination, body, created_at) VALUES (?1, ?2, ?3, ?4, ?5);
                    """, table: "outbox", id: row.messageID,
                    [.text(row.messageID), .text(row.eventID), .text(row.destination), .text(row.body),
                     .real(row.createdAt.timeIntervalSince1970)])
            }
            if fault == .afterOutbox { throw EventStoreError.injectedFault(.afterOutbox) }
        }
    }

    // MARK: - Leases (DATA-03)

    /// States `claim` accepts.
    private static let claimableStates: Set<String> = ["queued"]
    /// States an expired lease's task can be in for reconciliation to move it.
    private static let leasedStates: Set<String> = ["leased", "running"]

    /// Claims `taskID` for `holder` for `duration` seconds. In one transaction: any
    /// expired lease on the task is reconciled first, then the claim requires no live
    /// lease and a `queued` snapshot, and writes a new attempt (new attempt ID, next
    /// fencing generation), the lease, and the `leased` snapshot with its event.
    /// Exactly one of any concurrent claims wins; the others get `leaseHeld` (or
    /// `notClaimable`) and hold nothing.
    @discardableResult
    public func claim(_ taskID: String, holder: String, for duration: TimeInterval,
                      fault: EventStoreFault? = nil) throws -> LeaseToken {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw EventStoreError.closed }
        guard duration > 0, duration.isFinite else { throw EventStoreError.invalidLeaseDuration(duration) }
        try execute("BEGIN IMMEDIATE;")
        do {
            let now = clock()
            _ = try reconcile(taskID, now: now)
            var refusal: EventStoreError?
            if let live = try leaseRow(taskID) {
                refusal = .leaseHeld(taskID: taskID, generation: live.token.generation)
            } else if let snapshot = try snapshotRow(taskID) {
                if !Self.claimableStates.contains(snapshot.state) {
                    refusal = .notClaimable(taskID: taskID, state: snapshot.state)
                }
            } else {
                refusal = .unknownTask(taskID)
            }
            if let refusal {
                // Keep any reconciliation done above; the claim itself wrote nothing.
                try execute("COMMIT;")
                throw refusal
            }
            do {
                try checkDispatch(taskID, policy: try retryPolicyRow(taskID), now: now)
            } catch let error as EventStoreError {
                if case .retryRefused = error { try execute("COMMIT;") }
                throw error
            }
            let generation = (try rows("SELECT MAX(generation) FROM execution_attempt WHERE task_id = ?1;",
                                       [.text(taskID)]) { $0.int(0) }.first ?? 0) + 1
            let token = LeaseToken(taskID: taskID, attemptID: "att-\(UUID().uuidString.lowercased())", generation: generation)
            try run("""
                INSERT INTO execution_attempt (attempt_id, task_id, generation, holder, claimed_at) VALUES (?1, ?2, ?3, ?4, ?5);
                """, table: "execution_attempt", id: token.attemptID,
                [.text(token.attemptID), .text(taskID), .int(generation), .text(holder), .real(now.timeIntervalSince1970)])
            try run("""
                INSERT INTO execution_lease (task_id, attempt_id, generation, holder, expires_at, heartbeat_at)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6);
                """, table: "execution_lease", id: taskID,
                [.text(taskID), .text(token.attemptID), .int(generation), .text(holder),
                 .real(now.addingTimeInterval(duration).timeIntervalSince1970), .real(now.timeIntervalSince1970)])
            if fault == .afterLease { throw EventStoreError.injectedFault(.afterLease) }
            try transition(taskID, to: "leased", kind: "lease.claimed", eventID: "lease-claimed-\(token.attemptID)",
                           token: token, detail: "\"holder\":\(Self.jsonString(holder))", now: now)
            try commitMutation()
            return token
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Extends the current, unexpired lease to `duration` seconds from now (never
    /// shortening it) and returns the new expiry. Not a state transition: no revision,
    /// event or outbox row is written. A superseded token gets `staleLease`, an expired
    /// one `leaseExpired`.
    @discardableResult
    public func heartbeat(_ token: LeaseToken, extendBy duration: TimeInterval) throws -> Date {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw EventStoreError.closed }
        guard duration > 0, duration.isFinite else { throw EventStoreError.invalidLeaseDuration(duration) }
        try execute("BEGIN IMMEDIATE;")
        do {
            let now = clock()
            let lease = try requireLiveLease(token, now: now)
            let expiry = max(lease.expiresAt, now.addingTimeInterval(duration))
            try run("""
                UPDATE execution_lease SET expires_at = ?1, heartbeat_at = ?2
                WHERE task_id = ?3 AND attempt_id = ?4 AND generation = ?5;
                """, table: "execution_lease", id: token.taskID,
                [.real(expiry.timeIntervalSince1970), .real(now.timeIntervalSince1970),
                 .text(token.taskID), .text(token.attemptID), .int(token.generation)])
            try commitMutation()
            return expiry
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Admits the start of the current attempt: requires the live lease and a `leased`
    /// snapshot, records the admission on the attempt and commits `running`, all before
    /// any launch or effect. After this, expiry can no longer prove that nothing started.
    public func admitStart(_ token: LeaseToken) throws {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw EventStoreError.closed }
        try execute("BEGIN IMMEDIATE;")
        do {
            let now = clock()
            _ = try requireLiveLease(token, now: now)
            let state = try snapshotRow(token.taskID)?.state ?? ""
            guard state == "leased" else { throw EventStoreError.notClaimable(taskID: token.taskID, state: state) }
            let policy = try retryPolicyRow(token.taskID)
            try checkDispatch(token.taskID, policy: policy, now: now)
            if var policy, policy.eligibleAt != nil {
                policy.remainingBudget -= 1
                policy.eligibleAt = nil
                try saveRetryPolicy(token.taskID, policy)
            }
            try run("UPDATE execution_attempt SET start_admitted_at = ?1 WHERE attempt_id = ?2;",
                    table: "execution_attempt", id: token.attemptID,
                    [.real(now.timeIntervalSince1970), .text(token.attemptID)])
            try transition(token.taskID, to: "running", kind: "attempt.start-admitted",
                           eventID: "start-admitted-\(token.attemptID)", token: token, detail: nil, now: now)
            try commitMutation()
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Releases the current lease before any start was admitted: the attempt closes as
    /// `released` and the task returns to `queued`. At or after the stored retry deadline the
    /// attempt instead closes as `timeout` and the task goes to `timeout`, in the same transaction.
    /// A started attempt cannot be released this way (`notClaimable` with state `running`).
    public func release(_ token: LeaseToken) throws {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw EventStoreError.closed }
        try execute("BEGIN IMMEDIATE;")
        do {
            let now = clock()
            _ = try requireLiveLease(token, now: now)
            let state = try snapshotRow(token.taskID)?.state ?? ""
            guard state == "leased", try attemptRow(token.attemptID)?.startAdmittedAt == nil else {
                throw EventStoreError.notClaimable(taskID: token.taskID, state: state)
            }
            if try deadlineReached(token.taskID, now: now) {
                // No start, but the dispatch window has closed: requeueing would schedule work past it.
                try closeAttempt(token, outcome: .timeout, now: now)
                try transition(token.taskID, to: "timeout", kind: "lease.released",
                               eventID: "lease-released-\(token.attemptID)", token: token,
                               detail: "\"outcome\":\(Self.jsonString(AttemptOutcome.timeout.rawValue))", now: now)
            } else {
                try closeAttempt(token, outcome: .released, now: now)
                try transition(token.taskID, to: "queued", kind: "lease.released",
                               eventID: "lease-released-\(token.attemptID)", token: token, detail: nil, now: now)
            }
            try commitMutation()
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Reconciles every lease whose expiry has passed by the store's clock. With no
    /// start admitted the task returns to `queued` (it can be claimed again), or to `timeout`
    /// at or after its stored retry deadline; with a start admitted it goes to `uncertainty`. Outbox and acknowledgement rows are not touched.
    @discardableResult
    public func reconcileExpiredLeases() throws -> [LeaseReconciliation] {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw EventStoreError.closed }
        try execute("BEGIN IMMEDIATE;")
        do {
            let now = clock()
            let expired = try rows("SELECT task_id FROM execution_lease WHERE expires_at <= ?1 ORDER BY task_id;",
                                   [.real(now.timeIntervalSince1970)]) { $0.text(0) }
            var done: [LeaseReconciliation] = []
            for taskID in expired {
                if let result = try reconcile(taskID, now: now) { done.append(result) }
            }
            try commitMutation()
            return done
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Reconciles `taskID`'s lease if it has expired. Call inside a transaction.
    private func reconcile(_ taskID: String, now: Date) throws -> LeaseReconciliation? {
        guard let lease = try leaseRow(taskID), lease.expiresAt <= now else { return nil }
        let started = try attemptRow(lease.token.attemptID)?.startAdmittedAt != nil
        let state = try snapshotRow(taskID)?.state ?? ""
        let outcome: AttemptOutcome
        let next: String
        if !Self.leasedStates.contains(state) {
            (outcome, next) = (started ? .expired : .expiredNoStart, state)
        } else if started {
            (outcome, next) = (.uncertain, "uncertainty")
        } else if try deadlineReached(taskID, now: now) {
            (outcome, next) = (.timeout, "timeout")
        } else {
            (outcome, next) = (.expiredNoStart, "queued")
        }
        try closeAttempt(lease.token, outcome: outcome, now: now)
        if next != "complete", next != "cancelled" {
            try transition(taskID, to: next, kind: "lease.expired", eventID: "lease-expired-\(lease.token.attemptID)",
                       token: lease.token, detail: "\"outcome\":\(Self.jsonString(outcome.rawValue))", now: now)
        }
        return LeaseReconciliation(token: lease.token, outcome: outcome, state: next)
    }

    /// Whether the task's stored retry deadline exists and `now` is at or past it.
    private func deadlineReached(_ taskID: String, now: Date) throws -> Bool {
        guard let deadline = try retryPolicyRow(taskID)?.deadline else { return false }
        return now >= deadline
    }

    /// Closes the attempt and deletes its lease row. Call inside a transaction.
    private func closeAttempt(_ token: LeaseToken, outcome: AttemptOutcome, now: Date) throws {
        try run("UPDATE execution_attempt SET closed_at = ?1, outcome = ?2 WHERE attempt_id = ?3 AND closed_at IS NULL;",
                table: "execution_attempt", id: token.attemptID,
                [.real(now.timeIntervalSince1970), .text(outcome.rawValue), .text(token.attemptID)])
        try run("DELETE FROM execution_lease WHERE task_id = ?1 AND attempt_id = ?2;", table: "execution_lease",
                id: token.taskID, [.text(token.taskID), .text(token.attemptID)])
    }

    /// Writes the next snapshot revision in state `to` (keeping the body) and its event.
    private func transition(_ taskID: String, to state: String, kind: String, eventID: String,
                            token: LeaseToken, detail: String?, now: Date) throws {
        guard let current = try snapshotRow(taskID) else { throw EventStoreError.unknownTask(taskID) }
        var body = "{\"attempt\":\(Self.jsonString(token.attemptID)),\"generation\":\(token.generation)"
        body += ",\"from\":\(Self.jsonString(current.state)),\"to\":\(Self.jsonString(state))"
        if let detail { body += ",\(detail)" }
        body += "}"
        try writeBatch(EventStoreCommit(
            snapshot: TaskSnapshotRecord(taskID: taskID, revision: current.revision + 1, state: state,
                                         body: current.body, updatedAt: now),
            event: TaskEventRecord(eventID: eventID, taskID: taskID, kind: kind, body: body, recordedAt: now)), now: now)
    }

    /// The token's lease if it is the task's current lease and has not expired.
    private func requireLiveLease(_ token: LeaseToken, now: Date) throws -> LeaseRecord {
        guard let lease = try leaseRow(token.taskID), lease.token == token else {
            throw EventStoreError.staleLease(taskID: token.taskID, generation: token.generation)
        }
        guard lease.expiresAt > now else {
            throw EventStoreError.leaseExpired(taskID: token.taskID, generation: token.generation)
        }
        return lease
    }

    private static func jsonString(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [])) ?? Data("[\"\"]".utf8)
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }

    // MARK: - Acknowledgements (DATA-03)

    /// Records a durable receipt for outbox message `messageID`. The row must already be
    /// committed (`unknownMessage` otherwise). A redelivery of an acknowledged message
    /// returns `.duplicate` with the stored receipt for identical content, or raises an idempotency conflict.
    @discardableResult
    public func acknowledge(_ messageID: String, receipt: String) throws -> AcknowledgeResult {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { throw EventStoreError.closed }
        try execute("BEGIN IMMEDIATE;")
        do {
            if let existing = try acknowledgementRow(messageID) {
                guard existing.receipt.utf8.elementsEqual(receipt.utf8) else {
                    throw EventStoreError.idempotencyConflict(messageID)
                }
                try execute("COMMIT;")
                return .duplicate(existing)
            }
            let known = try rows("SELECT 1 FROM outbox WHERE message_id = ?1;", [.text(messageID)]) { $0.int(0) }
            guard !known.isEmpty else { throw EventStoreError.unknownMessage(messageID) }
            let ack = OutboxAcknowledgement(messageID: messageID, receipt: receipt, acknowledgedAt: clock())
            try run("INSERT INTO outbox_ack (message_id, receipt, acknowledged_at) VALUES (?1, ?2, ?3);",
                    table: "outbox_ack", id: messageID,
                    [.text(messageID), .text(receipt), .real(ack.acknowledgedAt.timeIntervalSince1970)])
            try commitMutation()
            return .recorded(ack)
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func commitMutation() throws {
        try faultHook?(.beforeCommit)
        try execute("COMMIT;")
        try faultHook?(.afterCommit)
    }

    // MARK: - Reading

    /// The stored snapshot for `taskID`, if any.
    public func snapshot(_ taskID: String) throws -> TaskSnapshotRecord? {
        lock.lock(); defer { lock.unlock() }
        return try rows("SELECT task_id, revision, state, body, updated_at FROM task_snapshot WHERE task_id = ?1;",
                        [.text(taskID)]) { s in
            TaskSnapshotRecord(taskID: s.text(0), revision: s.int(1), state: s.text(2), body: s.text(3),
                               updatedAt: Date(timeIntervalSince1970: s.real(4)))
        }.first
    }

    /// Every event for `taskID`, in commit order.
    public func events(_ taskID: String) throws -> [TaskEventRecord] {
        lock.lock(); defer { lock.unlock() }
        return try rows("SELECT event_id, task_id, kind, body, recorded_at FROM task_event WHERE task_id = ?1 ORDER BY sequence;",
                        [.text(taskID)]) { s in
            TaskEventRecord(eventID: s.text(0), taskID: s.text(1), kind: s.text(2), body: s.text(3),
                            recordedAt: Date(timeIntervalSince1970: s.real(4)))
        }
    }

    /// Every outbox row, in commit order.
    public func outbox() throws -> [OutboxRecord] {
        lock.lock(); defer { lock.unlock() }
        return try rows("SELECT message_id, event_id, destination, body, created_at FROM outbox ORDER BY sequence;", []) { s in
            OutboxRecord(messageID: s.text(0), eventID: s.text(1), destination: s.text(2), body: s.text(3),
                         createdAt: Date(timeIntervalSince1970: s.real(4)))
        }
    }

    /// The number of rows in each table.
    public func counts() throws -> EventStoreCounts {
        lock.lock(); defer { lock.unlock() }
        func count(_ table: String) throws -> Int {
            try rows("SELECT COUNT(*) FROM \(table);", []) { $0.int(0) }.first ?? 0
        }
        return EventStoreCounts(snapshots: try count("task_snapshot"), events: try count("task_event"),
                                outbox: try count("outbox"), attempts: try count("execution_attempt"),
                                leases: try count("execution_lease"), acknowledgements: try count("outbox_ack"))
    }

    /// The task's lease row, if one is held (it may have expired and await reconciliation).
    public func lease(_ taskID: String) throws -> LeaseRecord? {
        lock.lock(); defer { lock.unlock() }
        return try leaseRow(taskID)
    }

    /// Every attempt for `taskID`, by generation.
    public func attempts(_ taskID: String) throws -> [AttemptRecord] {
        lock.lock(); defer { lock.unlock() }
        return try rows("\(Self.attemptSelect) WHERE task_id = ?1 ORDER BY generation;", [.text(taskID)], Self.readAttempt)
    }

    public func retryPolicy(_ taskID: String) throws -> TaskRetryPolicy? {
        lock.lock(); defer { lock.unlock() }
        return try retryPolicyRow(taskID)
    }

    private func retryPolicyRow(_ taskID: String) throws -> TaskRetryPolicy? {
        guard let body = try rows("SELECT policy FROM retry_policy WHERE task_id = ?1;", [.text(taskID)],
                                  { $0.text(0) }).first else { return nil }
        return try JSONDecoder().decode(TaskRetryPolicy.self, from: Data(body.utf8))
    }

    private func saveRetryPolicy(_ taskID: String, _ policy: TaskRetryPolicy) throws {
        let data = try JSONEncoder().encode(policy)
        try run("""
            INSERT INTO retry_policy (task_id, policy) VALUES (?1, ?2)
            ON CONFLICT(task_id) DO UPDATE SET policy = excluded.policy;
            """, table: "retry_policy", id: taskID, [.text(taskID), .text(String(decoding: data, as: UTF8.self))])
    }

    /// The stored receipt for `messageID`, if acknowledged.
    public func acknowledgement(_ messageID: String) throws -> OutboxAcknowledgement? {
        lock.lock(); defer { lock.unlock() }
        return try acknowledgementRow(messageID)
    }

    /// Outbox rows with no receipt yet, in commit order: what a deliverer still has to send.
    public func unacknowledgedOutbox() throws -> [OutboxRecord] {
        lock.lock(); defer { lock.unlock() }
        return try rows("""
            SELECT o.message_id, o.event_id, o.destination, o.body, o.created_at FROM outbox o
            LEFT JOIN outbox_ack a ON a.message_id = o.message_id WHERE a.message_id IS NULL ORDER BY o.sequence;
            """, []) { s in
            OutboxRecord(messageID: s.text(0), eventID: s.text(1), destination: s.text(2), body: s.text(3),
                         createdAt: Date(timeIntervalSince1970: s.real(4)))
        }
    }

    private static let attemptSelect =
        "SELECT attempt_id, task_id, generation, holder, claimed_at, start_admitted_at, closed_at, outcome FROM execution_attempt"

    private static func readAttempt(_ s: Row) -> AttemptRecord {
        AttemptRecord(attemptID: s.text(0), taskID: s.text(1), generation: s.int(2), holder: s.text(3),
                      claimedAt: Date(timeIntervalSince1970: s.real(4)),
                      startAdmittedAt: s.optionalReal(5).map(Date.init(timeIntervalSince1970:)),
                      closedAt: s.optionalReal(6).map(Date.init(timeIntervalSince1970:)),
                      outcome: s.isNull(7) ? nil : AttemptOutcome(rawValue: s.text(7)))
    }

    private func attemptRow(_ attemptID: String) throws -> AttemptRecord? {
        try rows("\(Self.attemptSelect) WHERE attempt_id = ?1;", [.text(attemptID)], Self.readAttempt).first
    }

    private func leaseRow(_ taskID: String) throws -> LeaseRecord? {
        try rows("SELECT task_id, attempt_id, generation, holder, expires_at, heartbeat_at FROM execution_lease WHERE task_id = ?1;",
                 [.text(taskID)]) { s in
            LeaseRecord(token: LeaseToken(taskID: s.text(0), attemptID: s.text(1), generation: s.int(2)),
                        holder: s.text(3), expiresAt: Date(timeIntervalSince1970: s.real(4)),
                        heartbeatAt: Date(timeIntervalSince1970: s.real(5)))
        }.first
    }

    private func snapshotRow(_ taskID: String) throws -> TaskSnapshotRecord? {
        try rows("SELECT task_id, revision, state, body, updated_at FROM task_snapshot WHERE task_id = ?1;",
                 [.text(taskID)]) { s in
            TaskSnapshotRecord(taskID: s.text(0), revision: s.int(1), state: s.text(2), body: s.text(3),
                               updatedAt: Date(timeIntervalSince1970: s.real(4)))
        }.first
    }

    private func acknowledgementRow(_ messageID: String) throws -> OutboxAcknowledgement? {
        try rows("SELECT message_id, receipt, acknowledged_at FROM outbox_ack WHERE message_id = ?1;", [.text(messageID)]) { s in
            OutboxAcknowledgement(messageID: s.text(0), receipt: s.text(1), acknowledgedAt: Date(timeIntervalSince1970: s.real(2)))
        }.first
    }

    /// The lines `PRAGMA integrity_check` returns, followed by any `foreign_key_check`
    /// violations. A healthy store returns exactly `["ok"]`.
    public func integrityCheck() throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        return try integrityLines()
    }

    private func integrityLines() throws -> [String] {
        var lines = try rows("PRAGMA integrity_check;", []) { $0.text(0) }
        lines += try rows("PRAGMA foreign_key_check;", []) { "foreign key: \($0.text(0)) rowid \($0.int(1))" }
        return lines
    }

    /// The schema version stored in the open file.
    public func storedSchemaVersion() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        return try rows("PRAGMA user_version;", []) { $0.int(0) }.first ?? 0
    }

    /// Sets the folder to exactly 0700 and the file and any sidecars to exactly 0600.
    /// SQLite creates the sidecars with the file's mode; this also repairs any made under
    /// another one, and clears setuid, setgid and sticky bits (the full 0o7777 mode is
    /// compared, as in `protectFolder` and `prepareFile`). Throws `protectionFailed` if a chmod fails.
    public func protectFiles() throws {
        try Self.protectFolder(folder)
        var info = Darwin.stat()
        for url in [file] + sidecars {
            if lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_mode & 0o7777 != 0o600 {
                guard chmod(url.path, LocalStateProtection.fileMode) == 0 else {
                    throw EventStoreError.protectionFailed("\(url.lastPathComponent): chmod errno \(errno)")
                }
            }
        }
    }

    /// Sets `folder` to exactly 0700 whenever its mode differs, including owner-only
    /// modes such as 0500. Throws `protectionFailed` if it is missing or chmod fails.
    private static func protectFolder(_ folder: URL) throws {
        var info = Darwin.stat()
        guard lstat(folder.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw EventStoreError.protectionFailed("\(folder.lastPathComponent): not a folder")
        }
        let wanted = mode_t(LocalStateProtection.folderMode)
        if info.st_mode & 0o7777 != wanted, chmod(folder.path, wanted) != 0 {
            throw EventStoreError.protectionFailed("\(folder.lastPathComponent): chmod errno \(errno)")
        }
    }


    // These mailbox methods share one connection inside the root lock and this transaction.
    func withMailboxTransaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execute("COMMIT;")
            return result
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    func mailboxManifest() throws -> MailboxMigration.Manifest? {
        guard let marker = try queryText("SELECT value FROM meta WHERE key = 'mailbox_import';") else { return nil }
        let manifest = try JSONDecoder().decode(MailboxMigration.Manifest.self, from: Data(marker.utf8))
        guard manifest.version == MailboxMigration.version else {
            throw EventStoreError.unsupportedSchemaVersion(manifest.version)
        }
        return manifest
    }

    func finishMailboxImport(_ manifest: MailboxMigration.Manifest) throws {
        let marker = String(decoding: try JSONEncoder().encode(manifest), as: UTF8.self)
        try run("INSERT INTO meta VALUES ('mailbox_import', ?1);",
                table: "meta", id: "mailbox_import", [.text(marker)])
    }

    func mailboxRecords(_ path: String) throws -> [(ordinal: Int, payload: Data)] {
        try rows("SELECT ordinal, payload FROM mailbox_record WHERE path = ?1 ORDER BY ordinal;",
                 [.text(path)]) { ($0.int(0), $0.blob(1)) }
    }

    func mailboxPaths(prefix: String) throws -> [String] {
        try rows("""
            SELECT DISTINCT path FROM mailbox_record
            WHERE substr(path, 1, length(?1)) = ?1 ORDER BY path;
            """, [.text(prefix)]) { $0.text(0) }
    }

    func appendMailboxRecord(_ path: String, _ payload: Data) throws {
        try run("""
            INSERT INTO mailbox_record
            SELECT ?1, COALESCE(MAX(ordinal) + 1, 0), ?2 FROM mailbox_record WHERE path = ?1;
            """, table: "mailbox_record", id: path, [.text(path), .blob(payload)])
    }

    func putMailboxFile(_ path: String, _ payload: Data) throws {
        try run("""
            INSERT INTO mailbox_record VALUES (?1, 0, ?2)
            ON CONFLICT(path, ordinal) DO UPDATE SET payload = excluded.payload;
            """, table: "mailbox_record", id: path, [.text(path), .blob(payload)])
    }

    @discardableResult
    func removeMailboxRecords(_ path: String, ordinal: Int? = nil) throws -> Int {
        let filter = ordinal == nil ? "" : " AND ordinal = ?2"
        var values: [Value] = [.text(path)]
        if let ordinal { values.append(.int(ordinal)) }
        try run("DELETE FROM mailbox_record WHERE path = ?1\(filter);",
                table: "mailbox_record", id: path, values)
        return Int(sqlite3_changes(try connection()))
    }

    // MARK: - Schema

    private static let schemaSQL = """
        CREATE TABLE meta (
            key   TEXT PRIMARY KEY NOT NULL,
            value TEXT NOT NULL
        ) STRICT;
        CREATE TABLE task_snapshot (
            task_id    TEXT PRIMARY KEY NOT NULL,
            revision   INTEGER NOT NULL CHECK (revision >= 1),
            state      TEXT NOT NULL,
            body       TEXT NOT NULL,
            updated_at REAL NOT NULL
        ) STRICT;
        CREATE TABLE task_event (
            sequence    INTEGER PRIMARY KEY AUTOINCREMENT,
            event_id    TEXT NOT NULL UNIQUE,
            task_id     TEXT NOT NULL REFERENCES task_snapshot(task_id),
            revision    INTEGER NOT NULL,
            kind        TEXT NOT NULL,
            body        TEXT NOT NULL,
            recorded_at REAL NOT NULL,
            UNIQUE (task_id, revision)
        ) STRICT;
        CREATE TABLE outbox (
            sequence     INTEGER PRIMARY KEY AUTOINCREMENT,
            message_id   TEXT NOT NULL UNIQUE,
            event_id     TEXT NOT NULL REFERENCES task_event(event_id),
            destination  TEXT NOT NULL,
            body         TEXT NOT NULL,
            created_at   REAL NOT NULL
        ) STRICT;
        CREATE INDEX task_event_by_task ON task_event(task_id, sequence);
        CREATE INDEX outbox_by_event ON outbox(event_id);
        """ + leaseSchemaSQL + retrySchemaSQL

    /// DATA-03 tables: added to a new store, and to a version 1 store on open.
    private static let leaseSchemaSQL = """
        CREATE TABLE execution_attempt (
            attempt_id        TEXT PRIMARY KEY NOT NULL,
            task_id           TEXT NOT NULL REFERENCES task_snapshot(task_id),
            generation        INTEGER NOT NULL CHECK (generation >= 1),
            holder            TEXT NOT NULL,
            claimed_at        REAL NOT NULL,
            start_admitted_at REAL,
            closed_at         REAL,
            outcome           TEXT,
            UNIQUE (task_id, generation)
        ) STRICT;
        CREATE TABLE execution_lease (
            task_id      TEXT PRIMARY KEY NOT NULL REFERENCES task_snapshot(task_id),
            attempt_id   TEXT NOT NULL UNIQUE REFERENCES execution_attempt(attempt_id),
            generation   INTEGER NOT NULL CHECK (generation >= 1),
            holder       TEXT NOT NULL,
            expires_at   REAL NOT NULL,
            heartbeat_at REAL NOT NULL
        ) STRICT;
        CREATE TABLE outbox_ack (
            message_id      TEXT PRIMARY KEY NOT NULL REFERENCES outbox(message_id),
            receipt         TEXT NOT NULL,
            acknowledged_at REAL NOT NULL
        ) STRICT;
        """

    private static let retrySchemaSQL = """
        CREATE TABLE retry_policy (
            task_id TEXT PRIMARY KEY NOT NULL REFERENCES task_snapshot(task_id),
            policy  TEXT NOT NULL
        ) STRICT;
        CREATE TABLE command_receipt (
            command_id TEXT PRIMARY KEY NOT NULL,
            content    TEXT NOT NULL,
            decision   TEXT NOT NULL
        ) STRICT;
        """

    private static let mailboxSchemaSQL = """
        CREATE TABLE mailbox_record (
            path TEXT NOT NULL,
            ordinal INTEGER NOT NULL,
            payload BLOB NOT NULL,
            PRIMARY KEY (path, ordinal)
        ) STRICT;
        """

    private static let version1Tables: Set<String> = ["meta", "task_snapshot", "task_event", "outbox"]
    private static let leaseTables: Set<String> = ["execution_attempt", "execution_lease", "outbox_ack"]
    private static let retryTables: Set<String> = ["retry_policy", "command_receipt"]

    private func checkOrCreateSchema() throws {
        // Read version metadata under the write lock so simultaneous openers serialize migrations.
        try execute("BEGIN IMMEDIATE;")
        do {
            let version = try rows("PRAGMA user_version;", []) { $0.int(0) }.first ?? 0
            let tables = Set(try rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%';", []) {
                $0.text(0)
            })
            if version == 0 {
                guard tables.isEmpty else { throw EventStoreError.unrecognisedDatabase }
                try execute(Self.schemaSQL)
            } else {
                guard (1...Self.schemaVersion).contains(version) else {
                    throw EventStoreError.unsupportedSchemaVersion(version)
                }
                var required = Self.version1Tables
                if version >= 2 { required.formUnion(Self.leaseTables) }
                if version >= 3 { required.formUnion(Self.retryTables) }
                if version >= 4 { required.insert("mailbox_record") }
                guard required.isSubset(of: tables),
                      version >= 2 || tables.isDisjoint(with: Self.leaseTables),
                      version >= 3 || tables.isDisjoint(with: Self.retryTables),
                      version >= 4 || !tables.contains("mailbox_record") else {
                    throw EventStoreError.unrecognisedDatabase
                }
                let recorded = try queryText("SELECT value FROM meta WHERE key = 'schema_version';")
                guard recorded == String(version) else {
                    throw EventStoreError.unsupportedSchemaVersion(Int(recorded ?? "") ?? -1)
                }
                if version == 1 { try execute(Self.leaseSchemaSQL) }
                if version < 3 { try execute(Self.retrySchemaSQL) }
            }
            if version < 4 { try execute(Self.mailboxSchemaSQL) }
            if version != Self.schemaVersion {
                try run("""
                    INSERT INTO meta (key, value) VALUES ('schema_version', ?1)
                    ON CONFLICT(key) DO UPDATE SET value = excluded.value;
                    """, table: "meta", id: "schema_version", [.text(String(Self.schemaVersion))])
                try execute("PRAGMA user_version = \(Self.schemaVersion);")
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Creates the file 0600 before SQLite opens it (so it never exists with the umask's
    /// mode) and tightens an existing one. Refuses a link in place of the file.
    private static func prepareFile(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, LocalStateProtection.fileMode)
        guard fd >= 0 else { throw EventStoreError.openFailed("\(url.lastPathComponent): errno \(errno)") }
        defer { Darwin.close(fd) }
        var info = Darwin.stat()
        guard fstat(fd, &info) == 0 else {
            throw EventStoreError.protectionFailed("\(url.lastPathComponent): fstat errno \(errno)")
        }
        if info.st_mode & 0o7777 != 0o600, fchmod(fd, LocalStateProtection.fileMode) != 0 {
            throw EventStoreError.protectionFailed("\(url.lastPathComponent): fchmod errno \(errno)")
        }
    }

    // MARK: - SQLite helpers (call with the lock held)

    private enum Value {
        case text(String)
        case blob(Data)
        case int(Int)
        case real(Double)
    }

    private struct Row {
        let statement: OpaquePointer
        func text(_ column: Int32) -> String {
            guard let bytes = sqlite3_column_text(statement, column) else { return "" }
            return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, column))),
                          as: UTF8.self)
        }
        func blob(_ column: Int32) -> Data {
            guard let pointer = sqlite3_column_blob(statement, column) else { return Data() }
            return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, column)))
        }

        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func optionalReal(_ column: Int32) -> Double? { isNull(column) ? nil : real(column) }
    }

    /// `SQLITE_CONSTRAINT_PRIMARYKEY` and `SQLITE_CONSTRAINT_UNIQUE` (macros Swift does not import).
    private static let constraintPrimaryKey = SQLITE_CONSTRAINT | (6 << 8)
    private static let constraintUnique = SQLITE_CONSTRAINT | (8 << 8)

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func connection() throws -> OpaquePointer {
        guard let db else { throw EventStoreError.closed }
        return db
    }

    private func error(_ code: Int32) -> EventStoreError {
        let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "closed"
        return .sqlite(code: code, message: message)
    }

    private func execute(_ sql: String) throws {
        let db = try connection()
        let status = sqlite3_exec(db, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw error(status) }
    }

    private func queryText(_ sql: String) throws -> String? {
        try rows(sql, []) { $0.text(0) }.first
    }

    private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer {
        let db = try connection()
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else { throw error(status) }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let bound: Int32
            switch value {
            case .text(let text):
                bound = sqlite3_bind_text64(statement, position, text, UInt64(text.utf8.count),
                                            Self.transient, UInt8(SQLITE_UTF8))
            case .blob(let data):
                bound = data.isEmpty ? sqlite3_bind_zeroblob(statement, position, 0) : data.withUnsafeBytes {
                    sqlite3_bind_blob64(statement, position, $0.baseAddress, UInt64($0.count), Self.transient)
                }
            case .int(let number): bound = sqlite3_bind_int64(statement, position, Int64(number))
            case .real(let number): bound = sqlite3_bind_double(statement, position, number)
            }
            guard bound == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw error(bound)
            }
        }
        return statement
    }

    /// Runs one write statement. A primary-key or unique violation becomes `duplicateID`.
    private func run(_ sql: String, table: String, id: String, _ values: [Value]) throws {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return }
        if status == Self.constraintPrimaryKey || status == Self.constraintUnique {
            throw EventStoreError.duplicateID(table: table, id: id)
        }
        throw error(status)
    }

    private func rows<T>(_ sql: String, _ values: [Value], _ read: (Row) -> T) throws -> [T] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var result: [T] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_ROW { result.append(read(Row(statement: statement))); continue }
            if status == SQLITE_DONE { return result }
            throw error(status)
        }
    }
}

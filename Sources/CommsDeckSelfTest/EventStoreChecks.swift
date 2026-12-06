//
//  EventStoreChecks.swift
//  CommsDeckSelfTest
//
//  DATA-02: the SQLite event store commits a snapshot, an event and outbox rows in one
//  transaction; a failure injected mid-transaction leaves the previous rows unchanged;
//  duplicate event and message IDs and stale revisions are refused without partial
//  writes; after close and reopen the rows are there and `integrity_check` is `ok`; the
//  schema version is checked on open; the folder is 0700 and the file, `-wal` and
//  `-shm` are 0600.
//
//  DATA-03 (`leaseChecks`): concurrent claims from separate connections leave exactly one
//  winner and losers that hold nothing; a heartbeat extends only the current unexpired
//  lease and writes no revision or event; expiry with no start admitted requeues and a
//  new claim gets a new attempt and generation while the old token is fenced; expiry
//  after start admission records `uncertainty`; acknowledgements survive expiry and a
//  redelivery is deduplicated without reapplying anything. The clock is injected.
//  Set `DATA03_EVIDENCE=1` to print the claim race and acknowledgement evidence to stderr.
//

@_spi(SelfTest) import CommsDeckCore
import CryptoKit
import Darwin
import Foundation
import SQLite3

private func eventStoreTempFolder() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-data02-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("store", isDirectory: true)
}

private let storeClock = Date(timeIntervalSince1970: 1_800_000_000)

/// A batch for `task` at `revision`, with event `eventID` and one outbox row per message ID.
private func batch(_ task: String, revision: Int, state: String, eventID: String,
                   messages: [String]) -> EventStoreCommit {
    let at = storeClock.addingTimeInterval(Double(revision))
    return EventStoreCommit(
        snapshot: TaskSnapshotRecord(taskID: task, revision: revision, state: state,
                                     body: "{\"state\":\"\(state)\"}", updatedAt: at),
        event: TaskEventRecord(eventID: eventID, taskID: task, kind: "transition:\(state)",
                               body: "{\"to\":\"\(state)\"}", recordedAt: at),
        outbox: messages.map { OutboxRecord(messageID: $0, eventID: eventID, destination: "pilot",
                                            body: "{\"task\":\"\(task)\"}", createdAt: at) })
}

/// Opens a store in a fresh folder, commits revision 1 of `task-a`, runs `body`, then deletes the folder.
private func withSeededStore(_ body: (EventStore, URL) throws -> Void) throws {
    let folder = eventStoreTempFolder()
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let store = try EventStore(folder: folder)
    defer { store.close() }
    try store.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: ["msg-1", "msg-2"]))
    try body(store, folder)
}

/// Checks that only revision 1 of `task-a` and its event and two messages exist.
private func expectSeedOnly(_ store: EventStore, _ context: String) throws {
    try expectEqual(try store.counts(), EventStoreCounts(snapshots: 1, events: 1, outbox: 2), "\(context): row counts")
    let snapshot = try store.snapshot("task-a")
    try expectEqual(snapshot?.revision, 1, "\(context): snapshot revision")
    try expectEqual(snapshot?.state, "queued", "\(context): snapshot state")
    try expectEqual(try store.events("task-a").map(\.eventID), ["evt-1"], "\(context): events")
    try expectEqual(try store.outbox().map(\.messageID), ["msg-1", "msg-2"], "\(context): outbox")
}

/// Sets `PRAGMA user_version` on a closed store file directly with SQLite.
private func setUserVersion(_ file: URL, _ version: Int) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
        throw CheckFailure(message: "could not open \(file.lastPathComponent)")
    }
    defer { sqlite3_close_v2(db) }
    guard sqlite3_exec(db, "PRAGMA user_version = \(version);", nil, nil, nil) == SQLITE_OK else {
        throw CheckFailure(message: "could not set user_version")
    }
}

/// `--event-store-probe <folder>`: a second process of this binary opens the store in
/// `<folder>` (so the open-time integrity check runs with nothing in memory), reports
/// integrity and row counts, commits revision 2 of `task-a`, and prints one JSON line.
func runEventStoreProbe(_ arguments: [String]) -> Int32 {
    guard let path = arguments.first else { return 2 }
    do {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        switch arguments.dropFirst().first {
        case "crash-lifecycle":
            guard arguments.count == 4, let target = EventStoreFault(rawValue: arguments[3]) else { return 2 }
            let part = faultStepParts(arguments[2])
            let store = try EventStore(folder: folder, clock: { part.time }, faultHook: { point in
                if point == target {
                    _ = kill(getpid(), SIGKILL)
                    _exit(3)
                }
            })
            try faultLifecycleStep(part.operation, on: store)
            return 3
        case "replay-effect":
            let store = try EventStore(folder: folder)
            try verifyAcknowledgedEffect(store)
            return 0
        case "migrate-mailbox":
            try MailboxMigration.migrate(root: folder)
            return 0
        case "send-mailbox":
            try Mailbox(root: folder).send(from: "owner", to: "codex", text: "second process")
            return 0
        default:
            break
        }
        let store = try EventStore(folder: folder)
        defer { store.close() }
        let integrity = try store.integrityCheck()
        let before = try store.counts()
        try store.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2", messages: ["msg-3"]))
        let after = try store.counts()
        let report: [String: Any] = [
            "pid": Int(getpid()), "integrity": integrity,
            "before": [before.snapshots, before.events, before.outbox],
            "after": [after.snapshots, after.events, after.outbox],
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        FileHandle.standardOutput.write(data)
        return 0
    } catch {
        FileHandle.standardError.write(Data("event-store-probe: \(error)\n".utf8))
        return 1
    }
}

/// Runs `--event-store-probe` in a second process and returns its JSON report.
private func runEventStoreProbeProcess(_ folder: URL) throws -> [String: Any] {
    guard let binary = Bundle.main.executableURL else { throw CheckFailure(message: "no executable path") }
    let process = Process()
    process.executableURL = binary
    process.arguments = ["--event-store-probe", folder.path]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    // Read before waiting so a full pipe can never block the child.
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try expectEqual(process.terminationStatus, 0, "event-store probe exited cleanly")
    guard let report = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw CheckFailure(message: "event-store probe printed no report")
    }
    return report
}

let eventStoreChecks: [Check] = mailboxMigrationChecks + lifecycleFaultChecks + [

    Check(name: "DATA-02: a new store is WAL, at the current schema version, folder 0700 and file, -wal and -shm 0600") {
        try withSeededStore { store, folder in
            try expectEqual(try store.storedSchemaVersion(), EventStore.schemaVersion, "schema version on disk")
            try expectEqual(LocalStateProtection.mode(of: folder), 0o700, "store folder mode")
            try expectEqual(LocalStateProtection.mode(of: store.file), 0o600, "database file mode")
            for sidecar in store.sidecars {
                try expect(FileManager.default.fileExists(atPath: sidecar.path),
                           "\(sidecar.lastPathComponent) exists while open (WAL mode)")
                try expectEqual(LocalStateProtection.mode(of: sidecar), 0o600, "\(sidecar.lastPathComponent) mode")
            }
        }
    },

    Check(name: "DATA-02: one commit writes the snapshot, the event and every outbox row together") {
        try withSeededStore { store, _ in
            try expectSeedOnly(store, "after the first commit")
            try store.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2", messages: ["msg-3"]))
            try expectEqual(try store.counts(), EventStoreCounts(snapshots: 1, events: 2, outbox: 3), "second commit counts")
            try expectEqual(try store.snapshot("task-a")?.state, "leased", "snapshot advanced")
            try expectEqual(try store.events("task-a").map(\.eventID), ["evt-1", "evt-2"], "events in commit order")
        }
    },

    Check(name: "DATA-02 rollback: a failure forced after the snapshot, the event or the outbox leaves the previous rows unchanged") {
        try withSeededStore { store, _ in
            for fault in [EventStoreFault.afterSnapshot, .afterEvent, .afterOutbox] {
                try expectThrows(EventStoreError.injectedFault(fault), "fault \(fault.rawValue) is raised") {
                    try store.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2",
                                           messages: ["msg-3", "msg-4"]), fault: fault)
                }
                try expectSeedOnly(store, "after \(fault.rawValue)")
                // A new task's first write is rolled back too: no snapshot is left behind.
                try expectThrows(EventStoreError.injectedFault(fault), "fault \(fault.rawValue) on a new task") {
                    try store.commit(batch("task-b", revision: 1, state: "queued", eventID: "evt-b1",
                                           messages: ["msg-b1"]), fault: fault)
                }
                try expectEqual(try store.snapshot("task-b"), nil, "no task-b snapshot after \(fault.rawValue)")
                try expectSeedOnly(store, "after \(fault.rawValue) on task-b")
            }
            // The same batch commits cleanly afterwards: nothing was left half-written.
            try store.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2", messages: ["msg-3", "msg-4"]))
            try expectEqual(try store.counts(), EventStoreCounts(snapshots: 1, events: 2, outbox: 4), "clean retry commits")
        }
    },

    Check(name: "DATA-02 denial: a duplicate event ID or outbox message ID is rejected and nothing from that commit is kept") {
        try withSeededStore { store, _ in
            try expectThrows(EventStoreError.duplicateID(table: "task_event", id: "evt-1"), "duplicate event ID") {
                try store.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-1", messages: ["msg-9"]))
            }
            try expectSeedOnly(store, "after a duplicate event ID")
            try expectThrows(EventStoreError.duplicateID(table: "outbox", id: "msg-2"), "duplicate message ID") {
                try store.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2", messages: ["msg-9", "msg-2"]))
            }
            try expectSeedOnly(store, "after a duplicate message ID")
            try expectThrows(EventStoreError.duplicateID(table: "task_event", id: "evt-1"), "duplicate event ID on another task") {
                try store.commit(batch("task-b", revision: 1, state: "queued", eventID: "evt-1", messages: []))
            }
            try expectSeedOnly(store, "after a duplicate event ID on task-b")
        }
    },

    Check(name: "DATA-02 denial: a stale or skipped revision and a mismatched record are rejected without writing") {
        try withSeededStore { store, _ in
            try expectThrows(EventStoreError.staleRevision(taskID: "task-a", expected: 2, found: 1), "replayed revision") {
                try store.commit(batch("task-a", revision: 1, state: "paused", eventID: "evt-x", messages: []))
            }
            try expectThrows(EventStoreError.staleRevision(taskID: "task-a", expected: 2, found: 3), "skipped revision") {
                try store.commit(batch("task-a", revision: 3, state: "paused", eventID: "evt-x", messages: []))
            }
            var wrong = batch("task-a", revision: 2, state: "paused", eventID: "evt-x", messages: ["msg-x"])
            wrong.outbox[0].eventID = "evt-other"
            try expectThrows(EventStoreError.mismatchedRecord("outbox msg-x is for evt-other, not evt-x"), "outbox for another event") {
                try store.commit(wrong)
            }
            try expectSeedOnly(store, "after refused commits")
        }
    },

    Check(name: "DATA-02 restart: close and reopen keeps every row, integrity_check is ok, and commits continue") {
        let folder = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let first = try EventStore(folder: folder)
        try first.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: ["msg-1", "msg-2"]))
        try expectThrows(EventStoreError.injectedFault(.afterOutbox), "forced failure before close") {
            try first.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2", messages: ["msg-3"]), fault: .afterOutbox)
        }
        first.close()
        try expectThrows(EventStoreError.closed, "a closed store refuses writes") {
            try first.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2", messages: []))
        }

        let reopened = try EventStore(folder: folder)
        defer { reopened.close() }
        try expectEqual(try reopened.integrityCheck(), ["ok"], "integrity_check after reopen")
        try expectSeedOnly(reopened, "after reopen")
        try expectEqual(try reopened.snapshot("task-a")?.updatedAt, storeClock.addingTimeInterval(1), "timestamp round-trips")
        try expectThrows(EventStoreError.duplicateID(table: "outbox", id: "msg-1"), "duplicate message ID after reopen") {
            try reopened.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2", messages: ["msg-1"]))
        }
        try reopened.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2", messages: ["msg-3"]))
        try expectEqual(try reopened.counts(), EventStoreCounts(snapshots: 1, events: 2, outbox: 3), "commit after reopen")
        try expectEqual(try reopened.integrityCheck(), ["ok"], "integrity_check after a commit on the reopened store")
    },

    Check(name: "DATA-02: an unknown schema version or a foreign database is refused on open") {
        let folder = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try EventStore(folder: folder).close()
        try setUserVersion(folder.appendingPathComponent(EventStore.fileName), 99)
        try expectThrows(EventStoreError.unsupportedSchemaVersion(99), "a newer schema version is refused") {
            _ = try EventStore(folder: folder)
        }

        let foreign = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: foreign.deletingLastPathComponent()) }
        try LocalStateProtection.ensureFolder(foreign)
        var db: OpaquePointer?
        let file = foreign.appendingPathComponent(EventStore.fileName)
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw CheckFailure(message: "could not create foreign db") }
        sqlite3_exec(db, "CREATE TABLE other (x INTEGER);", nil, nil, nil)
        sqlite3_close_v2(db)
        try expectThrows(EventStoreError.unrecognisedDatabase, "a database with other tables and no version is refused") {
            _ = try EventStore(folder: foreign)
        }
    },

    Check(name: "DATA-02: reopening tightens a 0755 folder and a 0644 file back to 0700 and 0600") {
        let folder = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try EventStore(folder: folder).close()
        let file = folder.appendingPathComponent(EventStore.fileName)
        _ = chmod(folder.path, 0o755)
        _ = chmod(file.path, 0o644)
        let store = try EventStore(folder: folder)
        defer { store.close() }
        try store.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: []))
        try expectEqual(LocalStateProtection.mode(of: folder), 0o700, "folder tightened")
        try expectEqual(LocalStateProtection.mode(of: file), 0o600, "file tightened")
        for sidecar in store.sidecars where FileManager.default.fileExists(atPath: sidecar.path) {
            try expectEqual(LocalStateProtection.mode(of: sidecar), 0o600, "\(sidecar.lastPathComponent) mode")
        }
    },

    Check(name: "DATA-02 restart: a second process opens the closed store, integrity is ok, counts match and it commits") {
        let folder = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let first = try EventStore(folder: folder)
        try first.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: ["msg-1", "msg-2"]))
        try expectThrows(EventStoreError.injectedFault(.afterEvent), "forced failure before close") {
            try first.commit(batch("task-a", revision: 2, state: "leased", eventID: "evt-2", messages: ["msg-3"]), fault: .afterEvent)
        }
        first.close()

        let report = try runEventStoreProbeProcess(folder)
        try expect((report["pid"] as? Int).map { $0 != Int(getpid()) } == true, "probe ran in another process")
        try expectEqual(report["integrity"] as? [String], ["ok"], "integrity_check in the second process")
        try expectEqual(report["before"] as? [Int], [1, 1, 2], "row counts seen by the second process")
        try expectEqual(report["after"] as? [Int], [1, 2, 3], "commit in the second process")

        let reopened = try EventStore(folder: folder)
        defer { reopened.close() }
        try expectEqual(try reopened.integrityCheck(), ["ok"], "integrity_check after the second process closed")
        try expectEqual(try reopened.snapshot("task-a")?.revision, 2, "the second process's commit is durable")
        try reopened.commit(batch("task-a", revision: 3, state: "running", eventID: "evt-3", messages: []))
        try expectEqual(try reopened.counts(), EventStoreCounts(snapshots: 1, events: 3, outbox: 3), "healthy reopen still commits")
    },

    Check(name: "DATA-02 denial: a store that fails foreign_key_check on open is refused") {
        let folder = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try EventStore(folder: folder).close()
        var db: OpaquePointer?
        let file = folder.appendingPathComponent(EventStore.fileName)
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw CheckFailure(message: "could not open \(file.lastPathComponent)")
        }
        // foreign_keys is off on this raw connection, so an orphan event can be written.
        let status = sqlite3_exec(db, """
            INSERT INTO task_event (event_id, task_id, revision, kind, body, recorded_at)
            VALUES ('evt-orphan', 'no-such-task', 1, 'k', '{}', 0);
            """, nil, nil, nil)
        sqlite3_close_v2(db)
        try expectEqual(status, SQLITE_OK, "orphan row written")
        try expectThrows(EventStoreError.integrityFailed(["ok", "foreign key: task_event rowid 1"]), "a store with an orphan row is refused") {
            _ = try EventStore(folder: folder)
        }
    },

    Check(name: "DATA-02: an owner-only 0500 folder is repaired to 0700 on open and the store commits") {
        let folder = eventStoreTempFolder()
        defer {
            _ = chmod(folder.path, 0o700)
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        }
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o500])
        try expectEqual(LocalStateProtection.mode(of: folder), 0o500, "folder starts at 0500")
        let store = try EventStore(folder: folder)
        defer { store.close() }
        try expectEqual(LocalStateProtection.mode(of: folder), 0o700, "folder repaired to 0700")
        try store.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: []))
        try expectEqual(LocalStateProtection.mode(of: store.file), 0o600, "file 0600")
        store.close()
        _ = chmod(folder.path, 0o500)
        let again = try EventStore(folder: folder)
        defer { again.close() }
        try expectEqual(LocalStateProtection.mode(of: folder), 0o700, "an existing 0500 folder is repaired on reopen")
        try expectEqual(try again.counts().snapshots, 1, "rows survive the repair")
    },

    Check(name: "DATA-02: reopening repairs a 02600 database file and -wal and -shm sidecars to exactly 0600") {
        let folder = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let first = try EventStore(folder: folder)
        try first.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: []))
        let file = first.file
        let sidecars = first.sidecars
        first.close()
        // LocalStateProtection.mode masks with 0o777 and would pass 02600, so read the
        // full mode with lstat here.
        func fullMode(_ url: URL) -> mode_t? {
            var info = Darwin.stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            return info.st_mode & 0o7777
        }
        // SQLite removes the sidecars on the last close; recreate them empty so each is present.
        for sidecar in sidecars where !FileManager.default.fileExists(atPath: sidecar.path) {
            try expect(FileManager.default.createFile(atPath: sidecar.path, contents: nil),
                       "\(sidecar.lastPathComponent) recreated")
        }
        for url in [file] + sidecars {
            try expectEqual(chmod(url.path, 0o2600), 0, "\(url.lastPathComponent) chmod 02600 (errno \(errno))")
            try expectEqual(fullMode(url), 0o2600, "\(url.lastPathComponent) starts at 02600")
        }
        let store = try EventStore(folder: folder)
        defer { store.close() }
        for url in [file] + sidecars {
            try expect(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent) exists after reopen")
            try expectEqual(fullMode(url), 0o600, "\(url.lastPathComponent) repaired to exactly 0600")
        }
        try expectEqual(try store.integrityCheck(), ["ok"], "integrity after the repair")
        try expectEqual(try store.counts().snapshots, 1, "rows survive the repair")
    },
] + leaseChecks + retryChecks

// MARK: - DATA-03 leases, heartbeats and acknowledgements

/// A clock the checks move by hand.
private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ start: Date) { value = start }
    var now: Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); value += seconds; lock.unlock() }
}

private func evidence(_ line: String) {
    guard ProcessInfo.processInfo.environment["DATA03_EVIDENCE"] == "1" else { return }
    FileHandle.standardError.write(Data("DATA-03 evidence: \(line)\n".utf8))
}

/// Opens a store with a manual clock, seeds `task-a` as `queued` with `msg-1` and `msg-2`, runs `body`.
private func withLeaseStore(_ body: (EventStore, ManualClock, URL) throws -> Void) throws {
    let folder = eventStoreTempFolder()
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let clock = ManualClock(storeClock)
    let store = try EventStore(folder: folder, clock: { clock.now })
    defer { store.close() }
    try store.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: ["msg-1", "msg-2"]))
    try body(store, clock, folder)
}

private final class ClaimResults: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var winners: [(holder: String, token: LeaseToken)] = []
    private(set) var losers: [(holder: String, error: String)] = []
    func won(_ holder: String, _ token: LeaseToken) { lock.lock(); winners.append((holder, token)); lock.unlock() }
    func lost(_ holder: String, _ error: Error) { lock.lock(); losers.append((holder, "\(error)")); lock.unlock() }
}

private let leaseChecks: [Check] = [

    Check(name: "DATA-03 race: concurrent claims on one execution from separate connections leave exactly one winner; losers hold no lease") {
        let folder = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let clock = ManualClock(storeClock)
        let contenders = 8
        let stores = try (0..<contenders).map { _ in try EventStore(folder: folder, clock: { clock.now }) }
        defer { stores.forEach { $0.close() } }
        for round in 1...10 {
            let task = "race-\(round)"
            try stores[0].commit(batch(task, revision: 1, state: "queued", eventID: "evt-\(task)", messages: []))
            let results = ClaimResults()
            DispatchQueue.concurrentPerform(iterations: contenders) { index in
                let holder = "worker-\(index)"
                do { results.won(holder, try stores[index].claim(task, holder: holder, for: 60)) }
                catch { results.lost(holder, error) }
            }
            try expectEqual(results.winners.count, 1, "\(task): exactly one winner")
            try expectEqual(results.losers.count, contenders - 1, "\(task): every other claim lost")
            let winner = results.winners[0]
            for loser in results.losers {
                try expectEqual(loser.error, EventStoreError.leaseHeld(taskID: task, generation: 1).description,
                                "\(task): \(loser.holder) refused because the lease is held")
            }
            let reader = stores[round % contenders]
            try expectEqual(try reader.lease(task)?.token, winner.token, "\(task): the only lease is the winner's")
            try expectEqual(try reader.lease(task)?.holder, winner.holder, "\(task): lease holder")
            let attempts = try reader.attempts(task)
            try expectEqual(attempts.map(\.holder), [winner.holder], "\(task): one attempt, the winner's; no loser attempt")
            try expectEqual(attempts.first?.generation, 1, "\(task): first fencing generation")
            try expectEqual(try reader.snapshot(task)?.state, "leased", "\(task): snapshot leased")
            try expectEqual(try reader.snapshot(task)?.revision, 2, "\(task): one transition, not one per contender")
            // A loser that guesses a token holds nothing: the store refuses it.
            let forged = LeaseToken(taskID: task, attemptID: "att-forged", generation: 1)
            try expectThrows(EventStoreError.staleLease(taskID: task, generation: 1), "\(task): a loser's guessed token is refused") {
                try reader.heartbeat(forged, extendBy: 60)
            }
            if round == 1 {
                evidence("winner \(winner.holder) attempt \(winner.token.attemptID) generation \(winner.token.generation)")
                for loser in results.losers.sorted(by: { $0.holder < $1.holder }) {
                    evidence("loser \(loser.holder): \(loser.error); lease rows for it: 0; attempts for it: 0")
                }
            }
        }
        try expectEqual(try stores[0].counts().leases, 10, "one lease per execution across 10 races")
        try expectEqual(try stores[0].counts().attempts, 10, "one attempt per execution across 10 races")
        try expectEqual(try stores[0].integrityCheck(), ["ok"], "integrity after the races")
    },

    Check(name: "DATA-03: a heartbeat extends only the current unexpired lease and is not a state transition") {
        try withLeaseStore { store, clock, _ in
            let token = try store.claim("task-a", holder: "worker-1", for: 30)
            try expectEqual(token.generation, 1, "first generation")
            let afterClaim = try store.counts()
            let revision = try store.snapshot("task-a")?.revision
            clock.advance(20)
            try expectEqual(try store.heartbeat(token, extendBy: 30), storeClock.addingTimeInterval(50), "heartbeat moves expiry to now + 30")
            try expectEqual(try store.heartbeat(token, extendBy: 1), storeClock.addingTimeInterval(50), "a heartbeat never shortens the lease")
            try expectEqual(try store.lease("task-a")?.heartbeatAt, storeClock.addingTimeInterval(20), "heartbeat time recorded")
            try expectEqual(try store.counts(), afterClaim, "no event, outbox, attempt or lease row added by heartbeats")
            try expectEqual(try store.snapshot("task-a")?.revision, revision, "no revision change from heartbeats")
            var stale = token
            stale.generation = 2
            try expectThrows(EventStoreError.staleLease(taskID: "task-a", generation: 2), "a token with another generation") {
                try store.heartbeat(stale, extendBy: 30)
            }
            try expectThrows(EventStoreError.invalidLeaseDuration(0), "a zero extension is refused") {
                try store.heartbeat(token, extendBy: 0)
            }
            clock.advance(30) // now = 50 = expiry: expired.
            try expectThrows(EventStoreError.leaseExpired(taskID: "task-a", generation: 1), "an expired lease cannot be revived") {
                try store.heartbeat(token, extendBy: 30)
            }
            try expectThrows(EventStoreError.leaseExpired(taskID: "task-a", generation: 1), "an expired lease cannot admit a start") {
                try store.admitStart(token)
            }
            try expectEqual(try store.lease("task-a")?.expiresAt, storeClock.addingTimeInterval(50), "expiry unchanged by refused heartbeat")
        }
    },

    Check(name: "DATA-03: expiry with no start admitted requeues; the next claim gets a new attempt and generation and the old token is fenced") {
        try withLeaseStore { store, clock, _ in
            let first = try store.claim("task-a", holder: "worker-1", for: 30)
            try expectThrows(EventStoreError.leaseHeld(taskID: "task-a", generation: 1), "a second claim while live") {
                try store.claim("task-a", holder: "worker-2", for: 30)
            }
            clock.advance(31)
            let second = try store.claim("task-a", holder: "worker-2", for: 30)
            try expectEqual(second.generation, 2, "fencing generation advanced")
            try expect(second.attemptID != first.attemptID, "a new attempt ID")
            let attempts = try store.attempts("task-a")
            try expectEqual(attempts.map(\.outcome), [.expiredNoStart, nil], "the first attempt closed as expired-no-start")
            try expectEqual(attempts.first?.closedAt, storeClock.addingTimeInterval(31), "closed at the injected time")
            try expectEqual(try store.events("task-a").map(\.kind),
                            ["transition:queued", "lease.claimed", "lease.expired", "lease.claimed"], "event history")
            try expectEqual(try store.counts().leases, 1, "still one lease for the execution")

            // The fenced first worker can no longer heartbeat, start or write.
            try expectThrows(EventStoreError.staleLease(taskID: "task-a", generation: 1), "old token heartbeat") {
                try store.heartbeat(first, extendBy: 30)
            }
            try expectThrows(EventStoreError.staleLease(taskID: "task-a", generation: 1), "old token start") {
                try store.admitStart(first)
            }
            let before = try store.counts()
            try expectThrows(EventStoreError.staleLease(taskID: "task-a", generation: 1), "old token fenced write") {
                try store.commit(batch("task-a", revision: 5, state: "review", eventID: "evt-late", messages: ["msg-late"]), lease: first)
            }
            try expectEqual(try store.counts(), before, "the fenced write left nothing")
            // The current worker's fenced write is accepted.
            try store.commit(batch("task-a", revision: 5, state: "leased", eventID: "evt-progress", messages: []), lease: second)

            try store.release(second)
            try expectEqual(try store.snapshot("task-a")?.state, "queued", "release before start requeues")
            try expectEqual(try store.attempts("task-a").map(\.outcome), [.expiredNoStart, .released], "attempt outcomes")
            try expectEqual(try store.lease("task-a"), nil, "no lease after release")
            try expectEqual(try store.claim("task-a", holder: "worker-3", for: 30).generation, 3, "claimable again")
        }
    },

    Check(name: "DATA-03: acknowledgement by message ID after commit; a redelivery is deduplicated; expiry keeps acknowledgements and does not reapply") {
        try withLeaseStore { store, clock, _ in
            try expectThrows(EventStoreError.unknownMessage("msg-missing"), "no ack before the row is committed") {
                try store.acknowledge("msg-missing", receipt: "r-0")
            }
            guard case .recorded(let ack1) = try store.acknowledge("msg-1", receipt: "pilot-receipt-1") else {
                throw CheckFailure(message: "first ack not recorded")
            }
            try expectEqual(ack1.acknowledgedAt, storeClock, "ack time from the injected clock")

            // No start admitted: expiry requeues and the ack stays.
            let first = try store.claim("task-a", holder: "worker-1", for: 30)
            clock.advance(31)
            let requeued = try store.reconcileExpiredLeases()
            try expectEqual(requeued, [LeaseReconciliation(token: first, outcome: .expiredNoStart, state: "queued")], "requeued")
            try expectEqual(try store.acknowledgement("msg-1"), ack1, "ack kept through a no-start expiry")

            // Start admitted, then a progress result with an outbox message, acknowledged.
            let second = try store.claim("task-a", holder: "worker-2", for: 30)
            try store.admitStart(second)
            try expectEqual(try store.attempts("task-a").last?.startAdmittedAt, clock.now, "start admission recorded")
            let revision = try store.snapshot("task-a")?.revision ?? 0
            try store.commit(batch("task-a", revision: revision + 1, state: "running", eventID: "evt-result",
                                   messages: ["msg-result"]), lease: second)
            guard case .recorded(let ack2) = try store.acknowledge("msg-result", receipt: "pilot-receipt-2") else {
                throw CheckFailure(message: "result ack not recorded")
            }
            try expectEqual(try store.unacknowledgedOutbox().map(\.messageID), ["msg-2"], "only msg-2 is still undelivered")

            clock.advance(31)
            let uncertain = try store.reconcileExpiredLeases()
            try expectEqual(uncertain, [LeaseReconciliation(token: second, outcome: .uncertain, state: "uncertainty")],
                            "an admitted start with unresolved effects records uncertainty")
            try expectEqual(try store.reconcileExpiredLeases(), [], "reconciling again does nothing")
            try expectThrows(EventStoreError.notClaimable(taskID: "task-a", state: "uncertainty"), "uncertainty blocks redispatch") {
                try store.claim("task-a", holder: "worker-3", for: 30)
            }
            try expectEqual(try store.acknowledgement("msg-result"), ack2, "ack kept through an uncertain expiry")
            try expectEqual(try store.acknowledgement("msg-1"), ack1, "earlier ack still kept")

            // Redelivery after expiry: the same receipts come back, nothing is written or reapplied.
            let settled = try store.counts()
            let settledSnapshot = try store.snapshot("task-a")
            let settledEvents = try store.events("task-a")
            clock.advance(100)
            try expectEqual(try store.acknowledge("msg-result", receipt: "pilot-receipt-2"), .duplicate(ack2),
                            "redelivery returns the stored receipt")
            try expectEqual(try store.acknowledge("msg-1", receipt: "pilot-receipt-1"), .duplicate(ack1), "redelivery of msg-1")
            try expectEqual(try store.counts(), settled, "no rows added by redelivery")
            try expectEqual(try store.snapshot("task-a"), settledSnapshot, "snapshot not reapplied")
            try expectEqual(try store.events("task-a"), settledEvents, "no event from redelivery")
            try expectEqual(settled.acknowledgements, 2, "two durable acknowledgements")
            evidence("after expiry: state \(settledSnapshot?.state ?? "-") rev \(settledSnapshot?.revision ?? 0); "
                     + "ack msg-result receipt \(ack2.receipt) at \(ack2.acknowledgedAt.timeIntervalSince1970) still present; "
                     + "redelivery -> duplicate, counts \(settled) unchanged, events \(settledEvents.count) unchanged")
        }
    },

    Check(name: "DATA-03 rollback: a fault after the attempt and lease rows leaves no attempt, lease or snapshot change") {
        try withLeaseStore { store, _, _ in
            try expectThrows(EventStoreError.injectedFault(.afterLease), "claim fault") {
                try store.claim("task-a", holder: "worker-1", for: 30, fault: .afterLease)
            }
            try expectSeedOnly(store, "after a failed claim")
            try expectEqual(try store.counts(), EventStoreCounts(snapshots: 1, events: 1, outbox: 2), "no attempt or lease left")
            try expectThrows(EventStoreError.unknownTask("task-none"), "claim of a missing task") {
                try store.claim("task-none", holder: "worker-1", for: 30)
            }
            try expectThrows(EventStoreError.invalidLeaseDuration(-1), "negative lease") {
                try store.claim("task-a", holder: "worker-1", for: -1)
            }
            try expectEqual(try store.claim("task-a", holder: "worker-1", for: 30).generation, 1, "claim succeeds afterwards")
        }
    },

    Check(name: "DATA-03: a version 1 store is upgraded to the current schema on open and keeps its rows") {
        let folder = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let first = try EventStore(folder: folder)
        try first.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: ["msg-1", "msg-2"]))
        first.close()
        var db: OpaquePointer?
        let file = folder.appendingPathComponent(EventStore.fileName)
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw CheckFailure(message: "could not open \(file.lastPathComponent)")
        }
        let status = sqlite3_exec(db, """
            DROP TABLE mailbox_record; DROP TABLE retry_policy; DROP TABLE command_receipt;
            DROP TABLE execution_lease; DROP TABLE execution_attempt; DROP TABLE outbox_ack;
            UPDATE meta SET value = '1' WHERE key = 'schema_version'; PRAGMA user_version = 1;
            """, nil, nil, nil)
        sqlite3_close_v2(db)
        try expectEqual(status, SQLITE_OK, "store rewritten as version 1")
        let store = try EventStore(folder: folder)
        defer { store.close() }
        try expectEqual(try store.storedSchemaVersion(), EventStore.schemaVersion, "upgraded to current schema")
        try expectSeedOnly(store, "after the upgrade")
        try expectEqual(try store.claim("task-a", holder: "worker-1", for: 30).generation, 1, "claims work after the upgrade")
        try expectEqual(try store.integrityCheck(), ["ok"], "integrity after the upgrade")
    },
]

// MARK: - DATA-04 idempotency and retry

private func storeTransition(_ store: EventStore, _ state: String, lease: LeaseToken? = nil) throws {
    let revision = (try store.snapshot("task-a")?.revision ?? 0) + 1
    try store.commit(batch("task-a", revision: revision, state: state, eventID: "evt-\(revision)", messages: []),
                     lease: lease)
}

private func withRetryStore(_ policy: TaskRetryPolicy,
                            _ body: (EventStore, ManualClock, URL) throws -> Void) throws {
    let folder = eventStoreTempFolder()
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let clock = ManualClock(storeClock)
    let store = try EventStore(folder: folder, clock: { clock.now })
    defer { store.close() }
    try store.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: []),
                     retryPolicy: policy)
    try body(store, clock, folder)
}

private let retryChecks: [Check] = [
    Check(name: "DATA-04: identical command and acknowledgement replay; changed content conflicts without writes") {
        try withLeaseStore { store, clock, folder in
            let token = try store.claim("task-a", holder: "worker", for: 30)
            try store.admitStart(token)
            let result = batch("task-a", revision: 4, state: "complete", eventID: "evt-result", messages: ["msg-result"])
            let decision = try store.commit(result, lease: token, commandID: "cmd-result")
            guard case .recorded(let ack) = try store.acknowledge("msg-result", receipt: "received") else {
                throw CheckFailure(message: "missing initial acknowledgement")
            }
            store.close()
            clock.advance(31)
            let reopened = try EventStore(folder: folder, clock: { clock.now })
            defer { reopened.close() }
            let counts = try reopened.counts()
            let events = try reopened.events("task-a")
            let outbox = try reopened.outbox()
            let attempts = try reopened.attempts("task-a")
            try expectEqual(try reopened.commit(result, lease: token, commandID: "cmd-result"), decision, "original decision")
            try expectEqual(try reopened.acknowledge("msg-result", receipt: "received"), .duplicate(ack), "original receipt")
            var changed = result
            changed.outbox[0].body = "different"
            try expectThrows(EventStoreError.idempotencyConflict("cmd-result"), "different command content") {
                try reopened.commit(changed, lease: token, commandID: "cmd-result")
            }
            try expectThrows(EventStoreError.idempotencyConflict("msg-result"), "different acknowledgement content") {
                try reopened.acknowledge("msg-result", receipt: "different")
            }
            try expectThrows(EventStoreError.illegalTransition(taskID: "task-a", from: "complete", to: "queued"),
                             "complete absorbs requeue") {
                try storeTransition(reopened, "queued")
            }
            try expectEqual(try reopened.snapshot("task-a"), decision, "snapshot unchanged")
            try expectEqual(try reopened.events("task-a"), events, "events unchanged")
            try expectEqual(try reopened.outbox(), outbox, "outbox unchanged")
            try expectEqual(try reopened.counts(), counts, "counts unchanged")
            try expectEqual(try reopened.attempts("task-a"), attempts, "closed attempt unchanged")
            try expectEqual(attempts.map(\.outcome), [.complete], "attempt closes with the result")
            try expectEqual(try reopened.unacknowledgedOutbox().map(\.messageID), ["msg-1", "msg-2"], "result delivery reconciled")
        }
    },

    Check(name: "DATA-04: non-idempotent failure cannot retry or queue directly") {
        let policy = TaskRetryPolicy(classification: .nonIdempotent, operationKey: "key", remainingBudget: 2, delay: 0)
        try withRetryStore(policy) { store, _, _ in
            let token = try store.claim("task-a", holder: "worker", for: 30)
            try store.admitStart(token)
            try storeTransition(store, "failed", lease: token)
            let rows = try store.counts()
            try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .unsafeRepetition), "no safe repetition") {
                try storeTransition(store, "retry")
            }
            try expectThrows(EventStoreError.illegalTransition(taskID: "task-a", from: "failed", to: "queued"), "no bypass") {
                try storeTransition(store, "queued")
            }
            try expectEqual(try store.counts(), rows, "refusals leave no writes")
            try expectEqual(try store.attempts("task-a").map(\.outcome), [.failed], "failed attempt closed once")
        }
    },

    Check(name: "DATA-04: unresolved start atomically requests review without redispatch") {
        let policy = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 2, delay: 0)
        try withRetryStore(policy) { store, clock, _ in
            let token = try store.claim("task-a", holder: "worker", for: 30)
            try store.admitStart(token)
            clock.advance(30)
            try expectEqual(try store.reconcileExpiredLeases().map(\.outcome), [.uncertain], "unresolved attempt closed")
            let review = try store.unacknowledgedOutbox()
            try expectEqual(review.map(\.destination), ["review"], "one durable review request")
            try expectEqual(review.first?.createdAt, clock.now, "review timestamp uses injected clock")
            try expectEqual(try store.reconcileExpiredLeases(), [], "expiry replay is inert")
            try expectThrows(EventStoreError.notClaimable(taskID: "task-a", state: "uncertainty"), "claim blocked") {
                try store.claim("task-a", holder: "worker", for: 30)
            }
            try expectThrows(EventStoreError.illegalTransition(taskID: "task-a", from: "uncertainty", to: "queued"), "requeue blocked") {
                try storeTransition(store, "queued")
            }
            try expectEqual(try store.unacknowledgedOutbox(), review, "review request unchanged")
        }
    },

    Check(name: "DATA-04: retry eligibility and budget survive reopen and resume, then the last start spends the budget") {
        let policy = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 1, delay: 10,
                                     deadline: storeClock.addingTimeInterval(60))
        try withRetryStore(policy) { store, clock, folder in
            let first = try store.claim("task-a", holder: "worker", for: 30)
            try store.admitStart(first)
            try storeTransition(store, "failed", lease: first)
            try storeTransition(store, "retry")
            let persisted = try store.retryPolicy("task-a")
            try expectEqual(persisted?.eligibleAt, storeClock.addingTimeInterval(10), "stored eligibility")
            try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .beforeEligibility), "early requeue") {
                try storeTransition(store, "queued")
            }
            try storeTransition(store, "paused")
            store.close()
            let reopened = try EventStore(folder: folder, clock: { clock.now })
            defer { reopened.close() }
            try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .beforeEligibility), "early resume") {
                try storeTransition(reopened, "queued")
            }
            clock.advance(10)
            try storeTransition(reopened, "queued")
            try expectEqual(try reopened.retryPolicy("task-a"), persisted, "resume preserves policy")
            let noStart = try reopened.claim("task-a", holder: "worker", for: 30)
            try reopened.release(noStart)
            try expectEqual(try reopened.retryPolicy("task-a"), persisted, "no-start release preserves policy")
            let second = try reopened.claim("task-a", holder: "worker", for: 30)
            try reopened.admitStart(second)
            try storeTransition(reopened, "failed", lease: second)
            try expectEqual(try reopened.retryPolicy("task-a")?.remainingBudget, 0, "budget spent once")
            try expectEqual(try reopened.attempts("task-a").map(\.outcome), [.failed, .released, .failed], "attempt history")
            try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .budgetExhausted), "used the last retry") {
                try storeTransition(reopened, "retry")
            }
        }
    },

    Check(name: "DATA-04: timeout can schedule while the dispatch window holds; deadline and cancellation block dispatch") {
        let policy = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 1, delay: 5,
                                     deadline: storeClock.addingTimeInterval(10))
        try withRetryStore(policy) { store, clock, _ in
            try storeTransition(store, "timeout")
            try storeTransition(store, "retry")
            clock.advance(5)
            try storeTransition(store, "queued")
            let token = try store.claim("task-a", holder: "worker", for: 30)
            clock.advance(5)
            try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .deadlinePassed), "late start") {
                try store.admitStart(token)
            }
            try storeTransition(store, "cancelled", lease: token)
            try expectThrows(EventStoreError.illegalTransition(taskID: "task-a", from: "cancelled", to: "queued"),
                             "cancelled absorbs requeue") {
                try storeTransition(store, "queued")
            }
            try expectEqual(try store.attempts("task-a").map(\.outcome), [.cancelled], "cancelled attempt closed")
        }
    },

    Check(name: "DATA-04: version 2 migration retains snapshots, attempts and receipts") {
        try withLeaseStore { store, clock, folder in
            let token = try store.claim("task-a", holder: "worker", for: 30)
            try store.release(token)
            try store.acknowledge("msg-1", receipt: "received")
            let counts = try store.counts()
            store.close()
            var db: OpaquePointer?
            guard sqlite3_open_v2(folder.appendingPathComponent(EventStore.fileName).path, &db,
                                  SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
                throw CheckFailure(message: "could not open migration fixture")
            }
            let status = sqlite3_exec(db, """
                DROP TABLE mailbox_record; DROP TABLE retry_policy; DROP TABLE command_receipt;
                UPDATE meta SET value = '2' WHERE key = 'schema_version'; PRAGMA user_version = 2;
                """, nil, nil, nil)
            sqlite3_close_v2(db)
            try expectEqual(status, SQLITE_OK, "version 2 fixture")
            let reopened = try EventStore(folder: folder, clock: { clock.now })
            defer { reopened.close() }
            try expectEqual(try reopened.storedSchemaVersion(), EventStore.schemaVersion, "schema upgraded")
            try expectEqual(try reopened.counts(), counts, "existing rows retained")
            try expectEqual(try reopened.attempts("task-a").map(\.outcome), [.released], "attempt history retained")
            try expectEqual(try reopened.acknowledgement("msg-1")?.receipt, "received", "receipt retained")
            try expectEqual(try reopened.integrityCheck(), ["ok"], "integrity after migration")
        }
    },

    Check(name: "DATA-04: an idempotent policy needs a nonblank operation key; a keyless retry is unsafe") {
        for key in [nil, "", "  \n"] as [String?] {
            let folder = eventStoreTempFolder()
            defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
            let store = try EventStore(folder: folder, clock: { storeClock })
            defer { store.close() }
            let policy = TaskRetryPolicy(classification: .idempotent, operationKey: key, remainingBudget: 2, delay: 0)
            try expectRefusalWritesNothing(store, "key \(String(describing: key))") {
                try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .invalidPolicy),
                                 "idempotent policy without a key") {
                    try store.commit(batch("task-a", revision: 1, state: "queued", eventID: "evt-1", messages: ["msg-1"]),
                                     retryPolicy: policy)
                }
            }
            try expectEqual(try store.snapshot("task-a"), nil, "no snapshot")
            try expectEqual(try store.outbox(), [], "no outbox")
            try expectEqual(try store.retryPolicy("task-a"), nil, "no policy")
        }
        let blank = TaskRetryPolicy(classification: .nonIdempotent, operationKey: " ", remainingBudget: 2, delay: 0)
        try withRetryStore(blank) { store, _, _ in
            try storeTransition(store, "timeout")
            try expectRefusalWritesNothing(store, "blank-key retry") {
                try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .unsafeRepetition), "blank key") {
                    try storeTransition(store, "retry")
                }
            }
        }
    },

    Check(name: "DATA-04: a timeout cannot retry with an exhausted budget or a non-idempotent class") {
        let exhausted = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 0, delay: 0)
        try withRetryStore(exhausted) { store, _, _ in
            try storeTransition(store, "timeout")
            try expectRefusalWritesNothing(store, "exhausted timeout retry") {
                try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .budgetExhausted), "no budget") {
                    try storeTransition(store, "retry")
                }
            }
        }
        let unsafe = TaskRetryPolicy(classification: .nonIdempotent, operationKey: "key", remainingBudget: 2, delay: 0)
        try withRetryStore(unsafe) { store, _, _ in
            try storeTransition(store, "timeout")
            try expectRefusalWritesNothing(store, "non-idempotent timeout retry") {
                try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .unsafeRepetition), "unsafe") {
                    try storeTransition(store, "retry")
                }
            }
        }
    },

    Check(name: "DATA-04: a direct requeue at or after the deadline, or with no budget left, is refused") {
        for late in [10.0, 11.0] {
            let policy = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 1, delay: 0,
                                         deadline: storeClock.addingTimeInterval(10))
            try withRetryStore(policy) { store, clock, _ in
                try storeTransition(store, "timeout")
                try storeTransition(store, "retry")
                clock.advance(late)
                try expectRefusalWritesNothing(store, "requeue at +\(late)") {
                    try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .deadlinePassed), "late requeue") {
                        try storeTransition(store, "queued")
                    }
                }
            }
        }
        let empty = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 0, delay: 0)
        try withRetryStore(empty) { store, _, _ in
            let token = try store.claim("task-a", holder: "worker", for: 30)
            try store.admitStart(token)
            try storeTransition(store, "paused")
            try expectRefusalWritesNothing(store, "requeue with no budget") {
                try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .budgetExhausted), "no budget") {
                    try storeTransition(store, "queued")
                }
            }
        }
    },

    Check(name: "DATA-04: a no-start release at or after the deadline closes as timeout; before it, or with no deadline, it requeues") {
        for late in [10.0, 12.0] {
            let policy = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 1, delay: 5,
                                         deadline: storeClock.addingTimeInterval(10))
            try withRetryStore(policy) { store, clock, _ in
                try storeTransition(store, "timeout")
                try storeTransition(store, "retry")
                clock.advance(5)
                try storeTransition(store, "queued")
                let token = try store.claim("task-a", holder: "worker", for: 30)
                clock.advance(late - 5)
                let revision = try store.snapshot("task-a")?.revision ?? 0
                try store.release(token)
                let snapshot = try store.snapshot("task-a")
                try expectEqual(snapshot?.state, "timeout", "late release at +\(late) times out")
                try expectEqual(snapshot?.revision, revision + 1, "one revision")
                try expectEqual(try store.events("task-a").last?.kind, "lease.released", "release event")
                try expectEqual(try store.attempts("task-a").map(\.outcome), [.timeout], "attempt closed once as timeout")
                try expectEqual(try store.reconcileExpiredLeases(), [], "lease closed with the release")
                try expectRefusalWritesNothing(store, "stale second release at +\(late)") {
                    try expectThrows(EventStoreError.staleLease(taskID: "task-a", generation: token.generation), "release once") {
                        try store.release(token)
                    }
                }
                try expectRefusalWritesNothing(store, "claim after late release at +\(late)") {
                    try expectThrows(EventStoreError.notClaimable(taskID: "task-a", state: "timeout"), "no redispatch") {
                        try store.claim("task-a", holder: "worker", for: 30)
                    }
                }
                try expectRefusalWritesNothing(store, "retry after late release at +\(late)") {
                    try expectThrows(EventStoreError.retryRefused(taskID: "task-a", reason: .deadlinePassed), "no late retry") {
                        try storeTransition(store, "retry")
                    }
                }
            }
        }
        let early = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 1, delay: 0,
                                    deadline: storeClock.addingTimeInterval(15))
        try withRetryStore(early) { store, clock, _ in
            let token = try store.claim("task-a", holder: "worker", for: 30)
            clock.advance(14)
            try store.release(token)
            try expectEqual(try store.snapshot("task-a")?.state, "queued", "release before the deadline requeues")
            try expectEqual(try store.attempts("task-a").map(\.outcome), [.released], "released attempt")
        }
        try withLeaseStore { store, clock, _ in
            let token = try store.claim("task-a", holder: "worker", for: 30)
            clock.advance(29)
            try store.release(token)
            try expectEqual(try store.snapshot("task-a")?.state, "queued", "no deadline requeues")
            try expectEqual(try store.attempts("task-a").map(\.outcome), [.released], "released attempt")
        }
    },

    Check(name: "DATA-04: no-start expiry at or after the deadline closes as timeout; earlier or undated expiry requeues; a start goes to uncertainty") {
        for deadline in [30.0, 20.0] {
            let policy = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 1, delay: 0,
                                         deadline: storeClock.addingTimeInterval(deadline))
            try withRetryStore(policy) { store, clock, _ in
                let token = try store.claim("task-a", holder: "worker", for: 30)
                clock.advance(30)
                let done = try store.reconcileExpiredLeases()
                try expectEqual(done, [LeaseReconciliation(token: token, outcome: .timeout, state: "timeout")],
                                "expiry with deadline +\(deadline) times out")
                try expectEqual(try store.snapshot("task-a")?.state, "timeout", "timeout written")
                let requeued = try store.events("task-a").contains {
                    $0.kind == "lease.expired" && $0.body.contains("\"to\":\"queued\"")
                }
                try expect(!requeued, "no queued write on expiry")
                try expectEqual(try store.attempts("task-a").map(\.outcome), [.timeout], "attempt closed once")
                try expectEqual(try store.reconcileExpiredLeases(), [], "expiry replay is inert")
                try expectRefusalWritesNothing(store, "claim after late expiry with deadline +\(deadline)") {
                    try expectThrows(EventStoreError.notClaimable(taskID: "task-a", state: "timeout"), "claim path reconciles too") {
                        try store.claim("task-a", holder: "worker", for: 30)
                    }
                }
            }
        }
        let early = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 1, delay: 0,
                                    deadline: storeClock.addingTimeInterval(31))
        try withRetryStore(early) { store, clock, _ in
            _ = try store.claim("task-a", holder: "worker", for: 30)
            clock.advance(30)
            try expectEqual(try store.reconcileExpiredLeases().map(\.state), ["queued"], "expiry before the deadline requeues")
            try expectEqual(try store.attempts("task-a").map(\.outcome), [.expiredNoStart], "no-start attempt")
        }
        try withLeaseStore { store, clock, _ in
            _ = try store.claim("task-a", holder: "worker", for: 30)
            clock.advance(60)
            try expectEqual(try store.reconcileExpiredLeases().map(\.state), ["queued"], "no deadline requeues")
        }
        let started = TaskRetryPolicy(classification: .idempotent, operationKey: "key", remainingBudget: 1, delay: 0,
                                      deadline: storeClock.addingTimeInterval(10))
        try withRetryStore(started) { store, clock, _ in
            let token = try store.claim("task-a", holder: "worker", for: 30)
            try store.admitStart(token)
            clock.advance(30)
            try expectEqual(try store.reconcileExpiredLeases().map(\.outcome), [.uncertain], "admitted start stays uncertain")
            try expectEqual(try store.snapshot("task-a")?.state, "uncertainty", "uncertainty after the deadline")
        }
    },

    Check(name: "DATA-04: a version 2 migration whose schema_version write aborts stays at version 2, then migrates") {
        try withLeaseStore { store, clock, folder in
            let token = try store.claim("task-a", holder: "worker", for: 30)
            try store.release(token)
            try store.acknowledge("msg-1", receipt: "received")
            let counts = try store.counts()
            store.close()
            let path = folder.appendingPathComponent(EventStore.fileName).path
            try rawSQL(path, """
                DROP TABLE mailbox_record; DROP TABLE retry_policy; DROP TABLE command_receipt;
                UPDATE meta SET value = '2' WHERE key = 'schema_version'; PRAGMA user_version = 2;
                CREATE TRIGGER fault_schema_version BEFORE UPDATE ON meta WHEN NEW.key = 'schema_version'
                BEGIN SELECT RAISE(ABORT, 'injected schema_version fault'); END;
                """)
            let before = try rawRowCounts(path)
            let contentsBefore = try rawPriorContents(path)
            for table in ["task_snapshot", "task_event", "outbox"] {
                try expect(contentsBefore.contains { $0.hasPrefix("\(table): ") }, "seeded \(table) rows to compare")
            }
            do {
                let opened = try EventStore(folder: folder, clock: { clock.now })
                opened.close()
                throw CheckFailure(message: "open with the schema_version fault should fail")
            } catch is EventStoreError {}
            try expectEqual(try rawText(path, "PRAGMA user_version;"), "2", "user_version stays 2")
            try expectEqual(try rawText(path, "SELECT value FROM meta WHERE key = 'schema_version';"), "2", "meta marker stays 2")
            try expectEqual(try rawText(path, """
                SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN ('retry_policy', 'command_receipt');
                """), "0", "retry tables absent")
            try expectEqual(try rawRowCounts(path), before, "prior rows retained")
            try expectEqual(try rawPriorContents(path), contentsBefore, "prior snapshot, event and outbox contents identical")
            try rawSQL(path, "DROP TRIGGER fault_schema_version;")
            let reopened = try EventStore(folder: folder, clock: { clock.now })
            defer { reopened.close() }
            try expectEqual(try reopened.storedSchemaVersion(), EventStore.schemaVersion, "later open migrates")
            try expectEqual(try rawText(path, "SELECT value FROM meta WHERE key = 'schema_version';"),
                            String(EventStore.schemaVersion), "current meta marker")
            try expectEqual(try reopened.counts(), counts, "rows retained after migration")
            try expectEqual(try reopened.attempts("task-a").map(\.outcome), [.released], "attempt history retained")
            try expectEqual(try reopened.acknowledgement("msg-1")?.receipt, "received", "receipt retained")
            try expectEqual(try reopened.integrityCheck(), ["ok"], "integrity after migration")
        }
    },
]

/// Runs a refusal and requires the snapshot, events, outbox and row counts to be unchanged.
private func expectRefusalWritesNothing(_ store: EventStore, _ label: String, _ body: () throws -> Void) throws {
    let snapshot = try store.snapshot("task-a")
    let events = try store.events("task-a")
    let outbox = try store.outbox()
    let counts = try store.counts()
    let policy = try store.retryPolicy("task-a")
    try body()
    try expectEqual(try store.snapshot("task-a"), snapshot, "\(label): snapshot unchanged")
    try expectEqual(try store.events("task-a"), events, "\(label): events unchanged")
    try expectEqual(try store.outbox(), outbox, "\(label): outbox unchanged")
    try expectEqual(try store.counts(), counts, "\(label): counts unchanged")
    try expectEqual(try store.retryPolicy("task-a"), policy, "\(label): policy unchanged")
}

private func withRawDatabase<T>(_ path: String, _ body: (OpaquePointer) throws -> T) throws -> T {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
        sqlite3_close_v2(db)
        throw CheckFailure(message: "could not open \(path)")
    }
    defer { sqlite3_close_v2(db) }
    return try body(db)
}

private func rawSQL(_ path: String, _ sql: String) throws {
    try withRawDatabase(path) { db in
        let status = sqlite3_exec(db, sql, nil, nil, nil)
        guard status == SQLITE_OK else {
            throw CheckFailure(message: "raw SQL failed: \(String(cString: sqlite3_errmsg(db)))")
        }
    }
}

private func rawText(_ path: String, _ sql: String) throws -> String? {
    try withRawDatabase(path) { db in
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw CheckFailure(message: "raw prepare failed: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: text)
    }
}

/// Every column of every task_snapshot, task_event and outbox row, in rowid order.
private func rawPriorContents(_ path: String, tables: [String] = ["task_snapshot", "task_event", "outbox"]) throws -> [String] {
    try tables.flatMap { table in
        try withRawDatabase(path) { db -> [String] in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT * FROM \(table) ORDER BY rowid;", -1, &statement, nil) == SQLITE_OK else {
                throw CheckFailure(message: "raw prepare failed: \(String(cString: sqlite3_errmsg(db)))")
            }
            defer { sqlite3_finalize(statement) }
            var rows: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let columns = (0..<sqlite3_column_count(statement)).map { index -> String in
                    let name = String(cString: sqlite3_column_name(statement, index))
                    guard sqlite3_column_type(statement, index) != SQLITE_NULL,
                          let text = sqlite3_column_text(statement, index) else { return "\(name)=NULL" }
                    return "\(name)=\(String(cString: text))"
                }
                rows.append("\(table): " + columns.joined(separator: "|"))
            }
            return rows
        }
    }
}

private func rawRowCounts(_ path: String) throws -> [String] {
    try ["task_snapshot", "task_event", "outbox", "execution_attempt", "execution_lease", "outbox_ack"].map {
        "\($0)=\(try rawText(path, "SELECT COUNT(*) FROM \($0);") ?? "")"
    }
}



private let faultTask = "fault-task"
private let faultEffect = "acknowledged-effect"
private let faultReceipt = "effect applied once"

private func faultLifecycleStep(_ step: String, on store: EventStore) throws {
    let lease = try store.lease(faultTask)?.token
    switch step {
    case "claim", "long-claim":
        _ = try store.claim(faultTask, holder: "worker", for: step == "long-claim" ? 90 : 30)
    case "start", "release", "heartbeat":
        guard let lease else { throw CheckFailure(message: "missing fixture lease for \(step)") }
        switch step {
        case "start": try store.admitStart(lease)
        case "release": try store.release(lease)
        default: _ = try store.heartbeat(lease, extendBy: 60)
        }
    case "expire":
        _ = try store.reconcileExpiredLeases()
    case "ack":
        try store.acknowledge("pending-effect", receipt: "second effect")
    default:
        let revision = (try store.snapshot(faultTask)?.revision ?? 0) + 1
        let event = "fault-\(revision)"
        let policy = revision == 1
            ? TaskRetryPolicy(classification: .idempotent, operationKey: "fixture", remainingBudget: 2, delay: 0,
                              deadline: storeClock.addingTimeInterval(60))
            : nil
        _ = try store.commit(batch(faultTask, revision: revision, state: step, eventID: event,
                                   messages: ["effect-\(revision)"]), lease: lease, commandID: event, retryPolicy: policy)
    }
}

private func verifyAcknowledgedEffect(_ store: EventStore) throws {
    guard let original = try store.acknowledgement(faultEffect) else {
        throw CheckFailure(message: "acknowledged effect was lost")
    }
    try expectEqual(original.receipt, faultReceipt, "original receipt retained")
    try expectEqual(original.acknowledgedAt, storeClock, "original acknowledgement time retained")
    try expectEqual(try store.outbox().filter { $0.messageID == faultEffect }.count, 1, "one durable effect")
    let pending = try store.unacknowledgedOutbox()
    try expect(!pending.contains { $0.messageID == faultEffect }, "acknowledged effect is excluded from delivery")
    try expectEqual(try store.acknowledge(faultEffect, receipt: faultReceipt), .duplicate(original),
                    "duplicate delivery returns the first receipt")
    try expectThrows(EventStoreError.idempotencyConflict(faultEffect), "conflicting receipt cannot overwrite the effect") {
        try store.acknowledge(faultEffect, receipt: "changed effect")
    }
    try expectEqual(try store.integrityCheck(), ["ok"], "reopened store integrity")
}

private let lifecycleFaultChecks: [Check] = [
    Check(name: "DATA-06: process death on both sides of lifecycle commits and SQLITE_FULL preserve acknowledged effects") {
        let queued = ["queued"]
        let leased = queued + ["claim"]
        let running = leased + ["start"]
        let failed = running + ["failed"]
        let review = running + ["review"]
        let retry = failed + ["retry"]
        let paused = running + ["paused"]
        let uncertain = running + ["expire"]
        // Each row specifies a reachable prefix, outgoing operations, and the expected states.
        let cases: [([String], [(String, String?)])] = [
            ([], [("queued", "queued"), ("ack", nil)]),
            (queued, [("queued", "queued"), ("claim", "leased"), ("paused", "paused"),
                      ("cancelled", "cancelled"), ("timeout", "timeout")]),
            (leased, [("leased", "leased"), ("start", "running"), ("release", "queued"),
                      ("expire", "queued"), ("heartbeat", "leased"), ("paused", "paused"),
                      ("cancelled", "cancelled"), ("timeout", "timeout"), ("uncertainty", "uncertainty")]),
            (running, [("running", "running"), ("review", "review"), ("complete", "complete"), ("failed", "failed"),
                       ("paused", "paused"), ("cancelled", "cancelled"), ("timeout", "timeout"),
                       ("uncertainty", "uncertainty"), ("expire", "uncertainty")]),
            (review, [("review", "review"), ("complete", "complete"), ("failed", "failed"), ("cancelled", "cancelled")]),
            (failed, [("retry", "retry")]),
            (running + ["timeout"], [("retry", "retry")]),
            (retry, [("queued", "queued"), ("paused", "paused"), ("cancelled", "cancelled"), ("timeout", "timeout")]),
            (paused, [("queued", "queued"), ("cancelled", "cancelled")]),
            (uncertain, [("review", "review"), ("complete", "complete"), ("failed", "failed"),
                         ("paused", "paused"), ("cancelled", "cancelled"), ("timeout", "timeout")]),
            (retry + ["queued", "claim"], [("start", "running")]),
            (leased, [("expire-at-deadline", "timeout")]),
            (queued + ["long-claim"], [("release-at-deadline", "timeout")]),
        ]
        for (prefix, transitions) in cases {
            for (step, state) in transitions {
                try checkLifecycleFault(prefix: prefix, step: step, expectedState: state)
            }
        }
    },

    Check(name: "DATA-06: restart fences a superseded lease and neither command replay nor redelivery repeats an effect") {
        let folder = eventStoreTempFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let first = try EventStore(folder: folder, clock: { storeClock })
        try faultLifecycleStep("queued", on: first)
        let stale = try first.claim(faultTask, holder: "first", for: 30)
        first.close()
        let reopened = try EventStore(folder: folder, clock: { storeClock.addingTimeInterval(31) })
        let current = try reopened.claim(faultTask, holder: "second", for: 30)
        try expectEqual(current.generation, stale.generation + 1, "restart fences the previous generation")
        try reopened.admitStart(current)
        let path = reopened.file.path
        let before = try faultStoreContents(path)
        let effect = batch(faultTask, revision: 6, state: "complete", eventID: "final-effect", messages: [faultEffect])
        try expectThrows(EventStoreError.staleLease(taskID: faultTask, generation: stale.generation), "stale writer fenced") {
            try reopened.commit(effect, lease: stale, commandID: "finish")
        }
        try expectEqual(try faultStoreContents(path), before, "stale writer leaves no effect or receipt")
        _ = try reopened.commit(effect, lease: current, commandID: "finish")
        reopened.close()
        let ackStore = try EventStore(folder: folder, clock: { storeClock })
        try ackStore.acknowledge(faultEffect, receipt: faultReceipt)
        let acknowledged = try faultStoreContents(path)
        ackStore.close()

        try runFaultProbe(folder, arguments: ["replay-effect"])
        let restarted = try EventStore(folder: folder)
        defer { restarted.close() }
        try expectEqual(try restarted.commit(effect, lease: current, commandID: "finish"), effect.snapshot,
                        "command replay returns its durable decision after lease closure")
        try expectEqual(try faultStoreContents(path), acknowledged, "exactly one event, effect and receipt survive replay")
        try expectEqual(try restarted.snapshot(faultTask)?.state, "complete", "acknowledged task stays complete")
    },
]

private func faultStepParts(_ step: String) -> (operation: String, time: Date) {
    switch step {
    case "expire": return ("expire", storeClock.addingTimeInterval(31))
    case "expire-at-deadline": return ("expire", storeClock.addingTimeInterval(60))
    case "release-at-deadline": return ("release", storeClock.addingTimeInterval(60))
    default: return (step, storeClock)
    }
}

private func faultStoreContents(_ path: String) throws -> [String] {
    try rawPriorContents(path, tables: [
        "task_snapshot", "task_event", "outbox", "execution_attempt", "execution_lease",
        "outbox_ack", "retry_policy", "command_receipt",
    ])
}

private func runFaultProbe(_ folder: URL, arguments: [String], killed: Bool = false) throws {
    guard let binary = Bundle.main.executableURL else { throw CheckFailure(message: "no executable path") }
    let process = Process()
    process.executableURL = binary
    process.arguments = ["--event-store-probe", folder.path] + arguments
    try process.run()
    process.waitUntilExit()
    try expectEqual(process.terminationReason, killed ? .uncaughtSignal : .exit, "\(arguments): termination reason")
    try expectEqual(process.terminationStatus, killed ? SIGKILL : 0, "\(arguments): termination status")
}

private func checkLifecycleFault(prefix: [String], step: String, expectedState: String?) throws {
    let folder = eventStoreTempFolder()
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let label = (prefix + [step]).joined(separator: " → ")
    let seed = try EventStore(folder: folder, clock: { storeClock })
    try seed.commit(batch("ack-task", revision: 1, state: "queued", eventID: "original-event",
                          messages: [faultEffect, "pending-effect"]))
    try seed.acknowledge(faultEffect, receipt: faultReceipt)
    seed.close()
    for part in prefix.map(faultStepParts) {
        let store = try EventStore(folder: folder, clock: { part.time })
        try faultLifecycleStep(part.operation, on: store)
        store.close()
    }
    let path = seed.file.path
    let before = try faultStoreContents(path)
    let part = faultStepParts(step)
    let diskFull = EventStoreError.sqlite(code: SQLITE_FULL, message: "simulated database or disk is full")
    let full = try EventStore(folder: folder, clock: { part.time }, faultHook: { point in
        if point == .beforeCommit { throw diskFull }
    })
    let oldRevision = try full.snapshot(faultTask)?.revision ?? 0
    try expectThrows(diskFull, "\(label): SQLITE_FULL at commit") {
        try faultLifecycleStep(part.operation, on: full)
    }
    try expectEqual(try faultStoreContents(path), before, "\(label): disk-full rollback")
    full.close()

    try runFaultProbe(folder, arguments: ["crash-lifecycle", step, EventStoreFault.beforeCommit.rawValue], killed: true)
    try runFaultProbe(folder, arguments: ["replay-effect"])
    try expectEqual(try faultStoreContents(path), before, "\(label): pre-commit crash rolls back all rows")

    try runFaultProbe(folder, arguments: ["crash-lifecycle", step, EventStoreFault.afterCommit.rawValue], killed: true)
    let committed = try faultStoreContents(path)
    try runFaultProbe(folder, arguments: ["replay-effect"])
    try expectEqual(try faultStoreContents(path), committed, "\(label): reopen and duplicate acknowledgement are inert")
    let recovered = try EventStore(folder: folder)
    defer { recovered.close() }
    try expectEqual(try recovered.snapshot(faultTask)?.state, expectedState, "\(label): committed state survives")
    if step == "ack" {
        try expectEqual(try recovered.acknowledgement("pending-effect")?.receipt, "second effect", "\(label): ack survives")
    } else if step == "heartbeat" {
        try expectEqual(try recovered.snapshot(faultTask)?.revision, oldRevision, "\(label): no state transition")
        try expectEqual(try recovered.lease(faultTask)?.expiresAt, storeClock.addingTimeInterval(60), "\(label): heartbeat survives")
    } else {
        try expectEqual(try recovered.snapshot(faultTask)?.revision, oldRevision + 1, "\(label): one revision")
        try expectEqual(try recovered.events(faultTask).count, oldRevision + 1, "\(label): one event per revision")
    }
}

private let mailboxMigrationChecks: [Check] = [
    Check(name: "DATA-05: production open imports legacy bytes and routes stale and fresh writers to SQLite") {
        try withTemporaryMailbox { mailbox in
            let root = mailbox.root
            let initial = try mailbox.send(from: "owner", to: "codex claude", text: "fixture")
            _ = try mailbox.take(for: "claude")
            _ = try mailbox.updateSeatState(for: "codex", presence: .away)
            let pilot = PilotStore(root: root)
            _ = pilot.choose("codex", reason: "fixture", tree: SubagentTreeCounts(orbitals: 0, suborbitals: 0))
            try expectEqual(pilot.events().count, 1, "fixture pilot log")
            let files = ["log/messages.jsonl", "log/events.jsonl", "log/pilot.jsonl",
                         "inbox/codex/\(initial.id).json", "delivered/claude/\(initial.id).json",
                         "seats/claude.json", "seats/codex.json"]
            let original = try Dictionary(uniqueKeysWithValues: files.map {
                ($0, try Data(contentsOf: root.appendingPathComponent($0)))
            })
            let opened = Mailbox.open(root: root)
            let path = MailboxMigration.storeFolder(in: root).appendingPathComponent(EventStore.fileName).path
            try expect(FileManager.default.fileExists(atPath: path), "production open created the SQLite store")
            guard let marker = try rawText(path, "SELECT value FROM meta WHERE key = 'mailbox_import';") else {
                throw CheckFailure(message: "production open did not commit the migration marker")
            }
            let manifest = try JSONDecoder().decode(MailboxMigration.Manifest.self, from: Data(marker.utf8))
            try expectEqual(manifest.version, 1, "migration marker version")
            try expectEqual(manifest.sources.map(\.path), files.sorted(), "source coverage")

            for source in manifest.sources {
                guard let bytes = original[source.path] else { throw CheckFailure(message: "unexpected source") }
                let records = source.path.hasSuffix(".jsonl") ? bytes.split(separator: 10).map { Data($0) } : [bytes]
                var framed = Data()
                for record in records {
                    framed.append(contentsOf: withUnsafeBytes(of: UInt64(record.count).bigEndian) { Array($0) })
                    framed.append(record)
                }
                let digest = SHA256.hash(data: framed).map { String(format: "%02x", $0) }.joined()
                try expectEqual(source.count, records.count, "manifest record count")
                try expectEqual(source.sha256, digest, "manifest SHA-256")
                let encoded = records.map { $0.map { String(format: "%02X", $0) }.joined() }.joined(separator: ":")
                try expectEqual(try rawText(path, """
                    SELECT group_concat(payload, ':') FROM (
                        SELECT hex(payload) AS payload FROM mailbox_record
                        WHERE path = '\(source.path)' ORDER BY ordinal
                    );
                    """), encoded, "stored records match source bytes")
            }
            try expectEqual(mailbox.timeline().map(\.id), [initial.id], "original ID")
            try expectEqual(mailbox.pending(for: "codex").map(\.id), [initial.id], "pending copy migrated")
            try expectEqual(mailbox.pendingCount(for: "claude"), 0, "delivered copy stays delivered")
            try expectEqual(mailbox.seatState(for: "codex").presence, .away, "seat state migrated")
            try expectEqual(pilot.events().count, 1, "pilot history migrated")

            let afterOpen = try opened.send(from: "owner", to: "codex", text: "production handle")
            try expectEqual(try rawText(path, """
                SELECT json_extract(CAST(payload AS TEXT), '$.id') FROM mailbox_record
                WHERE path = 'inbox/codex/\(afterOpen.id).json';
                """), afterOpen.id, "production handle writes to SQLite")

            let child = try startMailboxProbe(root: root, mode: "send-mailbox")
            child.waitUntilExit()
            try expectEqual(child.terminationStatus, 0, "second process wrote through SQLite")
            let sent = try mailbox.send(from: "owner", to: "codex", text: "preexisting handle")
            try expectEqual(Set(try mailbox.take(for: "codex").map(\.text)),
                            Set(["fixture", "production handle", "second process", "preexisting handle"]), "all writers share one inbox")
            _ = pilot.clear(reason: "fixture")
            try expectEqual(pilot.events().count, 2, "pilot writes through SQLite")
            let removed = try mailbox.deleteNote(id: sent.id)
            try expect(removed, "SQLite deletion")
            try expectEqual(mailbox.timeline().count, 3, "deleted note disappears")
            try expectEqual(try MailboxMigration.migrate(root: root), manifest, "retry returns committed manifest")
            for (file, bytes) in original {
                try expectEqual(try Data(contentsOf: root.appendingPathComponent(file)), bytes, "legacy file unchanged")
            }
        }
    },

    Check(name: "DATA-05: a failed production import keeps legacy storage authoritative") {
        try withTemporaryMailbox { mailbox in
            let root = mailbox.root
            let initial = try mailbox.send(from: "owner", to: "codex", text: "legacy note")
            let invalidSource = root.appendingPathComponent("log/pilot.jsonl", isDirectory: true)
            try FileManager.default.createDirectory(at: invalidSource, withIntermediateDirectories: false)

            let opened = Mailbox.open(root: root)
            let path = MailboxMigration.storeFolder(in: root).appendingPathComponent(EventStore.fileName).path
            let later = try opened.send(from: "owner", to: "codex", text: "legacy fallback note")
            try expectEqual(try rawText(path, "SELECT value FROM meta WHERE key = 'mailbox_import';"), nil,
                            "failed import leaves no marker")
            try expectEqual(try rawText(path, "SELECT count(*) FROM mailbox_record;"), "0",
                            "failed import leaves no SQLite mailbox records")
            let legacyLog = try String(contentsOf: root.appendingPathComponent("log/messages.jsonl"), encoding: .utf8)
            try expect(legacyLog.contains(later.id), "production handle writes to legacy storage")
            try expectEqual(mailbox.timeline().map(\.id), [initial.id, later.id], "legacy handle sees both notes")
        }
    },

    Check(name: "DATA-05: killing an importer after WAL writes rolls back rows and authority, then retry imports once") {
        try withTemporaryMailbox { mailbox in
            let root = mailbox.root
            let initial = try mailbox.send(from: "owner", to: "codex", text: "before import")
            // Repeated rows preserve JSONL's multiplicity while forcing uncommitted pages to spill to WAL.
            let file = root.appendingPathComponent("log/pilot.jsonl")
            let line = Data(("{\"fixture\":\"" + String(repeating: "x", count: 16_384) + "\"}\n").utf8)
            let recordCount = 4096
            var contents = Data(capacity: line.count * recordCount)
            for _ in 0..<recordCount { contents.append(line) }
            try contents.write(to: file)
            let store = try EventStore(folder: MailboxMigration.storeFolder(in: root))
            defer { store.close() }
            let wal = store.sidecars[0]
            func walSize() throws -> UInt64 {
                let info = try FileManager.default.attributesOfItem(atPath: wal.path)
                return (info[.size] as? NSNumber)?.uint64Value ?? 0
            }
            let before = try walSize()
            let child = try startMailboxProbe(root: root, mode: "migrate-mailbox")
            defer {
                if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) }
                child.waitUntilExit()
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while child.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                if try walSize() > before { break }
                Thread.sleep(forTimeInterval: 0.001)
            }
            let spilled = try walSize() > before
            try expect(spilled && child.isRunning, "live importer spilled uncommitted pages")
            try expectEqual(kill(child.processIdentifier, SIGKILL), 0, "kill importer")
            child.waitUntilExit()
            try expectEqual(child.terminationReason, .uncaughtSignal, "child died from a signal")
            try expectEqual(try rawText(store.file.path, "SELECT count(*) FROM mailbox_record;"), "0", "rows rolled back")
            try expectEqual(try rawText(store.file.path, "SELECT value FROM meta WHERE key = 'mailbox_import';"), nil,
                            "marker rolled back")
            try expectEqual(mailbox.timeline().map(\.id), [initial.id], "legacy authority survived")
            let later = try mailbox.send(from: "owner", to: "codex", text: "between tries")
            let manifest = try MailboxMigration.migrate(root: root)
            try expectEqual(manifest.sources.first { $0.path == "log/pilot.jsonl" }?.count, recordCount,
                            "retry imports every line once")
            try expectEqual(mailbox.timeline().map(\.id), [initial.id, later.id], "retry includes intervening legacy write")
        }
    },
]

private func startMailboxProbe(root: URL, mode: String) throws -> Process {
    guard let binary = Bundle.main.executableURL else { throw CheckFailure(message: "no executable path") }
    let process = Process()
    process.executableURL = binary
    process.arguments = ["--event-store-probe", root.path, mode]
    try process.run()
    return process
}

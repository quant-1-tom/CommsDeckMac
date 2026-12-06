//
//  Diagnostics.swift
//  CommsDeckCore
//
//  OPS-02 — Diagnostics and safe mode.
//
//  * `SafeMode` says whether this launch is a recovery launch: the `--safe-mode` launch
//    flag or the `safeMode` setting in the app's defaults. `WorkerGate` is the one
//    switch the app asks before it starts a seat turn, elects a pilot, runs the
//    Hyperdrive scheduler, or runs an agent CLI to check accounts or usage. In safe mode
//    every answer is no, so no agent worker (seat, pilot or sub-agent) is started.
//  * `StaleJobReconciler.reconcile` tidies what an earlier launch left running: open
//    sub-agents marked `working` are finished as interrupted (through
//    `SubagentStore.recoverInterrupted`, so results still unwind to the pilot), and
//    seats left `active` are set `idle`. It writes only under the app folder (`seats`,
//    `subagents`, `log/flight-log.json`). The task board, messages, credentials and the
//    owner's project folders are never written. Running it twice changes nothing more.
//  * `HealthSnapshot.capture` reads the app folder and reports counts, stale jobs, which
//    sign-in folders exist (never their contents) and folder sizes. It writes nothing.
//    `rendered()` is JSON in which every string has gone through `Diagnostics.redact`.
//  * `CredentialClear.run` and `LogExport.run` are explicit actions: nothing in startup
//    or safe mode calls them. Credential clear revokes every active brokered grant and
//    signs each installed CLI out through its own `signOut`. Log export copies an
//    allowlist of operational logs (never message bodies, never the SQLite store) to a
//    new folder outside the app folder, redacted, as 0600 files, with a health snapshot.
//

import Darwin
import Foundation

// MARK: - Redaction

public enum Diagnostics {

    /// `text` with raw credentials, e-mail addresses and the home folder's user name removed.
    /// Credentials use the broker's secret scan; home paths become `~` (or `/Users/[user]`).
    public static func redact(_ text: String, home: String = NSHomeDirectory()) -> String {
        var result = CredentialBroker.redacted(text)
        let trimmedHome = home.hasSuffix("/") ? String(home.dropLast()) : home
        if trimmedHome.count > 1 {
            result = result.replacingOccurrences(of: trimmedHome, with: "~")
        }
        for (pattern, template) in extraRules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: template)
        }
        return result
    }

    /// Shapes the broker's scan does not cover but a diagnostics file must not carry.
    private static let extraRules: [(String, String)] = [
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "[email]"),
        (#"/Users/[^/\s"']+"#, "/Users/[user]"),
        (#"(?i)\b(bearer)\s+[A-Za-z0-9._~+/=-]{12,}"#, "$1 [redacted]"),
        (#"(?i)\b(authorization|password|passwd|secret|api[_-]?key|access[_-]?token)(["']?\s*[:=]\s*["']?)(?!\[redacted\])[^\s"',}]+"#, "$1$2[redacted]"),
        (#"\bxai-[A-Za-z0-9]{20,}\b"#, "[redacted]"),
        (#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#, "[redacted]"),
    ]

    /// Whether `text` still holds anything `redact` would remove (other than the home path).
    public static func containsSecrets(_ text: String) -> Bool {
        redact(text, home: "") != text
    }
}

// MARK: - Safe mode

public enum SafeMode {

    /// Launch argument that starts Comms Deck in safe mode for this launch only.
    public static let launchFlag = "--safe-mode"

    /// Defaults key (in the app's own domain) that keeps safe mode on across launches.
    public static let settingKey = "safeMode"

    /// True when this launch is a safe-mode launch.
    public static func isRequested(arguments: [String] = CommandLine.arguments,
                                   defaults: UserDefaults = .standard) -> Bool {
        arguments.dropFirst().contains(launchFlag) || defaults.bool(forKey: settingKey)
    }
}

/// What may start a worker or run an agent CLI in this launch.
public struct WorkerGate: Equatable, Sendable {

    public enum Kind: String, CaseIterable, Sendable {
        /// A seat answering its inbox (this is also how the pilot and sub-agents run).
        case seatTurn
        /// Choosing (or keeping) a pilot.
        case pilotElection
        /// The Hyperdrive scheduler sending task briefs.
        case scheduler
        /// Running an agent CLI to check sign-in or usage.
        case accountCheck
    }

    public let safeMode: Bool

    public init(safeMode: Bool) {
        self.safeMode = safeMode
    }

    /// The gate for this launch, from the launch flag and the setting.
    public static func forLaunch(arguments: [String] = CommandLine.arguments,
                                 defaults: UserDefaults = .standard) -> WorkerGate {
        WorkerGate(safeMode: SafeMode.isRequested(arguments: arguments, defaults: defaults))
    }

    /// Whether `kind` may run. Every kind is refused in safe mode.
    public func allows(_ kind: Kind) -> Bool {
        !safeMode
    }

    /// The `isSignedIn` value to pass to a seat's turn tick: a refused gate reads as
    /// signed out, so the tick updates its counters and never starts a turn.
    public func mayStartTurn(isSignedIn: Bool) -> Bool {
        isSignedIn && allows(.seatTurn)
    }

    /// Starts a turn on every dispatcher with work, when allowed. Blocks for each turn.
    /// Returns the seats that ran. The app runs turns through `AgentTurnModel.tick` with
    /// `mayStartTurn`; this is the same rule for callers without the app.
    @discardableResult
    public func runWaitingTurns(_ dispatchers: [any SeatTurnDispatcher], signedIn: Set<String>) -> [String] {
        var ran: [String] = []
        for dispatcher in dispatchers
        where mayStartTurn(isSignedIn: signedIn.contains(dispatcher.seatID)) && dispatcher.hasWork() {
            dispatcher.processInbox(onProgress: nil)
            ran.append(dispatcher.seatID)
        }
        return ran
    }
}

// MARK: - Stale jobs

public struct StaleJobReport: Codable, Equatable, Sendable {
    /// Sub-agent ids that were `working` and are now finished as interrupted.
    public var interruptedSubagents: [String] = []
    /// Seats that were `active` and are now `idle`.
    public var idledSeats: [String] = []

    public init(interruptedSubagents: [String] = [], idledSeats: [String] = []) {
        self.interruptedSubagents = interruptedSubagents
        self.idledSeats = idledSeats
    }

    public var total: Int { interruptedSubagents.count + idledSeats.count }
}

public enum StaleJobReconciler {

    /// The status a seat left `active` is given.
    public static let interruptedStatus = "Interrupted when the app closed"

    /// Jobs an earlier launch left running, without changing anything.
    public static func find(mailbox: Mailbox) -> StaleJobReport {
        let store = SubagentStore(root: mailbox.root)
        return StaleJobReport(
            interruptedSubagents: store.all().filter { $0.status == .working }.map(\.id).sorted(),
            idledSeats: mailbox.configuredSeatIDs().filter { mailbox.seatState(for: $0).presence == .active }.sorted()
        )
    }

    /// Finishes every job an earlier launch left running and returns what it changed.
    /// Call before any worker starts. Writes only the app's own seat, sub-agent and
    /// flight-log records.
    @discardableResult
    public static func reconcile(mailbox: Mailbox, now: Date = Date()) -> StaleJobReport {
        let stale = find(mailbox: mailbox)
        SubagentStore(root: mailbox.root).recoverInterrupted(now: now)
        var idled: [String] = []
        for seat in stale.idledSeats {
            if (try? mailbox.updateSeatState(for: seat, presence: .idle, statusText: .some(interruptedStatus), now: now)) != nil {
                idled.append(seat)
            }
        }
        let still = Set(SubagentStore(root: mailbox.root).all().filter { $0.status == .working }.map(\.id))
        return StaleJobReport(interruptedSubagents: stale.interruptedSubagents.filter { !still.contains($0) },
                              idledSeats: idled)
    }
}

// MARK: - Health snapshot

public struct HealthSnapshot: Codable, Equatable, Sendable {

    public struct SeatHealth: Codable, Equatable, Sendable {
        public var seat: String
        public var presence: String
        public var status: String?
        public var pending: Int
    }

    public var format = "commsdeck-health/1"
    public var generatedAt: String
    public var appVersion: String
    public var osVersion: String
    public var safeMode: Bool
    public var appFolder: String
    public var seats: [SeatHealth]
    public var ownerPending: Int
    public var subagents: [String: Int]
    public var staleJobs: StaleJobReport
    public var tasks: [String: Int]
    public var eventStorePresent: Bool
    /// Sign-in folder → `present` or `absent`. Contents are never read.
    public var signInFolders: [String: String]
    public var activeCredentialGrants: Int
    /// Top-level app folder → bytes, never following links.
    public var folderBytes: [String: Int64]

    /// Sign-in and tool folders under the app folder, reported by presence only.
    public static let signInFolderNames = ["grok", "codex", "github", "devin", "vibe", "config/claude"]

    /// Top-level folders whose sizes are reported.
    public static let sizedFolders = ["log", "inbox", "delivered", "seats", "reasoning", "subagents",
                                      "attachments", "config", "agents"]

    /// Reads the state under `mailbox.root`. Writes nothing.
    public static func capture(
        mailbox: Mailbox,
        appVersion: String,
        safeMode: Bool,
        grants: CredentialGrantStore = CredentialBroker.grants,
        now: Date = Date()
    ) -> HealthSnapshot {
        let root = mailbox.root
        let fm = FileManager.default
        let seats = mailbox.configuredSeatIDs().map { seat -> SeatHealth in
            let state = mailbox.seatState(for: seat)
            return SeatHealth(seat: seat, presence: state.presence.rawValue, status: state.statusText,
                              pending: mailbox.pendingCount(for: seat))
        }
        var subagents: [String: Int] = [:]
        for agent in SubagentStore(root: root).all() { subagents[agent.status.rawValue, default: 0] += 1 }
        var tasks: [String: Int] = [:]
        for task in CommsTaskStore(root: root).load() { tasks[task.status.rawValue, default: 0] += 1 }
        var signIn: [String: String] = [:]
        for name in signInFolderNames {
            signIn[name] = fm.fileExists(atPath: root.appendingPathComponent(name).path) ? "present" : "absent"
        }
        var sizes: [String: Int64] = [:]
        for name in sizedFolders {
            let url = root.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) { sizes[name] = byteCount(url) }
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let snapshot = HealthSnapshot(
            generatedAt: ISO8601DateFormatter().string(from: now),
            appVersion: appVersion,
            osVersion: "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            safeMode: safeMode,
            appFolder: root.path,
            seats: seats,
            ownerPending: mailbox.pendingCount(for: Seats.owner),
            subagents: subagents,
            staleJobs: StaleJobReconciler.find(mailbox: mailbox),
            tasks: tasks,
            eventStorePresent: fm.fileExists(atPath: MailboxMigration.storeFolder(in: root)
                .appendingPathComponent(EventStore.fileName).path),
            signInFolders: signIn,
            activeCredentialGrants: grants.allGrants.filter { $0.state == .active && !$0.isExpired(now: now) }.count,
            folderBytes: sizes
        )
        return snapshot.redacted()
    }

    /// The same snapshot with every free-text field passed through `Diagnostics.redact`.
    public func redacted(home: String = NSHomeDirectory()) -> HealthSnapshot {
        var copy = self
        copy.appVersion = Diagnostics.redact(appVersion, home: home)
        copy.appFolder = Diagnostics.redact(appFolder, home: home)
        copy.seats = seats.map { seat in
            var seat = seat
            seat.status = seat.status.map { Diagnostics.redact($0, home: home) }
            return seat
        }
        return copy
    }

    /// Pretty, key-sorted JSON. Redacted again as a whole, so no field can carry a secret.
    public func rendered(home: String = NSHomeDirectory()) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let text = (try? encoder.encode(redacted(home: home))).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return Diagnostics.redact(text, home: home)
    }

    private static func byteCount(_ url: URL) -> Int64 {
        var info = Darwin.stat()
        guard lstat(url.path, &info) == 0 else { return 0 }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return Int64(info.st_size) }
        var total: Int64 = 0
        guard let walker = FileManager.default.enumerator(atPath: url.path) else { return 0 }
        while let rel = walker.nextObject() as? String {
            var entry = Darwin.stat()
            if lstat(url.path + "/" + rel, &entry) == 0, (entry.st_mode & S_IFMT) == S_IFREG {
                total += Int64(entry.st_size)
            }
        }
        return total
    }
}

// MARK: - Credential clear

public struct CredentialClearReport: Equatable, Sendable {
    /// Grant ids revoked.
    public var revokedGrants: [String]
    /// CLI folder names whose `signOut` reported success.
    public var signedOut: [String]
    /// CLI folder names whose `signOut` reported failure.
    public var failed: [String]
    /// CLI folder names skipped because the CLI is not installed.
    public var notInstalled: [String]
}

public enum CredentialClear {

    /// Revokes every active brokered grant and signs out each CLI through its own
    /// command. Explicit only: startup and safe mode never call this. Files are never
    /// deleted directly, so nothing outside what each CLI removes for itself is touched.
    public static func run(clis: [any AgentCLI],
                           grants: CredentialGrantStore = CredentialBroker.grants) -> CredentialClearReport {
        var report = CredentialClearReport(revokedGrants: [], signedOut: [], failed: [], notInstalled: [])
        for grant in grants.allGrants where grant.state == .active {
            if grants.revoke(id: grant.id) != nil { report.revokedGrants.append(grant.id) }
        }
        for cli in clis {
            let name = cli.home.lastPathComponent
            guard cli.isInstalled else { report.notInstalled.append(name); continue }
            if cli.signOut() { report.signedOut.append(name) } else { report.failed.append(name) }
        }
        return report
    }
}

// MARK: - Log export

public enum LogExportError: Error, Equatable, CustomStringConvertible {
    case destinationNotEmpty(String)
    case destinationInsideAppFolder
    case io(String)

    public var description: String {
        switch self {
        case .destinationNotEmpty(let p): return "export destination is not empty: \(p)"
        case .destinationInsideAppFolder: return "export destination is inside the app folder"
        case .io(let m): return "I/O error: \(m)"
        }
    }
}

public struct LogExportReport: Equatable, Sendable {
    /// Files written, relative to the destination.
    public var written: [String]
    /// Allowlisted logs that were missing, not plain files, or not text.
    public var skipped: [String]
}

public enum LogExport {

    /// The only logs exported, relative to the app folder. Message bodies
    /// (`log/messages.jsonl`) and the SQLite store are never exported.
    public static let includedLogs = ["log/flight-log.json", "log/pilot.jsonl", "log/events.jsonl"]

    /// A file larger than this is cut to its last part.
    public static let maxBytesPerFile = 8 * 1024 * 1024

    /// Writes redacted copies of `includedLogs` and `health.json` into `destination`,
    /// which must be new or empty and outside the app folder. Reads the app folder only.
    @discardableResult
    public static func run(mailbox: Mailbox, to destination: URL, health: HealthSnapshot,
                           home: String = NSHomeDirectory()) throws -> LogExportReport {
        let fm = FileManager.default
        let root = mailbox.root.standardizedFileURL.resolvingSymlinksInPath().path
        let target = destination.standardizedFileURL.resolvingSymlinksInPath().path
        if target == root || target.hasPrefix(root + "/") { throw LogExportError.destinationInsideAppFolder }
        if fm.fileExists(atPath: destination.path) {
            let contents = (try? fm.contentsOfDirectory(atPath: destination.path)) ?? ["?"]
            guard contents.isEmpty else { throw LogExportError.destinationNotEmpty(Diagnostics.redact(destination.path, home: home)) }
        }
        do {
            try LocalStateProtection.ensureFolder(destination, tighten: true)
        } catch {
            throw LogExportError.io(Diagnostics.redact("\(error)", home: home))
        }

        var report = LogExportReport(written: [], skipped: [])
        for relative in includedLogs {
            let source = mailbox.root.appendingPathComponent(relative)
            guard let data = readPlainFile(source.path) else { report.skipped.append(relative); continue }
            let tail = data.count > maxBytesPerFile ? data.suffix(maxBytesPerFile) : data
            guard let text = String(data: Data(tail), encoding: .utf8) else { report.skipped.append(relative); continue }
            let name = relative.replacingOccurrences(of: "/", with: "-")
            do {
                try LocalStateProtection.writePrivate(Data(Diagnostics.redact(text, home: home).utf8),
                                                      to: destination.appendingPathComponent(name))
            } catch {
                throw LogExportError.io(Diagnostics.redact("\(error)", home: home))
            }
            report.written.append(name)
        }
        do {
            try LocalStateProtection.writePrivate(Data(health.rendered(home: home).utf8),
                                                  to: destination.appendingPathComponent("health.json"))
        } catch {
            throw LogExportError.io(Diagnostics.redact("\(error)", home: home))
        }
        report.written.append("health.json")
        return report
    }

    /// The contents of a regular file at `path`, never through a link.
    private static func readPlainFile(_ path: String) -> Data? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = Darwin.stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: false).readDataToEndOfFile()
    }
}

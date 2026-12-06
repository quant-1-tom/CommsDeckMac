//
//  Retention.swift
//  CommsDeckCore
//
//  OPS-03: how long this Mac keeps operational records, and per-task deadlines.
//
//  Retention covers only records Comms Deck already keeps for its own operation:
//
//      log/flight-log.json      finished flight-log entries (pending ones are never removed)
//      log/pilot.jsonl          pilot election and handover events
//      log/events.jsonl         delivery transitions, for notes no longer waiting in an inbox
//      delivered/<seat>/*.json  copies of notes already taken by a seat
//
//  The message log (`log/messages.jsonl`), inbox copies, seat state, tasks, settings,
//  attachments, agent memory and credentials are never touched here. The owner chooses a
//  window in Settings (`config/retention-days.txt`); the default keeps everything, so
//  nothing is removed until the owner opts in.
//
//  Deletion is unlink (file backend) or row delete (SQLite backend). Neither is a secure
//  erase: APFS is copy-on-write and SSD controllers remap blocks, so macOS offers no way to
//  overwrite one file's old contents in place, and freed SQLite pages can hold old bytes
//  until reused or vacuumed. FileVault is the protection for data at rest.
//
//  A per-task deadline can only shorten the reply time limit the owner set. A missing,
//  zero, negative, damaged or larger deadline leaves the owner's limit as it is.
//

import Darwin
import Foundation

// MARK: - Retention window

public enum RetentionPolicy {

    /// The choices offered in Settings, in days. `nil` means keep everything.
    public static let choices: [Int?] = [7, 30, 90, 365, nil]

    /// Used when nothing has been chosen or the saved value is not a choice: keep everything.
    public static let defaultDays: Int? = nil

    /// Every record kind retention may remove. Anything else is out of scope.
    public static let scope = ["log/flight-log.json", "log/pilot.jsonl", "log/events.jsonl", "delivered/"]

    /// The file that holds the choice.
    public static func settingFile(root: URL) -> URL {
        root.appendingPathComponent("config/retention-days.txt")
    }

    /// The saved window in days, or `nil` to keep everything.
    public static func days(root: URL) -> Int? {
        guard let text = try? String(contentsOf: settingFile(root: root), encoding: .utf8) else {
            return defaultDays
        }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "none" { return nil }
        if let days = Int(value), choices.contains(where: { $0 == days }) { return days }
        return defaultDays
    }

    /// Saves the choice. `nil` saves "keep everything". A value that is not a choice is refused.
    public static func save(_ days: Int?, root: URL) throws {
        guard choices.contains(where: { $0 == days }) else { throw CocoaError(.keyValueValidation) }
        let text = days.map { String($0) } ?? "none"
        try LocalStateProtection.writePrivate(Data(text.utf8), to: settingFile(root: root))
    }

    /// How a choice reads in Settings.
    public static func label(for days: Int?) -> String {
        guard let days else { return "Keep everything" }
        switch days {
        case 7: return "1 week"
        case 365: return "1 year"
        default: return "\(days) days"
        }
    }

    /// The moment before which a record is past the window, or `nil` when everything is kept.
    public static func cutoff(days: Int?, now: Date) -> Date? {
        guard let days, days > 0 else { return nil }
        return now.addingTimeInterval(-TimeInterval(days) * 24 * 60 * 60)
    }
}

// MARK: - Sweep

/// What one sweep removed. Counts only; no record text.
public struct RetentionReport: Equatable, Sendable {
    public var flightLogEntries = 0
    public var pilotEvents = 0
    public var deliveryEvents = 0
    public var deliveredNotes = 0

    public init() {}

    public var total: Int { flightLogEntries + pilotEvents + deliveryEvents + deliveredNotes }

    public var summary: String {
        total == 0 ? "Nothing was past the retention window."
            : "Removed \(flightLogEntries) flight-log, \(pilotEvents) pilot-log, \(deliveryEvents) event-log record(s) and \(deliveredNotes) delivered note copy(ies)."
    }
}

public enum RetentionSweep {

    /// Applies the owner's saved window. With "keep everything" nothing is read or changed.
    @discardableResult
    public static func run(mailbox: Mailbox, now: Date = Date()) throws -> RetentionReport {
        try run(mailbox: mailbox, days: RetentionPolicy.days(root: mailbox.root), now: now)
    }

    /// Removes in-scope records older than `days`. `nil` or a non-positive window removes nothing.
    @discardableResult
    public static func run(mailbox: Mailbox, days: Int?, now: Date = Date()) throws -> RetentionReport {
        var report = RetentionReport()
        guard let cutoff = RetentionPolicy.cutoff(days: days, now: now) else { return report }
        let root = mailbox.root
        report.flightLogEntries = try pruneFlightLog(root: root, cutoff: cutoff)

        try MailboxMigration.withStorage(root: root, write: true) { store in
            let decoder = JSONDecoder()
            let logFolder = root.appendingPathComponent("log", isDirectory: true)

            report.pilotEvents = try JsonLinesStore.removeLines(
                from: logFolder.appendingPathComponent("pilot.jsonl"), store: store
            ) { line in
                guard let event = try? decoder.decode(PilotEvent.self, from: line) else { return false }
                return Date(timeIntervalSince1970: event.time) < cutoff
            }

            // A note still waiting in any inbox keeps all its delivery events.
            let waiting = Set(try notePaths(root: root, base: "inbox", store: store).map(\.id))
            report.deliveryEvents = try JsonLinesStore.removeLines(
                from: logFolder.appendingPathComponent("events.jsonl"), store: store
            ) { line in
                guard let event = try? decoder.decode(DeliveryEvent.self, from: line),
                      !waiting.contains(event.noteID),
                      let sent = sentDate(noteID: event.noteID) else { return false }
                return sent < cutoff
            }

            for entry in try notePaths(root: root, base: "delivered", store: store) {
                guard let sent = sentDate(noteID: entry.id), sent < cutoff else { continue }
                if let store {
                    report.deliveredNotes += try store.removeMailboxRecords(entry.path)
                } else if Darwin.unlink(root.appendingPathComponent(entry.path).path) == 0 {
                    report.deliveredNotes += 1
                } else if errno != ENOENT {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        return report
    }

    /// The send time encoded in a note id (`<20-digit nanoseconds>-<pid>-<seq>`), or `nil`
    /// when the id does not carry one. A record of unknown age is always kept.
    public static func sentDate(noteID: String) -> Date? {
        let digits = noteID.prefix(while: { $0.isASCII && $0.isNumber })
        guard digits.count == 20, noteID.dropFirst(20).first == "-",
              let nanoseconds = UInt64(digits) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(nanoseconds) / 1_000_000_000)
    }

    /// Finished flight-log entries requested before `cutoff`. Accepted or launched ones stay.
    /// Runs at launch before any turn starts, so it does not race the flight-log writer.
    private static func pruneFlightLog(root: URL, cutoff: Date) throws -> Int {
        let file = root.appendingPathComponent("log/flight-log.json")
        guard let data = try? Data(contentsOf: file),
              let entries = try? JSONDecoder().decode([FlightLogEntry].self, from: data) else { return 0 }
        let kept = entries.filter { $0.status.pending || $0.requestedAt >= cutoff }
        guard kept.count < entries.count else { return 0 }
        try LocalStateProtection.writePrivate(try JSONEncoder().encode(kept), to: file)
        return entries.count - kept.count
    }

    /// `<base>/<seat>/<id>.json` records, from SQLite when it is authoritative, else from disk.
    private static func notePaths(root: URL, base: String, store: EventStore?) throws -> [(path: String, id: String)] {
        var paths: [String] = []
        if let store {
            paths = try store.mailboxPaths(prefix: base + "/")
        } else {
            let fm = FileManager.default
            let folder = root.appendingPathComponent(base, isDirectory: true)
            for seat in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !seat.hasPrefix(".") {
                var info = Darwin.stat()
                let seatFolder = folder.appendingPathComponent(seat)
                guard lstat(seatFolder.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { continue }
                for name in (try? fm.contentsOfDirectory(atPath: seatFolder.path)) ?? [] {
                    let file = seatFolder.appendingPathComponent(name)
                    guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
                    paths.append("\(base)/\(seat)/\(name)")
                }
            }
        }
        return paths.compactMap { path in
            let parts = path.split(separator: "/")
            guard parts.count == 3, parts[2].hasSuffix(".json") else { return nil }
            return (path, String(parts[2].dropLast(5)))
        }
    }
}

// MARK: - Per-task deadline

/// A deadline a task may ask for. It can only shorten the owner's reply time limit.
public enum TaskDeadline {

    /// Longest deadline that counts (7 days). Anything longer is treated as no deadline,
    /// never clamped down to 7 days, and keeps `minutes * 60` far from overflow.
    static let maxMinutes = 7 * 24 * 60

    /// The seconds a turn gets: the shorter of the task's deadline and `capSeconds`.
    /// A missing, zero, negative or over-7-day deadline (including `Int.max`) leaves the cap
    /// unchanged; it cannot extend, disable or replace the cap.
    public static func effectiveSeconds(requestedMinutes: Int?, capSeconds: TimeInterval) -> TimeInterval {
        guard let requestedMinutes, requestedMinutes > 0, requestedMinutes <= maxMinutes else { return capSeconds }
        return min(TimeInterval(requestedMinutes) * 60, capSeconds)
    }

    /// The same, against the reply time limit saved in Settings.
    public static func effectiveSeconds(requestedMinutes: Int?, root: URL) -> TimeInterval {
        effectiveSeconds(requestedMinutes: requestedMinutes, capSeconds: ReplyTimeLimit.seconds(root: root))
    }

    /// Reads a deadline such as `10`, `10m`, `10 min`, `10 minutes`, `2h` or `1 hour`.
    /// Anything else, including `none`, `off`, zero, negatives and anything over 7 days,
    /// is `nil` (no deadline).
    public static func parseMinutes(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digits = value.prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty, digits.count <= 6, let number = Int(digits), number > 0 else { return nil }
        let unit = value.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
        let minutes: Int
        switch unit {
        case "", "m", "min", "mins", "minute", "minutes": minutes = number
        case "h", "hr", "hrs", "hour", "hours": minutes = number * 60
        default: return nil
        }
        return minutes <= maxMinutes ? minutes : nil
    }
}

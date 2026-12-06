//
//  RetentionChecks.swift
//  CommsDeckSelfTest
//
//  OPS-03: retention touches only the in-scope operational records and only past the
//  window, and a per-task deadline can never extend or disable the reply time limit.
//

import CommsDeckCore
import Foundation

private let day: TimeInterval = 24 * 60 * 60

private func lines(_ url: URL) -> [String] {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
}

/// One old note taken by codex, one old note still waiting for claude (codex took its copy),
/// and one recent note taken by codex.
private func seedNotes(_ mailbox: Mailbox, now: Date) throws -> (old: Note, waiting: Note, recent: Note) {
    let old = try mailbox.send(from: "owner", to: "codex", text: "old", now: now.addingTimeInterval(-40 * day))
    let waiting = try mailbox.send(from: "owner", to: "codex, claude", text: "waiting", now: now.addingTimeInterval(-40 * day))
    _ = try mailbox.take(for: "codex", now: now.addingTimeInterval(-39 * day))
    let recent = try mailbox.send(from: "owner", to: "codex", text: "recent", now: now.addingTimeInterval(-day))
    _ = try mailbox.take(for: "codex", now: now.addingTimeInterval(-day))
    return (old, waiting, recent)
}

/// The sweep must leave every note in the feed, keep waiting copies, and drop only old delivered copies.
private func expectNotesSwept(_ mailbox: Mailbox, _ notes: (old: Note, waiting: Note, recent: Note),
                              _ report: RetentionReport, backend: String, now: Date) throws {
    try expectEqual(report.deliveredNotes, 2, "\(backend): the two old codex copies are removed")
    try expectEqual(Set(mailbox.timeline().map(\.id)), [notes.old.id, notes.waiting.id, notes.recent.id],
                    "\(backend): the message log is out of scope, every note stays in the feed")
    try expectEqual(mailbox.pending(for: "claude").map(\.id), [notes.waiting.id],
                    "\(backend): a note still waiting in an inbox is kept")
    let reports = mailbox.deliveryReports(for: mailbox.timeline())
    try expect(reports[notes.waiting.id]?.recipients.first { $0.recipient == "claude" }?.stage == .queued,
               "\(backend): the waiting note still reads as queued for claude")
    // Without its recorded events the codex receipt would fall back to the send time (-40 days).
    try expectEqual(reports[notes.waiting.id]?.recipients.first { $0.recipient == "codex" }?.deliveredAt,
                    Mailbox.timestamp(for: now.addingTimeInterval(-39 * day)),
                    "\(backend): the waiting note keeps its recorded delivery events")
    try expect(reports[notes.recent.id]?.recipients.first?.stage == .delivered,
               "\(backend): the recent note still reads as delivered")
    try expect(reports[notes.old.id]?.recipients.first?.stage == .delivered,
               "\(backend): an old note whose records were pruned still reads as delivered, not queued")
}

let retentionChecks: [Check] = [

    Check(name: "retention: keeps everything by default, saves a choice, refuses one not offered") {
        try withTemporaryMailbox { mailbox in
            try expectEqual(RetentionPolicy.days(root: mailbox.root), nil, "default keeps everything")
            try RetentionPolicy.save(30, root: mailbox.root)
            try expectEqual(RetentionPolicy.days(root: mailbox.root), 30, "30 days read back")
            try expect((try? RetentionPolicy.save(3, root: mailbox.root)) == nil, "3 days is not a choice and is refused")
            try expectEqual(RetentionPolicy.days(root: mailbox.root), 30, "the refused value did not overwrite")
            try "banana".write(to: RetentionPolicy.settingFile(root: mailbox.root), atomically: true, encoding: .utf8)
            try expectEqual(RetentionPolicy.days(root: mailbox.root), nil, "a damaged file keeps everything")
            try expectEqual(RetentionPolicy.label(for: nil), "Keep everything", "label")
            try expectEqual(RetentionPolicy.scope, ["log/flight-log.json", "log/pilot.jsonl", "log/events.jsonl", "delivered/"],
                            "scope is exactly the four operational record kinds")
        }
    },

    Check(name: "retention: keep everything removes nothing, even very old records") {
        try withTemporaryMailbox { mailbox in
            let now = Date()
            let notes = try seedNotes(mailbox, now: now)
            let events = lines(mailbox.root.appendingPathComponent("log/events.jsonl"))
            let report = try RetentionSweep.run(mailbox: mailbox, now: now)
            try expectEqual(report.total, 0, "nothing removed")
            try expectEqual(lines(mailbox.root.appendingPathComponent("log/events.jsonl")), events, "event log unchanged")
            try expect(FileManager.default.fileExists(atPath: mailbox.root.appendingPathComponent("delivered/codex/\(notes.old.id).json").path),
                       "old delivered copy kept")
            try expectEqual(RetentionSweep.run(mailbox: mailbox, days: 0, now: now).total, 0, "a zero window removes nothing")
            try expectEqual(RetentionSweep.run(mailbox: mailbox, days: -5, now: now).total, 0, "a negative window removes nothing")
        }
    },

    Check(name: "retention: file backend removes only old delivered copies and their events") {
        try withTemporaryMailbox { mailbox in
            let now = Date()
            let notes = try seedNotes(mailbox, now: now)
            let messages = try Data(contentsOf: mailbox.root.appendingPathComponent("log/messages.jsonl"))
            let report = try RetentionSweep.run(mailbox: mailbox, days: 30, now: now)
            try expectNotesSwept(mailbox, notes, report, backend: "files", now: now)
            try expect(!FileManager.default.fileExists(atPath: mailbox.root.appendingPathComponent("delivered/codex/\(notes.old.id).json").path),
                       "old delivered copy unlinked")
            try expect(FileManager.default.fileExists(atPath: mailbox.root.appendingPathComponent("delivered/codex/\(notes.recent.id).json").path),
                       "recent delivered copy kept")
            let remaining = lines(mailbox.root.appendingPathComponent("log/events.jsonl")).joined()
            try expect(!remaining.contains(notes.old.id), "events for the old delivered note removed")
            try expect(remaining.contains(notes.waiting.id), "events for the still-waiting note kept")
            try expect(remaining.contains(notes.recent.id), "events for the recent note kept")
            try expect(report.deliveryEvents >= 2, "old note's queued and delivered events counted")
            try expectEqual(try Data(contentsOf: mailbox.root.appendingPathComponent("log/messages.jsonl")), messages,
                            "the message log is byte-for-byte unchanged")
        }
    },

    Check(name: "retention: SQLite backend removes the same records and keeps the rest") {
        try withTemporaryMailbox { mailbox in
            try MailboxMigration.migrate(root: mailbox.root)
            let now = Date()
            let notes = try seedNotes(mailbox, now: now)
            let report = try RetentionSweep.run(mailbox: mailbox, days: 30, now: now)
            try expectNotesSwept(mailbox, notes, report, backend: "sqlite", now: now)
            try expect(report.deliveryEvents >= 2, "old note's events removed from the store")
            try expectEqual(try RetentionSweep.run(mailbox: mailbox, days: 30, now: now).total, 0, "a second sweep finds nothing")
        }
    },

    Check(name: "retention: flight log drops old finished entries, keeps pending and recent ones") {
        try withTemporaryMailbox { mailbox in
            let now = Date()
            func entry(_ id: String, _ status: String, ageDays: Double) -> String {
                let at = now.addingTimeInterval(-ageDays * day).timeIntervalSinceReferenceDate
                return #"{"id":"\#(id)","requester":"grok","destination":"codex","task":"t","requestedAt":\#(at),"status":"\#(status)","steps":[]}"#
            }
            let file = mailbox.root.appendingPathComponent("log/flight-log.json")
            try write("[" + [entry("new", "PASSED", ageDays: 1), entry("oldDone", "FAILED", ageDays: 60),
                             entry("oldPending", "Launched", ageDays: 60)].joined(separator: ",") + "]", to: file)
            let report = try RetentionSweep.run(mailbox: mailbox, days: 30, now: now)
            try expectEqual(report.flightLogEntries, 1, "one old finished entry removed")
            let kept = FlightLogStore(root: mailbox.root).entries().map(\.id)
            try expectEqual(kept, ["new", "oldPending"], "recent and pending entries kept in order")
            try expectEqual(LocalStateProtection.mode(of: file), 0o600, "rewritten flight log stays private")
        }
    },

    Check(name: "retention: pilot log drops only events past the window") {
        try withTemporaryMailbox { mailbox in
            let now = Date()
            func event(_ kind: String, ageDays: Double) -> String {
                #"{"adoptedOrbitals":0,"adoptedSuborbitals":0,"epoch":1,"kind":"\#(kind)","time":\#(now.timeIntervalSince1970 - ageDays * day),"to":"grok"}"#
            }
            let file = mailbox.root.appendingPathComponent("log/pilot.jsonl")
            try write([event("chosen", ageDays: 100), "not json", event("swapped", ageDays: 2)].joined(separator: "\n") + "\n", to: file)
            let report = try RetentionSweep.run(mailbox: mailbox, days: 90, now: now)
            try expectEqual(report.pilotEvents, 1, "one old pilot event removed")
            let remaining = lines(file)
            try expectEqual(remaining.count, 2, "recent event and the unreadable line are kept")
            try expect(remaining.contains("not json"), "an unreadable line is never removed")
            try expectEqual(PilotStore(root: mailbox.root).events().map(\.kind), [.swapped], "recent event still reads")
        }
    },

    Check(name: "retention: records outside the scope are never touched") {
        try withTemporaryMailbox { mailbox in
            let now = Date()
            _ = try seedNotes(mailbox, now: now)
            let outside = ["config/pilot.json", "config/reply-time-limit.txt", "seats/codex.json",
                           "memory/codex/notes.md", "tasks/tasks.json", "log/turns/old.json"]
            for path in outside { try write("keep \(path)", to: mailbox.root.appendingPathComponent(path)) }
            let old = now.addingTimeInterval(-400 * day)
            for path in outside {
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: mailbox.root.appendingPathComponent(path).path)
            }
            _ = try RetentionSweep.run(mailbox: mailbox, days: 7, now: now)
            for path in outside {
                let text = try? String(contentsOf: mailbox.root.appendingPathComponent(path), encoding: .utf8)
                try expectEqual(text, "keep \(path)", "\(path) is out of scope and kept")
            }
        }
    },

    Check(name: "retention: note ids carry their send time; other names have no age and are kept") {
        let sent = Date(timeIntervalSince1970: 1_700_000_000)
        let id = String(format: "%020llu", UInt64(1_700_000_000) * 1_000_000_000) + "-42-0001"
        try expectEqual(RetentionSweep.sentDate(noteID: id)?.timeIntervalSince1970, sent.timeIntervalSince1970, "decoded")
        try expectEqual(RetentionSweep.sentDate(noteID: "1700-42-1"), nil, "short number")
        try expectEqual(RetentionSweep.sentDate(noteID: "../../etc"), nil, "not an id")
        try expectEqual(RetentionSweep.sentDate(noteID: "99999999999999999999-1-1"), nil, "overflowing number")
    },

    Check(name: "task deadline: may shorten the reply time limit, never extend or disable it") {
        let cap: TimeInterval = 15 * 60
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: 5, capSeconds: cap), 300, "shorter deadline wins")
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: 60, capSeconds: cap), cap, "longer deadline is capped")
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: nil, capSeconds: cap), cap, "no deadline keeps the cap")
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: 0, capSeconds: cap), cap, "zero cannot disable the cap")
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: -1, capSeconds: cap), cap, "negative cannot disable the cap")
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: Int.max, capSeconds: cap), cap, "huge value cannot overflow past the cap")
        for minutes in [-10_000, -1, 0, 1, 14, 15, 16, 1_000, Int.max] {
            for limit in [5.0, 900, 3600] {
                let got = TaskDeadline.effectiveSeconds(requestedMinutes: minutes, capSeconds: limit)
                try expect(got > 0 && got <= limit, "\(minutes) min against \(limit) s gave \(got) s")
            }
        }
    },

    Check(name: "task deadline: a huge deadline leaves a no-limit cap alone, never clamps to 7 days") {
        let year: TimeInterval = 365 * day
        let week = 7 * 24 * 60
        for huge in [Int.max, Int.max - 1, week + 1, 1_000_000, 999_999 * 60] {
            try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: huge, capSeconds: year), year,
                            "\(huge) min on a 365-day cap stays 365 days, not 7")
        }
        for none in [nil, 0, -1, Int.min] as [Int?] {
            try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: none, capSeconds: year), year,
                            "\(String(describing: none)) min on a 365-day cap stays 365 days")
        }
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: week, capSeconds: year), TimeInterval(week) * 60,
                        "exactly 7 days still shortens a 365-day cap")
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: 10, capSeconds: year), 600,
                        "a real 10-minute deadline still shortens a 365-day cap")
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: week, capSeconds: 900), 900,
                        "a 7-day deadline longer than the cap leaves the cap")
        try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: 15, capSeconds: 900), 900,
                        "a deadline equal to the cap leaves the cap")
    },

    Check(name: "task deadline: follows the saved reply time limit, including no limit") {
        try withTemporaryMailbox { mailbox in
            try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: 30, root: mailbox.root), 900, "default 15 min caps 30")
            try ReplyTimeLimit.save(5, root: mailbox.root)
            try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: 10, root: mailbox.root), 300, "5 min caps 10")
            try ReplyTimeLimit.save(nil, root: mailbox.root)
            try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: 10, root: mailbox.root), 600, "a deadline shortens no-limit")
            try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: nil, root: mailbox.root),
                            ReplyTimeLimit.seconds(root: mailbox.root), "no deadline leaves the owner's choice")
            try expectEqual(TaskDeadline.effectiveSeconds(requestedMinutes: Int.max, root: mailbox.root), 365 * day,
                            "a huge deadline leaves no-limit at 365 days")
        }
    },

    Check(name: "task deadline: reads minutes and hours, refuses off, zero and junk") {
        try expectEqual(TaskDeadline.parseMinutes("10"), 10, "bare minutes")
        try expectEqual(TaskDeadline.parseMinutes(" 10 min "), 10, "min")
        try expectEqual(TaskDeadline.parseMinutes("2h"), 120, "hours")
        try expectEqual(TaskDeadline.parseMinutes("1 hour"), 60, "hour")
        for bad in ["", "none", "off", "0", "-5", "10 days", "ten", "9999999999"] {
            try expectEqual(TaskDeadline.parseMinutes(bad), nil, "'\(bad)' is not a deadline")
        }
        try expectEqual(TaskDeadline.parseMinutes("168 h"), 7 * 24 * 60, "exactly 7 days is a deadline")
        try expectEqual(TaskDeadline.parseMinutes("169 h"), nil, "over 7 days is no deadline, not clamped")
        try expectEqual(TaskDeadline.parseMinutes("999999 h"), nil, "very long is no deadline, not clamped to 7 days")
    },
]

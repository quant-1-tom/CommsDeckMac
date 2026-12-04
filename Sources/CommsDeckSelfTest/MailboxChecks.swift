//
//  MailboxChecks.swift
//  CommsDeckSelfTest
//
//  Checks for sending, taking, recipient resolution, durable chronological
//  logging, delivery receipts, and live wait-reason diagnostics.
//

import CommsDeckCore
import Foundation

/// Every mailbox, receipt, and seat-state check, in execution order.
let mailboxChecks: [Check] = [

    Check(name: "composer: an empty selection addresses every connected seat") {
        let connected = ["grok", "claude", "codex"]
        try expectEqual(Seats.composerRecipients(selected: [], connected: connected), connected, "default recipients")
        try expectEqual(Seats.composerRecipients(selected: [], connected: []), [], "no connected recipients")
    },

    Check(name: "composer: an explicit selection addresses only the selected seats") {
        let connected = ["grok", "claude", "codex"]
        let selected = ["codex", "grok"]
        try expectEqual(Seats.composerRecipients(selected: selected, connected: connected), selected, "selected recipients in order")
    },

    Check(name: "pilot mailbox: the queue belongs to the role and receipts follow the active pilot") {
        try withTemporaryMailbox { mailbox in
            let note = try mailbox.send(from: Seats.owner, to: "@Pilot", text: "hello")
            try expectEqual(note.via, Seats.pilot, "owner note uses the pilot role")
            try expectEqual(mailbox.pending(for: Seats.pilot), [note], "shared inbox copy")
            try expectEqual(mailbox.pendingCount(for: "claude"), 0, "concrete inbox is empty")
            try expectEqual(mailbox.deliveryReport(for: note).recipients.first?.activeWaitReason, .noPilot, "no pilot")
            try expectEqual(Seats.descriptor(for: Seats.pilot).displayName, "Pilot", "pilot descriptor")

            try mailbox.updateSeatState(for: Seats.pilot, presence: .spent)
            try mailbox.updateSeatState(for: "claude", presence: .active)
            try expectEqual(mailbox.configuredSeatIDs(), ["claude"], "virtual seat is excluded")
            try expect(!mailbox.isConfigured(Seats.pilot), "virtual seat cannot be configured")
            let pilot = PilotStore(root: mailbox.root)
            pilot.choose("claude", reason: "owner", tree: SubagentTreeCounts(orbitals: 0, suborbitals: 0))
            let reports = mailbox.deliveryReports(for: [note])
            try expectEqual(reports[note.id]?.recipients.first?.activeWaitReason, .seatBusy, "pilot's concrete state")

            let hidden = try mailbox.send(from: Seats.owner, to: Seats.pilot, text: "private", isPrivate: true)
            try expectEqual(try mailbox.take(for: Seats.pilot, takenBy: "claude"), [note], "take from shared inbox")
            try expectEqual(mailbox.pending(for: Seats.pilot), [hidden], "private note stays queued")
            pilot.choose("codex", reason: "owner", tree: SubagentTreeCounts(orbitals: 0, suborbitals: 0))
            let receipt = mailbox.deliveryReport(for: note).recipients.first
            try expectEqual(receipt?.takenBy, "claude", "taking seat survives the swap")
            try expectEqual(receipt?.recipientDisplayName, "Pilot (Claude)", "delivery label")
            try expectEqual(receipt?.events.first?.waitReason, .noPilot, "initial reason remains in history")

            let messages = mailbox.root.appendingPathComponent("log/messages.jsonl")
            try FileManager.default.removeItem(at: messages)
            try expectEqual(mailbox.timeline(), [note, hidden], "timeline finds pilot copies without the log")
        }
    },

    Check(name: "mailbox: legacy note, delivery event and seat state JSON still decode") {
        let decoder = JSONDecoder()
        let note = try decoder.decode(Note.self, from: Data("""
        {"id":"1","from":"owner","to":"claude","time":"2026-01-01 10:00:00","machine":"local","text":"old note"}
        """.utf8))
        try expectEqual(note.via, nil, "legacy note has no role")
        let event = try decoder.decode(DeliveryEvent.self, from: Data("""
        {"id":"1-claude-delivered","noteID":"1","recipient":"claude","stage":"delivered","time":"2026-01-01 10:00:00"}
        """.utf8))
        try expectEqual(event.takenBy, nil, "legacy event has no taking seat")
        let state = try decoder.decode(SeatState.self, from: Data("""
        {"seat":"claude","presence":"idle","hasUnsentDraft":false,"updatedAt":"","lastSeenEpoch":0}
        """.utf8))
        try expectEqual(state, SeatState.initial(for: "claude"), "legacy seat state")
    },

    Check(name: "send: a note to two seats is written once per recipient") {
        try withTemporaryMailbox { mailbox in
            let note = try mailbox.send(from: "owner", to: "claude, grok", text: "hello")

            try expectEqual(note.to, "claude+grok", "recipients recorded on the note")
            try expectEqual(mailbox.pendingCount(for: "claude"), 1, "claude's inbox")
            try expectEqual(mailbox.pendingCount(for: "grok"), 1, "grok's inbox")
            try expectEqual(mailbox.pendingCount(for: "codex"), 0, "codex's inbox")
        }
    },

    Check(name: "send: surrounding whitespace is trimmed from the text") {
        try withTemporaryMailbox { mailbox in
            let note = try mailbox.send(from: "owner", to: "claude", text: "  hi there \n")
            try expectEqual(note.text, "hi there", "trimmed text")
        }
    },

    Check(name: "send: empty text is rejected") {
        try withTemporaryMailbox { mailbox in
            try expectThrows(MailboxError.emptyNote, "empty text") {
                _ = try mailbox.send(from: "owner", to: "claude", text: "   ")
            }
        }
    },

    Check(name: "send: an unknown seat is rejected and named in the error") {
        try withTemporaryMailbox { mailbox in
            try expectThrows(MailboxError.unknownSeat("nobody"), "unknown seat") {
                _ = try mailbox.send(from: "owner", to: "nobody", text: "hi")
            }
        }
    },

    Check(name: "take: each note is returned once, oldest first") {
        try withTemporaryMailbox { mailbox in
            try mailbox.send(from: "owner", to: "claude", text: "first")
            try mailbox.send(from: "owner", to: "claude", text: "second")

            let taken = try mailbox.take(for: "claude")
            try expectEqual(taken.map { $0.text }, ["first", "second"], "notes taken, in order")
            try expectEqual(mailbox.pendingCount(for: "claude"), 0, "inbox after taking")

            // A second take finds nothing, because the notes were moved to `delivered`.
            try expectEqual(try mailbox.take(for: "claude").count, 0, "second take")
        }
    },

    Check(name: "pending: reading does not take the note") {
        try withTemporaryMailbox { mailbox in
            try mailbox.send(from: "owner", to: "claude", text: "still here")

            try expectEqual(mailbox.pending(for: "claude").map { $0.text }, ["still here"], "pending notes")
            try expectEqual(mailbox.pendingCount(for: "claude"), 1, "inbox after reading")
        }
    },

    Check(name: "recipients: 'all' does not include the sender") {
        try withTemporaryMailbox { mailbox in
            let note = try mailbox.send(from: "claude", to: "all", text: "team")

            try expect(!note.recipientSeats.contains("claude"), "sender left out of 'all'")
            try expectEqual(mailbox.pendingCount(for: "claude"), 0, "sender's inbox")
            try expectEqual(mailbox.pendingCount(for: "codex"), 1, "codex's inbox")
            try expectEqual(mailbox.pendingCount(for: "lumo"), 1, "lumo's inbox")
        }
    },

    Check(name: "recipients: a leading minus drops a seat from 'all'") {
        try withTemporaryMailbox { mailbox in
            let note = try mailbox.send(from: "owner", to: "all -grok", text: "not grok")

            try expect(!note.recipientSeats.contains("grok"), "grok left out")
            try expectEqual(mailbox.pendingCount(for: "grok"), 0, "grok's inbox")
            try expectEqual(mailbox.pendingCount(for: "claude"), 1, "claude's inbox")
        }
    },

    Check(name: "recipients: leading @ signs and plus signs are accepted") {
        try withTemporaryMailbox { mailbox in
            let note = try mailbox.send(from: "owner", to: "@claude+@codex", text: "two")
            try expectEqual(note.to, "claude+codex", "recipients")
        }
    },

    Check(name: "recipients: excluding every named seat leaves no one to send to") {
        try withTemporaryMailbox { mailbox in
            try expectThrows(MailboxError.noRecipients, "only excluded seats") {
                _ = try mailbox.send(from: "owner", to: "-claude", text: "nobody")
            }
        }
    },

    Check(name: "timeline: chronological log survives after all recipients take their notes") {
        try withTemporaryMailbox { mailbox in
            _ = try mailbox.send(from: "owner", to: "codex", text: "step 1")
            _ = try mailbox.take(for: "codex")
            _ = try mailbox.send(from: "codex", to: "claude", text: "step 2")
            _ = try mailbox.take(for: "claude")

            let history = mailbox.timeline()
            try expectEqual(history.map { $0.text }, ["step 1", "step 2"], "chronological history")
        }
    },

    Check(name: "receipts: partial and complete multi-seat delivery transitions are recorded") {
        try withTemporaryMailbox { mailbox in
            let note = try mailbox.send(from: "owner", to: "codex, claude", text: "review sprint plan")

            let initial = mailbox.deliveryReport(for: note)
            try expectEqual(initial.deliveredCount, 0, "initially 0 delivered")
            try expectEqual(initial.waitingCount, 2, "initially 2 waiting")
            try expect(!initial.isFullyDelivered, "not yet fully delivered")

            // Codex reads; Claude has not read yet.
            _ = try mailbox.take(for: "codex")
            let mid = mailbox.deliveryReport(for: note)
            try expectEqual(mid.deliveredCount, 1, "1 delivered after codex read")
            try expectEqual(mid.waitingCount, 1, "1 still waiting")
            try expectEqual(mid.recipients[0].stage, .delivered, "codex stage")
            try expectEqual(mid.recipients[0].events.map { $0.stage }, [.queued, .delivered], "codex events")
            try expectEqual(mid.recipients[1].stage, .queued, "claude still queued")

            // Claude reads; note is now fully delivered.
            _ = try mailbox.take(for: "claude")
            let final = mailbox.deliveryReport(for: note)
            try expect(final.isFullyDelivered, "fully delivered after claude read")
            try expectEqual(final.deliveredCount, 2, "both delivered")
        }
    },

    Check(name: "wait reasons: distinguishes busy, unsent draft, pull-only, offline, spent, and quiet FYI") {
        try withTemporaryMailbox { mailbox in
            try mailbox.updateSeatState(for: "claude", presence: .active, statusText: .some("running tests"))
            try mailbox.updateSeatState(for: "codex", presence: .idle, hasUnsentDraft: true)
            try mailbox.updateSeatState(for: "vibe", presence: .spent)
            try mailbox.updateSeatState(for: "grok", presence: .away)

            let normal = try mailbox.send(from: "owner", to: "claude, codex, lumo, vibe, grok", text: "status check")
            let report = mailbox.deliveryReport(for: normal)
            let reasons = Dictionary(uniqueKeysWithValues: report.recipients.map { ($0.recipient, $0.activeWaitReason) })

            try expectEqual(reasons["claude"] ?? nil, .seatBusy, "active seat -> seatBusy")
            try expectEqual(reasons["codex"] ?? nil, .unsentDraft, "draft flag -> unsentDraft")
            try expectEqual(reasons["lumo"] ?? nil, .pullOnlySeat, "lumo -> pullOnlySeat")
            try expectEqual(reasons["vibe"] ?? nil, .seatSpent, "spent seat -> seatSpent")
            try expectEqual(reasons["grok"] ?? nil, .seatOffline, "away seat -> seatOffline")

            let quietNote = try mailbox.send(from: "owner", to: "claude", text: "fyi only", quiet: true)
            let quietReport = mailbox.deliveryReport(for: quietNote)
            try expectEqual(quietReport.recipients.first?.activeWaitReason, .quietFYI, "quiet note -> quietFYI")
        }
    },
]

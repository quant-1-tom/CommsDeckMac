//
//  StatusVocabularyChecks.swift
//  CommsDeckSelfTest
//
//  UX-02: every visible delivery, wait, or reply status uses one word that
//  matches the stored event, carries an icon and the stored time, reads the
//  same to VoiceOver, and a failure always names a next step.
//

import CommsDeckCore
import Foundation

private func vocabNote(id: String = "n1", to: String = "codex", from: String = Seats.owner, text: String = "hello") -> Note {
    Note(id: id, from: from, to: to, time: "2026-12-06 10:28:00", machine: "mac", quiet: false, isPrivate: false, text: text)
}

private func queuedReceipt(_ recipient: String, reason: WaitReason?, at time: String = "2026-12-06 10:28:00") -> RecipientReceipt {
    RecipientReceipt(
        recipient: recipient, stage: .queued, activeWaitReason: reason, queuedAt: time, deliveredAt: nil,
        events: [DeliveryEvent(noteID: "n1", recipient: recipient, stage: .queued, waitReason: reason, time: time)]
    )
}

private func deliveredReceipt(_ recipient: String, at time: String) -> RecipientReceipt {
    RecipientReceipt(
        recipient: recipient, stage: .delivered, activeWaitReason: nil, queuedAt: "2026-12-06 10:28:00", deliveredAt: time,
        events: [
            DeliveryEvent(noteID: "n1", recipient: recipient, stage: .queued, time: "2026-12-06 10:28:00"),
            DeliveryEvent(noteID: "n1", recipient: recipient, stage: .delivered, time: time, takenBy: recipient),
        ]
    )
}

let statusVocabularyChecks: [Check] = [

    Check(name: "status vocabulary: each status has a distinct word and icon") {
        let words = DeliveryStatus.allCases.map(\.label)
        try expectEqual(words, ["Queued", "Delivered", "Running", "Result received", "Verified", "Failed"], "status words")
        try expectEqual(Set(DeliveryStatus.allCases.map(\.symbolName)).count, DeliveryStatus.allCases.count, "one icon per status")
    },

    Check(name: "status vocabulary: stored delivery stages keep their own word") {
        try expectEqual(DeliveryStatus(stage: .queued), .queued, "queued stage")
        try expectEqual(DeliveryStatus(stage: .delivered), .delivered, "delivered stage")
        let event = DeliveryEvent(noteID: "n1", recipient: "codex", stage: .delivered, time: "2026-12-06 10:29:41")
        try expectEqual(event.statusLine.text(seconds: true), "Delivered 10:29:41", "event row text")
        try expectEqual(event.statusLine.accessibilityText(seconds: true), "Delivered 10:29:41", "event VoiceOver text matches")
    },

    Check(name: "status vocabulary: stored reply step outcomes map without guessing") {
        try expectEqual(DeliveryStatus(stepOutcome: "completed"), .resultReceived, "completed step")
        try expectEqual(DeliveryStatus(stepOutcome: "failed"), .failed, "failed step")
        try expectEqual(DeliveryStatus(stepOutcome: "in_progress"), .running, "in-progress step")
        try expectEqual(DeliveryStatus(stepOutcome: "pending"), .running, "pending step")
        try expectEqual(DeliveryStatus(stepOutcome: "verified"), .verified, "verified step")
        try expect(DeliveryStatus(stepOutcome: nil) == nil, "an unrecorded outcome is not shown as running or done")
        try expect(DeliveryStatus(stepOutcome: "mystery") == nil, "an unknown outcome is not relabelled")
    },

    Check(name: "status vocabulary: ready-in-inbox no longer says a bare Queued") {
        try expect(WaitReason.readyInInbox.shortLabel != "Queued", "readyInInbox short label")
        try expect(!WaitReason.readyInInbox.explanation.contains("immediate"), "readyInInbox does not promise immediate delivery")
        let report = NoteDeliveryReport(note: vocabNote(), recipients: [queuedReceipt("codex", reason: .readyInInbox)])
        try expectEqual(report.statusLine.text(), "Queued 10:28", "idle seat pill shows stored stage and time only")
    },

    Check(name: "status vocabulary: a queued pill names its time and wait reason") {
        let busy = NoteDeliveryReport(note: vocabNote(), recipients: [queuedReceipt("codex", reason: .seatBusy)])
        try expectEqual(busy.statusLine.status, .queued, "stage")
        try expectEqual(busy.statusLine.text(), "Queued 10:28 \u{00B7} Seat busy", "busy pill")
        try expectEqual(busy.statusLine.accessibilityText(), busy.statusLine.text(), "VoiceOver reads the visible words")
        let unknown = NoteDeliveryReport(note: vocabNote(), recipients: [queuedReceipt("codex", reason: nil)])
        try expectEqual(unknown.statusLine.text(), "Queued 10:28", "no reason still shows the stored stage and time")
    },

    Check(name: "status vocabulary: multi-recipient pills count from stored receipts") {
        let note = vocabNote(to: "codex+claude")
        let partial = NoteDeliveryReport(note: note, recipients: [
            deliveredReceipt("codex", at: "2026-12-06 10:29:00"), queuedReceipt("claude", reason: .seatOffline),
        ])
        try expectEqual(partial.statusLine.text(), "Queued 1/2 10:28", "partial pill")
        let full = NoteDeliveryReport(note: note, recipients: [
            deliveredReceipt("codex", at: "2026-12-06 10:29:00"), deliveredReceipt("claude", at: "2026-12-06 10:31:00"),
        ])
        try expectEqual(full.statusLine.text(), "Delivered 2/2 10:31", "full pill uses the latest stored delivery time")
    },

    Check(name: "status vocabulary: every failure carries a next step") {
        let noPilot = DeliveryStatusLine(status: .failed, detail: "No active pilot to receive the brief.")
        try expect(noPilot.nextStep?.contains("Choose a pilot") == true, "no-pilot failure says to choose a pilot")
        try expect(noPilot.accessibilityText().contains("Next step:"), "VoiceOver reads the next step")
        let other = DeliveryStatusLine(status: .failed, detail: "disk full")
        try expect(!(other.nextStep ?? "").isEmpty, "a generic failure still has a next step")
        let bare = DeliveryStatusLine(status: .failed)
        try expect(!(bare.nextStep ?? "").isEmpty, "a failure with no message still has a next step")
        try expect(DeliveryStatusLine(status: .delivered).nextStep == nil, "success has no next step")
    },

    Check(name: "status vocabulary: a failed reply step names a next step on the row and in VoiceOver") {
        let bare = DeliveryStatusLine.step(outcome: "failed", detail: nil)
        try expectEqual(bare?.status, .failed, "failed step line")
        let bareNext = bare?.nextStep ?? ""
        try expect(!bareNext.isEmpty, "a failed step with nil detail still has a next step")
        try expect(bareNext.contains("Flight Log") && !bareNext.contains("Press Build"), "step next step points at the Flight Log, not Build")
        try expect(!(DeliveryStatusLine.step(outcome: "failed", detail: "  ")?.nextStep ?? "").isEmpty, "blank detail still has a next step")
        let rowText = DeliveryStatusLine.stepNextStepText(outcome: "failed", detail: nil)
        try expectEqual(rowText, "Next step: \(bareNext)", "row shows Next step text")
        let label = DeliveryStatusLine.stepRowAccessibilityLabel(label: "Run tests", outcome: "failed", detail: nil)
        try expectEqual(label, "Run tests. Failed. Next step: \(bareNext)", "row VoiceOver label includes the next step")
        let named = DeliveryStatusLine.step(outcome: "failed", detail: "exit 2")?.nextStep ?? ""
        try expect(named.contains("exit 2") && named.contains("Flight Log"), "next step names the stored detail")
        for outcome in ["pending", "in_progress", "completed", nil] as [String?] {
            try expect(DeliveryStatusLine.stepNextStepText(outcome: outcome, detail: "d") == nil, "no next step for \(outcome ?? "nil")")
        }
        try expectEqual(DeliveryStatusLine.stepRowAccessibilityLabel(label: "Read", outcome: "completed", detail: "ok"),
                        "Read. Result received. ok", "non-failed row label unchanged")
        let path = FileManager.default.currentDirectoryPath + "/Sources/CommsDeck/CommsFeedView.swift"
        guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        try expect(source.contains("DeliveryStatusLine.stepNextStepText("), "feed step row shows the next step")
        try expect(source.contains("DeliveryStatusLine.stepRowAccessibilityLabel("), "feed step row VoiceOver uses the shared label")
    },

    Check(name: "status vocabulary: task rows find their stored brief note") {
        let brief = vocabNote(to: Seats.pilot, text: "Build request\nTask ID: T-1\nTitle: One")
        try expect(CommsTaskBoard.isBrief(brief, forTaskID: "T-1"), "brief matches its task")
        try expect(!CommsTaskBoard.isBrief(brief, forTaskID: "T-10"), "a longer ID does not match")
        try expect(!CommsTaskBoard.isBrief(vocabNote(to: "codex", text: "Task ID: T-1"), forTaskID: "T-1"), "only pilot briefs")
        try expect(!CommsTaskBoard.isBrief(vocabNote(to: Seats.pilot, from: "codex", text: "Task ID: T-1"), forTaskID: "T-1"), "only owner briefs")
    },

    Check(name: "status vocabulary: the feed has no generic Queued fallback") {
        let path = FileManager.default.currentDirectoryPath + "/Sources/CommsDeck/CommsFeedView.swift"
        guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        try expect(!source.contains("?? \"Queued\""), "CommsFeedView no longer falls back to a bare Queued")
        try expect(source.contains("report.statusLine"), "CommsFeedView reads the stored status line")
    },
]

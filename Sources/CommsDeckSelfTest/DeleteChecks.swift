//
//  DeleteChecks.swift
//  CommsDeckSelfTest
//
//  Checks for deleting a message: it leaves the log, the delivery records, every inbox
//  copy and its saved reasoning, other messages are untouched, and a message sent at the
//  same moment as a delete is never lost.
//

import CommsDeckCore
import Foundation

private func logText(_ mailbox: Mailbox, _ name: String) -> String {
    let url = mailbox.root.appendingPathComponent("log/\(name)")
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}

let messageDeleteChecks: [Check] = [

    Check(name: "delete: a message leaves the log, its records and every copy, and others stay") {
        try withTemporaryMailbox { mailbox in
            let doomed = try mailbox.send(from: "owner", to: "claude, grok", text: "delete me")
            let kept = try mailbox.send(from: "owner", to: "claude", text: "keep me")
            _ = try mailbox.take(for: "claude", where: { $0.id == doomed.id })   // one copy delivered, one still waiting

            try expect(logText(mailbox, "messages.jsonl").contains(doomed.id), "the message is logged before the delete")
            try expect(logText(mailbox, "events.jsonl").contains(doomed.id), "its delivery records exist before the delete")

            let removed = try mailbox.deleteNote(id: doomed.id)
            try expect(removed, "something was removed")

            try expectEqual(mailbox.timeline().map(\.id), [kept.id], "only the other message is left")
            try expect(!logText(mailbox, "messages.jsonl").contains(doomed.id), "gone from the message log")
            try expect(!logText(mailbox, "events.jsonl").contains(doomed.id), "gone from the delivery records")
            try expectEqual(mailbox.pendingCount(for: "grok"), 0, "the copy waiting for grok is gone")
            try expect(!FileManager.default.fileExists(atPath: mailbox.root.appendingPathComponent("delivered/claude/\(doomed.id).json").path), "the taken copy is gone")
            try expect(logText(mailbox, "events.jsonl").contains(kept.id), "the other message keeps its records")
            try expectEqual(mailbox.pendingCount(for: "claude"), 1, "the other message is still waiting")
        }
    },

    Check(name: "delete: deleting twice does nothing, and an id that is not a note id is refused") {
        try withTemporaryMailbox { mailbox in
            let note = try mailbox.send(from: "owner", to: "claude", text: "once")
            let first = try mailbox.deleteNote(id: note.id)
            let second = try mailbox.deleteNote(id: note.id)
            try expect(first, "first delete removes it")
            try expect(!second, "second delete finds nothing")

            var refused = false
            do { _ = try mailbox.deleteNote(id: "../config/tools") } catch { refused = true }
            try expect(refused, "a path is refused, not followed")
        }
    },

    Check(name: "delete: messages sent while others are deleted are not lost") {
        try withTemporaryMailbox { mailbox in
            var doomed: [String] = []
            for index in 0..<40 {
                doomed.append(try mailbox.send(from: "owner", to: "claude", text: "doomed \(index)").id)
            }

            let finished = DispatchGroup()
            let queue = DispatchQueue(label: "delete-checks", attributes: .concurrent)
            let lock = NSLock()
            var kept: [String] = []
            var failure: Error?

            finished.enter()
            queue.async {
                defer { finished.leave() }
                do {
                    for index in 0..<120 {
                        let note = try mailbox.send(from: "owner", to: "grok", text: "keep \(index)")
                        lock.lock(); kept.append(note.id); lock.unlock()
                    }
                } catch {
                    lock.lock(); failure = error; lock.unlock()
                }
            }
            finished.enter()
            queue.async {
                defer { finished.leave() }
                do {
                    for id in doomed { try mailbox.deleteNote(id: id) }
                } catch {
                    lock.lock(); failure = error; lock.unlock()
                }
            }
            finished.wait()

            if let failure { throw failure }
            let left = Set(mailbox.timeline().map(\.id))
            try expectEqual(left, Set(kept), "every message sent during the deletes survives, and every doomed one is gone")
            try expectEqual(kept.count, 120, "all 120 were sent")
        }
    },

    Check(name: "delete: a reply's saved reasoning is deleted on its own") {
        try withTemporaryMailbox { mailbox in
            let store = TurnTraceStore(root: mailbox.root)
            let trace = GrokTurnTrace(reasoning: "thinking it through", isReasoningCut: false, steps: [], seconds: 2)
            try store.save(trace, noteID: "123-456")
            try store.save(trace, noteID: "123-789")
            try expect(store.noteIDs().contains("123-456"), "saved")
            try expect(store.delete(noteID: "123-456"), "deleted")
            try expect(!store.noteIDs().contains("123-456"), "gone")
            try expect(store.noteIDs().contains("123-789"), "the other reply keeps its reasoning")
            try expect(!store.delete(noteID: "123-456"), "nothing to delete the second time")
            try expect(!store.delete(noteID: "../x"), "a path is refused")
        }
    },
]

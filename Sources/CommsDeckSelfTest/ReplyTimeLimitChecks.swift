//
//  ReplyTimeLimitChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the reply time limit: the default, the saved choice, a damaged file, and what a
//  reply is given.
//

import CommsDeckCore
import Foundation

let replyTimeLimitChecks: [Check] = [

    Check(name: "reply time limit: 15 minutes by default, and a saved choice is kept") {
        try withTemporaryMailbox { mailbox in
            try expectEqual(ReplyTimeLimit.minutes(root: mailbox.root), 15, "the default")
            try expectEqual(ReplyTimeLimit.seconds(root: mailbox.root), 900, "15 minutes in seconds")

            try ReplyTimeLimit.save(30, root: mailbox.root)
            try expectEqual(ReplyTimeLimit.minutes(root: mailbox.root), 30, "saved 30 is read back")
            try expectEqual(ReplyTimeLimit.seconds(root: mailbox.root), 1800, "30 minutes in seconds")
        }
    },

    Check(name: "reply time limit: no limit is saved, read back, and gives a reply far more time") {
        try withTemporaryMailbox { mailbox in
            try ReplyTimeLimit.save(nil, root: mailbox.root)
            try expectEqual(ReplyTimeLimit.minutes(root: mailbox.root), nil, "no limit read back")
            try expect(ReplyTimeLimit.seconds(root: mailbox.root) > 24 * 60 * 60, "no limit is more than a day")
        }
    },

    Check(name: "reply time limit: a damaged or unlisted value falls back to the default") {
        try withTemporaryMailbox { mailbox in
            let file = ReplyTimeLimit.settingFile(root: mailbox.root)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "banana".write(to: file, atomically: true, encoding: .utf8)
            try expectEqual(ReplyTimeLimit.minutes(root: mailbox.root), 15, "not a number")
            try "7".write(to: file, atomically: true, encoding: .utf8)
            try expectEqual(ReplyTimeLimit.minutes(root: mailbox.root), 15, "a number that is not offered")
        }
    },

    Check(name: "reply time limit: the choices are labelled as Settings shows them") {
        try expectEqual(ReplyTimeLimit.label(for: 5), "5 minutes", "five")
        try expectEqual(ReplyTimeLimit.label(for: 60), "1 hour", "an hour")
        try expectEqual(ReplyTimeLimit.label(for: nil), "No limit", "no limit")
        try expectEqual(ReplyTimeLimit.choices.count, 5, "five choices")
    },
]

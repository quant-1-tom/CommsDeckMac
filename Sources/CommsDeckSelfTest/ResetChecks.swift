//
//  ResetChecks.swift
//  CommsDeckSelfTest
//
//  Checks that "Start over" removes exactly its list and keeps sign-ins, tools and anything else.
//

import CommsDeckCore
import Foundation

private func writeFile(_ relative: String, in root: URL) throws {
    let url = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "x".write(to: url, atomically: true, encoding: .utf8)
}

let resetChecks: [Check] = [

    Check(name: "start over: clears messages, switches and workspaces, and keeps sign-ins and tools") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-reset-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let cleared = [
            "log/messages.jsonl", "inbox/a.json", "delivered/b.json", "seats/grok.json",
            "reasoning/n.json", "agents/grok/workspace/f.txt", "config/tools/grok.json",
            "config/sessions/grok.json", "config/github-repos.json", "config/workspace-grok.txt",
        ]
        let kept = [
            "grok/bin/grok", "codex/auth.json", "codex/config.toml", "github/bin/gh", "config/unknown.txt",
        ]
        for file in cleared + kept { try writeFile(file, in: root) }

        let removed = try AppReset.run(root: root)
        try expectEqual(Set(removed), Set(AppReset.removedItems), "every listed item existed and was removed")
        for file in cleared {
            try expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path), "gone: \(file)")
        }
        for file in kept {
            try expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path), "kept: \(file)")
        }
    },

    Check(name: "start over: never removes sign-in folders, and a second run is harmless") {
        for item in AppReset.removedItems {
            for keep in ["grok", "codex", "github"] {
                try expect(!item.hasPrefix(keep), "\(item) would remove \(keep)")
            }
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-reset-empty-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try expectEqual(try AppReset.run(root: root), [], "nothing to remove on a fresh folder")
    },
]

//
//  AgentOrderChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the owner's dragged agent order: how it is applied, how a drag
//  moves one row, and that the file round-trips.
//

import CommsDeckCore
import Foundation

let agentOrderChecks: [Check] = [

    Check(name: "agent order: a saved order leads, and new agents follow the catalog") {
        try expectEqual(
            AgentOrder.applying(["grok", "codex", "lumo", "zeta"], preferred: ["lumo", "codex"]),
            ["lumo", "codex", "grok", "zeta"],
            "preferred seats first, then catalog order"
        )
        try expectEqual(
            AgentOrder.applying(["codex", "grok"], preferred: []),
            ["codex", "grok"],
            "no saved order is the catalog order"
        )
        try expectEqual(
            AgentOrder.applying(["codex"], preferred: ["gone", "CODEX", " codex "]),
            ["codex"],
            "unknown seats are dropped and the name is matched loosely"
        )
    },

    Check(name: "agent order: a drag moves a row before or after another") {
        let rows = ["codex", "claude", "grok"]
        try expectEqual(
            AgentOrder.moving("codex", in: rows, relativeTo: "grok", after: true),
            ["claude", "grok", "codex"],
            "dropping past the last row moves it to the end"
        )
        try expectEqual(
            AgentOrder.moving("grok", in: rows, relativeTo: "codex", after: false),
            ["grok", "codex", "claude"],
            "dropping above the first row moves it to the start"
        )
        try expectEqual(
            AgentOrder.moving("codex", in: rows, relativeTo: "claude", after: false),
            rows,
            "a row already in that place stays put"
        )
        try expectEqual(
            AgentOrder.moving("codex", in: rows, relativeTo: "codex", after: true),
            rows,
            "a row cannot be moved relative to itself"
        )
    },

    Check(name: "agent order: reordering the visible rows keeps a disconnected agent where it was") {
        try expectEqual(
            AgentOrder.replacingVisible(["codex", "lumo", "grok", "claude"], with: ["grok", "codex", "claude"]),
            ["grok", "lumo", "codex", "claude"],
            "lumo stays in its saved slot while the others move"
        )
        try expectEqual(
            AgentOrder.replacingVisible([], with: ["grok", "codex"]),
            ["grok", "codex"],
            "the first drag becomes the saved order"
        )
    },

    Check(name: "agent order: adjacent rows wait until the pointer is well inside them") {
        try expect(!AgentOrder.shouldMove(from: 0, to: 1, after: true, fraction: 0.6), "not far enough to move down")
        try expect(AgentOrder.shouldMove(from: 0, to: 1, after: true, fraction: 0.75), "far enough to move down")
        try expect(!AgentOrder.shouldMove(from: 1, to: 0, after: false, fraction: 0.4), "not far enough to move up")
        try expect(AgentOrder.shouldMove(from: 1, to: 0, after: false, fraction: 0.2), "far enough to move up")
        try expect(AgentOrder.shouldMove(from: 0, to: 2, after: false, fraction: 0.4), "a row further away moves immediately")
    },

    Check(name: "agent order: the list is saved and read back") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-agent-order-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentOrderStore(root: root)
        try expectEqual(store.load(), [], "a missing file is an empty order")
        store.save(["lumo", "Grok", "lumo", " "])
        try expectEqual(store.load(), ["lumo", "grok"], "blanks and duplicates are dropped")
        let file = try String(contentsOf: store.fileURL, encoding: .utf8)
        try expect(file.contains("lumo") && file.contains("grok"), "the order is written under config")
    },
]

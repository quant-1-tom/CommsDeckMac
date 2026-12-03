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

    Check(name: "agent order: a row lands where its center passes another row, and the others open a gap") {
        let tops = [0.0, 50.0, 100.0]
        let heights = [40.0, 40.0, 40.0]
        try expectEqual(AgentOrder.landingIndex(from: 0, rowTop: 0, tops: tops, heights: heights), 0, "a row at rest stays")
        try expectEqual(AgentOrder.landingIndex(from: 1, rowTop: 50, tops: tops, heights: heights), 1, "the middle row at rest stays")
        try expectEqual(AgentOrder.landingIndex(from: 2, rowTop: 100, tops: tops, heights: heights), 2, "the last row at rest stays")
        try expectEqual(AgentOrder.landingIndex(from: 0, rowTop: 49, tops: tops, heights: heights), 0, "not past the next center")
        try expectEqual(AgentOrder.landingIndex(from: 0, rowTop: 51, tops: tops, heights: heights), 1, "past the next center")
        try expectEqual(AgentOrder.landingIndex(from: 0, rowTop: 100, tops: tops, heights: heights), 2, "past the last center")
        try expectEqual(AgentOrder.landingIndex(from: 2, rowTop: 50, tops: tops, heights: heights), 2, "not past the previous center")
        try expectEqual(AgentOrder.landingIndex(from: 2, rowTop: 49, tops: tops, heights: heights), 1, "past the previous center")
        try expectEqual(AgentOrder.landingIndex(from: 2, rowTop: -1, tops: tops, heights: heights), 0, "above the first center")
        try expectEqual(
            AgentOrder.moving("codex", in: ["codex", "claude", "grok"], to: 2),
            ["claude", "grok", "codex"],
            "landing index 2 is the end of the list"
        )

        let gap = AgentOrder.gapOffsets(from: 0, landing: 2, heights: [10, 20, 30], spacing: 4)
        try expectEqual(gap, [58, -14, -14], "the picked-up row's slot opens at the end and the others slide up")
        try expectEqual(
            AgentOrder.gapOffsets(from: 1, landing: 1, heights: [10, 20, 30], spacing: 4),
            [0, 0, 0],
            "a row that stays put opens no gap"
        )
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

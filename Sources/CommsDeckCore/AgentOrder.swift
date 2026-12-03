//
//  AgentOrder.swift
//  CommsDeckCore
//
//  The order the owner has dragged the agents into. It is kept in
//  `config/agent-order.json` in the app folder. Agents that are not connected
//  stay in the saved list so they return to the same place when they come back.
//  Anyone the owner has not placed yet follows the catalog order, after the
//  ones they have.
//

import Foundation

public struct AgentOrderList: Codable, Equatable, Sendable {
    public var ids: [String]

    public init(ids: [String] = []) {
        self.ids = ids
    }
}

public enum AgentOrder {

    /// `ids` in the saved order, then any id the saved order does not mention, in catalog order.
    public static func applying(_ ids: [String], preferred: [String]) -> [String] {
        let catalog = Seats.displayOrder(normalized(ids))
        let available = Set(catalog)
        var result: [String] = []
        var seen = Set<String>()
        for id in normalized(preferred) where available.contains(id) && seen.insert(id).inserted {
            result.append(id)
        }
        for id in catalog where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    /// Moves `source` to just before or just after `target`. The list is unchanged when that is already true.
    public static func moving(_ source: String, in ids: [String], relativeTo target: String, after: Bool) -> [String] {
        guard source != target,
              let from = ids.firstIndex(of: source),
              var targetIndex = ids.firstIndex(of: target) else { return ids }
        var next = ids
        next.remove(at: from)
        if from < targetIndex { targetIndex -= 1 }
        let insertAt = min(after ? targetIndex + 1 : targetIndex, next.count)
        next.insert(source, at: insertAt)
        return next
    }

    /// Writes `visible` over the seats that are on screen, and leaves everyone else where they were.
    public static func replacingVisible(_ preferred: [String], with visible: [String]) -> [String] {
        let showing = Set(visible)
        let offline = preferred.filter { !showing.contains($0) }
        var result = visible
        for id in offline {
            let index = min(preferred.firstIndex(of: id) ?? result.count, result.count)
            result.insert(id, at: index)
        }
        return normalized(result)
    }

    /// Moves `source` to `index` in the final list. `index` is where it lands after the move, not an index into the list with `source` still in it.
    public static func moving(_ source: String, in ids: [String], to index: Int) -> [String] {
        guard let from = ids.firstIndex(of: source) else { return ids }
        guard index >= 0, index < ids.count, from != index else { return ids }
        var next = ids
        next.remove(at: from)
        next.insert(source, at: min(index, next.count))
        return next
    }

    /// Top of each row when they are stacked from the top with `spacing` between them.
    public static func rowTops(heights: [Double], spacing: Double) -> [Double] {
        var tops: [Double] = []
        tops.reserveCapacity(heights.count)
        var y = 0.0
        for (index, height) in heights.enumerated() {
            tops.append(y)
            y += height
            if index + 1 < heights.count { y += spacing }
        }
        return tops
    }

    /// Where the dragged row lands. `rowTop` is its current top, in the same coordinates as `tops`.
    ///
    /// The row stays put until its center passes another row's center. The result is an index in the
    /// final list, so it can be handed to `moving(_:in:to:)`.
    public static func landingIndex(from: Int, rowTop: Double, tops: [Double], heights: [Double]) -> Int {
        let count = min(tops.count, heights.count)
        guard from >= 0, from < count else { return max(0, from) }
        let center = rowTop + heights[from] / 2
        var landing = 0
        for index in 0..<count where index != from {
            let mid = tops[index] + heights[index] / 2
            if center >= mid { landing += 1 }
        }
        return landing
    }

    /// How far each row shifts so a gap the size of the dragged row opens at `landing`.
    ///
    /// The dragged row's own value is where it should settle. While the pointer is down, the view
    /// ignores that and follows the pointer instead.
    public static func gapOffsets(from: Int, landing: Int, heights: [Double], spacing: Double) -> [Double] {
        let count = heights.count
        guard count > 0, from >= 0, from < count, landing >= 0, landing < count else {
            return Array(repeating: 0, count: count)
        }
        if from == landing { return Array(repeating: 0, count: count) }
        let layout = rowTops(heights: heights, spacing: spacing)
        var order = Array(0..<count)
        order.remove(at: from)
        order.insert(from, at: min(landing, order.count))
        var target = Array(repeating: 0.0, count: count)
        var y = 0.0
        for (position, index) in order.enumerated() {
            target[index] = y
            y += heights[index]
            if position + 1 < count { y += spacing }
        }
        return (0..<count).map { target[$0] - layout[$0] }
    }

    /// Trims, lowercases, and drops blanks and duplicates. The first spelling wins.
    public static func normalized(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in ids {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            result.append(id)
        }
        return result
    }
}

public struct AgentOrderStore: Sendable {

    public let fileURL: URL

    public init(root: URL) {
        fileURL = root.appendingPathComponent("config/agent-order.json")
    }

    public func load() -> [String] {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode(AgentOrderList.self, from: data) else { return [] }
        return AgentOrder.normalized(list.ids)
    }

    public func save(_ ids: [String]) {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let list = AgentOrderList(ids: AgentOrder.normalized(ids))
            try encoder.encode(list).write(to: fileURL, options: .atomic)
        } catch {
            // The order is a convenience; failing to save it must not stop the sidebar.
        }
    }
}

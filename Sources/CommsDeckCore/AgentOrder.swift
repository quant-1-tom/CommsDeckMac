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

    /// Adjacent rows only swap once the pointer is well inside them, so a drag does not flicker.
    public static func shouldMove(from: Int, to: Int, after: Bool, fraction: Double) -> Bool {
        if from == to { return false }
        if from + 1 == to && after && fraction < 0.7 { return false }
        if from == to + 1 && !after && fraction > 0.3 { return false }
        return true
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

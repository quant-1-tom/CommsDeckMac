//
//  OrbitBudget.swift
//  CommsDeckCore
//
//  The owner sets how many orbitals and suborbitals may be open.
//  The settings live in config/orbit-budget.json.
//

import Foundation

/// The owner's limits for orbitals and suborbitals.
public struct OrbitBudget: Codable, Equatable, Sendable {
    /// Most open orbitals.
    public var maxOrbitals = 6
    /// Most open suborbitals under one orbital.
    public var maxSuborbitalsPerOrbital = 3
    /// Most open suborbitals in the whole crew.
    public var maxSuborbitalsTotal = 9

    public init() {}

    public init(maxOrbitals: Int = 6, maxSuborbitalsPerOrbital: Int = 3, maxSuborbitalsTotal: Int = 9) {
        self.maxOrbitals = maxOrbitals
        self.maxSuborbitalsPerOrbital = maxSuborbitalsPerOrbital
        self.maxSuborbitalsTotal = maxSuborbitalsTotal
    }

    private enum CodingKeys: String, CodingKey {
        case maxOrbitals, maxSuborbitalsPerOrbital, maxSuborbitalsTotal
    }

    /// Missing keys keep their defaults, and obsolete keys are ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OrbitBudget()
        maxOrbitals = try c.decodeIfPresent(Int.self, forKey: .maxOrbitals) ?? d.maxOrbitals
        maxSuborbitalsPerOrbital = try c.decodeIfPresent(Int.self, forKey: .maxSuborbitalsPerOrbital) ?? d.maxSuborbitalsPerOrbital
        maxSuborbitalsTotal = try c.decodeIfPresent(Int.self, forKey: .maxSuborbitalsTotal) ?? d.maxSuborbitalsTotal
    }

    /// The same limits, kept within the supported ranges.
    public func clamped() -> OrbitBudget {
        var b = self
        b.maxOrbitals = min(max(b.maxOrbitals, 0), 20)
        b.maxSuborbitalsPerOrbital = min(max(b.maxSuborbitalsPerOrbital, 0), 10)
        b.maxSuborbitalsTotal = min(max(b.maxSuborbitalsTotal, 0), 50)
        return b
    }
}

/// `config/orbit-budget.json`. A missing or unreadable file gives the defaults.
public struct OrbitBudgetStore: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public var file: URL {
        root.appendingPathComponent("config", isDirectory: true).appendingPathComponent("orbit-budget.json")
    }

    public func load() -> OrbitBudget {
        guard let data = try? Data(contentsOf: file),
              let budget = try? JSONDecoder().decode(OrbitBudget.self, from: data) else { return OrbitBudget() }
        return budget.clamped()
    }

    /// Saves the budget, clamped to sane ranges.
    public func save(_ budget: OrbitBudget) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(budget.clamped()).write(to: file, options: .atomic)
    }
}

/// How many orbitals and suborbitals are open.
public struct SubagentTreeCounts: Equatable, Sendable {
    public let orbitals: Int
    public let suborbitals: Int

    public init(orbitals: Int, suborbitals: Int) {
        self.orbitals = orbitals
        self.suborbitals = suborbitals
    }
}

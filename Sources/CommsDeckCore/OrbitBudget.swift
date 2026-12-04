//
//  OrbitBudget.swift
//  CommsDeckCore
//
//  The owner's limits for the pilot's crew: how many orbitals and suborbitals may be open,
//  how many turns each may get, and how many turns the whole crew may use. Stored in
//  `config/orbit-budget.json` and edited in Settings → Crew. Only the owner changes it.
//
//  The crew's running turn count lives in `subagents/budget.json` (see `SubagentStore`).
//

import Foundation

/// The owner's limits for orbitals and suborbitals.
public struct OrbitBudget: Codable, Equatable, Sendable {
    /// Most open orbitals.
    public var maxOrbitals = 6
    /// Turns a new orbital gets unless the pilot says otherwise.
    public var orbitalTurnsDefault = 5
    /// The most turns the pilot can give one orbital.
    public var orbitalTurnsMax = 30
    /// Most open suborbitals under one orbital.
    public var maxSuborbitalsPerOrbital = 3
    /// Most open suborbitals in the whole crew.
    public var maxSuborbitalsTotal = 9
    /// Turns a new suborbital gets unless its orbital says otherwise.
    public var suborbitalTurnsDefault = 3
    /// The most turns one suborbital can get.
    public var suborbitalTurnsMax = 10
    /// Every orbital and suborbital turn, wakes included, until the counter is reset.
    public var treeTurnLimit = 150

    public init() {}

    public init(maxOrbitals: Int = 6, orbitalTurnsDefault: Int = 5, orbitalTurnsMax: Int = 30,
                maxSuborbitalsPerOrbital: Int = 3, maxSuborbitalsTotal: Int = 9,
                suborbitalTurnsDefault: Int = 3, suborbitalTurnsMax: Int = 10, treeTurnLimit: Int = 150) {
        self.maxOrbitals = maxOrbitals
        self.orbitalTurnsDefault = orbitalTurnsDefault
        self.orbitalTurnsMax = orbitalTurnsMax
        self.maxSuborbitalsPerOrbital = maxSuborbitalsPerOrbital
        self.maxSuborbitalsTotal = maxSuborbitalsTotal
        self.suborbitalTurnsDefault = suborbitalTurnsDefault
        self.suborbitalTurnsMax = suborbitalTurnsMax
        self.treeTurnLimit = treeTurnLimit
    }

    private enum CodingKeys: String, CodingKey {
        case maxOrbitals, orbitalTurnsDefault, orbitalTurnsMax, maxSuborbitalsPerOrbital, maxSuborbitalsTotal
        case suborbitalTurnsDefault, suborbitalTurnsMax, treeTurnLimit
    }

    /// Missing keys keep their defaults, so an older file still loads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OrbitBudget()
        maxOrbitals = try c.decodeIfPresent(Int.self, forKey: .maxOrbitals) ?? d.maxOrbitals
        orbitalTurnsDefault = try c.decodeIfPresent(Int.self, forKey: .orbitalTurnsDefault) ?? d.orbitalTurnsDefault
        orbitalTurnsMax = try c.decodeIfPresent(Int.self, forKey: .orbitalTurnsMax) ?? d.orbitalTurnsMax
        maxSuborbitalsPerOrbital = try c.decodeIfPresent(Int.self, forKey: .maxSuborbitalsPerOrbital) ?? d.maxSuborbitalsPerOrbital
        maxSuborbitalsTotal = try c.decodeIfPresent(Int.self, forKey: .maxSuborbitalsTotal) ?? d.maxSuborbitalsTotal
        suborbitalTurnsDefault = try c.decodeIfPresent(Int.self, forKey: .suborbitalTurnsDefault) ?? d.suborbitalTurnsDefault
        suborbitalTurnsMax = try c.decodeIfPresent(Int.self, forKey: .suborbitalTurnsMax) ?? d.suborbitalTurnsMax
        treeTurnLimit = try c.decodeIfPresent(Int.self, forKey: .treeTurnLimit) ?? d.treeTurnLimit
    }

    /// The same limits, kept within sane ranges: defaults never above their maximum.
    public func clamped() -> OrbitBudget {
        var b = self
        b.maxOrbitals = min(max(b.maxOrbitals, 0), 20)
        b.orbitalTurnsMax = min(max(b.orbitalTurnsMax, 1), 100)
        b.orbitalTurnsDefault = min(max(b.orbitalTurnsDefault, 1), b.orbitalTurnsMax)
        b.maxSuborbitalsPerOrbital = min(max(b.maxSuborbitalsPerOrbital, 0), 10)
        b.maxSuborbitalsTotal = min(max(b.maxSuborbitalsTotal, 0), 50)
        b.suborbitalTurnsMax = min(max(b.suborbitalTurnsMax, 1), 50)
        b.suborbitalTurnsDefault = min(max(b.suborbitalTurnsDefault, 1), b.suborbitalTurnsMax)
        b.treeTurnLimit = min(max(b.treeTurnLimit, 1), 2_000)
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

/// The crew's turns since the last reset (`subagents/budget.json`). Reset at launch and by the owner.
public struct CrewTurnCounter: Codable, Equatable, Sendable {
    public var treeTurnsUsed: Int
    /// When counting started, in seconds since 1970.
    public var since: TimeInterval

    public init(treeTurnsUsed: Int = 0, since: TimeInterval) {
        self.treeTurnsUsed = treeTurnsUsed
        self.since = since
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

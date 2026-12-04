//
//  Seats.swift
//  CommsDeckCore
//
//  The named seats that notes can be addressed to, along with their adapter
//  capabilities and visual identity tokens.
//
//   CommsDeckCore stays free of AppKit/SwiftUI imports so it can run inside
//  headless CLI tools, MCP servers, and automated self-tests. Visual accents
//  and icons are therefore expressed as semantic tokens and SF Symbol names.
//

import Foundation

/// How notes reach a seat on this Mac (Slide 03 & Slide 08: "Seat Adapters").
public enum SeatDeliveryMode: String, Codable, Equatable, Sendable {
    /// Terminal CLI agent with lifecycle hooks and stdio MCP tools (e.g. Codex, Claude Code).
    case cliHooksAndMCP = "cli_hooks_mcp"

    /// Desktop or app agent that polls via `read_messages` over MCP without push wakeup (e.g. Lumo).
    case pullOnlyMCP = "pull_only_mcp"

    /// The human operator running the crew in the macOS app.
    case nativeApp = "native_app"

    /// Short human-readable label for UI capability badges.
    public var badgeLabel: String {
        switch self {
        case .cliHooksAndMCP:
            return "CLI + MCP"
        case .pullOnlyMCP:
            return "Pull MCP"
        case .nativeApp:
            return "Owner"
        }
    }
}

/// Semantic accent color token for a seat, mapped to concrete `SwiftUI.Color` values in the UI layer.
public enum SeatAccent: String, Codable, Equatable, Sendable {
    case cyan
    case orange
    case green
    case purple
    case blue
    case teal
    case pink
    case indigo
}

/// Static metadata describing a known seat on the Comms Deck.
public struct SeatDescriptor: Equatable, Identifiable, Sendable {
    /// Canonical lowercase seat identifier used on disk and in MCP calls (e.g. `"codex"`).
    public let id: String

    /// Human-readable display title shown in the macOS interface (e.g. `"Codex"`).
    public let displayName: String

    /// SF Symbol name representing this seat in sidebars, chips, and timelines.
    public let symbolName: String

    /// Semantic color token matching the Comms Deck design palette.
    public let accent: SeatAccent

    /// How notes are delivered to this seat.
    public let deliveryMode: SeatDeliveryMode

    /// True for the primary CLI pair (`codex` and `claude`, Slide 03 & Slide 10).
    public let isPrimarySeat: Bool

    public init(
        id: String,
        displayName: String,
        symbolName: String,
        accent: SeatAccent,
        deliveryMode: SeatDeliveryMode,
        isPrimarySeat: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.symbolName = symbolName
        self.accent = accent
        self.deliveryMode = deliveryMode
        self.isPrimarySeat = isPrimarySeat
    }
}

/// Registry of seats known to this Mac.
///
/// Ordering follows the macOS product concept: the primary CLI pair (`codex`, `claude`)
/// comes first, followed by `vibe`, `lumo` (pull-only MCP), and the remaining CLI seats.
public enum Seats {
    /// Uses the selected recipients, or every connected seat when the selection is empty.
    public static func composerRecipients(selected: [String], connected: [String]) -> [String] {
        selected.isEmpty ? connected : selected
    }

    /// Rich descriptors for every agent seat in display order.
    public static let agentDescriptors: [SeatDescriptor] = [
        SeatDescriptor(
            id: "codex",
            displayName: "Codex",
            symbolName: "chevron.left.forwardslash.chevron.right",
            accent: .cyan,
            deliveryMode: .cliHooksAndMCP,
            isPrimarySeat: true
        ),
        SeatDescriptor(
            id: "claude",
            displayName: "Claude",
            symbolName: "sun.max.fill",
            accent: .orange,
            deliveryMode: .cliHooksAndMCP,
            isPrimarySeat: true
        ),
        SeatDescriptor(
            id: "vibe",
            displayName: "Vibe",
            symbolName: "waveform.path.ecg",
            accent: .green,
            deliveryMode: .cliHooksAndMCP
        ),
        SeatDescriptor(
            id: "lumo",
            displayName: "Lumo",
            symbolName: "sparkles",
            accent: .purple,
            deliveryMode: .pullOnlyMCP
        ),
        SeatDescriptor(
            id: "grok",
            displayName: "Grok",
            symbolName: "bolt.fill",
            accent: .pink,
            deliveryMode: .cliHooksAndMCP
        ),
        SeatDescriptor(
            id: "gravity",
            displayName: "Gravity",
            symbolName: "globe",
            accent: .blue,
            deliveryMode: .cliHooksAndMCP
        ),
        SeatDescriptor(
            id: "devin",
            displayName: "Devin",
            symbolName: "hammer.fill",
            accent: .teal,
            deliveryMode: .cliHooksAndMCP
        ),
    ]

    /// Descriptor for the human owner running the deck.
    public static let ownerDescriptor = SeatDescriptor(
        id: owner,
        displayName: "You",
        symbolName: "person.crop.circle.fill",
        accent: .indigo,
        deliveryMode: .nativeApp
    )

    /// Descriptor for the shared pilot inbox.
    public static let pilotDescriptor = SeatDescriptor(
        id: pilot,
        displayName: "Pilot",
        symbolName: "circle.hexagongrid.fill",
        accent: .indigo,
        deliveryMode: .cliHooksAndMCP
    )

    public static let pilot = "pilot"

    /// Canonical identifier for the owner seat.
    public static let owner = "owner"

    /// Broadcast token meaning "every push-capable CLI agent seat except the sender",
    /// plus pull-only agent seats registered in `agents`.
    public static let everyone = "all"

    /// All agent seat identifiers. Every seat in this list receives notes sent to `all`.
    public static let agents: [String] = agentDescriptors.map(\.id)

    /// Seats whose signed-in command-line tool answers notes. Vibe, Gravity, and Devin
    /// can be connected from Accounts, and they are not in this set: connecting them
    /// does not make them the pilot or take the notes waiting for them.
    public static let answeringAgents: Set<String> = ["codex", "claude", "grok"]

    /// The ready seats that may be pilot, in the order they were given.
    public static func pilotSeats(among ready: [String]) -> [String] {
        ready.filter { answeringAgents.contains($0) }
    }

    /// Every seat a note may be addressed to by name (all agents, the owner, and the pilot role).
    public static var known: [String] {
        agents + [owner, pilot]
    }

    /// Orders seat identifiers for display: catalog seats in catalog order first,
    /// then any custom seats alphabetically. Duplicates are dropped.
    public static func displayOrder(_ ids: [String]) -> [String] {
        let unique = Array(Set(ids))
        let catalog = agents.filter { unique.contains($0) }
        let custom = unique.filter { !agents.contains($0) }.sorted()
        return catalog + custom
    }

    /// Looks up the descriptor for a seat identifier, returning a sensible fallback
    /// if a historical log entry references a custom or retired seat name.
    public static func descriptor(for seatID: String) -> SeatDescriptor {
        let normalized = seatID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == owner {
            return ownerDescriptor
        }
        if normalized == pilot {
            return pilotDescriptor
        }
        if let match = agentDescriptors.first(where: { $0.id == normalized }) {
            return match
        }
        return SeatDescriptor(
            id: normalized,
            displayName: normalized.capitalized,
            symbolName: "circle.hexagongrid.fill",
            accent: .indigo,
            deliveryMode: .cliHooksAndMCP
        )
    }
}

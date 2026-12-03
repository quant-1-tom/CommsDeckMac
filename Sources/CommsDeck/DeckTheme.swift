//
//  DeckTheme.swift
//  CommsDeck
//
//  Visual design tokens for Comms Deck on macOS.
//
//  Matches the dark navy/charcoal command-deck palette from the product design
//  deck: subtle elevated cards, crisp 1pt hairline borders, electric purple
//  primary accents, and distinct per-seat colors (Codex cyan, Claude orange,
//  Vibe green, Lumo purple).
//

import CommsDeckCore
import SwiftUI

/// Centralized color and surface tokens used across all three columns of the app.
enum DeckTheme {

    /// Deep background canvas behind the center feed and inspectors.
    static let canvasBackground = Color(red: 0.07, green: 0.08, blue: 0.11)

    /// Slightly elevated card surface for messages, receipts, and composer bars.
    static let cardBackground = Color(red: 0.11, green: 0.12, blue: 0.17)

    /// Highlighted card surface when a message row is selected for inspection.
    static let selectedCardBackground = Color(red: 0.16, green: 0.15, blue: 0.26)

    /// Subtle hairline border separating dark surfaces.
    static let subtleBorder = Color.white.opacity(0.09)

    /// Active border around the currently inspected message or focused control.
    static let accentBorder = Color(red: 0.56, green: 0.39, blue: 0.96).opacity(0.75)

    /// Primary brand purple used on send buttons, active filter pills, and Warp Core accents.
    static let brandPurple = Color(red: 0.55, green: 0.36, blue: 0.96)

    /// Maps semantic `SeatAccent` tokens from `CommsDeckCore` to concrete SwiftUI colors.
    static func color(for accent: SeatAccent) -> Color {
        switch accent {
        case .cyan:
            return Color(red: 0.22, green: 0.78, blue: 0.95)
        case .orange:
            return Color(red: 0.96, green: 0.58, blue: 0.24)
        case .green:
            return Color(red: 0.24, green: 0.84, blue: 0.56)
        case .purple:
            return Color(red: 0.68, green: 0.44, blue: 0.98)
        case .blue:
            return Color(red: 0.33, green: 0.58, blue: 0.98)
        case .teal:
            return Color(red: 0.20, green: 0.80, blue: 0.76)
        case .pink:
            return Color(red: 0.95, green: 0.40, blue: 0.65)
        case .indigo:
            return Color(red: 0.48, green: 0.52, blue: 0.98)
        }
    }

    /// Convenience helper returning the accent color for a seat identifier.
    static func seatColor(_ seatID: String) -> Color {
        color(for: Seats.descriptor(for: seatID).accent)
    }

    /// Status indicator color for a seat's operational `SeatPresence`.
    static func presenceColor(_ presence: SeatPresence) -> Color {
        switch presence {
        case .active:
            return Color(red: 0.24, green: 0.86, blue: 0.54) // Neon green: actively working
        case .idle:
            return Color(red: 0.32, green: 0.72, blue: 0.96) // Calm cyan-blue: ready
        case .away:
            return Color.gray.opacity(0.65)                  // Muted gray: offline
        case .spent:
            return Color(red: 0.96, green: 0.66, blue: 0.22) // Amber: quota exhausted
        }
    }
}

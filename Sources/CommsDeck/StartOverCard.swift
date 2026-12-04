//
//  StartOverCard.swift
//  CommsDeck
//
//  The "Start over" card on the Settings screen. It only asks the view model to start the
//  reset; the confirmation and the restart are handled there.
//

import SwiftUI

struct StartOverCard: View {

    let onReset: () -> Void
    /// The running copy is the one in the project folder, so Reset rebuilds it first.
    let rebuildsFromSource: Bool
    /// True while that rebuild is running.
    let isRebuilding: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start over")
                .font(.headline)
            Text(rebuildsFromSource
                 ? "Clears every message, the saved replies and reasoning, the agents\u{2019} switches and workspaces, rebuilds this app from the project folder, then restarts. Your Grok, Codex, Claude, Vibe, Gravity, Devin and GitHub sign-ins and installed tools are kept, and your project folders are not touched."
                 : "Clears every message, the saved replies and reasoning, the agents\u{2019} switches and workspaces, then restarts Comms Deck. Your Grok, Codex, Claude, Vibe, Gravity, Devin and GitHub sign-ins and installed tools are kept, and your project folders are not touched.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if isRebuilding {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Rebuilding Comms Deck from the project folder\u{2026}")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Button("Reset Comms Deck\u{2026}", role: .destructive, action: onReset)
                .buttonStyle(.bordered)
                .disabled(isRebuilding)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
    }
}

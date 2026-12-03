//
//  StartOverCard.swift
//  CommsDeck
//
//  The "Start over" card on the Accounts screen. It only asks the view model to start the
//  reset; the confirmation and the restart are handled there.
//

import SwiftUI

struct StartOverCard: View {

    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start over")
                .font(.headline)
            Text("Clears every message, the saved replies and reasoning, the agents\u{2019} switches and workspaces, and the saved repository list, then restarts Comms Deck. Your Grok, Codex and GitHub sign-ins and installed tools are kept, and your project folders are not touched.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Reset Comms Deck\u{2026}", role: .destructive, action: onReset)
                .buttonStyle(.bordered)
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

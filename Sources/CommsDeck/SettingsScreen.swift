//
//  SettingsScreen.swift
//  CommsDeck
//
//  The Settings source: check for an update, restart Comms Deck, or start over.
//

import CommsDeckCore
import SwiftUI

struct SettingsView: View {

    /// Checks for and installs a newer Comms Deck.
    @ObservedObject var updates: AppUpdateModel
    /// Restarts Comms Deck without clearing anything.
    let onRestart: () -> Void
    /// Starts Comms Deck over from nothing, after the owner confirms.
    let onReset: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings")
                        .font(.title2.bold())
                    Text("Update Comms Deck, restart it, or clear this Mac\u{2019}s messages and start over.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                UpdateAndRestartCard(updates: updates, onRestart: onRestart)

                StartOverCard(onReset: onReset)
            }
            .padding(.bottom, 16)
        }
    }
}

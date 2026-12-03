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
    /// The running copy is the one in the project folder, so Reset rebuilds it first.
    let rebuildsFromSource: Bool
    /// True while that rebuild is running.
    let isRebuilding: Bool
    /// Rebuilds from source, then restarts. Keeps everything.
    let onRebuildAndRestart: () -> Void
    /// Whether Comms Deck opens at login.
    @ObservedObject var loginItem: LoginItemModel
    /// The longest one reply may take, in minutes, or `nil` for no limit.
    let replyTimeLimit: Int?
    /// Saves a new reply time limit.
    let onSetReplyTimeLimit: (Int?) -> Void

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

                UpdateAndRestartCard(
                    updates: updates,
                    onRestart: onRestart,
                    canRebuild: rebuildsFromSource,
                    isRebuilding: isRebuilding,
                    onRebuildAndRestart: onRebuildAndRestart,
                    loginItem: loginItem
                )

                ReplyTimeLimitCard(minutes: replyTimeLimit, setMinutes: onSetReplyTimeLimit)

                StartOverCard(onReset: onReset, rebuildsFromSource: rebuildsFromSource, isRebuilding: isRebuilding)
            }
            .padding(.bottom, 16)
        }
    }
}

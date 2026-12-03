//
//  UpdateAndRestartCard.swift
//  CommsDeck
//
//  The "Updates and restart" card on the Accounts screen. It shows the version, checks GitHub
//  for a newer release, installs it, and restarts Comms Deck. Start over is the card below it.
//

import CommsDeckCore
import SwiftUI

struct UpdateAndRestartCard: View {

    @ObservedObject var updates: AppUpdateModel
    /// Restarts Comms Deck without clearing anything.
    let onRestart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Updates and restart")
                .font(.headline)
            Text(AppVersion.label)
                .font(.callout.monospacedDigit())
            statusLine
            if !updates.isInstalledApp {
                Text("Updates replace the app you opened. Open Comms Deck from Applications to install one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button("Check for Updates") {
                    updates.checkForUpdates()
                }
                .buttonStyle(.bordered)
                .disabled(updates.isBusy)

                if let release = updates.availableRelease {
                    Button("Install Version \(release.version) and Restart") {
                        updates.install()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Spacer()

                Button("Restart Comms Deck", action: onRestart)
                    .buttonStyle(.bordered)
                    .disabled(updates.isBusy)
            }

            Text("Updates come from the newest release on GitHub. Installing keeps your messages, sign-ins and settings. Restart reopens Comms Deck and keeps everything.")
                .font(.caption)
                .foregroundStyle(.secondary)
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

    @ViewBuilder
    private var statusLine: some View {
        switch updates.state {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking GitHub\u{2026}")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .upToDate:
            Text("Comms Deck is up to date.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .available(let release):
            Text("Version \(release.version) is available.")
                .font(.callout.weight(.medium))
        case .installing(let version):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Installing version \(version)\u{2026} Comms Deck will restart.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

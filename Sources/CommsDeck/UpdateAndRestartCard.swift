//
//  UpdateAndRestartCard.swift
//  CommsDeck
//
//  The "Updates and restart" card on the Settings screen. It shows the version, checks GitHub
//  for a newer release, installs it, and restarts Comms Deck. Start over is the card below it.
//

import CommsDeckCore
import SwiftUI

struct UpdateAndRestartCard: View {

    @ObservedObject var updates: AppUpdateModel
    /// Restarts Comms Deck without clearing anything.
    let onRestart: () -> Void
    /// Whether this copy is the project's build, so it can rebuild from source.
    let canRebuild: Bool
    /// True while a rebuild is running.
    let isRebuilding: Bool
    /// Rebuilds from source, then restarts. Keeps everything.
    let onRebuildAndRestart: () -> Void
    @ObservedObject var loginItem: LoginItemModel
    /// Opens the verified restore flow, for recovering data after a bad update.
    var onRestoreBackup: (() -> Void)? = nil

    /// Where every release, including earlier versions, can be downloaded by hand.
    static let releasesPage = URL(string: "https://github.com/quant-1-tom/CommsDeckMac/releases")!

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Updates and restart")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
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
                    .disabled(updates.isBusy || isRebuilding)
            }

            if canRebuild {
                HStack(spacing: 10) {
                    Button("Rebuild and Restart", action: onRebuildAndRestart)
                        .buttonStyle(.bordered)
                        .disabled(updates.isBusy || isRebuilding)
                    if isRebuilding {
                        ProgressView().controlSize(.small)
                        Text("Building from the project folder\u{2026}")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Builds the newest code from the project folder, then restarts. Use it after a code change. Messages are kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle(isOn: Binding(get: { loginItem.isOn }, set: { loginItem.set($0) })) {
                Text("Open Comms Deck when I log in")
                    .font(.callout)
            }
            .toggleStyle(.switch)
            if let message = loginItem.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Updates come from the newest release on GitHub. Installing keeps your messages, sign-ins and settings. Restart reopens Comms Deck and keeps everything.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()
            recovery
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
            Text("Not checked since Comms Deck opened.")
                .font(.callout)
                .foregroundStyle(.secondary)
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
            VStack(alignment: .leading, spacing: 2) {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                Text("This copy of Comms Deck was not changed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Update recovery: what to do when an update fails or a new version misbehaves.
    private var recovery: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Update recovery")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("An update replaces this app only after its checksum and version match; if a step fails, the current copy stays. If a new version misbehaves, start it in safe mode (Diagnostics below), download an earlier release by hand, or restore your data from a backup.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if case .failed = updates.state {
                    Button("Try Again") { updates.checkForUpdates() }
                        .buttonStyle(.bordered)
                        .accessibilityHint("Checks GitHub again. Nothing is installed without asking.")
                }
                Button("Open Releases Page") { NSWorkspace.shared.open(Self.releasesPage) }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens every Comms Deck release in your browser, including earlier versions.")
                if let onRestoreBackup {
                    Button("Restore from Backup\u{2026}", action: onRestoreBackup)
                        .buttonStyle(.bordered)
                        .disabled(updates.isBusy || isRebuilding)
                        .accessibilityHint("Checks a backup and shows what would change before asking to restore.")
                }
            }
        }
    }
}

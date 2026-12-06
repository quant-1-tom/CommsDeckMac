//
//  SettingsScreen.swift
//  CommsDeck
//
//  The Settings source: check for an update, restart Comms Deck, start over, or use
//  diagnostics and safe mode (OPS-02).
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

                if let deck = DeckViewModel.current {
                    RetentionCard(model: deck)
                    DiagnosticsCard(model: deck)
                }
            }
            .padding(.bottom, 16)
        }
    }
}

/// OPS-02: safe mode, a redacted health snapshot, log export and an explicit sign-out.
/// Nothing here runs unless the owner presses its button.
struct DiagnosticsCard: View {

    @ObservedObject var model: DeckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Diagnostics and safe mode")
                .font(.headline)
            Text(model.workerGate.safeMode
                 ? "This launch is in safe mode: no agent, pilot or sub-agent will start. Jobs left running were marked interrupted."
                 : "Safe mode starts Comms Deck without any agents, so you can look around or export logs. You can also launch with --safe-mode.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.reconciledJobs.total > 0 {
                Text("At launch: \(model.reconciledJobs.interruptedSubagents.count) sub-agent(s) and \(model.reconciledJobs.idledSeats.count) seat(s) left running were marked interrupted.")
                    .font(.caption)
            }
            Toggle("Start in safe mode next time", isOn: Binding(
                get: { model.safeModeSetting },
                set: { model.setSafeModeSetting($0) }
            ))
            .accessibilityHint("Takes effect after Comms Deck restarts. Nothing is deleted.")
            HStack(spacing: 8) {
                Button(model.shownHealthSnapshot == nil ? "Show Health" : "Hide Health") { model.toggleHealthSnapshot() }
                Button("Copy Health") { model.copyHealthSnapshot() }
                Button("Export Logs\u{2026}") { model.exportDiagnostics() }
                    .help("Saves redacted logs and a health snapshot to a folder you choose. Message text is not included.")
                Spacer()
                Button("Sign Out Everywhere\u{2026}", role: .destructive) { model.confirmAndClearCredentials() }
                    .help("Signs every agent and GitHub out, after you confirm.")
            }
            if let snapshot = model.shownHealthSnapshot {
                ScrollView {
                    Text(snapshot)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .accessibilityLabel("Health snapshot")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

/// OPS-03: how long the flight log, pilot log, event log and delivered note copies are kept.
struct RetentionCard: View {

    @ObservedObject var model: DeckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Record retention")
                .font(.headline)
            Text("Older flight-log, pilot-log and delivery records, and copies of notes already delivered, are removed when Comms Deck starts. Messages in the feed, tasks, memory and settings are kept. Removal is an ordinary delete: macOS cannot securely erase a single file on APFS, so rely on FileVault.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Keep records for", selection: Binding(
                get: { model.retentionDays },
                set: { model.setRetentionDays($0) }
            )) {
                ForEach(RetentionPolicy.choices, id: \.self) { choice in
                    Text(RetentionPolicy.label(for: choice)).tag(choice)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 320)
            .accessibilityHint("Takes effect the next time Comms Deck starts.")
            Text("At this launch: \(model.lastRetentionReport.summary)")
                .font(.caption)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

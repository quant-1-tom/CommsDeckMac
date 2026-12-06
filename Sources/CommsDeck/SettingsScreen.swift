//
//  SettingsScreen.swift
//  CommsDeck
//
//  The Settings source (UI-10): operations settings in labelled groups, each showing its
//  current status and what pressing it does. Accounts (one collapsed dropdown per agent
//  and one for GitHub), updates and update recovery, backup and
//  restore (OPS-01), diagnostics and safe mode (OPS-02), retention (OPS-03) and the reply
//  time limit, then destructive actions last. Every destructive button asks first.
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
    /// Saves a verified backup of Comms Deck's own state (OPS-01).
    var onBackUp: (() -> Void)? = nil
    /// Checks a backup, previews it, and restores after the owner confirms (OPS-01).
    var onRestoreBackup: (() -> Void)? = nil
    /// Comms Deck's data folder, measured for the reset preview.
    var dataRoot: URL? = nil
    /// The agents shown in the Accounts group.
    var runtimes: [AgentRuntime] = []
    /// GitHub's sign-in, the last dropdown in the Accounts group. Nil hides the group.
    var githubAccounts: AccountsModel? = nil
    /// Where Grok works, shown on its account card.
    var grokFolder: AgentFolder? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Accounts and operations settings, grouped. Open an agent or GitHub to sign in and set what it may do. Each shows its current status and what it does. Destructive actions are last and always ask first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let githubAccounts, let grokFolder {
                    SettingsGroupHeader(title: "Accounts")
                    AccountsSettingsGroup(runtimes: runtimes, githubAccounts: githubAccounts, grokFolder: grokFolder)
                }

                SettingsGroupHeader(title: "Updates and recovery")
                UpdateAndRestartCard(
                    updates: updates,
                    onRestart: onRestart,
                    canRebuild: rebuildsFromSource,
                    isRebuilding: isRebuilding,
                    onRebuildAndRestart: onRebuildAndRestart,
                    loginItem: loginItem,
                    onRestoreBackup: onRestoreBackup
                )

                SettingsGroupHeader(title: "Backup and restore")
                if let deck = DeckViewModel.current {
                    BackupRestoreCard(model: deck, onBackUp: onBackUp, onRestoreBackup: onRestoreBackup)
                } else {
                    BackupRestoreCard(model: nil, onBackUp: onBackUp, onRestoreBackup: onRestoreBackup)
                }

                SettingsGroupHeader(title: "Diagnostics and safe mode")
                if let deck = DeckViewModel.current {
                    DiagnosticsCard(model: deck)
                }

                SettingsGroupHeader(title: "Retention and time limits")
                if let deck = DeckViewModel.current {
                    RetentionCard(model: deck)
                }
                ReplyTimeLimitCard(minutes: replyTimeLimit, setMinutes: onSetReplyTimeLimit)

                SettingsGroupHeader(title: "Destructive actions")
                StartOverCard(onReset: onReset, rebuildsFromSource: rebuildsFromSource, isRebuilding: isRebuilding,
                              root: dataRoot, onBackUp: onBackUp)
                if let deck = DeckViewModel.current {
                    SignOutCard(model: deck)
                }
            }
            .padding(.bottom, 16)
        }
    }
}

/// A group title on the Settings screen, read by VoiceOver as a heading.
struct SettingsGroupHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 6)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }
}

/// OPS-01 / UI-10: verified backup and restore. Backup writes nothing live; restore verifies,
/// previews, asks, saves a safety backup, writes only changed files, and restarts.
struct BackupRestoreCard: View {

    /// Supplies the session status. Nil outside a running deck.
    let model: DeckViewModel?
    let onBackUp: (() -> Void)?
    let onRestoreBackup: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Backup and restore")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let model {
                BackupStatusLine(model: model)
            }
            Text("A backup holds messages, tasks, logs, reasoning, attachments, settings and orbital memory, each file checksummed and read back before it counts. Sign-ins, installed tools and agent workspaces are never included. A passphrase seals it with AES-256-GCM.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Restore checks every checksum first, then lists each file it would add or replace and asks. Before writing it saves a safety backup of the current state; files the backup does not hold are kept. Comms Deck restarts afterward.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Back Up Now\u{2026}") { onBackUp?() }
                    .buttonStyle(.bordered)
                    .disabled(onBackUp == nil || model?.isBackupBusy == true)
                    .accessibilityHint("Chooses a folder and saves a verified backup. Nothing live changes.")
                Button("Restore from Backup\u{2026}") { onRestoreBackup?() }
                    .buttonStyle(.bordered)
                    .disabled(onRestoreBackup == nil || model?.isBackupBusy == true)
                    .accessibilityHint("Checks a backup and shows what would change. Nothing is written until you confirm.")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

/// The backup card's live status, observed separately so the card works without a deck.
private struct BackupStatusLine: View {
    @ObservedObject var model: DeckViewModel

    var body: some View {
        HStack(spacing: 6) {
            if model.isBackupBusy { ProgressView().controlSize(.small) }
            Text(model.backupStatus)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Backup status: \(model.backupStatus)")
    }
}

/// OPS-02's explicit sign-out, shown with the other destructive actions. It still asks first.
struct SignOutCard: View {

    @ObservedObject var model: DeckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sign out everywhere")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Signs Grok, Codex, Claude, Vibe, Gravity, Devin and GitHub out through their own tools and revokes credentials handed to agents. Messages, settings and project folders are kept. You will need to sign in again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Sign Out Everywhere\u{2026}", role: .destructive) { model.confirmAndClearCredentials() }
                .buttonStyle(.bordered)
                .help("Signs every agent and GitHub out, after you confirm.")
                .accessibilityHint("Asks before signing anything out.")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

/// OPS-02: safe mode, a redacted health snapshot, log export and an explicit sign-out.
/// Nothing here runs unless the owner presses its button.
struct DiagnosticsCard: View {

    @ObservedObject var model: DeckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Diagnostics and safe mode")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(model.workerGate.safeMode ? "Safe mode: on now" : (model.safeModeSetting ? "Safe mode: next launch" : "Safe mode: off"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(model.workerGate.safeMode ? .orange : .secondary)
            }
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
            HStack {
                Text("Record retention")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Now: \(RetentionPolicy.label(for: model.retentionDays))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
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

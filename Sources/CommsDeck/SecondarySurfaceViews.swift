//
//  SecondarySurfaceViews.swift
//  CommsDeck
//
//  Clean native views for the other three navigation surfaces in the macOS shell:
//    - Warp Core (Slide 04 — live crew readiness overview; full Canvas reactor in Milestone 4)
//    - Tasks     (Slide 06 — single-holder load balancer; full board in Milestone 2)
//    - Flight Log (Slide 08 — local-by-default privacy guarantee & storage path inspector)
//

import CommsDeckCore
import SwiftUI

/// Center view for Warp Core, Tasks, and Flight Log sections.
struct SecondarySurfaceCenterView: View {

    let section: DeckSection
    @ObservedObject var model: DeckViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    model.isSidebarVisible.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Toggle Left Sidebar")

                Text(section.rawValue)
                    .font(.headline)

                Spacer()

                Button {
                    model.isInspectorVisible.toggle()
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Toggle Delivery Inspector")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider().overlay(DeckTheme.subtleBorder)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch section {
                    case .warpCore:
                        warpCoreOverview
                    case .tasks:
                        tasksOverview
                    case .flightLog:
                        flightLogOverview
                    case .system:
                        SystemResourcesView(monitor: model.system)
                    case .accounts:
                        AccountsView(
                            accounts: model.accounts,
                            grok: model.grok,
                            codexAccounts: model.codexAccounts,
                            codex: model.codex,
                            githubAccounts: model.githubAccounts,
                            grokFolder: model.grokFolderState()
                        )
                    case .settings:
                        SettingsView(
                            updates: model.updates,
                            onRestart: { model.restartComms() },
                            onReset: { model.confirmAndResetComms() },
                            rebuildsFromSource: model.resetRebuildsFromSource,
                            isRebuilding: model.isRebuilding,
                            onRebuildAndRestart: { model.rebuildAndRestart() },
                            loginItem: model.loginItem,
                            replyTimeLimit: model.replyTimeLimit,
                            onSetReplyTimeLimit: { model.setReplyTimeLimit($0) }
                        )
                    case .comms, .github:
                        EmptyView()
                    }
                }
                .padding(22)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DeckTheme.canvasBackground)
    }

    // MARK: - Warp Core Crew Overview

    private var warpCoreOverview: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Warp Core")
                        .font(.title2.bold())
                    Text("Crew readiness and queue depth at a glance.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.hasConfiguredSeats {
                    Text("ONLINE • \(model.onlineSeatCount)/\(model.seatSnapshots.count) SEATS")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.16))
                        .foregroundStyle(.green)
                        .clipShape(Capsule())
                }
            }

            if !model.hasConfiguredSeats {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No agents connected yet.")
                        .font(.headline)
                    Text("Agents appear here once they are set up. Connect Grok or Codex from Accounts, or let an agent check in over MCP.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Open Accounts") {
                        model.selectedSection = .accounts
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DeckTheme.brandPurple)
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

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                ForEach(model.seatSnapshots) { snapshot in
                    let color = DeckTheme.color(for: snapshot.descriptor.accent)
                    Button {
                        model.toggleSidebarSeat(snapshot.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: snapshot.descriptor.symbolName)
                                    .foregroundStyle(color)
                                Text(snapshot.descriptor.displayName)
                                    .font(.headline)
                                Spacer()
                                Circle()
                                    .fill(DeckTheme.presenceColor(snapshot.state.presence))
                                    .frame(width: 8, height: 8)
                            }
                            Text(snapshot.state.statusText ?? snapshot.state.presence.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            HStack {
                                Text(snapshot.descriptor.deliveryMode.badgeLabel)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(snapshot.pendingCount) queued")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(snapshot.pendingCount > 0 ? color : .secondary)
                            }
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(DeckTheme.cardBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Tasks Surface

    private var tasksOverview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tasks — One Task, One Holder")
                .font(.title2.bold())
            Text("Next milestone: multi-agent owner requests automatically assign one accountable seat and log explicit handoff reasons when a seat reaches its usage limit or goes offline.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Button("Open Comms Timeline") {
                model.selectedSection = .comms
            }
            .buttonStyle(.borderedProminent)
            .tint(DeckTheme.brandPurple)
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
    }

    // MARK: - Flight Log Surface ("Control what leaves the Mac" — Slide 08)

    private var flightLogOverview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Flight Log")
                    .font(.title2.bold())
                Spacer()
                Text("LOCAL ONLY (v1)")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(DeckTheme.brandPurple.opacity(0.22))
                    .foregroundStyle(DeckTheme.brandPurple)
                    .clipShape(Capsule())
            }

            Text("Comms Deck v1 keeps every note, receipt, and seat state strictly on this Mac by default. Nothing is pushed to a remote repository or webhook unless explicitly opted in.")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("LOCAL RELAY STORAGE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(model.mailboxPath)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Text("\(model.entries.count) chronological message(s) persisted in log/messages.jsonl")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(DeckTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(DeckTheme.subtleBorder, lineWidth: 1)
            )
        }
    }
}

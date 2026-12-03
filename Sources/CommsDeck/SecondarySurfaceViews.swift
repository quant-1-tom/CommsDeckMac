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
                        WarpCoreView(model: model)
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
                            claudeAccounts: model.claudeAccounts,
                            claude: model.claude,
                            vibeAccounts: model.vibeAccounts,
                            vibe: model.vibe,
                            devinAccounts: model.devinAccounts,
                            devin: model.devin,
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

    // MARK: - Tasks Surface

    private var tasksOverview: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tasks")
                .font(.title2.bold())
            Text("One staged change or to-do, held by one seat. Giving a task to an agent sends it a note, and the agent sees its open tasks with every message.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if let error = model.taskError {
                VStack(alignment: .leading, spacing: 8) {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.taskBoardLocked {
                        HStack(spacing: 10) {
                            Button("Try again") { model.reloadTasks() }
                            Button("Start a new board") { model.startNewTaskBoard() }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.red.opacity(0.08))
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                TextField("Task", text: $model.newTaskTitle)
                    .textFieldStyle(.roundedBorder)
                TextField("Notes", text: $model.newTaskDetail)
                    .textFieldStyle(.roundedBorder)
                Button("Add task") { model.addTask() }
                    .buttonStyle(.borderedProminent)
                    .tint(DeckTheme.brandPurple)
                    .disabled(model.newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if model.tasks.isEmpty {
                Text("No tasks yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(TaskStage.allCases) { stage in
                    let items = model.tasks.filter { $0.status == stage }
                    if !items.isEmpty {
                        Text(stage.title)
                            .font(.headline)
                        ForEach(items) { task in
                            taskRow(task)
                        }
                    }
                }
            }
        }
    }

    private func taskRow(_ task: CommsTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(task.title)
                .font(.subheadline.weight(.semibold))
            if !task.detail.isEmpty {
                Text(task.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Picker("Holder", selection: Binding(
                    get: { task.holder },
                    set: { model.assignTask(task.id, to: $0) }
                )) {
                    ForEach(model.taskHolders, id: \.self) { seat in
                        Text(Seats.descriptor(for: seat).displayName).tag(seat)
                    }
                }
                .pickerStyle(.menu)
                Picker("Status", selection: Binding(
                    get: { task.status },
                    set: { model.setTaskStatus(task.id, $0) }
                )) {
                    ForEach(TaskStage.allCases) { stage in
                        Text(stage.title).tag(stage)
                    }
                }
                .pickerStyle(.menu)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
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

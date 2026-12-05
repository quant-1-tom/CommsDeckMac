//
//  SecondarySurfaceViews.swift
//  CommsDeck
//
//  Clean native views for the other three navigation surfaces in the macOS shell:
//    - Tasks     (Slide 06 — single-holder load balancer; full board in Milestone 2)
//    - Flight Log (Slide 08 — local-by-default privacy guarantee & storage path inspector)
//

import CommsDeckCore
import SwiftUI

/// Center view for secondary sections.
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

            if section == .memory {
                MemoryView(root: model.memoryRoot)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch section {
                        case .tasks:
                            tasksOverview
                        case .flightLog:
                            flightLogOverview
                        case .system:
                            SystemResourcesView(monitor: model.system)
                        case .accounts:
                            AccountsView(
                                runtimes: model.runtimes,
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
                        case .comms, .github, .memory:
                            EmptyView()
                        }
                    }
                    .padding(22)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DeckTheme.canvasBackground)
    }

    // MARK: - Tasks Surface

    private var taskSubagents: [Subagent] {
        model.subagentsByParent.values.joined()
            .sorted { lhs, rhs in
                if (lhs.status == .working) != (rhs.status == .working) {
                    return lhs.status == .working
                }
                return lhs.id < rhs.id
            }
    }

    private var tasksOverview: some View {
        let subagents = taskSubagents
        let stages: [TaskStage] = model.showCompletedTasks ? [.done] : [.todo, .doing]
        let visibleTasks = model.tasks.filter { stages.contains($0.status) }
        return VStack(alignment: .leading, spacing: 22) {
            Picker("Tasks view", selection: $model.showCompletedTasks) {
                Text("Active").tag(false)
                Text("Completed").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if !model.showCompletedTasks && !subagents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sub-agent activity")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(subagents) { agent in
                        Button {
                            model.selectedSubagentID = agent.id
                        } label: {
                            SubagentActivityCard(agent: agent) { model.subagentProgress(id: agent.id) }
                        }
                        .buttonStyle(.plain)
                        .help("View \(agent.name)’s tasks and results")
                    }
                }
            }

            if !model.showCompletedTasks {
                VStack(alignment: .leading, spacing: 10) {
                    Text("New task")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    TextField("Task title", text: $model.newTaskTitle)
                    TextField("Notes (optional)", text: $model.newTaskDetail)
                    Button("Add task") { model.addTask() }
                        .buttonStyle(.borderedProminent)
                        .tint(DeckTheme.brandPurple)
                        .disabled(model.newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .textFieldStyle(.roundedBorder)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(taskCard)
            }

            if visibleTasks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(model.showCompletedTasks ? "No completed tasks" : "No active tasks")
                        .font(.headline)
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity)
                .background(taskCard)
            } else {
                ForEach(stages) { stage in
                    let items = visibleTasks.filter { $0.status == stage }.sorted { $0.updated > $1.updated }
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            taskStageHeading(stage, count: items.count)
                            ForEach(items) { task in
                                taskRow(task)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func taskStageHeading(_ stage: TaskStage, count: Int) -> some View {
        let symbol: String
        switch stage {
        case .todo: symbol = "circle"
        case .doing: symbol = "clock"
        case .done: symbol = "checkmark.circle.fill"
        }

        return HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(stage.title)
            Text(count, format: .number)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .font(.headline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(count == 1 ? "\(stage.title), 1 task" : "\(stage.title), \(count) tasks"))
        .accessibilityAddTraits(.isHeader)
    }

    private var taskCard: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return shape.fill(DeckTheme.cardBackground)
            .overlay(shape.strokeBorder(DeckTheme.subtleBorder, lineWidth: 1))
    }

    private func taskRow(_ task: CommsTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(task.title)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if !task.detail.isEmpty {
                Text(task.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if task.status == .done {
                taskField("Outcome", task.outcome)
            } else {
                taskField("Allocations", task.allocations?.joined(separator: "\n"))
                taskField("Blockers", task.blockers)
                taskField("Next step", task.nextStep)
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
            HStack(spacing: 8) {
                Button("Complete") { model.setTaskStatus(task.id, .done) }
                    .disabled(task.status == .done)
                    .accessibilityLabel(Text("Complete task: \(task.title)"))
                Button("Delete", role: .destructive) { model.confirmAndDeleteTask(task) }
                    .accessibilityLabel(Text("Delete task: \(task.title)"))
            }
            .buttonStyle(.bordered)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(taskCard)
    }

    @ViewBuilder
    private func taskField(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption.weight(.semibold))
                Text(value)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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

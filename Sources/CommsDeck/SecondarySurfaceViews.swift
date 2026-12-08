//
//  SecondarySurfaceViews.swift
//  CommsDeck
//
//  Clean native views for the other three navigation surfaces in the macOS shell:
//    - Tasks     (Slide 06 — single-holder load balancer; full board in Milestone 2)
//    - Flight Log (local request history and relay storage)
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

                if section.demoGroup == nil {
                    Text((section == .accounts ? DeckSection.settings : section).rawValue)
                        .font(.headline)
                }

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
            } else if section == .browser {
                BrowserView(model: model, page: model.browser)
            } else if section == .socialMedia {
                SocialMediaView(model: model)
            } else if section == .research {
                ResearchView(model: model, research: model.research)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch section {
                        case .tasks:
                            TaskBoardView(model: model)
                        case .flightLog:
                            flightLogOverview
                        case .system:
                            SystemResourcesView(monitor: model.system)
                        case .accounts, .settings:
                            // Accounts lives inside Settings; a stored Accounts selection opens Settings.
                            SettingsView(
                                updates: model.updates,
                                onRestart: { model.restartComms() },
                                onReset: { model.confirmAndResetComms() },
                                rebuildsFromSource: model.resetRebuildsFromSource,
                                isRebuilding: model.isRebuilding,
                                onRebuildAndRestart: { model.rebuildAndRestart() },
                                loginItem: model.loginItem,
                                replyTimeLimit: model.replyTimeLimit,
                                onSetReplyTimeLimit: { model.setReplyTimeLimit($0) },
                                onBackUp: { model.backUpNow() },
                                onRestoreBackup: { model.restoreFromBackup() },
                                dataRoot: URL(fileURLWithPath: model.mailboxPath, isDirectory: true),
                                runtimes: model.runtimes,
                                githubAccounts: model.githubAccounts,
                                grokFolder: model.grokFolderState()
                            )
                        case .agentSandbox, .systemsArchitect, .intelligenceRefinery, .nodeExplorer,
                             .agentArena, .memoryAtlas, .networkObservatory, .securityOperations,
                             .computeFoundry, .contextInspector, .consensusChamber, .economicEngine,
                             .timeMachine, .toolForge, .automationStudio:
                            DemoFeatureView(section: section)
                                .id(section)
                        case .inspire:
                            EmptyView()
                        case .comms, .github, .memory, .browser, .socialMedia, .research:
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


    // MARK: - Flight Log

    private var flightLogOverview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Flight Log")
                    .font(.title2.bold())
                Spacer()
                Text("STORED ON THIS MAC")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(DeckTheme.brandPurple.opacity(0.22))
                    .foregroundStyle(DeckTheme.brandPurple)
                    .clipShape(Capsule())
            }

            Text("Recent requests")
                .font(.headline)
            TraceTimelineView(entries: model.flightLogEntries)

            // SEC-12: storage is local; inference is not.
            Text(OutboundDisclosure.localStorageSentence + " A note you send is given to the receiving agent, whose provider reads it in the cloud; private notes are not sent. Nothing is pushed to a remote repository or webhook unless you or an agent with GitHub access does so.")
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
        .onAppear { model.refreshFlightLog() }
    }
}

/// The task board, shown by the Tasks destination. Hyperdrive
/// lives beside the Warp Core, not here.
struct TaskBoardView: View {

    @ObservedObject var model: DeckViewModel

    var body: some View {
        tasksOverview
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
        // Filters return the stored tasks unchanged, so every row action keeps its original ID.
        let visibleTasks = CommsTaskBoard.filtering(model.tasks, filter: model.taskFilter)
            .filter { stages.contains($0.status) }
        return VStack(alignment: .leading, spacing: 22) {
            Picker("Tasks view", selection: $model.showCompletedTasks) {
                Text("Active").tag(false)
                Text("Completed").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            taskFilterBar(stages: stages)

            if !model.showCompletedTasks {
                bulkAssignBar
            }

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
                    Text(model.taskFilter != CommsTaskFilter() ? "No tasks match the filters"
                         : model.showCompletedTasks ? "No completed tasks" : "No active tasks")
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
                        // Lazy: the board re-evaluates on every model publish (each 1.5 s
                        // refresh); build only visible rows.
                        LazyVStack(alignment: .leading, spacing: 8) {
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

    /// Search, holder, and stage filters. They only narrow what is shown.
    private func taskFilterBar(stages: [TaskStage]) -> some View {
        HStack(spacing: 8) {
            TextField("Search ID, title, notes", text: $model.taskFilter.query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Search tasks"))
            Picker("Holder", selection: $model.taskFilter.holder) {
                Text("Any holder").tag(String?.none)
                ForEach(model.taskHolders, id: \.self) { seat in
                    Text(Seats.descriptor(for: seat).displayName).tag(String?.some(seat))
                }
            }
            .fixedSize()
            .accessibilityLabel(Text("Filter by holder"))
            Picker("Status", selection: $model.taskFilter.status) {
                Text("Any status").tag(TaskStage?.none)
                ForEach(stages) { stage in
                    Text(stage.title).tag(TaskStage?.some(stage))
                }
            }
            .fixedSize()
            .accessibilityLabel(Text("Filter by status"))
            if model.taskFilter != CommsTaskFilter() {
                Button("Clear") { model.taskFilter = CommsTaskFilter() }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text("Clear task filters"))
            }
        }
        .labelsHidden()
    }

    /// Bulk assign: pick a holder for the ticked tasks, review the exact IDs, then apply.
    private var bulkAssignBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(model.bulkSelection.isEmpty ? "Tick tasks to assign them together"
                     : "\(model.bulkSelection.count) selected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Picker("New holder", selection: $model.bulkHolder) {
                    ForEach(model.taskHolders, id: \.self) { seat in
                        Text(Seats.descriptor(for: seat).displayName).tag(seat)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(Text("New holder for the selected tasks"))
                Button("Review assign…") { model.reviewBulkAssign() }
                    .buttonStyle(.bordered)
                    .disabled(model.bulkSelection.isEmpty)
                    .help("Show the selected task IDs and the new holder before anything changes")
            }
            if let review = model.bulkAssignReview {
                VStack(alignment: .leading, spacing: 6) {
                    Text(review.summary)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Apply") { model.confirmBulkAssign() }
                            .buttonStyle(.borderedProminent)
                            .tint(DeckTheme.brandPurple)
                            .accessibilityLabel(Text("Apply: assign \(review.taskIDs.count) tasks to \(Seats.descriptor(for: review.holder).displayName)"))
                        Button("Cancel") { model.cancelBulkAssign() }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(taskCard)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Bulk assign review"))
            }
        }
    }

    /// Prerequisite links on a row: each shows its ID and stage and narrows the board to it.
    @ViewBuilder
    private func taskDependencies(_ task: CommsTask) -> some View {
        let deps = task.dependsOn ?? []
        let open = Set(CommsTaskBoard.openPrerequisites(of: task, in: model.tasks))
        if !deps.isEmpty {
            HStack(spacing: 6) {
                Text("Depends on")
                    .font(.caption.bold())
                ForEach(deps, id: \.self) { id in
                    let stage = model.tasks.first { $0.id == id }?.status.title ?? "Missing"
                    Button {
                        model.taskFilter = CommsTaskFilter(query: id)
                    } label: {
                        Label("\(id) · \(stage)", systemImage: open.contains(id) ? "lock" : "checkmark")
                            .font(.caption)
                    }
                    .buttonStyle(.link)
                    .help("Show \(id) on the board")
                    .accessibilityLabel(Text("Prerequisite \(id), \(stage)"))
                }
            }
        }
        if model.editingDependenciesFor == task.id {
            HStack(spacing: 6) {
                TextField("Prerequisite IDs, comma-separated", text: $model.dependencyDraft)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(Text("Prerequisite IDs for \(task.title)"))
                Button("Save") {
                    model.setTaskDependencies(task.id, from: model.dependencyDraft)
                    model.editingDependenciesFor = nil
                }
                .buttonStyle(.bordered)
                Button("Cancel") { model.editingDependenciesFor = nil }
                    .buttonStyle(.bordered)
            }
        }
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

    /// One card on the Tasks board. The holder is shown, not edited: assigning and
    /// stage moves belong to the pilot and the board's mutations, so the row only
    /// offers Build (send the brief to the active pilot), Complete, and Delete.
    private func taskRow(_ task: CommsTask) -> some View {
        let openPrerequisites = CommsTaskBoard.openPrerequisites(of: task, in: model.tasks)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if task.status != .done {
                    Toggle(isOn: Binding(
                        get: { model.bulkSelection.contains(task.id) },
                        set: { on in
                            if on { model.bulkSelection.insert(task.id) } else { model.bulkSelection.remove(task.id) }
                        }
                    )) { EmptyView() }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .accessibilityLabel(Text("Select \(task.title) for bulk assign"))
                }
                Text(task.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 10)
                HStack(spacing: 4) {
                    Circle()
                        .fill(DeckTheme.seatColor(task.holder))
                        .frame(width: 6, height: 6)
                    Text(Seats.descriptor(for: task.holder).displayName)
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Held by \(Seats.descriptor(for: task.holder).displayName)"))
            }
            if !task.detail.isEmpty {
                Text(task.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if task.status == .done {
                taskField("Outcome", task.outcome)
            } else {
                taskAllocations(task.allocations ?? [])
                taskField("Blockers", task.blockers)
                taskField("Next step", task.nextStep)
            }
            Text(task.id)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .accessibilityLabel(Text("Task ID \(task.id)"))
            taskDependencies(task)
            HStack(spacing: 8) {
                Button {
                    model.sendTaskBriefToPilot(task)
                } label: {
                    Label("Build", systemImage: "hammer")
                }
                .buttonStyle(.borderedProminent)
                .tint(DeckTheme.brandPurple)
                .disabled(!openPrerequisites.isEmpty)
                .help(openPrerequisites.isEmpty ? "Send this task’s ID and brief to the active pilot"
                      : "Blocked until \(openPrerequisites.joined(separator: ", ")) is Completed")
                .accessibilityLabel(Text(openPrerequisites.isEmpty
                    ? "Build: send the brief for \(task.title) to the pilot"
                    : "Build blocked: waiting on \(openPrerequisites.joined(separator: ", "))"))

                if task.status != .done {
                    Button("Dependencies…") {
                        model.dependencyDraft = (task.dependsOn ?? []).joined(separator: ", ")
                        model.editingDependenciesFor = task.id
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text("Edit prerequisites for \(task.title)"))
                }

                Button("Complete") { model.setTaskStatus(task.id, .done) }
                    .buttonStyle(.bordered)
                    .disabled(task.status == .done)
                    .accessibilityLabel(Text("Complete task: \(task.title)"))
                Button("Delete", role: .destructive) { model.confirmAndDeleteTask(task) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text("Delete task: \(task.title)"))
                Spacer(minLength: 0)
            }
            taskDeliveryFeedback(task)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(taskCard)
    }

    /// Inline delivery feedback for the Build button: queued on success, the failure
    /// reason when the pilot route refused the note.
    @ViewBuilder
    private func taskDeliveryFeedback(_ task: CommsTask) -> some View {
        switch model.taskBriefDeliveries[task.id] {
        case .queued:
            // UX-02: read the status and time from the stored brief note, so the
            // row moves from Queued to Delivered with the receipt.
            let stored = model.entries
                .filter { CommsTaskBoard.isBrief($0.note, forTaskID: task.id) }
                .max { $0.note.time < $1.note.time }
            let line = stored?.report.statusLine ?? DeliveryStatusLine(status: .queued)
            let words = "\(line.status.label) for the pilot" + (line.time.map { " \(DeliveryStatus.clock($0))" } ?? "")
            Label(words, systemImage: line.status.symbolName)
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(line.status.tint)
                .help(line.status == .delivered ? "The pilot has taken the brief" : "The brief is in the pilot’s inbox")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(words))
        case .failed(let message):
            let line = DeliveryStatusLine(status: .failed, detail: message)
            VStack(alignment: .leading, spacing: 2) {
                Label("Brief failed: \(message)", systemImage: line.status.symbolName)
                    .font(.caption.weight(.medium))
                Text("Next step: \(line.nextStep ?? "")")
                    .font(.caption)
            }
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .help("The brief could not be sent")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Brief failed: \(message). Next step: \(line.nextStep ?? "")"))
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private func taskField(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The task's allocations, one line each: `Crew path: instructions`. When a crew member
    /// is live with that path, the crew path opens their detail sheet — the same navigation
    /// as the sidebar and the sub-agent activity cards.
    @ViewBuilder
    private func taskAllocations(_ allocations: [String]) -> some View {
        if !allocations.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("Allocations").font(.caption.weight(.semibold))
                ForEach(Array(allocations.enumerated()), id: \.offset) { _, allocation in
                    allocationRow(allocation)
                }
            }
        }
    }

    @ViewBuilder
    private func allocationRow(_ allocation: String) -> some View {
        let trimmed = allocation.trimmingCharacters(in: .whitespacesAndNewlines)
        let separator = trimmed.firstIndex(of: ":")
        let crewPath = separator.map { String(trimmed[..<$0]) } ?? trimmed
        let instructions = separator.map {
            String(trimmed[trimmed.index(after: $0)...]).trimmingCharacters(in: .whitespaces)
        } ?? ""
        if let agent = crewMember(for: crewPath) {
            Button {
                model.selectedSubagentID = agent.id
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "person.crop.circle")
                        .font(.caption2)
                        .foregroundStyle(DeckTheme.color(for: Seats.descriptor(for: agent.target).accent))
                    Text(instructions.isEmpty ? crewPath : "\(crewPath): \(instructions)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            .buttonStyle(.plain)
            .help("View \(agent.name)’s tasks and results")
            .accessibilityLabel(Text(instructions.isEmpty
                ? "Open \(agent.name)’s detail"
                : "Open \(agent.name)’s detail: \(instructions)"))
        } else {
            Text(allocation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The crew member whose live path matches an allocation's crew path.
    private func crewMember(for path: String) -> Subagent? {
        let wanted = path.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { return nil }
        return taskSubagents.first { $0.path.lowercased() == wanted }
    }
}

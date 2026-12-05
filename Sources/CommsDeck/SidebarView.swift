//
//  SidebarView.swift
//  CommsDeck
//
//  Left column of the three-column macOS shell (Slides 01, 04, 05, 06):
//    1. Local session title and team subtitle
//    2. Primary surfaces (Warp Core, Tasks, Flight Log)
//    3. Live Crew list showing seat icons, presence dots, adapter mode, and queue badges
//

import AppKit
import Combine
import CommsDeckCore
import SwiftUI

/// Left navigation and live crew sidebar.
struct SidebarView: View {

    @ObservedObject var model: DeckViewModel

    @StateObject private var branches = SidebarBranches()
    @StateObject private var codexAccess = CodexAccessMenuState()

    private var codexAccessSettings: CodexFullAccess {
        CodexFullAccess(root: URL(fileURLWithPath: model.mailboxPath, isDirectory: true))
    }
    private static let idleTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Named coordinate space for the agent rows, so a drag can tell the list's inside from its outside.
    private static let agentListSpace = "agentList"

    /// Movement below this is a click. Past it, the row is picked up where the pointer already is.
    private static let dragSlop: CGFloat = 4

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                brandHeader
                navigationSection
                Divider().overlay(DeckTheme.subtleBorder)
                agentsSection
                Divider().overlay(DeckTheme.subtleBorder)
                Text(AppVersion.label)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
            }
            .padding(14)
        }
        .background(DeckTheme.canvasBackground)
        .onAppear {
            updateBranches(branchActivity)
            codexAccess.enabled = codexAccessSettings.load()
        }
        .alert("Enable Full access for Codex?", isPresented: $codexAccess.confirmEnable) {
            Button("Cancel", role: .cancel) {}
            Button("Enable Full access", role: .destructive) { saveCodexFullAccess(true) }
        } message: {
            Text("New Codex orbital turns will run without a sandbox. They can access files and accounts available to your Mac account and push to GitHub as you, without asking. This applies to upcoming turns.")
        }
        .alert("Could not save Codex Full access", isPresented: $codexAccess.showSaveError) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: branchActivity) { updateBranches($0) }
        .onReceive(Self.idleTimer) { date in
            model.expireLiveCrew(now: date)
            updateBranches(branchActivity)
        }
    }

    private func saveCodexFullAccess(_ enabled: Bool) {
        do {
            try codexAccessSettings.save(enabled)
            codexAccess.enabled = enabled
        } catch {
            codexAccess.showSaveError = true
        }
    }

    // MARK: - Header

    private var brandHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DeckTheme.brandPurple.opacity(0.22))
                    .frame(width: 32, height: 32)
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DeckTheme.brandPurple)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.localSessionTitle)
                    .font(.headline.monospacedDigit())
                    .help("Counts active built-in agent turns and working sub-agents on this Mac.")
                Text("Local AI Agent Team")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Navigation

    private var navigationSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("SOURCES")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)

            ForEach(DeckSection.allCases.filter { $0 != .system }) { section in
                let isSelected = (model.selectedSection == section && model.focusedSeatID == nil)
                Button {
                    model.selectSection(section)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: section.symbolName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSelected ? DeckTheme.brandPurple : .secondary)
                            .frame(width: 18)

                        Text(section == .comms ? "Warp Core" : section.rawValue)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)

                        Spacer(minLength: 4)

                        if section == .comms && model.totalWaitingNotes > 0 {
                            SidebarCountBadge(count: model.totalWaitingNotes)
                        }
                        if section == .github {
                            GitHubChangeCount(github: model.github)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? DeckTheme.brandPurple.opacity(0.18) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Live Crew List

    private var agentsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            pilotTree
                .padding(.bottom, 4)

            HStack {
                Text("SEATS")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(model.onlineSeatCount)/\(model.seatSnapshots.count) ready")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)

            if model.seatSnapshots.isEmpty {
                Button {
                    model.selectedSection = .accounts
                } label: {
                    Text("No agents connected yet. Connect one in Accounts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: DeckViewModel.agentRowSpacing) {
                ForEach(model.seatSnapshots) { snapshot in
                    seatRow(snapshot)
                }
            }
            .coordinateSpace(name: Self.agentListSpace)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: AgentListSizeKey.self, value: proxy.size)
                }
            )
            .onPreferenceChange(AgentListSizeKey.self) { model.setAgentListSize($0) }
            .onPreferenceChange(AgentRowHeightKey.self) { heights in
                if heights != model.agentRowHeights {
                    model.agentRowHeights = heights
                }
            }
            .background(
                AgentDragEscapeMonitor(active: model.agentDrag?.isSettling == false) {
                    model.cancelAgentDrag()
                }
            )

            if model.focusedSeatID != nil {
                Button {
                    model.focusedSeatID = nil
                } label: {
                    Label("Show all crew notes", systemImage: "xmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, 4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var pilotIsWorking: Bool {
        guard let seat = model.activePilotSeat else { return false }
        return model.workingSeats.contains(seat)
            || model.seatSnapshots.contains { $0.id == seat && $0.state.presence == .active }
    }

    private func isWorking(_ node: OrbitNode) -> Bool {
        node.agent.status == .working || node.children.contains(where: isWorking)
    }

    private var branchActivity: [String: Bool] {
        let orbitals = model.presentedOrbitals
        guard !orbitals.isEmpty else { return [:] }
        var activity = [Seats.pilot: pilotIsWorking || orbitals.contains(where: isWorking)]
        for orbital in orbitals where !orbital.children.isEmpty {
            activity[orbital.id] = isWorking(orbital)
        }
        return activity
    }

    private func updateBranches(_ activity: [String: Bool]) {
        let now = ProcessInfo.processInfo.systemUptime
        var expansions: [String: SidebarBranchExpansion] = [:]
        for (id, working) in activity {
            var expansion = branches.expansion[id] ?? SidebarBranchExpansion()
            expansion.update(isWorking: working, now: now)
            expansions[id] = expansion
        }
        if expansions != branches.expansion { branches.expansion = expansions }
    }

    private func isExpanded(_ id: String) -> Bool {
        branches.expansion[id]?.isExpanded ?? true
    }

    private func disclosure(_ id: String, name: String, working: Bool) -> some View {
        Button {
            var expansion = branches.expansion[id] ?? SidebarBranchExpansion()
            expansion.toggle(now: ProcessInfo.processInfo.systemUptime)
            branches.expansion[id] = expansion
        } label: {
            Image(systemName: isExpanded(id) ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 18, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(working)
        .accessibilityLabel(isExpanded(id) ? "Collapse \(name)" : "Expand \(name)")
    }

    private var pilotTree: some View {
        let orbitals = model.presentedOrbitals
        let crewWorking = orbitals.contains(where: isWorking)
        let status = pilotIsWorking ? "Working" : crewWorking ? "Crew working"
            : model.activePilotSeat == nil ? "Unavailable" : "Idle"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if !orbitals.isEmpty {
                    disclosure(Seats.pilot, name: "Pilot", working: pilotIsWorking || crewWorking)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pilot").font(.subheadline.weight(.semibold))
                    Text(model.pilotDescriptor?.displayName ?? "Awaiting selection")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(pilotIsWorking || crewWorking ? model.pilotAccent : Color.secondary)
            }
            .padding(.leading, orbitals.isEmpty ? 22 : 0)

            if isExpanded(Seats.pilot) {
                ForEach(orbitals) { orbital in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            if !orbital.children.isEmpty {
                                disclosure(orbital.id, name: orbital.agent.name, working: isWorking(orbital))
                            }
                            subagentRow(orbital.agent, role: "Orbital")
                        }
                        .padding(.leading, orbital.children.isEmpty ? 22 : 0)

                        if isExpanded(orbital.id) {
                            ForEach(orbital.children) { child in
                                subagentRow(child.agent, role: "Suborbital")
                                    .padding(.leading, 44)
                            }
                        }
                    }
                    .padding(.leading, 14)
                }
            }
        }
        .padding(.horizontal, 6)
    }

    private func subagentRow(_ agent: Subagent, role: String) -> some View {
        let kind = Seats.descriptor(for: agent.target)
        let color = DeckTheme.color(for: kind.accent)
        let status: (label: String, tint: Color) = {
            switch agent.status {
            case .working: return ("Working", color)
            case .idle: return ("Idle", .secondary)
            case .failed: return ("Failed", .red)
            }
        }()
        return HStack(spacing: 5) {
            Button {
                model.selectedSubagentID = agent.id
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: kind.symbolName)
                        .foregroundStyle(color)
                    Text(agent.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 2)
                    if agent.fullAccess {
                        Image(systemName: "lock.open.fill")
                            .foregroundStyle(.orange)
                            .help("Latest launch used Full access")
                    }
                    Text(status.label)
                        .font(.caption2)
                        .foregroundStyle(status.tint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            Button {
                model.setSubagentPinned(id: agent.id, pinned: !agent.pinned)
            } label: {
                Image(systemName: agent.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(agent.pinned ? color : Color.secondary.opacity(0.75))
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(agent.pinned ? "Unpin \(agent.name)" : "Pin \(agent.name)")
            .accessibilityLabel(agent.pinned ? "Unpin \(agent.name)" : "Pin \(agent.name)")
        }
        .font(.caption)
        .padding(.vertical, 3)
        .help("\(agent.name), \(kind.displayName) \(role). \(status.label)\(agent.pinned ? ". Pinned." : "").")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(agent.name), \(role), \(status.label)\(agent.pinned ? ", pinned" : "")\(agent.fullAccess ? ", latest launch used Full access" : "")")
        .contextMenu {
            Button(agent.pinned ? "Unpin \(agent.name)" : "Pin \(agent.name)") {
                model.setSubagentPinned(id: agent.id, pinned: !agent.pinned)
            }
            Button("Show Details") { model.selectedSubagentID = agent.id }
            Button("Close \(agent.name)", role: .destructive) { model.closeSubagent(id: agent.id) }
        }
    }

    private func seatRow(_ snapshot: SeatSnapshot) -> some View {
        let isFocused = (model.focusedSeatID == snapshot.id)
        let seatColor = DeckTheme.color(for: snapshot.descriptor.accent)
        let isLifted = model.agentDrag?.seatID == snapshot.id
        let shift = rowShift(for: snapshot.id)
        let rowFill: Color = {
            if isLifted { return isFocused ? seatColor.opacity(0.22) : DeckTheme.cardBackground }
            return isFocused ? seatColor.opacity(0.16) : Color.clear
        }()
        let border: Color = isFocused ? seatColor.opacity(0.5) : (isLifted ? DeckTheme.subtleBorder : Color.clear)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: snapshot.descriptor.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(seatColor)
                    .frame(width: 16)

                Text(snapshot.descriptor.displayName)
                    .font(.subheadline.weight(isFocused ? .semibold : .regular))
                    .foregroundStyle(.primary)

                Spacer(minLength: 4)

                if snapshot.pendingCount > 0 {
                    Text("\(snapshot.pendingCount)")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(seatColor.opacity(0.24))
                        .foregroundStyle(seatColor)
                        .clipShape(Capsule())
                }

                if let turn = model.turnModel(for: snapshot.id) {
                    TurnActivityDot(grok: turn, presence: snapshot.state.presence)
                        .help("\(snapshot.state.presence.label) • \(snapshot.descriptor.deliveryMode.badgeLabel)")
                } else {
                    Circle()
                        .fill(DeckTheme.presenceColor(snapshot.state.presence))
                        .frame(width: 7, height: 7)
                        .help("\(snapshot.state.presence.label) • \(snapshot.descriptor.deliveryMode.badgeLabel)")
                }
            }

            if let statusText = snapshot.state.statusText, !statusText.isEmpty {
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, 24)
            } else if snapshot.descriptor.deliveryMode == .pullOnlyMCP {
                Text("Pull-only MCP")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 24)
            }

            ForEach(model.subagentsByParent[snapshot.id] ?? []) { agent in
                subagentRow(agent, role: "Sub-agent")
                    .padding(.leading, 24)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(rowFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(border, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .offset(shift)
        .zIndex(isLifted ? 1 : 0)
        .shadow(color: isLifted ? Color.black.opacity(0.32) : .clear, radius: isLifted ? 14 : 0, y: isLifted ? 6 : 0)
        .transaction { transaction in
            // The lifted row tracks the pointer. Neighbors, and the settle at the end, animate.
            if isLifted, model.agentDrag?.isSettling != true {
                transaction.animation = nil
            }
        }
        .contextMenu {
            if snapshot.id == CodexDispatcher.seat {
                Toggle("Full access", isOn: Binding(
                    get: { codexAccess.enabled },
                    set: { enabled in
                        if enabled { codexAccess.confirmEnable = true }
                        else { saveCodexFullAccess(false) }
                    }
                ))
            }
        }
        .gesture(rowDrag(snapshot))
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: AgentRowHeightKey.self, value: [snapshot.id: geo.size.height])
            }
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(snapshot.descriptor.displayName)
        .accessibilityHint("Click to show this agent's notes. Drag to reorder.")
        .accessibilityAction(.default) {
            model.toggleSidebarSeat(snapshot.id)
        }
    }

    /// How this row moves during a drag: the picked-up row follows the pointer, and the others slide to open a gap.
    private func rowShift(for id: String) -> CGSize {
        guard let drag = model.agentDrag, let index = drag.originIDs.firstIndex(of: id) else { return .zero }
        if id == drag.seatID { return drag.visualTranslation }
        let heights = drag.originIDs.map { Double(model.agentRowHeights[$0] ?? 44) }
        let offsets = AgentOrder.gapOffsets(
            from: drag.originIndex,
            landing: drag.landingIndex,
            heights: heights,
            spacing: Double(DeckViewModel.agentRowSpacing)
        )
        guard index < offsets.count else { return .zero }
        return CGSize(width: 0, height: offsets[index])
    }

    /// A small movement is still a click. Past that, the row lifts under the pointer without jumping to it.
    private func rowDrag(_ snapshot: SeatSnapshot) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.agentListSpace))
            .onChanged { value in
                let distance = hypot(value.translation.width, value.translation.height)
                if model.agentDrag?.seatID == snapshot.id {
                    model.updateAgentDrag(
                        translation: value.translation,
                        landingIndex: landingIndex(for: value.translation),
                        isOutside: Self.pointerIsOutside(value.location, in: model.agentListSize)
                    )
                    return
                }
                guard model.agentDrag == nil, distance >= Self.dragSlop else { return }
                model.beginAgentDrag(snapshot.id, translation: value.translation)
            }
            .onEnded { value in
                let distance = hypot(value.translation.width, value.translation.height)
                if model.agentDrag?.seatID == snapshot.id {
                    model.updateAgentDrag(
                        translation: value.translation,
                        landingIndex: landingIndex(for: value.translation),
                        isOutside: Self.pointerIsOutside(value.location, in: model.agentListSize)
                    )
                    model.endAgentDrag()
                } else if distance < Self.dragSlop {
                    model.toggleSidebarSeat(snapshot.id)
                }
            }
    }

    /// Where the floating row would land if it were released now.
    private func landingIndex(for translation: CGSize) -> Int {
        guard let drag = model.agentDrag else { return 0 }
        let heights = drag.originIDs.map { Double(model.agentRowHeights[$0] ?? 44) }
        let tops = AgentOrder.rowTops(heights: heights, spacing: Double(DeckViewModel.agentRowSpacing))
        let visualY = Double(translation.height - drag.translationOrigin.height)
        let rowTop = (drag.originIndex < tops.count ? tops[drag.originIndex] : 0) + visualY
        return AgentOrder.landingIndex(from: drag.originIndex, rowTop: rowTop, tops: tops, heights: heights)
    }

    private static func pointerIsOutside(_ point: CGPoint, in size: CGSize) -> Bool {
        guard size.width > 1, size.height > 1 else { return false }
        return point.x < 0 || point.y < 0 || point.x > size.width || point.y > size.height
    }
}

/// Sidebar disclosure state lives for the lifetime of the sidebar.
private final class SidebarBranches: ObservableObject {
    @Published var expansion: [String: SidebarBranchExpansion] = [:]
}

/// Heights of the agent rows, so a drag can open a gap the same size.
private struct AgentRowHeightKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]

    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// The agent list's size, in its own coordinate space.
private struct AgentListSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Watches for Escape while a row is being dragged, and puts the row back.
private struct AgentDragEscapeMonitor: NSViewRepresentable {
    var active: Bool
    let onEscape: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.isHidden = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onEscape = onEscape
        context.coordinator.setActive(active)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var onEscape: () -> Void = {}
        private var monitor: Any?

        func setActive(_ active: Bool) {
            if active, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    let isEscape = event.keyCode == 53 || event.charactersIgnoringModifiers == "\u{1b}"
                    guard isEscape else { return event }
                    self?.onEscape()
                    return nil
                }
            } else if !active, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// The number on a source row, matching the Comms waiting count.
private struct SidebarCountBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.caption2.monospacedDigit().weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(DeckTheme.brandPurple.opacity(0.25))
            .foregroundStyle(.white)
            .clipShape(Capsule())
    }
}

/// Changed files in the open repository. Observes the GitHub model on its own,
/// because the sidebar's view model does not publish that model's updates.
private struct GitHubChangeCount: View {
    @ObservedObject var github: GitHubModel

    var body: some View {
        if let count = github.status?.changes.count, count > 0 {
            SidebarCountBadge(count: count)
                .help(count == 1 ? "1 changed file in the open repository" : "\(count) changed files in the open repository")
        }
    }
}

/// The Codex seat menu and its confirmation and save-error alerts.
private final class CodexAccessMenuState: ObservableObject {
    @Published var enabled = false
    @Published var confirmEnable = false
    @Published var showSaveError = false
}

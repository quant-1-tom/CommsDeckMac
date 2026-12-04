//
//  SidebarView.swift
//  CommsDeck
//
//  Left column of the three-column macOS shell (Slides 01, 04, 05, 06):
//    1. App identity ("Comms Deck — Local AI Agent Team")
//    2. Primary surfaces (Warp Core, Comms, Tasks, Flight Log)
//    3. Live Crew list showing seat icons, presence dots, adapter mode, and queue badges
//

import AppKit
import CommsDeckCore
import SwiftUI

/// Left navigation and live crew sidebar.
struct SidebarView: View {

    @ObservedObject var model: DeckViewModel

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
        .sheet(isPresented: Binding(
            get: { model.selectedSubagentID != nil },
            set: { if !$0 { model.selectedSubagentID = nil } }
        )) {
            if let id = model.selectedSubagentID {
                SubagentDetailView(model: model, id: id)
            }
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
                Text("Comms Deck")
                    .font(.headline)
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

                        Text(section.rawValue)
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
            HStack {
                Text("AGENTS")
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

    /// One open sub-agent, indented under the agent that started it. Click to see its work.
    private func subagentRow(_ agent: Subagent) -> some View {
        let kind = Seats.descriptor(for: agent.target)
        let color = DeckTheme.color(for: kind.accent)
        let state: (symbol: String, tint: Color, label: String) = {
            switch agent.status {
            case .working: return ("circle.dotted", color, "Working")
            case .idle: return ("pause.circle", .secondary, "Idle")
            case .failed: return ("xmark.circle", .red, "Last task failed")
            }
        }()
        let isSelected = model.selectedSubagentID == agent.id
        // Inside the agent's row, whose own gesture handles clicks and drags, so this row
        // claims its click with a higher-priority gesture.
        return HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Image(systemName: kind.symbolName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(color)
                Text(agent.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text("\(agent.turnsLeft)/\(agent.turnLimit)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Image(systemName: state.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(state.tint)
        }
        .padding(.leading, 20)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isSelected ? color.opacity(0.16) : Color.clear)
        )
        .contentShape(Rectangle())
        .highPriorityGesture(TapGesture().onEnded { model.selectedSubagentID = agent.id })
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.selectedSubagentID = agent.id }
        .help("\(agent.name), a \(kind.displayName) sub-agent of \(Seats.descriptor(for: agent.parent).displayName). \(state.label). \(agent.turnsLeft) of \(agent.turnLimit) turns left.")
        .accessibilityLabel("\(agent.name), \(kind.displayName) sub-agent, \(state.label), \(agent.turnsLeft) of \(agent.turnLimit) turns left")
        .contextMenu {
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
                subagentRow(agent)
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

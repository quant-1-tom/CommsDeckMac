//
//  SidebarView.swift
//  CommsDeck
//
//  Left column of the three-column macOS shell (Slides 01, 04, 05, 06):
//    1. App identity ("Comms Deck — Local AI Agent Team")
//    2. Primary surfaces (Warp Core, Comms, Tasks, Flight Log)
//    3. Live Crew list showing seat icons, presence dots, adapter mode, and queue badges
//

import CommsDeckCore
import SwiftUI
import UniformTypeIdentifiers

/// Left navigation and live crew sidebar.
struct SidebarView: View {

    @ObservedObject var model: DeckViewModel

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

            ForEach(DeckSection.allCases) { section in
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

            ForEach(model.seatSnapshots) { snapshot in
                seatRow(snapshot)
            }
            .onPreferenceChange(AgentRowHeightKey.self) { heights in
                if heights != model.agentRowHeights {
                    model.agentRowHeights = heights
                }
            }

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

    private func seatRow(_ snapshot: SeatSnapshot) -> some View {
        let isFocused = (model.focusedSeatID == snapshot.id)
        let seatColor = DeckTheme.color(for: snapshot.descriptor.accent)
        let rowHeight = model.agentRowHeights[snapshot.id] ?? 44

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 10)
                    .help("Drag to reorder")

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
                    .padding(.leading, 42)
            } else if snapshot.descriptor.deliveryMode == .pullOnlyMCP {
                Text("Pull-only MCP")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 42)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isFocused ? seatColor.opacity(0.16) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isFocused ? seatColor.opacity(0.5) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.toggleSidebarSeat(snapshot.id)
        }
        .onDrag {
            model.beginAgentDrag(snapshot.id)
            return NSItemProvider(object: snapshot.id as NSString)
        } preview: {
            Text(snapshot.descriptor.displayName)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(DeckTheme.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(seatColor.opacity(0.7), lineWidth: 1)
                )
        }
        .onDrop(
            of: [.plainText, .utf8PlainText, .text],
            delegate: AgentReorderDropDelegate(targetID: snapshot.id, rowHeight: rowHeight, model: model)
        )
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: AgentRowHeightKey.self, value: [snapshot.id: geo.size.height])
            }
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(snapshot.descriptor.displayName)
        .accessibilityHint("Drag to reorder")
        .accessibilityAction(.default) {
            model.toggleSidebarSeat(snapshot.id)
        }
    }
}

/// Heights of the agent rows, so a drag can tell the top of a row from the bottom.
private struct AgentRowHeightKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]

    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Drops one agent row onto another and asks the model to move it.
private struct AgentReorderDropDelegate: DropDelegate {
    let targetID: String
    let rowHeight: CGFloat
    let model: DeckViewModel

    func validateDrop(info: DropInfo) -> Bool {
        model.draggingSeatID != nil
    }

    func dropEntered(info: DropInfo) {
        move(with: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        move(with: info)
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        move(with: info)
        model.finishAgentDrag()
        return true
    }

    private func move(with info: DropInfo) {
        let height = rowHeight > 1 ? rowHeight : 44
        let fraction = min(max(info.location.y / height, 0), 1)
        model.reorderDraggedAgent(relativeTo: targetID, after: fraction > 0.5, fraction: fraction)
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

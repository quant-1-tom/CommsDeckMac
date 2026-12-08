//
//  SidebarView.swift
//  CommsDeck
//
//  Left column of the three-column macOS shell: the brand header and one navigation
//  column of destinations. The version is shown once, in the window title.
//

import CommsDeckCore
import SwiftUI

/// Left navigation sidebar.
struct SidebarView: View {

    @ObservedObject var model: DeckViewModel
    @StateObject private var drag = SidebarDragState()

    private func dragValue(for section: DeckSection) -> String {
        "\(drag.id.uuidString):\(section.rawValue)"
    }

    /// Keeps retiring idle live agents while the window is open.
    private static let idleTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    brandHeader
                    navigationSection
                }
                .padding(.horizontal, 10)
                .padding(.top, 14)
                .padding(.bottom, 10)
            }
        }
        .background(DeckTheme.canvasBackground)
        .onReceive(Self.idleTimer) { date in
            model.expireLiveCrew(now: date)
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
                Text(verbatim: DeckViewModel.appDisplayName)
                    .font(.headline)
                    .lineLimit(1)
                Text("Local AI Agent Team")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Navigation

    private var navigationSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.sidebarSections) { section in
                let previous = model.sidebarSections.prefix(while: { $0 != section }).last
                if let group = section.demoGroup, previous?.demoGroup != group {
                    Text(group)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 8)
                        .padding(.top, 8)
                        .accessibilityAddTraits(.isHeader)
                }
                let isSelected = (model.selectedSection == section && model.focusedSeatID == nil)
                Button {
                    model.selectSection(section)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: section.symbolName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSelected ? DeckTheme.brandPurple : .secondary)
                            .frame(width: 20, alignment: .center)

                        Text(section.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.82))
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if section == .comms && model.totalWaitingNotes > 0 {
                            SidebarCountBadge(count: model.totalWaitingNotes)
                        }
                        if section == .github {
                            GitHubChangeCount(github: model.github)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? DeckTheme.brandPurple.opacity(0.16) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .draggable(dragValue(for: section))
                .dropDestination(for: String.self) { items, _ in
                    guard items.count == 1,
                          let source = model.sidebarSections.first(where: { dragValue(for: $0) == items[0] })
                    else { return false }
                    return withAnimation(.easeInOut(duration: 0.18)) {
                        model.moveSidebarSection(source, to: section)
                    }
                } isTargeted: { targeted in
                    if targeted {
                        drag.dropTarget = section
                    } else if drag.dropTarget == section {
                        drag.dropTarget = nil
                    }
                }
                .overlay {
                    if drag.dropTarget == section {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(DeckTheme.brandPurple, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .help("Go to \(section.title)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

/// Keeps drag feedback local to this sidebar and gives each sidebar its own payload ID.
private final class SidebarDragState: ObservableObject {
    let id = UUID()
    @Published var dropTarget: DeckSection?
}

/// The number on a navigation row, matching the Comms waiting count.
private struct SidebarCountBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.caption2.monospacedDigit().weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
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

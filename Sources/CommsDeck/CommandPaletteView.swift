//
//  CommandPaletteView.swift
//  CommsDeck
//
//  UI-11: command palette (⌘K). It lists only destinations and actions the shell already
//  has: the sidebar's sources, the existing sidebar and inspector toggles, and the existing
//  Back Up Now, Export Logs and account-usage refresh buttons. Type to filter, Up/Down move
//  the selection, Return runs it, Escape closes.
//

import AppKit
import SwiftUI

/// One palette row. `run` calls an action that already exists on `DeckViewModel`.
struct CommandPaletteItem: Identifiable {
    let id: String
    let title: String
    let symbolName: String
    let run: @MainActor () -> Void

    /// Everything the palette offers. Sections match the sidebar's SOURCES list (System is not in it).
    @MainActor
    static func existingActions(_ model: DeckViewModel) -> [CommandPaletteItem] {
        let sections = DeckSection.allCases.filter { $0 != .system }.map { section in
            CommandPaletteItem(
                id: "section.\(section.id)",
                title: "Go to \(section == .comms ? "Warp Core" : section.rawValue)",
                symbolName: section.symbolName,
                run: { model.selectSection(section) }
            )
        }
        let actions = [
            CommandPaletteItem(id: "action.toggleSidebar", title: "Show or Hide Sidebar",
                               symbolName: "sidebar.left", run: { model.isSidebarVisible.toggle() }),
            CommandPaletteItem(id: "action.toggleInspector", title: "Show or Hide Inspector",
                               symbolName: "sidebar.right", run: { model.isInspectorVisible.toggle() }),
            CommandPaletteItem(id: "action.backUpNow", title: "Back Up Now\u{2026}",
                               symbolName: "externaldrive", run: { model.backUpNow() }),
            CommandPaletteItem(id: "action.exportDiagnostics", title: "Export Logs\u{2026}",
                               symbolName: "square.and.arrow.up", run: { model.exportDiagnostics() }),
            CommandPaletteItem(id: "action.refreshAccountUsage", title: "Refresh Account Usage",
                               symbolName: "arrow.clockwise", run: { model.refreshAccountUsage(force: true) }),
        ]
        return sections + actions
    }
}

/// Palette text and selection. An object rather than `@State`, which the Command Line Tools
/// SDK cannot expand (no SwiftUIMacros plugin).
@MainActor
final class CommandPaletteState: ObservableObject {
    @Published var query = ""
    @Published var selection = 0
    var keyMonitor: Any?
}

/// Sheet listing `CommandPaletteItem.existingActions`, driven entirely from the keyboard.
struct CommandPaletteView: View {

    @ObservedObject var model: DeckViewModel

    @StateObject private var state = CommandPaletteState()
    @FocusState private var isSearchFocused: Bool

    private var items: [CommandPaletteItem] {
        let all = CommandPaletteItem.existingActions(model)
        let trimmed = state.query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return all }
        return all.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Go to a section or run an action", text: $state.query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($isSearchFocused)
                .accessibilityLabel("Command palette search")
                .onChange(of: state.query) { _ in state.selection = 0 }

            Divider().overlay(DeckTheme.subtleBorder)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        let rows = items
                        if rows.isEmpty {
                            Text("No matching section or action.")
                                .foregroundStyle(.secondary)
                                .padding(12)
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                            Button { run(item) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: item.symbolName)
                                        .frame(width: 18)
                                        .foregroundStyle(index == state.selection ? DeckTheme.brandPurple : .secondary)
                                    Text(item.title)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(index == state.selection ? DeckTheme.selectedCardBackground : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(item.id)
                            .accessibilityAddTraits(index == state.selection ? .isSelected : [])
                        }
                    }
                    .padding(6)
                }
                .onChange(of: state.selection) { newValue in
                    let rows = items
                    if rows.indices.contains(newValue) { proxy.scrollTo(rows[newValue].id) }
                }
            }
        }
        .frame(width: 440, height: 360)
        .background(DeckTheme.canvasBackground)
        .onAppear {
            isSearchFocused = true
            installKeyMonitor()
        }
        .onDisappear(perform: removeKeyMonitor)
    }

    private func run(_ item: CommandPaletteItem) {
        close()
        // Let the sheet dismiss before an action that may open its own panel or alert.
        DispatchQueue.main.async { item.run() }
    }

    private func close() {
        model.isCommandPaletteVisible = false
        model.sidebarFocusRequest += 1
    }

    /// Up/Down/Return/Escape are taken before the search field sees them.
    private func installKeyMonitor() {
        guard state.keyMonitor == nil else { return }
        state.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 125: // down arrow
                let count = items.count
                if count > 0 { state.selection = (state.selection + 1) % count }
                return nil
            case 126: // up arrow
                let count = items.count
                if count > 0 { state.selection = (state.selection - 1 + count) % count }
                return nil
            case 36, 76: // return, keypad enter
                let rows = items
                if rows.indices.contains(state.selection) { run(rows[state.selection]) }
                return nil
            case 53: // escape
                close()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = state.keyMonitor { NSEvent.removeMonitor(monitor) }
        state.keyMonitor = nil
    }
}

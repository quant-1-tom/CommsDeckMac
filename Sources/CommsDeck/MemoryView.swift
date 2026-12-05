import AppKit
import CommsDeckCore
import SwiftUI

struct MemoryView: View {
    let root: URL

    // Held in an ObservableObject rather than `@State`, which needs the SwiftUI
    // macro plugin that Command Line Tools do not ship (see DeckViewModel.swift).
    @StateObject private var state = MemoryViewState()

    private final class MemoryViewState: ObservableObject {
        @Published var snapshot = MemorySnapshot()
        @Published var loaded = false
        @Published var orbital: String?
        @Published var taskID: String?
        @Published var showClosed = false
        @Published var selection: Selection?
    }

    private struct Selection: Identifiable {
        let id = UUID()
        let document: MemoryDocument
        let line: Int?
    }

    private var availableSteps: [OrbitalMemoryEntry] {
        state.snapshot.steps.filter { state.showClosed || $0.run?.closed != true }
    }

    var body: some View {
        let available = availableSteps
        let orbitals = Set(available.map(\.orbital)).sorted()
        let taskIDs = Set(available.compactMap(\.taskID)).sorted()
        let visible = available.filter {
            (state.orbital == nil || $0.orbital == state.orbital) && (state.taskID == nil || $0.taskID == state.taskID)
        }

        VStack(alignment: .leading, spacing: 0) {
            filters(orbitals: orbitals, taskIDs: taskIDs)
            Divider().overlay(DeckTheme.subtleBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    heading("Orbital steps")
                    if visible.isEmpty {
                        empty(state.loaded ? "No matching step notes." : "Loading step notes…")
                    }
                    ForEach(visible) { entry in
                        stepRow(entry)
                        Divider().overlay(DeckTheme.subtleBorder)
                    }

                    heading("Shared memory")
                    if state.snapshot.shared.isEmpty {
                        empty(state.loaded ? "No shared memory files." : "Loading shared memory…")
                    }
                    ForEach(state.snapshot.shared) { document in
                        sharedRow(document)
                        Divider().overlay(DeckTheme.subtleBorder)
                    }
                }
            }
        }
        .task(id: root) {
            let root = root
            while !Task.isCancelled {
                let latest = await Task.detached(priority: .utility) { MemorySnapshot.load(root: root) }.value
                guard !Task.isCancelled else { return }
                state.snapshot = latest
                state.loaded = true
                clearMissingFilters()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        .onChange(of: state.showClosed) { _ in clearMissingFilters() }
        .sheet(item: $state.selection) { selected in
            MemoryFileView(document: selected.document, line: selected.line)
        }
    }

    private func filters(orbitals: [String], taskIDs: [String]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                orbitalPicker(orbitals)
                taskPicker(taskIDs)
                Toggle("Show closed orbitals", isOn: $state.showClosed)
            }
            VStack(alignment: .leading, spacing: 6) {
                orbitalPicker(orbitals)
                taskPicker(taskIDs)
                Toggle("Show closed orbitals", isOn: $state.showClosed)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func orbitalPicker(_ names: [String]) -> some View {
        Picker("Orbital", selection: $state.orbital) {
            Text("All orbitals").tag(nil as String?)
            ForEach(names, id: \.self) { Text($0).tag(Optional($0)) }
        }
        .fixedSize()
    }

    private func taskPicker(_ ids: [String]) -> some View {
        Picker("Task", selection: $state.taskID) {
            Text("All tasks").tag(nil as String?)
            ForEach(ids, id: \.self) { id in
                let title = state.snapshot.tasks.first { $0.id == id }?.title ?? id
                Text(title == id ? id : "\(title) (\(id))").tag(Optional(id))
            }
        }
        .frame(maxWidth: 250)
    }

    private func clearMissingFilters() {
        let available = availableSteps
        if let orbital = state.orbital, !available.contains(where: { $0.orbital == orbital }) { state.orbital = nil }
        if let taskID = state.taskID, !available.contains(where: { $0.taskID == taskID }) { state.taskID = nil }
    }

    private func stepRow(_ entry: OrbitalMemoryEntry) -> some View {
        let missingReport = entry.run?.endedWithoutReport == true
        let selected = state.selection?.document == entry.document && state.selection?.line == entry.step.number
        return Button {
            state.selection = Selection(document: entry.document, line: entry.step.number)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.step.text)
                    .font(.subheadline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(entry.orbital)
                    Text(entry.run.map { Seats.descriptor(for: $0.seat).displayName } ?? "Unknown kind")
                    if let date = entry.date {
                        Text("·")
                        Text(date, style: .relative)
                            .help(entry.step.timestamp == nil ? "File modification time" : "Step timestamp")
                    }
                    Spacer(minLength: 4)
                    if let taskID = entry.taskID {
                        Text(taskID).font(.caption2.monospaced())
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if missingReport {
                    Label("Ended without a final report", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .modifier(HistoryRowStyle(isSelected: selected, isFlagged: missingReport))
        }
        .buttonStyle(.plain)
        .help(entry.document.file.path)
    }

    private func sharedRow(_ document: MemoryDocument) -> some View {
        Button {
            state.selection = Selection(document: document, line: nil)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(document.file.lastPathComponent)
                    .font(.subheadline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(document.file.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)
                    Spacer(minLength: 4)
                    if let date = document.modified { Text(date, style: .relative) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .modifier(HistoryRowStyle(isSelected: state.selection?.document == document))
        }
        .buttonStyle(.plain)
        .help(document.file.path)
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
    }

    private func empty(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
    }
}

private struct MemoryFileView: View {
    let document: MemoryDocument
    let line: Int?

    @Environment(\.dismiss) private var dismiss
    @StateObject private var file = FileState()

    private final class FileState: ObservableObject {
        @Published var text: String?
        @Published var loaded = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(document.file.lastPathComponent).font(.headline)
                    Text(document.file.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if let line {
                        Text("Line \(line)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            Divider()
            if let text = file.text {
                ReadOnlyMemoryText(text: text, line: line)
            } else {
                Text(file.loaded ? "This file could not be read." : "Loading file…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(minWidth: 540, idealWidth: 720, minHeight: 420, idealHeight: 550)
        .task {
            let document = document
            let contents = await Task.detached(priority: .utility) { document.read() }.value
            guard !Task.isCancelled else { return }
            file.text = contents
            file.loaded = true
        }
    }
}

/// NSTextView keeps the full document selectable, including across line boundaries.
private struct ReadOnlyMemoryText: NSViewRepresentable {
    let text: String
    let line: Int?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textContainerInset = NSSize(width: 8, height: 8)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
        guard let line, line > 0 else { return }
        let source = text as NSString
        var position = 0
        for _ in 1..<line {
            guard position < source.length else { return }
            position = NSMaxRange(source.lineRange(for: NSRange(location: position, length: 0)))
        }
        guard position < source.length else { return }
        let range = source.lineRange(for: NSRange(location: position, length: 0))
        view.textStorage?.addAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.20), range: range)
        DispatchQueue.main.async { [weak view] in
            view?.scrollRangeToVisible(NSRange(location: range.location, length: 0))
        }
    }
}

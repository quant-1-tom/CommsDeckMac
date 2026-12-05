import AppKit
import CommsDeckCore
import SwiftUI

struct MemoryView: View {
    let root: URL

    @State private var snapshot = MemorySnapshot()
    @State private var loaded = false
    @State private var orbital: String?
    @State private var taskID: String?
    @State private var showClosed = false
    @State private var selection: Selection?

    private struct Selection: Identifiable {
        let id = UUID()
        let document: MemoryDocument
        let line: Int?
    }

    private var availableSteps: [OrbitalMemoryEntry] {
        snapshot.steps.filter { showClosed || $0.run?.closed != true }
    }

    var body: some View {
        let available = availableSteps
        let orbitals = Set(available.map(\.orbital)).sorted()
        let taskIDs = Set(available.compactMap(\.taskID)).sorted()
        let visible = available.filter {
            (orbital == nil || $0.orbital == orbital) && (taskID == nil || $0.taskID == taskID)
        }

        VStack(alignment: .leading, spacing: 0) {
            filters(orbitals: orbitals, taskIDs: taskIDs)
            Divider().overlay(DeckTheme.subtleBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    heading("Orbital steps")
                    if visible.isEmpty {
                        empty(loaded ? "No matching step notes." : "Loading step notes…")
                    }
                    ForEach(visible) { entry in
                        stepRow(entry)
                        Divider().overlay(DeckTheme.subtleBorder)
                    }

                    heading("Shared memory")
                    if snapshot.shared.isEmpty {
                        empty(loaded ? "No shared memory files." : "Loading shared memory…")
                    }
                    ForEach(snapshot.shared) { document in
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
                snapshot = latest
                loaded = true
                clearMissingFilters()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        .onChange(of: showClosed) { _ in clearMissingFilters() }
        .sheet(item: $selection) { selected in
            MemoryFileView(document: selected.document, line: selected.line)
        }
    }

    private func filters(orbitals: [String], taskIDs: [String]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                orbitalPicker(orbitals)
                taskPicker(taskIDs)
                Toggle("Show closed orbitals", isOn: $showClosed)
            }
            VStack(alignment: .leading, spacing: 6) {
                orbitalPicker(orbitals)
                taskPicker(taskIDs)
                Toggle("Show closed orbitals", isOn: $showClosed)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func orbitalPicker(_ names: [String]) -> some View {
        Picker("Orbital", selection: $orbital) {
            Text("All orbitals").tag(nil as String?)
            ForEach(names, id: \.self) { Text($0).tag(Optional($0)) }
        }
        .fixedSize()
    }

    private func taskPicker(_ ids: [String]) -> some View {
        Picker("Task", selection: $taskID) {
            Text("All tasks").tag(nil as String?)
            ForEach(ids, id: \.self) { id in
                let title = snapshot.tasks.first { $0.id == id }?.title ?? id
                Text(title == id ? id : "\(title) (\(id))").tag(Optional(id))
            }
        }
        .frame(maxWidth: 250)
    }

    private func clearMissingFilters() {
        let available = availableSteps
        if let orbital, !available.contains(where: { $0.orbital == orbital }) { self.orbital = nil }
        if let taskID, !available.contains(where: { $0.taskID == taskID }) { self.taskID = nil }
    }

    private func stepRow(_ entry: OrbitalMemoryEntry) -> some View {
        let missingReport = entry.run?.endedWithoutReport == true
        let selected = selection?.document == entry.document && selection?.line == entry.step.number
        return Button {
            selection = Selection(document: entry.document, line: entry.step.number)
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
            selection = Selection(document: document, line: nil)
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
            .modifier(HistoryRowStyle(isSelected: selection?.document == document))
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
    @State private var text: String?
    @State private var loaded = false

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
            if let text {
                ReadOnlyMemoryText(text: text, line: line)
            } else {
                Text(loaded ? "This file could not be read." : "Loading file…")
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
            text = contents
            loaded = true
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

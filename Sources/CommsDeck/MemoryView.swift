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
        @Published var query = ""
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

    private var cardQuery: MemoryCardQuery {
        MemoryCardQuery(text: state.query, orbital: state.orbital, taskID: state.taskID, showClosed: state.showClosed)
    }

    /// Filter choices follow closed runs, not the search box, so typing does not drop an orbital.
    private var listedSteps: [MemoryCard] {
        state.snapshot.stepCards(matching: MemoryCardQuery(showClosed: state.showClosed))
    }

    var body: some View {
        let listed = listedSteps
        let orbitals = Set(listed.map(\.orbital)).sorted()
        let taskIDs = Set(listed.compactMap(\.taskID)).sorted()
        let visibleSteps = state.snapshot.stepCards(matching: cardQuery)
        let visibleShared = state.snapshot.sharedCards(matching: MemoryCardQuery(text: state.query))

        VStack(alignment: .leading, spacing: 0) {
            filters(orbitals: orbitals, taskIDs: taskIDs)
            Divider().overlay(DeckTheme.subtleBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    heading("Orbital steps")
                    if visibleSteps.isEmpty {
                        empty(state.loaded ? "No matching step notes." : "Loading step notes…")
                    }
                    ForEach(visibleSteps) { card in
                        memoryCard(card)
                            .padding(.horizontal, 12)
                    }

                    heading("Shared memory")
                    if state.snapshot.shared.isEmpty {
                        empty(state.loaded ? "No shared memory files." : "Loading shared memory…")
                    } else if visibleShared.isEmpty {
                        empty("No matching shared memory.")
                    }
                    ForEach(visibleShared) { card in
                        memoryCard(card)
                            .padding(.horizontal, 12)
                    }
                }
                .padding(.bottom, 12)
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
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search note text", text: $state.query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Search memory notes"))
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
        let available = listedSteps
        if let orbital = state.orbital, !available.contains(where: { $0.orbital == orbital }) { state.orbital = nil }
        if let taskID = state.taskID, !available.contains(where: { $0.taskID == taskID }) { state.taskID = nil }
    }

    private func memoryCard(_ card: MemoryCard) -> some View {
        let selected = state.selection?.document == card.document && state.selection?.line == card.line
        let border = card.endedWithoutReport ? Color.red.opacity(selected ? 0.75 : 0.45)
            : selected ? DeckTheme.accentBorder : DeckTheme.subtleBorder
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            state.selection = Selection(document: card.document, line: card.line)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(card.note.isEmpty ? URL(fileURLWithPath: card.sourceFile).lastPathComponent : card.note)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                metadata(card)
                Text(card.sourceFile)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if card.endedWithoutReport {
                    Label("Ended without a final report", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(selected ? DeckTheme.selectedCardBackground : DeckTheme.cardBackground))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(card.sourceFile)
        .accessibilityHint(Text("Shows the raw note"))
    }

    private func metadata(_ card: MemoryCard) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 8, alignment: .leading)],
                  alignment: .leading, spacing: 4) {
            meta("Orbital", card.orbital, mono: false)
            meta("Task", card.task, mono: false)
            timeMeta(card)
            meta("File", URL(fileURLWithPath: card.sourceFile).lastPathComponent, mono: true)
            meta("Line", card.sourceLineLabel, mono: true)
            meta("Type", card.type, mono: false)
            meta("Confidence", card.confidence, mono: false)
            meta("Revision", card.revision, mono: false)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func meta(_ title: String, _ value: String, mono: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title).fontWeight(.semibold)
            Text(value)
                .font(mono ? .caption.monospaced() : .caption)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timeMeta(_ card: MemoryCard) -> some View {
        HStack(spacing: 4) {
            Text("Time").fontWeight(.semibold)
            if let date = card.timestamp {
                Text(date, style: .relative)
                    .help(card.timestampIsStepTime ? "Step timestamp" : "File modification time")
            } else {
                Text(MemoryCard.unknown)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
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

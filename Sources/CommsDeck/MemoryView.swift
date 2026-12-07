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
        /// The lasting Browser and Social Media orbitals and their step-note files.
        @Published var pageMemory: [PageOrbitalMemory] = []
        @Published var loaded = false
        @Published var query = ""
        @Published var orbital: String?
        @Published var taskID: String?
        @Published var showClosed = false
        @Published var selection: Selection?
        /// A day with several notes whose list shows under the graph.
        @Published var selectedDay: Date?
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
        let grid = MemoryActivityGrid(cards: visibleSteps, minimumWeeks: 20)
        let chosenDay = state.selectedDay.flatMap { day in grid.activeDays.first { $0.date == day } }

        VStack(alignment: .leading, spacing: 0) {
            filters(orbitals: orbitals, taskIDs: taskIDs)
            Divider().overlay(DeckTheme.subtleBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Orbital steps")
                    if visibleSteps.isEmpty {
                        empty(state.loaded ? "No matching step notes." : "Loading step notes…")
                    }
                    activityGraph(grid)
                        .padding(.horizontal, 12)
                    if let chosenDay, chosenDay.count > 1 {
                        dayList(title: chosenDay.summary(using: Self.dateFormatter), cards: chosenDay.cards)
                    }
                    if !grid.undated.isEmpty {
                        dayList(title: "\(grid.undated.count) \(grid.undated.count == 1 ? "note" : "notes") without a date",
                                cards: grid.undated)
                    }

                    heading("Page orbitals")
                    pageOrbitalRows
                        .padding(.horizontal, 12)

                    heading("Shared memory")
                    if state.snapshot.shared.isEmpty {
                        empty(state.loaded ? "No shared memory files." : "Loading shared memory…")
                    } else if visibleShared.isEmpty {
                        empty("No matching shared memory.")
                    } else {
                        sharedBlocks(visibleShared)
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
                let pages = await Task.detached(priority: .utility) { PageAgent.memory(root: root) }.value
                guard !Task.isCancelled else { return }
                state.snapshot = latest
                if pages != state.pageMemory { state.pageMemory = pages }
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

    // MARK: Activity graph

    private static let cellSize: CGFloat = 11
    private static let cellGap: CGFloat = 3
    private static let emptyCell = Color(red: 0.086, green: 0.106, blue: 0.133)
    /// GitHub's dark-theme contribution greens, lightest activity first.
    private static let greens: [Color] = [
        Color(red: 0.055, green: 0.267, blue: 0.161),
        Color(red: 0.0, green: 0.427, blue: 0.196),
        Color(red: 0.149, green: 0.651, blue: 0.255),
        Color(red: 0.224, green: 0.827, blue: 0.325),
    ]
    private static let dateFormatter = MemoryActivityDay.dateFormatter()
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static func color(level: Int) -> Color {
        level <= 0 ? emptyCell : greens[min(level, greens.count) - 1]
    }

    private func activityGraph(_ grid: MemoryActivityGrid) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Self.cellGap) {
                        ForEach(grid.weeks, id: \.first?.date) { week in
                            VStack(spacing: Self.cellGap) {
                                ForEach(week) { day in dayCell(day) }
                            }
                            .id(week.first?.date)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onAppear { proxy.scrollTo(grid.weeks.last?.first?.date, anchor: .trailing) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Orbital step activity"))
            legend(grid)
        }
    }

    @ViewBuilder
    private func dayCell(_ day: MemoryActivityDay) -> some View {
        let shape = RoundedRectangle(cornerRadius: 2, style: .continuous)
        let selected = state.selectedDay == day.date && day.count > 1
        let cell = shape
            .fill(day.inRange ? Self.color(level: day.level) : Color.clear)
            .overlay(shape.strokeBorder(day.endedWithoutReport ? Color.red
                                        : selected ? Color.white.opacity(0.85)
                                        : day.inRange && day.count == 0 ? Color.white.opacity(0.04) : Color.clear,
                                        lineWidth: day.endedWithoutReport || selected ? 1.5 : 1))
            .frame(width: Self.cellSize, height: Self.cellSize)
        if day.count > 0 {
            let summary = day.summary(using: Self.dateFormatter)
            Button {
                open(day)
            } label: {
                cell.contentShape(shape)
            }
            .buttonStyle(.plain)
            .help(summary)
            .accessibilityLabel(Text(day.endedWithoutReport ? "\(summary), includes a run that ended without a final report" : summary))
            .accessibilityHint(Text(day.count == 1 ? "Shows the raw note" : "Lists the notes below the graph"))
        } else {
            cell.accessibilityHidden(true)
        }
    }

    private func open(_ day: MemoryActivityDay) {
        if day.count == 1, let card = day.cards.first {
            state.selectedDay = nil
            state.selection = Selection(document: card.document, line: card.line)
        } else {
            state.selectedDay = state.selectedDay == day.date ? nil : day.date
        }
    }

    private func legend(_ grid: MemoryActivityGrid) -> some View {
        let total = grid.activeDays.reduce(0) { $0 + $1.count }
        return HStack(spacing: Self.cellGap) {
            Text("\(total) \(total == 1 ? "note" : "notes") on \(grid.activeDays.count) \(grid.activeDays.count == 1 ? "day" : "days")")
            Spacer(minLength: 12)
            Text("Less").padding(.trailing, 2)
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Self.color(level: level))
                    .frame(width: Self.cellSize, height: Self.cellSize)
            }
            Text("More").padding(.leading, 2)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func dayList(title: String, cards: [MemoryCard]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(cards) { card in noteRow(card) }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private func noteRow(_ card: MemoryCard) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let time = card.timestamp.map { Self.timeFormatter.string(from: $0) } ?? MemoryCard.unknown
        let file = URL(fileURLWithPath: card.sourceFile).lastPathComponent
        return Button {
            state.selection = Selection(document: card.document, line: card.line)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(card.note.isEmpty ? file : card.note)
                    .font(.callout)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Text(time)
                    Text(card.orbital)
                    if card.taskID != nil { Text(card.task).lineLimit(1) }
                    Text("\(file):\(card.sourceLineLabel)").font(.caption2.monospaced()).lineLimit(1).truncationMode(.middle)
                    if card.endedWithoutReport {
                        Label("Ended without a final report", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(DeckTheme.cardBackground))
            .overlay(shape.strokeBorder(card.endedWithoutReport ? Color.red.opacity(0.45) : DeckTheme.subtleBorder, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(card.sourceFile)
        .accessibilityHint(Text("Shows the raw note"))
    }

    /// One green block per shared memory file, wrapping to the panel width.
    private func sharedBlocks(_ cards: [MemoryCard]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 2, style: .continuous)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cellSize, maximum: Self.cellSize), spacing: Self.cellGap)],
                         alignment: .leading, spacing: Self.cellGap) {
            ForEach(cards) { card in
                let name = URL(fileURLWithPath: card.sourceFile).lastPathComponent
                let modified = card.timestamp.map { Self.dateFormatter.string(from: $0) }
                Button {
                    state.selection = Selection(document: card.document, line: card.line)
                } label: {
                    shape.fill(Self.color(level: 3))
                        .frame(width: Self.cellSize, height: Self.cellSize)
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .help(modified.map { "\(name), modified \($0)" } ?? name)
                .accessibilityLabel(Text(modified.map { "Shared memory \(name), modified \($0)" } ?? "Shared memory \(name)"))
                .accessibilityHint(Text("Shows the raw file"))
            }
        }
    }

    /// One entry per page orbital, named for its source, with its seat and memory files.
    private var pageOrbitalRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(state.pageMemory) { page in
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(page.source.title).font(.callout.weight(.semibold))
                        Text(page.orbital.map { "Orbital \($0.name) · \(Seats.descriptor(for: $0.target).displayName)" }
                             ?? "Not created yet: waiting for a ready seat")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if page.documents.isEmpty {
                        Text(page.orbital == nil ? "No memory yet." : "No step notes yet. They appear here once it works.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(page.documents) { document in
                        Button {
                            state.selection = Selection(document: document, line: nil)
                        } label: {
                            Text(document.file.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                                 + "/" + document.file.lastPathComponent)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.link)
                        .help(document.file.path)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(DeckTheme.cardBackground))
                .overlay(shape.strokeBorder(DeckTheme.subtleBorder, lineWidth: 1))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("\(page.source.title) orbital memory"))
            }
        }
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

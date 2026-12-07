//
//  PageAgentColumnView.swift
//  CommsDeck
//
//  The right-hand column on Browser, Social Media and Research Mode: that source's lasting orbital, with its
//  own seat and thread. It only calls model routes that queue notes through the inbox; it
//  starts no agent and runs no CLI. The orbital is created by the model through the crew store.
//

import CommsDeckCore
import SwiftUI

struct PageAgentColumnView: View {

    @ObservedObject var model: DeckViewModel
    let source: PageSource

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(DeckTheme.subtleBorder)
            thread
            Divider().overlay(DeckTheme.subtleBorder)
            composer
        }
        .background(DeckTheme.canvasBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(source.title) orbital")
    }

    private var symbolName: String {
        switch source {
        case .browser: return "globe"
        case .socialMedia: return "bubble.left.and.bubble.right"
        case .research: return "graduationcap"
        }
    }

    private var items: [PageThreadItem] { model.pageThreads[source] ?? [] }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: symbolName)
                .foregroundStyle(DeckTheme.brandPurple)
            VStack(alignment: .leading, spacing: 1) {
                Text(source.title)
                    .font(.headline)
                Text(model.pageOrbitals[source] == nil ? "Waiting for a ready seat" : "Lasting orbital of the pilot")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            seatMenu
        }
        .padding(12)
    }

    private var seatMenu: some View {
        Menu {
            if model.pageAgentSeatChoices.isEmpty {
                Text("No ready seat")
            }
            ForEach(model.pageAgentSeatChoices, id: \.self) { seat in
                Button {
                    model.choosePageSeat(seat, for: source)
                } label: {
                    let name = Seats.descriptor(for: seat).displayName
                    Text(seat == model.activePilotSeat ? "\(name) (pilot)" : name)
                }
            }
        } label: {
            Text(model.pageSeat(source).map { Seats.descriptor(for: $0).displayName } ?? "No seat")
                .font(.caption.weight(.semibold))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("The seat the \(source.title) orbital uses")
    }

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if items.isEmpty {
                        Text("Notes to \(source.title), and pilot notes that start with “\(source.title):”, show here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }
                    ForEach(items) { item in
                        PageThreadRow(item: item, delivered: model.pageNoteDelivered[item.id])
                            .id(item.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: items.last?.id) { last in
                if let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var draft: Binding<String> {
        Binding(get: { model.pageDrafts[source] ?? "" }, set: { model.pageDrafts[source] = $0 })
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Note for \(source.title)", text: draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(DeckTheme.cardBackground))
            HStack(spacing: 8) {
                Button("Send") { model.sendPageNote(source) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isDraftEmpty || model.pageSeat(source) == nil)
                Button("Send to pilot") { model.sendPageNoteToPilot(source) }
                    .disabled(isDraftEmpty || model.activePilotSeat == nil)
                    .help("Queue this note to the pilot, labelled \(source.title), so it shows in Mission Control")
                Spacer()
            }
            if let status = model.pageStatus[source], !status.isEmpty {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    private var isDraftEmpty: Bool {
        (model.pageDrafts[source] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private struct PageThreadRow: View {

    let item: PageThreadItem
    let delivered: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("\(name(item.from)) → \(recipients)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DeckTheme.seatColor(item.from))
                Spacer()
                Text(stateWord)
                    .font(.caption2)
                    .foregroundStyle(stateColor)
                Text(Self.clock.string(from: Date(timeIntervalSince1970: item.time)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(item.text)
                .font(.callout)
                .lineLimit(item.kind == .note ? nil : 12)
                .textSelection(.enabled)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(DeckTheme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(DeckTheme.subtleBorder, lineWidth: 1))
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func name(_ seat: String) -> String {
        Seats.known.contains(seat) ? Seats.descriptor(for: seat).displayName : seat
    }

    private var recipients: String {
        item.to.split(separator: "+").map { name(String($0)) }.joined(separator: ", ")
    }

    private var stateWord: String {
        switch item.kind {
        case .note: return delivered == true ? "Delivered" : "Queued"
        case .task: return "Task"
        case .result(let succeeded): return succeeded ? "Result" : "Failed"
        }
    }

    private var stateColor: Color {
        switch item.kind {
        case .note: return delivered == true ? .green : .orange
        case .task: return DeckTheme.brandPurple
        case .result(let succeeded): return succeeded ? .teal : .red
        }
    }
}

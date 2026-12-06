//
//  TraceTimelineView.swift
//  CommsDeck
//
//  UI-06: read-only Flight Log timeline. Selecting a row shows that entry.
//  Filters narrow the list. Nothing here replays a run, exports the log, or opens a link.
//

import CommsDeckCore
import SwiftUI

/// Read-only list of Flight Log entries. Selection only reveals the chosen entry.
struct TraceTimelineView: View {
    let entries: [FlightLogEntry]

    // Held in an ObservableObject rather than `@State`, which needs the SwiftUI
    // macro plugin that Command Line Tools do not ship (see DeckViewModel.swift).
    @StateObject private var state = TimelineState()

    private final class TimelineState: ObservableObject {
        @Published var status: String?
        @Published var destination: String?
        @Published var selectedID: String?
    }

    var body: some View {
        let all = TraceTimeline(entries: entries)
        let shown = TraceTimeline(entries: entries, filter: TraceTimeline.Filter(
            status: state.status, destination: state.destination))
        VStack(alignment: .leading, spacing: 12) {
            if entries.isEmpty {
                Text("No orbital requests yet.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("flightLog.timeline.empty")
            } else {
                filters(destinations: all.destinations)
                if shown.rows.isEmpty {
                    Text("No requests match this filter.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("flightLog.timeline.none")
                } else {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(shown.rows) { row in
                            rowButton(row)
                        }
                    }
                }
                if let selected = shown.row(id: state.selectedID ?? "") {
                    detail(selected)
                } else {
                    Text("Select a request to read its status, time, requester, destination, task, detail, and steps.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("flightLog.timeline.hint")
                }
            }
        }
        .accessibilityIdentifier("flightLog.timeline")
        .onAppear { syncFilters(entries) }
        .onChange(of: entries) { syncFilters($0) }
        .onChange(of: state.status) { _ in clearHiddenSelection(entries) }
        .onChange(of: state.destination) { _ in clearHiddenSelection(entries) }
    }

    private func filters(destinations: [String]) -> some View {
        HStack(spacing: 8) {
            Picker("Status", selection: $state.status) {
                Text("All statuses").tag(String?.none)
                ForEach(TraceTimeline.statusNames, id: \.self) { name in
                    Text(name).tag(String?.some(name))
                }
            }
            .fixedSize()
            .accessibilityLabel(Text("Filter by status"))
            Picker("Destination", selection: $state.destination) {
                Text("All destinations").tag(String?.none)
                ForEach(destinations, id: \.self) { name in
                    Text(name).tag(String?.some(name))
                }
            }
            .fixedSize()
            .accessibilityLabel(Text("Filter by destination"))
        }
        .labelsHidden()
        .controlSize(.small)
    }

    private func rowButton(_ row: TraceTimeline.Row) -> some View {
        let selected = state.selectedID == row.id
        return Button {
            state.selectedID = row.id
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.destination)
                        .font(.callout.weight(.semibold))
                    Text(row.requester + " · " + row.timeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                statusBadge(row.status)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? DeckTheme.selectedCardBackground : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(Text("\(row.destination), \(row.status.rawValue), \(row.requester), \(row.timeText)"))
        .accessibilityIdentifier("flightLog.timeline.row.\(row.id)")
    }

    private func detail(_ row: TraceTimeline.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(row.lines) { line in
                if line.id == "status" {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.label)
                            .font(.caption.bold())
                            .frame(width: 88, alignment: .leading)
                        statusBadge(row.status)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("\(line.label): \(line.value)"))
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.label)
                            .font(.caption.bold())
                            .frame(width: 88, alignment: .leading)
                        Text(line.value)
                            .font(.callout)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("\(line.label): \(line.value)"))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("flightLog.timeline.detail")
    }

    private func statusBadge(_ status: FlightLogEntry.Status) -> some View {
        Text(status.rawValue)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(statusColor(status).opacity(0.18))
            .foregroundStyle(statusColor(status))
            .clipShape(Capsule())
            .accessibilityLabel(Text("Status"))
            .accessibilityValue(Text(status.rawValue))
    }

    private func statusColor(_ status: FlightLogEntry.Status) -> Color {
        switch status {
        case .accepted, .launched: return .blue
        case .completed, .passed: return .green
        case .declined, .failed: return .red
        case .timeout, .cancelled, .interrupted: return .orange
        }
    }

    private func syncFilters(_ entries: [FlightLogEntry]) {
        let destinations = TraceTimeline(entries: entries).destinations
        if let destination = state.destination, !destinations.contains(destination) {
            state.destination = nil
        }
        clearHiddenSelection(entries)
    }

    private func clearHiddenSelection(_ entries: [FlightLogEntry]) {
        let shown = TraceTimeline(entries: entries, filter: TraceTimeline.Filter(
            status: state.status, destination: state.destination))
        if let selectedID = state.selectedID, shown.row(id: selectedID) == nil {
            state.selectedID = nil
        }
    }
}

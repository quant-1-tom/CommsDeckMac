//
//  DeliveryInspectorView.swift
//  CommsDeck
//
//  Right-hand inspector column: Account Usage on Mission Control and Settings only (refreshed on
//  appear and every 5 minutes) and,
//  on Comms, the focused seat's presence controls. Per-note delivery receipts are shown by the
//  note pills in the feed, not here.
//

import CommsDeckCore
import SwiftUI

/// Right-hand inspector displaying account usage and the focused seat's diagnostics.
struct DeliveryInspectorView: View {

    @ObservedObject var model: DeckViewModel

    /// Account usage only on Mission Control and Settings; the seat diagnostic only on Comms.
    private var panels: [InspectorPanel] {
        DeliveryInspectorLayout.panels(
            onComms: model.selectedSection == .comms,
            showsUsage: DeckViewModel.showsAccountUsage(on: model.selectedSection),
            hasFocusedSeat: model.focusedSeatSnapshot != nil
        )
    }

    var body: some View {
        let panels = self.panels
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if panels.contains(.accountUsage) {
                    AccountUsagePanel(model: model)
                        .onAppear { model.refreshAccountUsage() }
                        .task {
                            // Every 5 minutes while the inspector is open.
                            while !Task.isCancelled {
                                try? await Task.sleep(nanoseconds: 300_000_000_000)
                                guard !Task.isCancelled else { break }
                                model.refreshAccountUsage()
                            }
                        }
                }

                if panels.contains(.seatState), let seatSnapshot = model.focusedSeatSnapshot {
                    Divider().overlay(DeckTheme.subtleBorder)
                    seatDiagnosticCard(seatSnapshot)
                }
            }
            .padding(16)
        }
        .background(DeckTheme.canvasBackground)
    }

    // MARK: - Focused Seat Simulator / Diagnostics

    private func seatDiagnosticCard(_ snapshot: SeatSnapshot) -> some View {
        let color = DeckTheme.color(for: snapshot.descriptor.accent)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SEAT STATE • \(snapshot.descriptor.displayName.uppercased())")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(snapshot.state.presence.label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(DeckTheme.presenceColor(snapshot.state.presence))
            }

            HStack(spacing: 5) {
                ForEach(SeatPresence.allCases, id: \.rawValue) { presence in
                    let active = (snapshot.state.presence == presence)
                    Button {
                        model.setSeatPresence(snapshot.id, presence: presence)
                    } label: {
                        Text(presence.label)
                            .font(.caption2.weight(active ? .semibold : .regular))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(active ? color.opacity(0.28) : Color.white.opacity(0.06))
                            )
                            .foregroundStyle(active ? color : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                model.toggleUnsentDraft(for: snapshot.id)
            } label: {
                HStack {
                    Image(systemName: snapshot.state.hasUnsentDraft ? "checkmark.square.fill" : "square")
                    Text("Unsent draft in terminal window")
                    Spacer()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
    }
}

// MARK: - Status tint (UX-02)

extension DeliveryStatus {
    /// Colour for a status word; always paired with `symbolName` and the word itself.
    var tint: Color {
        switch self {
        case .queued: return .orange
        case .delivered: return .green
        case .running: return DeckTheme.brandPurple
        case .resultReceived: return .teal
        case .verified: return .green
        case .failed: return .red
        }
    }
}

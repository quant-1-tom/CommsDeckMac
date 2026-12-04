import CommsDeckCore
import SwiftUI

/// Transient presentation state shared by the two popover anchors in the Comms view.
final class PilotPickerPresentation: ObservableObject {
    enum Anchor { case core, composer }

    @Published var anchor: Anchor?
    @Published var coreHovered = false

    func open(_ anchor: Anchor) {
        self.anchor = anchor
    }

    func binding(for anchor: Anchor) -> Binding<Bool> {
        Binding(
            get: { self.anchor == anchor },
            set: { showing in
                if showing { self.open(anchor) }
                else if self.anchor == anchor { self.anchor = nil }
            }
        )
    }
}

extension DeckViewModel {
    var pilotDescriptor: SeatDescriptor? {
        activePilotSeat.map { Seats.descriptor(for: $0) }
    }

    var pilotAccent: Color {
        pilotDescriptor.map { DeckTheme.color(for: $0.accent) } ?? .secondary
    }

    /// The published groups already contain the whole tree keyed by each record's parent.
    var presentedOrbitals: [OrbitNode] {
        let groups = subagentsByParent
        return (groups[Seats.pilot] ?? []).map { parent in
            let children = (groups[SubagentStore.parentValue(forOrbital: parent.id)] ?? []).map { OrbitNode(agent: $0, children: []) }
            return OrbitNode(agent: parent, children: children)
        }
    }
}

/// The elected pilot and the account roster, available from either anchor.
struct PilotPickerView: View {
    @ObservedObject var model: DeckViewModel
    @ObservedObject var picker: PilotPickerPresentation

    private var crew: [SeatDescriptor] {
        Seats.agentDescriptors.filter { $0.deliveryMode == .cliHooksAndMCP }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pilot").font(.headline)
            Text(model.pilotDescriptor.map { "New notes go to \($0.displayName)." }
                 ?? "Comms Deck selects a pilot when an agent is ready.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            ForEach(crew) { seat in
                rosterRow(seat)
            }
            Divider()
            Button("Manage Accounts") {
                picker.anchor = nil
                model.selectedSection = .accounts
            }
            .buttonStyle(.link)
        }
        .padding(12)
        .frame(width: 300, alignment: .leading)
        .onExitCommand { picker.anchor = nil }
    }

    private func rosterRow(_ seat: SeatDescriptor) -> some View {
        let snapshot = model.seatSnapshots.first { $0.id == seat.id }
        let active = model.activePilotSeat == seat.id
        let color = DeckTheme.color(for: seat.accent)
        let presence = snapshot?.state.presence ?? .away
        let working = model.workingSeats.contains(seat.id)
        return HStack(spacing: 8) {
            Image(systemName: seat.symbolName)
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.16), in: Circle())
                .accessibilityHidden(true)
            Text(seat.displayName).font(.subheadline.weight(.semibold))
            Spacer()
            if active {
                Label("PILOT", systemImage: "checkmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(color.opacity(0.16), in: Capsule())
            }
            Circle()
                .fill(DeckTheme.presenceColor(working ? .active : presence))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(snapshot == nil ? "Not connected" : working ? "Working" : presence.label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(minHeight: 36)
        .accessibilityElement(children: .combine)
    }
}

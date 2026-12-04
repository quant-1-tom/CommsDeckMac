//
//  DeliveryInspectorView.swift
//  CommsDeck
//
//  Right-hand inspector column for Comms (Slide 05 & Slide 08):
//    - Shows the selected note's route ("You -> Codex + Claude") and locality metadata
//    - Breaks down every recipient's state transition timeline (Queued -> Delivered)
//    - Explains *why* any waiting note is held (busy turn, unsent draft, pull-only MCP, offline, quiet FYI)
//    - Provides local pilot controls to simulate pickup or seat state transitions on this Mac
//

import CommsDeckCore
import SwiftUI

/// Right-hand inspector displaying delivery receipts, wait reasons, and seat diagnostics.
struct DeliveryInspectorView: View {

    @ObservedObject var model: DeckViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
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
                Divider().overlay(DeckTheme.subtleBorder)

                if let entry = model.selectedEntry {
                    noteInspectorHeader(entry)
                    Divider().overlay(DeckTheme.subtleBorder)
                    recipientsSection(entry)
                } else {
                    emptyInspectorState
                }

                if let seatSnapshot = model.focusedSeatSnapshot {
                    Divider().overlay(DeckTheme.subtleBorder)
                    seatDiagnosticCard(seatSnapshot)
                }
            }
            .padding(16)
        }
        .background(DeckTheme.canvasBackground)
    }

    // MARK: - Empty State

    private var emptyInspectorState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Delivery Inspector", systemImage: "bolt.horizontal.circle")
                .font(.headline)
            Text("Select any note in Comms to see its per-seat queue receipt, delivery timestamp, or why it is currently waiting.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Selected Note Header

    private func noteInspectorHeader(_ entry: TimelineEntry) -> some View {
        let sender = Seats.descriptor(for: entry.note.from)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("DELIVERY")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(entry.report.isFullyDelivered ? "Complete" : "\(entry.report.waitingCount) waiting")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(entry.report.isFullyDelivered ? Color.green : Color.orange)
            }

            HStack(spacing: 6) {
                Text(sender.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DeckTheme.color(for: sender.accent))

                Image(systemName: "arrow.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)

                Text(entry.note.recipientSeats.map { Seats.descriptor(for: $0).displayName }.joined(separator: ", "))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
            }

            VStack(alignment: .leading, spacing: 3) {
                metadataRow(label: "Sent", value: entry.note.time)
                metadataRow(
                    label: "Destination",
                    value: entry.note.isPrivate ? "Local Mac only (private)" : "Local Mac inbox (v1 default)"
                )
                metadataRow(
                    label: "Wake policy",
                    value: entry.note.quiet ? "Quiet FYI (never wakes)" : "Deliver when seat is ready"
                )
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DeckTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(DeckTheme.subtleBorder, lineWidth: 1)
            )
        }
    }

    private func metadataRow(label: String, value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Per-Recipient Receipts & Events Timeline

    private func recipientsSection(_ entry: TimelineEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("RECIPIENT RECEIPTS")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(entry.report.recipients) { receipt in
                recipientCard(receipt)
            }
        }
    }

    private func recipientCard(_ receipt: RecipientReceipt) -> some View {
        let descriptor = Seats.descriptor(for: receipt.recipient)
        let accent = DeckTheme.color(for: descriptor.accent)

        return VStack(alignment: .leading, spacing: 10) {
            // Seat header
            HStack(spacing: 7) {
                Image(systemName: descriptor.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)

                Text(descriptor.displayName)
                    .font(.subheadline.weight(.semibold))

                Text(descriptor.deliveryMode.badgeLabel)
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.white.opacity(0.07))
                    .foregroundStyle(.secondary)
                    .clipShape(Capsule())

                Spacer()

                if receipt.stage == .delivered {
                    Label("Delivered", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    Label("Waiting", systemImage: "clock.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }

            // Live wait-reason explanation banner when queued
            if let reason = receipt.activeWaitReason {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(reason.explanation)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            // Chronological transition events (`Queued 10:28` -> `Delivered 10:28`)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(receipt.events) { event in
                    HStack(spacing: 8) {
                        Image(systemName: event.stage == .delivered ? "checkmark.circle.fill" : "circle.dotted")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(event.stage == .delivered ? Color.green : DeckTheme.brandPurple)

                        Text(event.stage == .delivered ? "Delivered" : "Queued")
                            .font(.caption.weight(.medium))

                        Spacer()

                        Text(event.clockTime)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Local pilot button to simulate pickup when testing without a live agent CLI
            // Grok and Codex have real delivery, so they need no simulation.
            if receipt.stage == .queued && model.turnModel(for: receipt.recipient) == nil {
                Button {
                    model.markInboxDelivered(for: receipt.recipient)
                } label: {
                    Label("Simulate \(descriptor.displayName) Read", systemImage: "tray.and.arrow.down")
                        .font(.caption2.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(accent.opacity(0.16))
                        .foregroundStyle(accent)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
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

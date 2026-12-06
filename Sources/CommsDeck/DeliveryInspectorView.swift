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

    /// UI-03: receipts belong to the selected Comms note; other sections keep only account usage.
    private var panels: [InspectorPanel] {
        DeliveryInspectorLayout.panels(
            onComms: model.selectedSection == .comms,
            hasSelectedNote: model.selectedEntry != nil,
            hasFocusedSeat: model.focusedSeatSnapshot != nil
        )
    }

    var body: some View {
        let panels = self.panels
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

                // UI-09: the capability and usage console, over the same stored usage.
                Divider().overlay(DeckTheme.subtleBorder)
                CapabilityConsoleView(model: model)

                if panels.contains(.noteReceipts), let entry = model.selectedEntry {
                    Divider().overlay(DeckTheme.subtleBorder)
                    noteInspectorHeader(entry)
                    Divider().overlay(DeckTheme.subtleBorder)
                    recipientsSection(entry)
                } else if panels.contains(.noteEmptyState) {
                    Divider().overlay(DeckTheme.subtleBorder)
                    emptyInspectorState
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
                Text(entry.report.isFullyDelivered ? "Delivered" : "\(entry.report.waitingCount) queued")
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

                Spacer(minLength: 4)

                // UI-03: copy the selected note from the inspector too.
                let copied = model.copiedMessageID == entry.id
                Button {
                    model.copyMessage(entry.id)
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(copied ? Color.green : Color.secondary)
                .help("Copy this message")
            }

            VStack(alignment: .leading, spacing: 3) {
                metadataRow(label: "Sent", value: entry.note.time)
                metadataRow(
                    label: "Destination",
                    value: entry.note.isPrivate ? "Held on this Mac (private, sent to no agent)" : "Stored on this Mac; read by the agent in its provider\u{2019}s cloud"
                )
                metadataRow(
                    label: "Wake policy",
                    value: entry.note.quiet ? "Quiet FYI (never wakes)" : "Deliver when seat is ready"
                )
                metadataRow(
                    label: "Attachments",
                    value: entry.note.attachments.isEmpty
                        ? "None"
                        : entry.note.attachments.map { "\($0.name) (\($0.sizeText))" }.joined(separator: ", ")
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
            Text("DELIVERY HISTORY")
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

                // UX-02: stored stage word, icon, and stored time; VoiceOver reads the same.
                let line = DeliveryStatusLine(status: receipt.statusLine.status, time: receipt.statusLine.time)
                Label(line.text(), systemImage: line.status.symbolName)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(line.status.tint)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(line.accessibilityText()))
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
                    let line = event.statusLine
                    HStack(spacing: 8) {
                        Image(systemName: line.status.symbolName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(line.status.tint)

                        Text(line.status.label)
                            .font(.caption.weight(.medium))

                        Spacer()

                        Text(event.clockTime)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(line.accessibilityText(seconds: true)))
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

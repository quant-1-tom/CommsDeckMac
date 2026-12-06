//
//  CapabilityConsoleView.swift
//  CommsDeck
//
//  The capability and usage console, over the `AccountUsage` the deck already stores.
//  One card per provider: auth state, every quota window, and when it was read.
//  Anything the stored usage does not say shows the word "Unknown", never zero.
//  Read-only by design: there is no control here that can change or raise a limit.
//

import CommsDeckCore
import SwiftUI

struct CapabilityConsoleView: View {
    @ObservedObject var model: DeckViewModel

    private var console: CapabilityConsole {
        CapabilityConsole.make(from: model.seatSnapshots.compactMap { model.accountUsage[$0.id] })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Capability console")
                .font(.headline)

            let cards = console.cards
            if cards.isEmpty {
                Text("No account usage stored yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(cards, id: \.seat) { card in
                    Divider()
                    cardView(card)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DeckTheme.subtleBorder, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func cardView(_ card: CapabilityConsole.Card) -> some View {
        let descriptor = Seats.descriptor(for: card.seat)
        let accent = DeckTheme.color(for: descriptor.accent)

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: descriptor.symbolName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 28, height: 28)
                .background(Circle().fill(accent.opacity(0.16)))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(descriptor.displayName)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(accent)
                    Text(card.authState)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.07))
                        .foregroundStyle(.secondary)
                        .clipShape(Capsule())
                    if let plan = card.plan {
                        Text(plan)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("Read \(card.readAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ForEach(Array(card.quotas.enumerated()), id: \.offset) { _, quota in
                    quotaRow(quota)
                }

                if let detail = card.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Role, scope, inherited limit, and blocked permission come from the stored
                // usage only; it carries none, so they read Unknown rather than a guess.
                capabilityRow("Role", value: card.roleText)
                capabilityRow("Scope", value: card.scopeText)
                capabilityRow("Inherited limit", value: card.inheritedLimitText)
                capabilityRow("Blocked permission", value: card.blockedPermissionText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quotaRow(_ quota: CapabilityConsole.Card.Quota) -> some View {
        let reset = resetDisplay(quota)
        return HStack(spacing: 8) {
            Text(quota.label)
            Spacer()
            Text(quota.remainingText)
                .foregroundStyle(quota.remaining == nil ? Color.secondary : Color.primary)
            Text("reset \(reset)")
                .foregroundStyle(reset == CapabilityConsole.unknownWord ? Color.secondary : Color.primary)
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(quota.label): \(quota.remainingText), reset \(reset)"))
    }

    /// The reset time in words, or "Unknown" when the stored usage does not give one.
    private func resetDisplay(_ quota: CapabilityConsole.Card.Quota) -> String {
        guard let reset = quota.resetsAt else { return CapabilityConsole.unknownWord }
        let seconds = reset.timeIntervalSinceNow
        if seconds <= 0 { return "now" }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return "in \(minutes)m" }
        if minutes < 60 * 24 { return "in \(minutes / 60)h" }
        return reset.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private func capabilityRow(_ label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .foregroundStyle(value == CapabilityConsole.unknownWord ? Color.secondary : Color.primary)
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(label): \(value)"))
    }
}

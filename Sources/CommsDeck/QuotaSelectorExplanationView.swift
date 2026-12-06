//
//  QuotaSelectorExplanationView.swift
//  CommsDeck
//
//  Read-only Accounts explanation of the quota selector. Eligible seats,
//  excluded seats, the reason, and the quota window come from the stored
//  usage snapshot via QuotaSelectorExplanation. Live dispatch, reserved
//  capacity, and a policy override show the word Unknown unless stored.
//  There is no control here that can change a seat, a limit, or a budget.
//

import CommsDeckCore
import SwiftUI

struct QuotaSelectorExplanationView: View {
    private var root: URL

    init(root: URL = Mailbox.defaultRoot()) {
        self.root = root
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            panel(QuotaSelectorExplanation.load(root: root, now: context.date))
        }
    }

    private func panel(_ explanation: QuotaSelectorExplanation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quota selector")
                .font(.headline)
            Text("This reading comes from the stored usage snapshot. It is not the live dispatch. Nothing here changes a seat, a limit, or a budget.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(QuotaSelectorExplanation.recommendationLabel)
                .font(.subheadline.weight(.semibold))
            factRow("Recommended", value: recommendedText(explanation))
            factRow("Reason", value: explanation.reasonText)
            seatLines(explanation.recommendation?.eligible, label: "Eligible")
            seatLines(explanation.recommendation?.excluded, label: "Excluded")
            factRow("Quota window", value: explanation.quotaWindowText)

            Text(QuotaSelectorExplanation.liveDispatchLabel)
                .font(.subheadline.weight(.semibold))
            factRow("Decision", value: explanation.liveDispatch)
            factRow("Reserved capacity", value: explanation.reservedCapacity)
            factRow("Policy override", value: explanation.policyOverride)
        }
        .padding(16)
        .frame(maxWidth: 520, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }

    private func recommendedText(_ explanation: QuotaSelectorExplanation) -> String {
        guard let recommendation = explanation.recommendation else {
            return QuotaSelectorExplanation.unknownWord
        }
        guard let seat = recommendation.recommended else { return "No orbital available." }
        return seat
    }

    @ViewBuilder
    private func seatLines(_ lines: [QuotaSelectorExplanation.Line]?, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.semibold))
            if let lines {
                if lines.isEmpty {
                    valueText("None")
                        .accessibilityLabel("\(label): none")
                } else {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        valueText("\(line.seat) — \(line.note)")
                            .accessibilityLabel("\(label): \(line.seat), \(line.note)")
                    }
                }
            } else {
                valueText(QuotaSelectorExplanation.unknownWord)
                    .accessibilityLabel("\(label): \(QuotaSelectorExplanation.unknownWord)")
            }
        }
    }

    private func factRow(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption.weight(.semibold))
            valueText(value)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }

    private func valueText(_ value: String) -> some View {
        Text(value)
            .font(.caption)
            .foregroundStyle(value == QuotaSelectorExplanation.unknownWord ? Color.secondary : Color.primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

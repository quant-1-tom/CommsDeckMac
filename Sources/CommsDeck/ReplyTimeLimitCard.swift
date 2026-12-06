//
//  ReplyTimeLimitCard.swift
//  CommsDeck
//
//  The reply time limit on the Settings screen: how long one reply from Grok or Codex may
//  take before the app stops it.
//

import CommsDeckCore
import SwiftUI

struct ReplyTimeLimitCard: View {

    /// The current limit in minutes, or `nil` for no limit.
    let minutes: Int?
    /// Saves a new limit.
    let setMinutes: (Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Reply time limit")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Now: \(ReplyTimeLimit.label(for: minutes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("The longest one reply may take before the app stops the agent. Large edits, builds and long reviews can take longer than a few minutes. A change applies to the next reply, not one already running.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Stop a reply after", selection: Binding(get: { minutes }, set: { setMinutes($0) })) {
                ForEach(ReplyTimeLimit.choices, id: \.self) { choice in
                    Text(ReplyTimeLimit.label(for: choice)).tag(choice)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 260, alignment: .leading)

            if minutes == nil {
                Text("With no limit, the app never stops a reply that gets stuck. Use it only when you are watching.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
    }
}

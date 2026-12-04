import CommsDeckCore
import SwiftUI

/// Shows remaining plan usage for connected seats.
struct AccountUsagePanel: View {
    @ObservedObject var model: DeckViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accounts: [AccountUsage] {
        model.seatSnapshots.compactMap { model.accountUsage[$0.id] }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 10) {
                header(now: context.date)

                if model.usageRefreshFinishedAt == nil {
                    Label("Loading account usage…", systemImage: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if accounts.isEmpty {
                    secondaryLine("No account usage available")
                } else {
                    ForEach(accounts, id: \.seat) { usage in
                        Divider()
                        accountRow(usage, now: context.date)
                    }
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

    private func header(now: Date) -> some View {
        HStack(spacing: 8) {
            Text("Account usage")
                .font(.headline)
            Spacer()
            if let finished = model.usageRefreshFinishedAt {
                let minutes = Int(max(0, now.timeIntervalSince(finished)) / 60)
                secondaryLine("Updated \(minutes) min ago")
                    .monospacedDigit()
            }
            Button {
                model.refreshAccountUsage(force: true)
            } label: {
                Group {
                    if model.isRefreshingUsage && !reduceMotion {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: model.isRefreshingUsage ? "hourglass" : "arrow.clockwise")
                    }
                }
                .frame(width: 20, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(model.isRefreshingUsage)
            .accessibilityLabel(model.isRefreshingUsage ? "Refreshing account usage" : "Refresh account usage")
            .help("Refresh account usage")
        }
    }

    private func accountRow(_ usage: AccountUsage, now: Date) -> some View {
        let descriptor = Seats.descriptor(for: usage.seat)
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
                    if let plan = usage.plan {
                        secondaryLine(plan)
                    }
                }

                switch usage.state {
                case .ok:
                    ForEach(Array(usage.windows.enumerated()), id: \.offset) { _, window in
                        windowRow(window, now: now)
                    }
                    if let detail = usage.detail, !detail.isEmpty {
                        secondaryLine(detail)
                    }
                case .signedOut:
                    secondaryLine("Not signed in")
                case .unsupported:
                    statusLine("Doesn't report plan usage", detail: usage.detail)
                case .failed:
                    statusLine("Couldn't read usage", detail: usage.detail)
                case .notInstalled:
                    secondaryLine("Not installed")
                }

                contextRow(model.contextUsage[usage.seat], now: now, accent: accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func contextRow(_ usage: ContextUsage?, now: Date, accent: Color) -> some View {
        let fraction = usage?.fraction
        let color: Color = (fraction ?? 0) > 0.9 ? .red : (fraction ?? 0) >= 0.7 ? .orange : accent

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Context")
                Spacer()
                if let usage {
                    if let window = usage.windowTokens, let fraction {
                        Text("\(tokenText(usage.usedTokens)) of \(tokenText(window)) · \(fraction.formatted(.percent.precision(.fractionLength(0))))")
                            .foregroundStyle(color)
                    } else {
                        Text("\(tokenText(usage.usedTokens)) used")
                    }
                    let minutes = Int(max(0, now.timeIntervalSince(usage.updated)) / 60)
                    Text("updated \(minutes) min ago")
                } else {
                    Text("Unknown")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)

            if let fraction {
                GeometryReader { geometry in
                    Capsule()
                        .fill(DeckTheme.subtleBorder)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(color)
                                .frame(width: geometry.size.width * min(max(fraction, 0), 1))
                        }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
        }
    }

    private func tokenText(_ count: Int) -> String {
        guard count >= 1_000 else { return count.formatted() }
        return "\((Double(count) / 1_000).formatted(.number.precision(.fractionLength(0))))k"
    }

    private func windowRow(_ window: UsageWindow, now: Date) -> some View {
        let remaining = window.remainingPercent
        let color: Color = remaining > 50 ? .green : remaining >= 20 ? .orange : .red

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(window.label)
                Spacer()
                Text("\(Int(remaining.rounded()))% left")
                if let reset = window.resetsAt {
                    Text(resetText(reset, now: now))
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)

            GeometryReader { geometry in
                Capsule()
                    .fill(DeckTheme.subtleBorder)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(color)
                            .frame(width: geometry.size.width * remaining / 100)
                    }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
    }

    private func resetText(_ date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds > 86_400 {
            return "resets \(date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
        }
        if seconds <= 0 { return "resets now" }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return "resets in \(minutes)m" }
        return "resets in \(minutes / 60)h \(minutes % 60)m"
    }

    private func statusLine(_ status: String, detail: String?) -> some View {
        let line = detail.flatMap { $0.isEmpty ? nil : "\(status) · \($0)" } ?? status
        return secondaryLine(line)
    }

    private func secondaryLine(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

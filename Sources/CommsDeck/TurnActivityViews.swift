//
//  TurnActivityViews.swift
//  CommsDeck
//
//  Shows that an agent is taking a turn, while it does:
//    - ThinkingDots: three dots that rise and fall in turn.
//    - TurnActivityDot: a seat's presence dot, with a ring pulsing outward while it works.
//    - GrokTurnRow: a card at the foot of the Comms feed, with the seat, dots and elapsed seconds.
//
//  Each view watches `AgentTurnModel` itself. The deck model does not republish changes
//  from it, so a view that only read it at render time would not update. With Reduce Motion
//  on, the dots stay still and the ring is not drawn; the state is still shown in text.
//

import CommsDeckCore
import SwiftUI

// MARK: - Dots

/// Three dots that rise and fall one after another.
struct ThinkingDots: View {

    let color: Color

    /// Seconds for one full wave across the three dots.
    var period: Double = 1.1

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            dots(waves: [1, 1, 1])
        } else {
            TimelineView(.animation) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                dots(waves: (0..<3).map { Self.wave(time: time, period: period, index: $0) })
            }
        }
    }

    /// Draws the three dots; `waves` holds each dot's 0...1 height.
    private func dots(waves: [Double]) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
                    .offset(y: -3.5 * waves[index])
                    .opacity(0.35 + 0.65 * waves[index])
            }
        }
        .frame(height: 12)
    }

    /// 0...1, a smooth wave that reaches its peak at a different moment for each dot.
    private static func wave(time: Double, period: Double, index: Int) -> Double {
        let angle = (time / period) * 2 * Double.pi - Double(index) * 0.9
        return (sin(angle) + 1) / 2
    }
}

// MARK: - Sidebar dot

/// A seat's presence dot. While Grok is working, a ring pulses out from it.
struct TurnActivityDot: View {

    @ObservedObject var grok: AgentTurnModel
    let presence: SeatPresence

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let pulseSeconds = 1.4

    var body: some View {
        let working = grok.isWorking
        let accent = DeckTheme.seatColor(grok.seat)
        let fill = DeckTheme.presenceColor(working ? .active : presence)

        ZStack {
            if working && !reduceMotion {
                TimelineView(.animation) { context in
                    let progress = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: Self.pulseSeconds) / Self.pulseSeconds
                    Circle()
                        .stroke(accent, lineWidth: 1.5)
                        .frame(width: 7, height: 7)
                        .scaleEffect(1 + 1.4 * progress)
                        .opacity(1 - progress)
                }
            }
            Circle()
                .fill(fill)
                .frame(width: 7, height: 7)
        }
        .frame(width: 16, height: 16)
        .animation(.easeInOut(duration: 0.2), value: working)
    }
}

// MARK: - Feed card

/// The card at the foot of the Comms feed while an agent is answering a note.
struct GrokTurnRow: View {

    @ObservedObject var grok: AgentTurnModel

    /// Scrolls the feed down to this card when it appears, so it is not hidden below the fold.
    let scrollProxy: ScrollViewProxy

    /// Whether the current filter would show Grok's replies at all.
    let isVisible: Bool

    private var anchorID: String { "turn-\(grok.seat)" }

    var body: some View {
        Group {
            if isVisible, grok.isWorking, let started = grok.turnStartedAt {
                TurnActivityCard(turn: grok, started: started)
                    .id(anchorID)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .onAppear {
                        withAnimation(.easeOut(duration: 0.25)) {
                            scrollProxy.scrollTo(anchorID, anchor: .bottom)
                        }
                    }
            }
        }
        .animation(.easeOut(duration: 0.25), value: grok.isWorking)
    }
}

/// Shows the live progress of an agent answering a note.
struct TurnActivityCard: View {

    @ObservedObject var turn: AgentTurnModel
    let started: Date?

    private var descriptor: SeatDescriptor { Seats.descriptor(for: turn.seat) }

    private var activityLine: String? {
        if turn.progress.isWritingReply { return "Writing the reply" }
        return turn.progress.activity
    }

    var body: some View {
        let accent = DeckTheme.color(for: descriptor.accent)
        ActivityCardFrame(symbol: descriptor.symbolName, accent: accent) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(descriptor.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                    Text("is working on a note")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    ThinkingDots(color: accent)
                    if let started {
                        ElapsedTime(since: started)
                    }
                    if turn.progress.toolSteps > 0 {
                        Text("\(turn.progress.toolSteps) step\(turn.progress.toolSteps == 1 ? "" : "s")")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if let activity = activityLine {
                    Label {
                        Text(activity)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } icon: {
                        Image(systemName: turn.progress.isWritingReply ? "text.bubble" : "wrench.and.screwdriver")
                            .font(.caption2)
                            .foregroundStyle(accent)
                    }
                }
                if !turn.progress.reasoning.isEmpty {
                    Text(turn.progress.reasoning)
                        .font(.caption.italic())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(descriptor.displayName) is working on a note" + (activityLine.map { ". \($0)" } ?? ""))
    }
}

/// Shows the current task of a working sub-agent.
struct SubagentActivityCard: View {

    let agent: Subagent
    let progress: () -> OrbitalProgress?

    var body: some View {
        let target = Seats.descriptor(for: agent.target)
        let parent = Seats.descriptor(for: agent.parent)
        let accent = DeckTheme.color(for: target.accent)

        ActivityCardFrame(symbol: target.symbolName, accent: accent) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(agent.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                    Text("\(target.displayName) sub-agent of \(parent.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if agent.status == .working {
                    HStack(spacing: 10) {
                        ThinkingDots(color: accent)
                        if let started = agent.started {
                            ElapsedTime(since: Date(timeIntervalSince1970: started))
                        }
                    }
                } else {
                    Text(agent.status == .idle ? "Idle" : "Last task failed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let latest = progress()
                    VStack(alignment: .leading, spacing: 4) {
                        if let latest {
                            Text(latest.activityLine(now: context.date))
                                .lineLimit(1)
                            if let warning = latest.warning {
                                Label(warning, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                            }
                            if latest.wrappingUp {
                                Text("Budget exhausted · Wrapping up")
                            }
                        }
                        if let latest, let tokens = latest.tokens {
                            ProgressView(value: Double(min(tokens, latest.budget.tokens)), total: Double(latest.budget.tokens)) {
                                Text("Tokens \(tokens.formatted()) / \(latest.budget.tokens.formatted())")
                            }
                        } else {
                            Text("Tokens unknown")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if let task = agent.currentTask {
                    Text(task)
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The icon and border shared by activity cards.
private struct ActivityCardFrame<Content: View>: View {

    let symbol: String
    let accent: Color
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 28, height: 28)
                .background(Circle().fill(accent.opacity(0.16)))

            content
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(accent.opacity(0.45), lineWidth: 1)
        )
    }
}

/// Seconds since a turn began, updated once a second.
private struct ElapsedTime: View {

    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text("\(max(0, Int(context.date.timeIntervalSince(since))))s")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

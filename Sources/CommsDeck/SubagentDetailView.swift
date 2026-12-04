//
//  SubagentDetailView.swift
//  CommsDeck
//
//  The sheet that opens when a sub-agent is clicked in the sidebar: who it is, how many
//  turns it has left, what it is doing, everything it was asked and answered, and Close.
//

import CommsDeckCore
import SwiftUI

struct SubagentDetailView: View {

    @ObservedObject var model: DeckViewModel
    let id: String

    @Environment(\.dismiss) private var dismiss

    /// Read from the published list so the sheet updates as the sub-agent works.
    private var agent: Subagent? {
        model.subagentsByParent.values.joined().first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let agent {
                header(agent)
                Divider()
                transcript(agent)
                Divider()
                HStack {
                    Text("Closing deletes its conversation and working folder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Close \(agent.name)", role: .destructive) {
                        model.closeSubagent(id: agent.id)
                        dismiss()
                    }
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("This sub-agent has been closed.")
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 600, minHeight: 420, idealHeight: 520)
    }

    private func header(_ agent: Subagent) -> some View {
        let kind = Seats.descriptor(for: agent.target)
        let color = DeckTheme.color(for: kind.accent)
        let status: (String, Color) = {
            switch agent.status {
            case .working: return ("Working", color)
            case .idle: return ("Idle, waiting for work", .secondary)
            case .failed: return ("Last task failed", .red)
            }
        }()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: kind.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(color)
                Text(agent.name)
                    .font(.title3.weight(.semibold))
                Text("\(kind.displayName) sub-agent of \(Seats.descriptor(for: agent.parent).displayName)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                Label(status.0, systemImage: agent.status == .working ? "circle.dotted" : "circle.fill")
                    .foregroundStyle(status.1)
                Label("\(agent.turnsLeft) of \(agent.turnLimit) turns left", systemImage: "gauge.with.dots.needle.33percent")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            if let task = agent.currentTask {
                Text("Now: \(task)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
        }
    }

    private func transcript(_ agent: Subagent) -> some View {
        let exchanges = model.subagentTranscript(id: agent.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if exchanges.isEmpty {
                    Text(agent.status == .working ? "Working on its first task…" : "No tasks finished yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(exchanges.enumerated()), id: \.offset) { index, exchange in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Task \(index + 1)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(exchange.task)
                            .font(.callout)
                            .textSelection(.enabled)
                        Text(exchange.succeeded ? "Result" : "Failed")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(exchange.succeeded ? Color.secondary : Color.red)
                            .padding(.top, 4)
                        Text(exchange.result)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(DeckTheme.cardBackground))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

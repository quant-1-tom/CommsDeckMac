//
//  AgentTurnModel.swift
//  CommsDeck
//
//  Runs the conversation with one agent (Grok or Codex): when a note is waiting in its
//  inbox and its account is signed in, it asks its dispatcher to answer it, off the main
//  thread. It also owns that agent's tool switches and the preview of what it is told.
//

import CommsDeckCore
import Foundation

@MainActor
final class AgentTurnModel: ObservableObject {

    /// The seat this model answers for, for example `grok`.
    let seat: String

    /// The switches that are on. Everything starts off.
    @Published private(set) var policy: AgentToolPolicy

    /// Whether the agent is answering a note right now.
    @Published private(set) var isWorking = false

    /// When the current turn started, for the elapsed-time readout. `nil` when idle.
    @Published private(set) var turnStartedAt: Date?

    /// What the agent is doing in the current turn, streamed as it works.
    @Published private(set) var progress = GrokTurnProgress()

    /// One line about the last turn, for the Accounts card. `nil` before the first turn.
    @Published private(set) var lastResult: String?

    /// Whether the last turn failed.
    @Published private(set) var lastFailed = false

    /// Private notes waiting for the agent. They are never sent, so they stay queued.
    @Published private(set) var heldPrivateCount = 0

    /// How many replies have saved reasoning on this Mac (across all agents).
    @Published private(set) var savedReasoningCount = 0

    /// Everything the agent would be told right now, for the preview.
    @Published private(set) var briefingPreview = ""

    /// Called after a turn ends so the deck can reload the feed.
    var onTurnFinished: (() -> Void)?

    private let mailbox: Mailbox
    private let dispatcher: any SeatTurnDispatcher
    private let store: AgentToolStore
    private let traces: TurnTraceStore

    init(mailbox: Mailbox, dispatcher: any SeatTurnDispatcher) {
        self.mailbox = mailbox
        self.dispatcher = dispatcher
        self.seat = dispatcher.seatID
        self.store = AgentToolStore(root: mailbox.root)
        self.traces = TurnTraceStore(root: mailbox.root)
        self.policy = AgentToolStore(root: mailbox.root).load(seat: dispatcher.seatID)
        refreshPreview()
    }

    /// Tidies state left by an earlier launch. Call once at startup.
    func start() {
        guard mailbox.isConfigured(seat) else { return }
        let state = mailbox.seatState(for: seat)
        if state.presence == .active {
            // The app closed in the middle of a turn, so nothing is working on it now.
            _ = try? mailbox.updateSeatState(for: seat, presence: .idle, statusText: .some("Interrupted when the app closed"))
        } else if Seats.answeringAgents.contains(seat),
                  state.statusText?.contains("not receiving notes yet") == true {
            _ = try? mailbox.updateSeatState(for: seat, statusText: .some("Ready for notes"))
        }
    }

    // MARK: - Switches

    func isEnabled(_ capability: AgentCapability) -> Bool {
        policy.isEnabled(capability)
    }

    /// Whether GitHub full access is on (it also turns on shell commands).
    var grantsGitHub: Bool { policy.grantsGitHub }

    /// Whether every capability of a card switch is on.
    func isOn(_ toggle: AgentSwitch) -> Bool {
        policy.isOn(toggle)
    }

    /// Turns a card switch on or off, saves it, and applies from the next message.
    func set(_ toggle: AgentSwitch, to isOn: Bool) {
        var updated = policy
        updated.set(toggle, to: isOn)
        save(updated)
    }

    /// Switches a capability on or off, saves it, and applies from the next message.
    func set(_ capability: AgentCapability, to isOn: Bool) {
        var updated = policy
        updated.set(capability, to: isOn)
        save(updated)
    }

    private func save(_ updated: AgentToolPolicy) {
        do {
            try store.save(updated, seat: seat)
            policy = updated
        } catch {
            lastResult = "Could not save that switch: \(error.localizedDescription)"
            lastFailed = true
        }
        refreshPreview()
    }

    /// Deletes the reasoning kept with every reply. The replies themselves stay.
    func clearSavedReasoning() {
        _ = traces.deleteAll()
        savedReasoningCount = traces.noteIDs().count
        onTurnFinished?()
    }

    func refreshPreview() {
        briefingPreview = dispatcher.currentBriefing()
    }

    // MARK: - Answering

    /// Looks for work. Cheap, so the deck calls it on every refresh.
    func tick(isSignedIn: Bool) {
        heldPrivateCount = mailbox.pending(for: seat).filter(\.isPrivate).count
        let savedCount = traces.noteIDs().count
        if savedCount != savedReasoningCount { savedReasoningCount = savedCount }
        guard isSignedIn, !isWorking, mailbox.isConfigured(seat), dispatcher.hasWork() else { return }

        isWorking = true
        turnStartedAt = Date()
        progress = GrokTurnProgress()
        let dispatcher = self.dispatcher
        Task.detached { [weak self] in
            let outcome = dispatcher.processInbox { update in
                Task { @MainActor in self?.progress = update }
            }
            await self?.finished(outcome)
        }
    }

    private func finished(_ outcome: DispatchOutcome) {
        isWorking = false
        turnStartedAt = nil
        switch outcome {
        case .replied(let recipient):
            lastResult = "Answered \(Seats.descriptor(for: recipient).displayName) just now."
            lastFailed = false
        case .failed(let message):
            lastResult = message
            lastFailed = true
        case .busy, .nothingToDo:
            break
        }
        refreshPreview()
        onTurnFinished?()
    }
}

import Foundation

/// Runs the owner conversation through the seat currently holding the Pilot role.
struct PilotDispatcher {
    private static let lock = NSLock()
    private static var running: Set<URL> = []
    // A failed request stays on disk and wakes again when new work arrives or the role changes.
    private static var failedInputs: [URL: Inputs] = [:]

    private struct Inputs: Equatable {
        let epoch: Int
        let liveNotes: Set<String>
        let wakingResults: Set<String>
    }

    let mailbox: Mailbox
    let seat: String
    let hub: SubagentHub?
    /// Gates the Pilot's model-directed Tasks and version writes and its reply (SEC-07).
    var broker: ActionPolicyBroker = .shared

    private var pilot: PilotStore { PilotStore(root: mailbox.root) }
    private var store: SubagentStore { hub?.store ?? SubagentStore(root: mailbox.root) }
    var isActive: Bool { pilot.currentSeat() == seat }

    var hasWork: Bool {
        guard isActive, !Self.lock.withLock({ Self.running.contains(mailbox.root.standardizedFileURL) }) else { return false }
        let state = pilot.load()
        let notes = mailbox.pending(for: Seats.pilot)
        return state.seat == seat && hasUntriedInputs(
            state: state, inputs: inputs(state: state, notes: notes, wakingResults: store.wakingResultIDs(queue: Seats.pilot))
        )
    }

    private func inputs(state: PilotState, notes: [Note], wakingResults: Set<String>) -> Inputs {
        Inputs(epoch: state.epoch, liveNotes: Set(notes.filter { !$0.isPrivate && !$0.quiet }.map(\.id)),
               wakingResults: wakingResults)
    }

    private func hasUntriedInputs(state: PilotState, inputs: Inputs) -> Bool {
        guard state.handoverPendingFor == seat || !inputs.liveNotes.isEmpty || !inputs.wakingResults.isEmpty else {
            return false
        }
        let root = mailbox.root.standardizedFileURL
        return Self.lock.withLock { Self.failedInputs[root] != inputs }
    }

    func briefingText(_ briefing: AgentBriefing) -> String {
        var briefing = briefing
        briefing.accountUsage = AccountUsageStore(root: mailbox.root).load()
        return briefing.pilotRules() + "\n\n" + briefing.pilotStatusBlock(tree: store.tree(), budget: store.budget,
                                                                        progress: hub?.crewProgress() ?? [:])
    }

    func process(
        briefing: AgentBriefing,
        run: (String, TurnCancellation) -> Result<(text: String, trace: GrokTurnTrace?), SubagentFailure>
    ) -> DispatchOutcome {
        let root = mailbox.root.standardizedFileURL
        guard Self.lock.withLock({ Self.running.insert(root).inserted }) else { return .busy }
        defer { Self.lock.withLock { _ = Self.running.remove(root) } }

        let state = pilot.load()
        guard isActive, state.seat == seat else { return .nothingToDo(heldPrivate: 0) }
        let waiting = mailbox.pending(for: Seats.pilot)
        let handoverPending = state.handoverPendingFor == seat
        let queued = inputs(state: state, notes: waiting, wakingResults: store.wakingResultIDs(queue: Seats.pilot))
        guard hasUntriedInputs(state: state, inputs: queued) else {
            return .nothingToDo(heldPrivate: waiting.filter(\.isPrivate).count)
        }

        // Leave notes in the shared inbox until posting the answer, so a change of seat
        // during the CLI turn leaves those notes available to the incoming Pilot.
        let notes = waiting.filter { !$0.isPrivate }
        let noteIDs = Set(notes.map(\.id))
        let batch = store.claimBatch(queue: Seats.pilot, by: seat)
        defer { store.releaseClaims(seat: seat) }
        let inputs = inputs(state: state, notes: notes, wakingResults: Set(
            zip(batch.files, batch.results).filter { $0.1.wakes }.map { $0.0.lastPathComponent }
        ))
        guard hasUntriedInputs(state: state, inputs: inputs) else {
            return .nothingToDo(heldPrivate: waiting.filter(\.isPrivate).count)
        }

        let handover: PilotEvent?
        if handoverPending {
            store.adopt(epoch: state.epoch)
            handover = pilot.events().last { $0.epoch == state.epoch && $0.to == seat }
                ?? PilotEvent(kind: .chosen, from: nil, to: seat, epoch: state.epoch,
                              time: state.since ?? Date().timeIntervalSince1970, reason: nil,
                              adoptedOrbitals: 0, adoptedSuborbitals: 0)
        } else {
            handover = nil
        }

        let name = Seats.descriptor(for: seat).displayName
        _ = try? mailbox.updateSeatState(for: seat, presence: .active, statusText: .some("Answering the owner"))
        var status = "Ready for notes"
        defer { _ = try? mailbox.updateSeatState(for: seat, presence: .idle, statusText: .some(status)) }

        briefing.deliverAttachments(notes)
        // Fresh Pilot turns use the shared history and cannot inherit a seat's legacy rules.
        // A handover carries only the latest messages; the status block carries the rest of the state.
        let timeline = mailbox.timeline()
        let earlier = handover == nil
            ? AgentBriefing.pilotHistory(timeline, excluding: noteIDs)
            : AgentBriefing.pilotHistory(timeline, excluding: noteIDs, limit: AgentBriefing.handoverHistoryLimit)
        var briefing = briefing
        briefing.accountUsage = AccountUsageStore(root: mailbox.root).load()
        let prompt = briefing.pilotTurnPrompt(notes: notes, earlier: earlier, results: batch.results,
                                             tree: store.tree(), budget: store.budget, handover: handover,
                                             historyTotal: AgentBriefing.pilotHistoryCount(timeline, excluding: noteIDs),
                                             progress: hub?.crewProgress() ?? [:])
        let cancellation = TurnCancellation()
        let pilot = self.pilot
        let watcher = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watcher.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(50))
        watcher.setEventHandler {
            if pilot.load().epoch != state.epoch { cancellation.cancel() }
        }
        watcher.resume()
        let result = run(prompt, cancellation)
        watcher.cancel()
        guard pilot.load().epoch == state.epoch, isActive else { return .nothingToDo(heldPrivate: 0) }

        do {
            switch result {
            case .success(let output):
                let policy = AgentToolStore(root: mailbox.root).load(seat: seat)
                // Every tag is read from the whole reply; `[[to:]]` markers are removed afterwards.
                let taskReply = PilotTaskUpdate.extract(from: output.text)
                var invalidTasks = taskReply.invalid
                var taskNotice = ""
                var tasksDenied = false
                do {
                    let current = try pilot.whileCurrent(seat: seat, epoch: state.epoch) {
                        guard !taskReply.updates.isEmpty else { return }
                        let outcome = try CommsTaskStore(root: mailbox.root).update(
                            actor: seat, grant: policy.brokerGrant, broker: broker) { current in
                            var tasks = current
                            let timestamp = Mailbox.timestamp(for: Date())
                            for update in taskReply.updates {
                                if !update.apply(to: &tasks, at: timestamp) { invalidTasks += 1 }
                            }
                            return tasks
                        }
                        if !outcome.didRun { tasksDenied = true }
                    }
                    guard current else { return .nothingToDo(heldPrivate: 0) }
                    if tasksDenied {
                        taskNotice = "Tasks were not updated: editing files is off for this seat."
                    } else if invalidTasks > 0 {
                        taskNotice = "Could not apply \(invalidTasks) invalid Tasks update(s)."
                    }
                } catch {
                    taskNotice = "Could not save Pilot updates to Tasks."
                }
                let reply = SubagentHub.reply(taskReply.text, hub: hub,
                                              caller: .pilot(seat: seat), callerPolicy: policy)
                let extracted = VersionChange.extractTag(from: AgentNotes.removingAddressedNotes(reply))
                if let change = extracted.change {
                    VersionChangeStore(root: mailbox.root).save(change, actor: seat, grant: policy.brokerGrant, broker: broker)
                }
                let text = String(extracted.text.prefix(CodexDispatcher.maxReplyCharacters))
                let fallback = handoverPending ? "\(name) has taken over as Pilot." : "I’ll continue coordinating the work."
                let (note, _) = try AgentReplyPoster.postPilotReply(
                    [text.isEmpty && taskNotice.isEmpty ? fallback : text, taskNotice]
                        .filter { !$0.isEmpty }.joined(separator: "\n\n"),
                    from: seat, mailbox: mailbox, broker: broker)
                if let trace = output.trace { try? TurnTraceStore(root: mailbox.root).save(trace, noteID: note.id) }
                store.acknowledge(batch)
                _ = try mailbox.take(for: Seats.pilot, takenBy: seat, where: { noteIDs.contains($0.id) })
                if handoverPending, pilot.load().epoch == state.epoch { _ = pilot.consumeHandover(for: seat) }
                Self.lock.withLock { _ = Self.failedInputs.removeValue(forKey: root) }
            case .failure(let failure):
                status = "Last turn failed"
                Self.lock.withLock { Self.failedInputs[root] = inputs }
                _ = try mailbox.send(from: seat, to: Seats.owner, via: Seats.pilot,
                                     text: "\(name) could not complete the Pilot turn. \(failure.message)")
            }
        } catch {
            status = "Could not finish the Pilot turn"
            return .failed("\(status): \(error.localizedDescription)")
        }

        if case .failure(let failure) = result { return .failed(failure.message) }
        return .replied(recipient: Seats.owner)
    }
}

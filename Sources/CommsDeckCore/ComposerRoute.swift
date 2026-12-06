//
//  ComposerRoute.swift
//  CommsDeckCore
//
//  UI-03: what the composer and the right-hand inspector show.
//    - The composer names the agent a draft goes to, or says it stays on this Mac, before Send.
//    - Delivery receipts belong to the selected Comms note only. Other sections keep the
//      account usage panel but never show a note's receipts or seat state.
//

import Foundation

/// One block of the right-hand inspector.
public enum InspectorPanel: String, CaseIterable, Sendable {
    /// Account usage for the signed-in agents. Shown on every section that has the inspector.
    case accountUsage
    /// The selected note's route, privacy, copy button and per-recipient delivery history.
    case noteReceipts
    /// Shown on Comms when no note is selected yet.
    case noteEmptyState
    /// The focused seat's presence controls.
    case seatState
}

public enum DeliveryInspectorLayout {
    /// The panels to show, top to bottom. Receipts appear only on Comms, for the selected note.
    public static func panels(onComms: Bool, hasSelectedNote: Bool, hasFocusedSeat: Bool) -> [InspectorPanel] {
        guard onComms else { return [.accountUsage] }
        var panels: [InspectorPanel] = [.accountUsage, hasSelectedNote ? .noteReceipts : .noteEmptyState]
        if hasFocusedSeat { panels.append(.seatState) }
        return panels
    }
}

public enum ComposerDestination {
    /// The line beside the composer's "To:" pill: who receives the draft and whether it wakes them.
    /// - Parameters:
    ///   - agentName: The pilot's display name, or nil when there is no pilot.
    ///   - isPrivate: The Private switch. A private note is given to no agent.
    ///   - quiet: The Quiet switch. A quiet note does not wake the agent.
    public static func summary(agentName: String?, isPrivate: Bool, quiet: Bool) -> String {
        guard let agentName else { return "No pilot: nothing can be sent yet" }
        if isPrivate {
            return "Held on this Mac only: \(agentName) does not receive it"
        }
        return quiet
            ? "Goes to \(agentName): quiet FYI, does not wake it"
            : "Goes to \(agentName): delivered when it is ready"
    }

    /// The SF Symbol for the same line.
    public static func symbol(isPrivate: Bool) -> String {
        isPrivate ? "lock.fill" : "paperplane"
    }
}

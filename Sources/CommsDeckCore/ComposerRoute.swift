//
//  ComposerRoute.swift
//  CommsDeckCore
//
//  UI-03: what the composer and the right-hand inspector show.
//    - The composer names the agent a draft goes to, or says it stays on this Mac, before Send.
//    - The inspector shows account usage on every section and, on Comms only, the focused
//      seat's state. Delivery receipts are shown by the note pills in the feed, not here.
//

import Foundation

/// One block of the right-hand inspector.
public enum InspectorPanel: String, CaseIterable, Sendable {
    /// Account usage for the signed-in agents. Shown on every section that has the inspector.
    case accountUsage
    /// The focused seat's presence controls.
    case seatState
}

public enum DeliveryInspectorLayout {
    /// The panels to show, top to bottom. Delivery receipts are not part of the inspector;
    /// the note pills in the feed show them.
    public static func panels(onComms: Bool, hasFocusedSeat: Bool) -> [InspectorPanel] {
        guard onComms, hasFocusedSeat else { return [.accountUsage] }
        return [.accountUsage, .seatState]
    }

    /// The panels when Account Usage is limited to some pages: only Mission Control and Settings
    /// show it. Other pages keep the inspector without it.
    public static func panels(onComms: Bool, showsUsage: Bool, hasFocusedSeat: Bool) -> [InspectorPanel] {
        let all = panels(onComms: onComms, hasFocusedSeat: hasFocusedSeat)
        return showsUsage ? all : all.filter { $0 != .accountUsage }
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

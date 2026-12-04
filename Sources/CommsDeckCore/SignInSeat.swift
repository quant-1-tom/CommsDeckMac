//
//  SignInSeat.swift
//  CommsDeckCore
//
//  A seat that can be connected from Accounts and does not answer notes.
//  Vibe, Gravity, and Devin use this until a turn runner exists for them.
//  `hasWork` stays false, so notes waiting for the seat are left where they are.
//

import Foundation

public struct SignInSeatDispatcher: SeatTurnDispatcher, Sendable {

    public let seatID: String

    public init(seatID: String) {
        self.seatID = seatID
    }

    public func hasWork() -> Bool { false }

    public func currentBriefing() -> String { "" }

    public func processInbox(onProgress: ((GrokTurnProgress) -> Void)?) -> DispatchOutcome {
        _ = onProgress
        return .nothingToDo(heldPrivate: 0)
    }
}

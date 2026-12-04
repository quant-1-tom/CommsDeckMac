//
//  AccountUsage.swift
//  CommsDeckCore
//
//  How much of each agent account's plan is left, for the usage panel on the Warp Core.
//  Each agent reports it its own way; a source per agent turns that into an `AccountUsage`.
//  Reading usage never runs a model turn.
//

import Foundation

/// One limit window of a plan, such as the 5-hour or the weekly window.
public struct UsageWindow: Codable, Equatable, Sendable {
    /// What the window is, in words: "5 hours", "Weekly".
    public var label: String
    /// 0...100, as the account reports it.
    public var usedPercent: Double
    /// When the window starts over, if known.
    public var resetsAt: Date?

    public init(label: String, usedPercent: Double, resetsAt: Date?) {
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    /// 0...100.
    public var remainingPercent: Double { min(max(100 - usedPercent, 0), 100) }

    /// A label for a window of this many minutes: 300 is "5 hours", 10080 is "Weekly".
    public static func label(minutes: Int) -> String {
        switch minutes {
        case 10_080: return "Weekly"
        case 1_440: return "Daily"
        case 43_200...44_640: return "Monthly"
        case let m where m % 1_440 == 0: return "\(m / 1_440) days"
        case let m where m % 60 == 0: return m == 60 ? "1 hour" : "\(m / 60) hours"
        default: return "\(minutes) minutes"
        }
    }
}

/// One account's usage at one moment.
public struct AccountUsage: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Windows are filled in.
        case ok
        /// The agent is installed but not signed in.
        case signedOut
        /// The agent does not report plan usage (or not for this kind of sign-in).
        case unsupported
        /// It should, but reading it failed this time; `detail` says why.
        case failed
        /// The agent's command-line tool is not installed.
        case notInstalled
    }

    public var seat: String
    public var state: State
    /// The plan name, when the account reports it ("Premium", "Pro").
    public var plan: String?
    /// Most constraining first is not required; the panel shows them in this order.
    public var windows: [UsageWindow]
    /// One extra line for the panel, such as pay-as-you-go spend, or why there is nothing to show.
    public var detail: String?
    public var fetched: Date

    public init(seat: String, state: State, plan: String? = nil, windows: [UsageWindow] = [], detail: String? = nil, fetched: Date = Date()) {
        self.seat = seat
        self.state = state
        self.plan = plan
        self.windows = windows
        self.detail = detail
        self.fetched = fetched
    }

    /// The least remaining across the windows, for a one-number summary. Nil without windows.
    public var lowestRemainingPercent: Double? {
        windows.map(\.remainingPercent).min()
    }
}

/// Reads one agent's account usage. Blocking; call it off the main thread.
public protocol AccountUsageSource: Sendable {
    var seat: String { get }
    func fetch(now: Date) -> AccountUsage
}

//
//  CapabilityConsole.swift
//  CommsDeckCore
//
//  A read-only capability and usage console over the `AccountUsage` the deck already
//  stores (`DeckViewModel.accountUsage`). One card per provider: its auth state, every
//  quota window the stored reading holds, and when the reading was taken.
//
//  The console never invents numbers: a quota the stored usage does not report is the
//  word "Unknown", never zero. Role, scope, inherited limit, and blocked permission are
//  "Unknown" too, unless the stored usage carries them (it currently does not).
//  The console reads only; nothing here can change or raise a limit.
//

import Foundation

public struct CapabilityConsole: Equatable, Sendable {
    /// The word shown for any value the stored usage does not report.
    public static let unknownWord = "Unknown"

    public struct Card: Equatable, Sendable {
        public struct Quota: Equatable, Sendable {
            /// What the window is, in words: "Weekly", "5 hours", or "Quota" when the
            /// stored usage names no window.
            public var label: String
            /// "37% left", or nil when the stored usage reports no quota for this window.
            public var remaining: String?
            /// When the window starts over, or nil when the stored usage does not say.
            public var resetsAt: Date?

            public init(label: String, remaining: String?, resetsAt: Date?) {
                self.label = label
                self.remaining = remaining
                self.resetsAt = resetsAt
            }

            /// The remaining text to show; "Unknown" when the stored usage is silent.
            public var remainingText: String { remaining ?? CapabilityConsole.unknownWord }
        }

        public var seat: String
        /// The auth state in words: "Signed in", "Signed out", "Not installed", and so on.
        public var authState: String
        /// The plan name, when the stored usage reports one.
        public var plan: String?
        /// One row per quota window; a single Unknown row when none is reported.
        public var quotas: [Quota]
        /// The extra line the stored usage carries, if any (pay-as-you-go spend, a failure reason).
        public var detail: String?
        /// The agent's role, or nil when the stored usage does not say.
        public var role: String?
        /// The credential scope, or nil when the stored usage does not say.
        public var scope: String?
        /// Any limit inherited from a team or parent plan, or nil when the stored usage does not say.
        public var inheritedLimit: String?
        /// A permission the account is blocked from, or nil when the stored usage does not say.
        public var blockedPermission: String?
        /// When the stored reading was taken.
        public var readAt: Date

        public init(seat: String, authState: String, plan: String?, quotas: [Quota], detail: String?,
                    role: String?, scope: String?, inheritedLimit: String?, blockedPermission: String?, readAt: Date) {
            self.seat = seat
            self.authState = authState
            self.plan = plan
            self.quotas = quotas
            self.detail = detail
            self.role = role
            self.scope = scope
            self.inheritedLimit = inheritedLimit
            self.blockedPermission = blockedPermission
            self.readAt = readAt
        }

        public var roleText: String { role ?? CapabilityConsole.unknownWord }
        public var scopeText: String { scope ?? CapabilityConsole.unknownWord }
        public var inheritedLimitText: String { inheritedLimit ?? CapabilityConsole.unknownWord }
        public var blockedPermissionText: String { blockedPermission ?? CapabilityConsole.unknownWord }
    }

    /// One card per provider, in the order the deck's seats are presented.
    public var cards: [Card]

    public init(cards: [Card]) {
        self.cards = cards
    }

    /// Builds the console from the usage the deck already stores. Pure.
    public static func make(from usages: [AccountUsage], now: Date = Date()) -> CapabilityConsole {
        CapabilityConsole(cards: usages.map { makeCard(from: $0) })
    }

    static func makeCard(from usage: AccountUsage) -> Card {
        let quotas: [Card.Quota]
        if usage.windows.isEmpty {
            // The stored usage names no window at all, so its quota is Unknown, not zero.
            quotas = [Card.Quota(label: "Quota", remaining: nil, resetsAt: nil)]
        } else {
            quotas = usage.windows.map { window in
                let remaining: String?
                if window.usedPercent.isFinite, (0...100).contains(window.usedPercent) {
                    remaining = "\(Int(window.remainingPercent.rounded()))% left"
                } else {
                    // A number the account should not have reported counts as Unknown.
                    remaining = nil
                }
                return Card.Quota(label: window.label, remaining: remaining, resetsAt: window.resetsAt)
            }
        }
        return Card(seat: usage.seat,
                    authState: authStateText(for: usage.state),
                    plan: usage.plan,
                    quotas: quotas,
                    detail: usage.detail,
                    role: nil, scope: nil, inheritedLimit: nil, blockedPermission: nil,
                    readAt: usage.fetched)
    }

    static func authStateText(for state: AccountUsage.State) -> String {
        switch state {
        case .ok: return "Signed in"
        case .signedOut: return "Signed out"
        case .unsupported: return "No plan usage reported"
        case .failed: return "Read failed"
        case .notInstalled: return "Not installed"
        }
    }
}

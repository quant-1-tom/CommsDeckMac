//
//  QuotaSelectorExplanation.swift
//  CommsDeckCore
//
//  A read-only explanation of the quota selector's existing decision.
//  Eligible seats, excluded seats, and the reason are the selector's own
//  text, produced only when a stored usage snapshot is on hand. The quota
//  window is that same text for the recommended seat's tightest window.
//
//  Live dispatch, reserved capacity, and a policy override are separate.
//  They stay the word "Unknown" unless a stored value is passed in. This
//  type never copies the selector's recommendation into the live dispatch,
//  and it never writes a seat, a limit, or a budget.
//

import Foundation

/// What Accounts shows about the quota selector, separate from live dispatch.
public struct QuotaSelectorExplanation: Equatable, Sendable {

    /// The word shown when a value is not stored.
    public static let unknownWord = "Unknown"

    /// Heading for the selector reading. Distinct from `liveDispatchLabel`.
    public static let recommendationLabel = "Quota-selector recommendation"

    /// Heading for a stored dispatch. Never filled from a fresh selector pass.
    public static let liveDispatchLabel = "Live dispatch"

    /// One ranked or excluded seat, in the selector's own words.
    public struct Line: Equatable, Sendable {
        public var seat: String
        public var note: String

        public init(seat: String, note: String) {
            self.seat = seat
            self.note = note
        }
    }

    /// The selector's reading of a stored usage snapshot.
    public struct Recommendation: Equatable, Sendable {
        /// Eligible seats, best first. The note is `OrbitalChoiceSelector`'s own.
        public var eligible: [Line]
        /// Seats the selector left out, with its own reason.
        public var excluded: [Line]
        /// The selector's reason sentence.
        public var reason: String
        /// The recommended seat's selector note when it names a window; otherwise Unknown.
        public var quotaWindow: String
        /// The seat the selector recommended, or nil when none is eligible.
        public var recommended: String?

        public init(eligible: [Line], excluded: [Line], reason: String, quotaWindow: String, recommended: String?) {
            self.eligible = eligible
            self.excluded = excluded
            self.reason = reason
            self.quotaWindow = quotaWindow
            self.recommended = recommended
        }
    }

    /// Nil when no stored usage snapshot can produce a selector reading.
    public var recommendation: Recommendation?
    /// A stored live decision, or `unknownWord`.
    public var liveDispatch: String
    /// Stored reserved capacity, or `unknownWord`.
    public var reservedCapacity: String
    /// A stored policy override, shown as words only. It is not applied.
    public var policyOverride: String

    public init(recommendation: Recommendation?, liveDispatch: String, reservedCapacity: String, policyOverride: String) {
        self.recommendation = recommendation
        self.liveDispatch = liveDispatch
        self.reservedCapacity = reservedCapacity
        self.policyOverride = policyOverride
    }

    /// The selector's reason, or Unknown when no snapshot produced one.
    public var reasonText: String { recommendation?.reason ?? Self.unknownWord }

    /// The selector's quota-window note, or Unknown when it did not name one.
    public var quotaWindowText: String { recommendation?.quotaWindow ?? Self.unknownWord }

    /// Eligible seats as `seat — note`, or Unknown when no snapshot produced them.
    /// Empty when the selector ran and named nobody.
    public var eligibleText: String { listText(recommendation?.eligible) }

    /// Excluded seats as `seat — note`, or Unknown when no snapshot produced them.
    public var excludedText: String { listText(recommendation?.excluded) }

    /// Builds the explanation. `snapshot` is the stored usage. Candidate usage is
    /// replaced from that snapshot, so an in-memory reading cannot stand in for it.
    /// An empty snapshot produces no recommendation. The three stored strings are
    /// the only source of live dispatch, reserved capacity, and policy override.
    public static func make(
        snapshot: [AccountUsage],
        candidates: [OrbitalChoiceCandidate],
        ownerOrder: [String] = [],
        now: Date = Date(),
        storedLiveDecision: String? = nil,
        storedReservedCapacity: String? = nil,
        storedPolicyOverride: String? = nil
    ) -> QuotaSelectorExplanation {
        let live = present(storedLiveDecision)
        let reserved = present(storedReservedCapacity)
        let policy = present(storedPolicyOverride)
        guard !snapshot.isEmpty else {
            return QuotaSelectorExplanation(
                recommendation: nil,
                liveDispatch: live,
                reservedCapacity: reserved,
                policyOverride: policy
            )
        }

        var usageBySeat: [String: AccountUsage] = [:]
        for usage in snapshot {
            usageBySeat[usage.seat] = usage
        }
        let bound = candidates.map { candidate in
            OrbitalChoiceCandidate(
                seat: candidate.seat,
                registered: candidate.registered,
                policy: candidate.policy,
                usage: usageBySeat[candidate.seat]
            )
        }
        let choice = OrbitalChoiceSelector.choose(candidates: bound, ownerOrder: ownerOrder, now: now)
        let window = quotaWindow(in: choice)
        return QuotaSelectorExplanation(
            recommendation: Recommendation(
                eligible: choice.ranking.map { Line(seat: $0.seat, note: $0.note) },
                excluded: choice.excluded.map { Line(seat: $0.seat, note: $0.note) },
                reason: choice.reason,
                quotaWindow: window,
                recommended: choice.recommended
            ),
            liveDispatch: live,
            reservedCapacity: reserved,
            policyOverride: policy
        )
    }

    /// Reads the stored usage snapshot, tool switches, and owner order under `root`
    /// and explains the selector's decision for `kinds`. Kinds are treated as
    /// registered, the same fallback `--choose-orbital` uses when the live hub
    /// does not pass its executors. Nothing is written.
    public static func load(
        root: URL,
        now: Date = Date(),
        kinds: [String] = Subagents.kinds,
        storedLiveDecision: String? = nil,
        storedReservedCapacity: String? = nil,
        storedPolicyOverride: String? = nil
    ) -> QuotaSelectorExplanation {
        let snapshot = AccountUsageStore(root: root).load()
        let tools = AgentToolStore(root: root)
        let usageBySeat = Dictionary(snapshot.map { ($0.seat, $0) }, uniquingKeysWith: { _, latest in latest })
        let candidates = kinds.map { seat in
            OrbitalChoiceCandidate(
                seat: seat,
                registered: true,
                policy: tools.load(seat: seat),
                usage: usageBySeat[seat]
            )
        }
        return make(
            snapshot: snapshot,
            candidates: candidates,
            ownerOrder: AgentOrderStore(root: root).load(),
            now: now,
            storedLiveDecision: storedLiveDecision,
            storedReservedCapacity: storedReservedCapacity,
            storedPolicyOverride: storedPolicyOverride
        )
    }

    /// The recommended seat's own selector note, when that note names the window
    /// the selector ranked on. Any other note is Unknown, not a made-up window.
    private static func quotaWindow(in choice: OrbitalChoice) -> String {
        guard let seat = choice.recommended,
              let line = choice.ranking.first(where: { $0.seat == seat }),
              line.note.contains("tightest window (") else {
            return unknownWord
        }
        return line.note
    }

    private static func present(_ stored: String?) -> String {
        guard let stored = stored?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty else {
            return unknownWord
        }
        return stored
    }

    private func listText(_ lines: [Line]?) -> String {
        guard let lines else { return Self.unknownWord }
        return lines.map { "\($0.seat) — \($0.note)" }.joined(separator: "\n")
    }
}

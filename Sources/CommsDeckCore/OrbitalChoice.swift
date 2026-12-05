//
//  OrbitalChoice.swift
//  CommsDeckCore
//
//  A deterministic local choice of one orbital seat, with zero model calls.
//
//  The pilot otherwise spends a model turn picking who to hand a task to. This
//  command works the choice out from local files instead:
//
//    - Candidates come from the seats that can actually work as orbitals (the
//      hub's registered executors, passed in; never the hard-coded kinds list,
//      which over-reports executor-less seats such as `gravity`).
//    - A candidate is eligible when it is registered and its Sub-agents switch
//      is on — the same two gates `Subagents.turnSetup` applies per launch.
//    - Eligible seats rank by fresh quota data from `config/account-usage.json`
//      (most remaining plan first). Seats without fresh data keep their unknown
//      usage — stale, failed or missing entries never boost or sink a seat.
//    - Ties, and the whole order when nothing has fresh data, follow the
//      owner's saved order (`config/agent-order.json`), then catalog order.
//      Explicit owner choices therefore always decide between equals.
//
//  Usage:
//
//    CommsDeck --choose-orbital [--root <folder>] [--kinds codex,claude,...] [--json]
//
//  Exits 0 when a seat is recommended, 1 when none is eligible.
//

import Foundation

/// One seat's inputs to the choice.
public struct OrbitalChoiceCandidate: Sendable {
    /// Seat identifier, for example "codex".
    public var seat: String
    /// True when an executor is registered for the seat on this Mac.
    public var registered: Bool
    /// The seat's saved tool policy; nil when nothing is saved (all switches off).
    public var policy: AgentToolPolicy?
    /// The last account usage the app read, or nil when nothing is known.
    public var usage: AccountUsage?

    public init(seat: String, registered: Bool, policy: AgentToolPolicy? = nil, usage: AccountUsage? = nil) {
        self.seat = seat
        self.registered = registered
        self.policy = policy
        self.usage = usage
    }
}

/// What the choice decided, with the reason and the full order for the report.
public struct OrbitalChoice: Equatable, Sendable {
    /// How one ranked or excluded seat reads, in plain words.
    public struct Line: Equatable, Sendable {
        public var seat: String
        public var note: String

        public init(seat: String, note: String) {
            self.seat = seat
            self.note = note
        }
    }

    /// The recommended seat, or nil when nothing is eligible.
    public var recommended: String?
    /// Why that seat, in one sentence.
    public var reason: String
    /// Every eligible seat, best first.
    public var ranking: [Line]
    /// Seats left out, with why.
    public var excluded: [Line]
}

public enum OrbitalChoiceSelector {

    private typealias Line = OrbitalChoice.Line

    /// How long a quota reading stays fresh. A reading older than this is
    /// treated as unknown usage, the same as a missing entry.
    public static let freshnessLimit: TimeInterval = 24 * 3_600

    /// True when `usage` carries numbers young enough to rank by.
    public static func isFresh(_ usage: AccountUsage, now: Date) -> Bool {
        usage.state == .ok
            && !usage.windows.isEmpty
            && now.timeIntervalSince(usage.fetched) <= freshnessLimit
    }

    /// The choice for `candidates`, best seat first. Pure: every input is given,
    /// nothing is read from disk, and no model is called.
    ///
    /// - Parameters:
    ///   - candidates: One entry per seat that could take the work.
    ///   - ownerOrder: The owner's saved order (`AgentOrderStore.load()`).
    ///   - now: The moment the freshness of quota data is judged at.
    public static func choose(
        candidates: [OrbitalChoiceCandidate],
        ownerOrder: [String] = [],
        now: Date = Date()
    ) -> OrbitalChoice {
        var ranking: [Line] = []
        var excluded: [Line] = []
        var eligible: [OrbitalChoiceCandidate] = []

        for candidate in candidates {
            guard candidate.registered else {
                excluded.append(Line(seat: candidate.seat, note: "no executor registered on this Mac"))
                continue
            }
            guard candidate.policy?.isEnabled(.subagents) == true else {
                excluded.append(Line(seat: candidate.seat, note: "Sub-agents switch is off"))
                continue
            }
            eligible.append(candidate)
        }

        // Quota tiers, best first: fresh numbers, unknown usage, usage that says
        // the account cannot serve work right now. Unknown usage is kept unknown:
        // it neither boosts nor sinks a seat within its tier.
        func tier(_ candidate: OrbitalChoiceCandidate) -> Int {
            guard let usage = candidate.usage else { return 1 }
            switch usage.state {
            case .ok:
                if isFresh(usage, now: now) { return 0 }
                if !usage.windows.isEmpty && now.timeIntervalSince(usage.fetched) < 0 {
                    // A reading stamped in the near future is a clock skew, not a
                    // reason to trust or distrust it; treat it as unknown.
                    return 1
                }
                return 1
            case .unsupported, .failed:
                return 1
            case .signedOut, .notInstalled:
                return 2
            }
        }

        // Owner order: the saved ids first, then the rest in catalog order.
        let ownerFirst = AgentOrder.applying(
            eligible.map(\.seat),
            preferred: ownerOrder
        )
        let ownerIndex = Dictionary(uniqueKeysWithValues: ownerFirst.enumerated().map { ($1, $0) })

        let ordered = eligible.sorted { lhs, rhs in
            let (leftTier, rightTier) = (tier(lhs), tier(rhs))
            if leftTier != rightTier { return leftTier < rightTier }
            if leftTier == 0,
               let left = lhs.usage?.lowestRemainingPercent,
               let right = rhs.usage?.lowestRemainingPercent,
               left != right {
                return left > right
            }
            let (leftRank, rightRank) = (ownerIndex[lhs.seat] ?? Int.max, ownerIndex[rhs.seat] ?? Int.max)
            if leftRank != rightRank { return leftRank < rightRank }
            return lhs.seat < rhs.seat
        }

        for candidate in ordered {
            ranking.append(Line(seat: candidate.seat, note: note(for: candidate, now: now)))
        }

        guard let first = ordered.first else {
            return OrbitalChoice(
                recommended: nil,
                reason: "No seat is available as an orbital: every candidate is unregistered or has the Sub-agents switch off.",
                ranking: [],
                excluded: excluded
            )
        }

        var why = reason(for: first, now: now)
        if ordered.count > 1 {
            why += " Ahead: " + ordered.dropFirst().prefix(3).map {
                "\(Seats.descriptor(for: $0.seat).displayName) (\(note(for: $0, now: now)))"
            }.joined(separator: ", ") + "."
        }
        return OrbitalChoice(recommended: first.seat, reason: why, ranking: ranking, excluded: excluded)
    }

    /// The one-line reason a seat sits where it does.
    static func note(for candidate: OrbitalChoiceCandidate, now: Date) -> String {
        guard let usage = candidate.usage else { return "usage unknown" }
        switch usage.state {
        case .ok where isFresh(usage, now: now):
            guard let window = usage.windows.min(by: { $0.remainingPercent < $1.remainingPercent }) else {
                return "usage unknown"
            }
            let plan = usage.plan.map { " on \($0)" } ?? ""
            return "\(Int(window.remainingPercent.rounded()))% left in the tightest window (\(window.label))\(plan)"
        case .ok:
            return "usage unknown (last read too long ago)"
        case .unsupported:
            return "does not report plan usage"
        case .failed:
            return "usage read failed last time"
        case .signedOut:
            return "account signed out"
        case .notInstalled:
            return "command-line tool not installed"
        default:
            return "usage unknown"
        }
    }

    /// Why the top seat is recommended.
    static func reason(for candidate: OrbitalChoiceCandidate, now: Date) -> String {
        let name = Seats.descriptor(for: candidate.seat).displayName
        let fresh = candidate.usage.map { isFresh($0, now: now) } ?? false
        if fresh, let usage = candidate.usage,
           let window = usage.windows.min(by: { $0.remainingPercent < $1.remainingPercent }) {
            let age = max(0, Int(now.timeIntervalSince(usage.fetched) / 3_600))
            let ageText = age == 0 ? "just now" : "read \(age)h ago"
            return "\(name): \(Int(window.remainingPercent.rounded()))% left in the tightest window (\(window.label)), the most of any eligible seat (\(ageText))."
        }
        if candidate.usage == nil {
            return "\(name): no seat has fresh usage data, and it comes first in the owner's saved order."
        }
        return "\(name): no seat has fresh usage data, and it comes first in the owner's saved order (\(note(for: candidate, now: now)))."
    }
}

// MARK: - Command entry point

/// The `--choose-orbital` command: reads the local files and prints the choice.
/// Zero model calls; it never starts anything.
public enum OrbitalChoiceCommand {

    public enum Outcome: Equatable, Sendable {
        /// A seat was recommended; the report was printed.
        case recommended(OrbitalChoice)
        /// No seat was eligible; the report was printed and the process should exit 1.
        case none(OrbitalChoice)

        /// True when a seat was recommended.
        public var choiceRecommended: Bool {
            if case .recommended = self { return true }
            return false
        }
    }

    /// Runs the command. `arguments` excludes the program name and the
    /// `--choose-orbital` flag itself. `now` is injectable for checks.
    public static func run(
        _ arguments: [String] = [],
        now: Date = Date()
    ) -> Outcome {
        var root = Mailbox.defaultRoot()
        // The hub's registered executors are authoritative; callers running the
        // live deck should pass them with `--kinds`. Without it the command falls
        // back to the same hard-coded list the hub itself falls back to.
        var kinds = Subagents.kinds
        var asJSON = false

        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--root" where index + 1 < arguments.count:
                index += 1
                root = URL(fileURLWithPath: arguments[index], isDirectory: true)
            case "--kinds" where index + 1 < arguments.count:
                index += 1
                kinds = AgentOrder.normalized(arguments[index].split(separator: ",").map(String.init))
            case "--json":
                asJSON = true
            default:
                break
            }
            index += 1
        }

        let usageByID = Dictionary(
            uniqueKeysWithValues: AccountUsageStore(root: root).load().map { ($0.seat, $0) }
        )
        let tools = AgentToolStore(root: root)
        let candidates = kinds.map { seat in
            OrbitalChoiceCandidate(
                seat: seat,
                registered: true, // `--kinds` names the seats with registered executors.
                policy: tools.load(seat: seat),
                usage: usageByID[seat]
            )
        }
        let choice = OrbitalChoiceSelector.choose(
            candidates: candidates,
            ownerOrder: AgentOrderStore(root: root).load(),
            now: now
        )

        guard asJSON else {
            print(text(choice))
            return choice.recommended == nil ? .none(choice) : .recommended(choice)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(JSONChoice(choice)) {
            print(String(decoding: data, as: UTF8.self))
        }
        return choice.recommended == nil ? .none(choice) : .recommended(choice)
    }

    /// The plain-text report.
    public static func text(_ choice: OrbitalChoice) -> String {
        var lines: [String] = []
        if let seat = choice.recommended {
            lines.append("Recommended orbital: \(seat)")
            lines.append("Reason: \(choice.reason)")
        } else {
            lines.append("No orbital available.")
            lines.append("Reason: \(choice.reason)")
        }
        if !choice.ranking.isEmpty {
            lines.append("Ranking:")
            for (position, line) in choice.ranking.enumerated() {
                lines.append("\(position + 1). \(line.seat) — \(line.note)")
            }
        }
        if !choice.excluded.isEmpty {
            lines.append("Excluded:")
            for line in choice.excluded {
                lines.append("- \(line.seat) — \(line.note)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The JSON report shape.
    private struct JSONChoice: Encodable {
        struct Line: Encodable {
            var seat: String
            var note: String
        }
        var recommended: String?
        var reason: String
        var ranking: [Line]
        var excluded: [Line]

        init(_ choice: OrbitalChoice) {
            recommended = choice.recommended
            reason = choice.reason
            ranking = choice.ranking.map { Line(seat: $0.seat, note: $0.note) }
            excluded = choice.excluded.map { Line(seat: $0.seat, note: $0.note) }
        }
    }
}

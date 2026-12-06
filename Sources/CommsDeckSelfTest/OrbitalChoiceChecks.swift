//
//  OrbitalChoiceChecks.swift
//  CommsDeckSelfTest
//
//  Worked examples for the deterministic orbital-choice command. Every example
//  runs on fixture files in a temporary root, with a fixed clock, so the choice
//  is reproducible. Zero model calls: the selector is pure code.
//

import CommsDeckCore
import Foundation

private let choiceNow = Date(timeIntervalSince1970: 1_796_371_200) // 2026-12-05T12:00:00Z

private func fixtureRoot() -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("orbital-choice-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func writeUsage(_ root: URL, _ usage: AccountUsage) {
    let store = AccountUsageStore(root: root)
    var existing = store.load().filter { $0.seat != usage.seat }
    existing.append(usage)
    try? store.save(existing)
}

private func writePolicy(_ root: URL, seat: String, subagents: Bool) throws {
    let store = AgentToolStore(root: root)
    var policy = AgentToolPolicy.allOff
    policy.set(AgentCapability.subagents, to: subagents)
    try store.save(policy, seat: seat)
}

private func writeOwnerOrder(_ root: URL, _ ids: [String]) throws {
    try FileManager.default.createDirectory(
        at: root.appendingPathComponent("config", isDirectory: true), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(AgentOrderList(ids: ids))
        .write(to: root.appendingPathComponent("config/agent-order.json"), options: .atomic)
}

/// Codex's Sub-agents switch on, everything else off.
private let onPolicy = AgentToolPolicy(enabled: [.subagents])

let orbitalChoiceChecks: [Check] = [
    Check(name: "orbital choice: fresh quota data ranks the seat with the most plan left first") {
        let root = fixtureRoot()
        // Codex has 45% left, Claude 80% left, both read an hour ago.
        writeUsage(root, AccountUsage(
            seat: "codex", state: .ok, plan: "Pro",
            windows: [UsageWindow(label: "5 hours", usedPercent: 55, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-3_600)))
        writeUsage(root, AccountUsage(
            seat: "claude", state: .ok, plan: "Max",
            windows: [UsageWindow(label: "Weekly", usedPercent: 20, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-3_600)))
        let choice = OrbitalChoiceSelector.choose(
            candidates: [
                OrbitalChoiceCandidate(seat: "codex", registered: true, policy: onPolicy, usage: AccountUsageStore(root: root).load().first { $0.seat == "codex" }),
                OrbitalChoiceCandidate(seat: "claude", registered: true, policy: onPolicy, usage: AccountUsageStore(root: root).load().first { $0.seat == "claude" }),
            ],
            ownerOrder: ["codex", "claude"],
            now: choiceNow)
        try expectEqual(choice.recommended, "claude", "most remaining plan wins")
        try expect(choice.reason.contains("80% left"), "reason quotes the number: \(choice.reason)")
        try expect(choice.reason.contains("Weekly"), "reason names the window: \(choice.reason)")
        try expectEqual(choice.ranking.map(\.seat), ["claude", "codex"], "full ranking")
    },

    Check(name: "orbital choice: stale quota data is not ranked; the seat drops to the unknown tier") {
        let root = fixtureRoot()
        // Codex looks almost untouched but the reading is 30 hours old; Claude's is fresh.
        writeUsage(root, AccountUsage(
            seat: "codex", state: .ok,
            windows: [UsageWindow(label: "Weekly", usedPercent: 1, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-30 * 3_600)))
        writeUsage(root, AccountUsage(
            seat: "claude", state: .ok,
            windows: [UsageWindow(label: "5 hours", usedPercent: 60, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-1_800)))
        let codex = AccountUsageStore(root: root).load().first { $0.seat == "codex" }
        let claude = AccountUsageStore(root: root).load().first { $0.seat == "claude" }
        try expect(!OrbitalChoiceSelector.isFresh(codex!, now: choiceNow), "30h-old reading is stale")
        try expect(OrbitalChoiceSelector.isFresh(claude!, now: choiceNow), "30min-old reading is fresh")
        let choice = OrbitalChoiceSelector.choose(
            candidates: [
                OrbitalChoiceCandidate(seat: "codex", registered: true, policy: onPolicy, usage: codex),
                OrbitalChoiceCandidate(seat: "claude", registered: true, policy: onPolicy, usage: claude),
            ],
            now: choiceNow)
        try expectEqual(choice.recommended, "claude", "fresh data beats a stale near-empty plan")
        try expectEqual(choice.ranking.map(\.seat), ["claude", "codex"], "stale seat after fresh ones")
        try expect(choice.ranking.last?.note.contains("usage unknown") == true, "stale seat reads as unknown: \(choice.ranking.last?.note ?? "")")
    },

    Check(name: "orbital choice: unavailable and unregistered agents are excluded with a reason") {
        let root = fixtureRoot()
        writeUsage(root, AccountUsage(
            seat: "grok", state: .ok,
            windows: [UsageWindow(label: "Weekly", usedPercent: 0, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-600)))
        let grok = AccountUsageStore(root: root).load().first { $0.seat == "grok" }
        let choice = OrbitalChoiceSelector.choose(
            candidates: [
                // Grok has the best quota but no executor registered on this Mac.
                OrbitalChoiceCandidate(seat: "grok", registered: false, policy: onPolicy, usage: grok),
                // Devin is registered but its Sub-agents switch is off.
                OrbitalChoiceCandidate(seat: "devin", registered: true, policy: AgentToolPolicy.allOff, usage: nil),
                OrbitalChoiceCandidate(seat: "codex", registered: true, policy: onPolicy, usage: nil),
            ],
            now: choiceNow)
        try expectEqual(choice.recommended, "codex", "only eligible seat wins")
        try expectEqual(choice.excluded.map(\.seat), ["grok", "devin"], "excluded, best quota first")
        try expect(choice.excluded[0].note.contains("no executor registered"), "grok's reason")
        try expect(choice.excluded[1].note.contains("Sub-agents switch is off"), "devin's reason")
    },

    Check(name: "orbital choice: unknown usage is preserved, not penalised, and the owner's order decides ties") {
        let root = fixtureRoot()
        try writeOwnerOrder(root, ["vibe", "codex", "claude"])
        // No usage file at all: every seat's usage is unknown.
        let choice = OrbitalChoiceSelector.choose(
            candidates: [
                OrbitalChoiceCandidate(seat: "codex", registered: true, policy: onPolicy, usage: nil),
                OrbitalChoiceCandidate(seat: "claude", registered: true, policy: onPolicy, usage: nil),
                OrbitalChoiceCandidate(seat: "vibe", registered: true, policy: onPolicy, usage: nil),
            ],
            ownerOrder: AgentOrderStore(root: root).load(),
            now: choiceNow)
        try expectEqual(choice.recommended, "vibe", "owner's saved order breaks the all-unknown tie")
        try expectEqual(choice.ranking.map(\.seat), ["vibe", "codex", "claude"], "owner order, then catalog order")
        try expect(choice.ranking.allSatisfy { $0.note == "usage unknown" }, "every seat reads as unknown")
        try expect(choice.reason.contains("owner's saved order"), "reason credits the owner's choice")
    },

    Check(name: "orbital choice: failed, signed-out and unsupported usage stay out of the fresh tier") {
        let root = fixtureRoot()
        for (seat, state): (String, AccountUsage.State) in [("codex", .failed), ("claude", .signedOut), ("grok", .notInstalled), ("vibe", .unsupported)] {
            writeUsage(root, AccountUsage(seat: seat, state: state, fetched: choiceNow.addingTimeInterval(-600)))
        }
        let loaded = AccountUsageStore(root: root).load()
        let choice = OrbitalChoiceSelector.choose(
            candidates: loaded.map { OrbitalChoiceCandidate(seat: $0.seat, registered: true, policy: onPolicy, usage: $0) },
            ownerOrder: [],
            now: choiceNow)
        try expectEqual(choice.ranking.map(\.seat), ["codex", "vibe", "claude", "grok"], "unknown-usage states before account problems, owner order inside a tier")
        try expect(choice.ranking[0].note.contains("usage read failed"), "failed note")
        try expect(choice.ranking[1].note.contains("does not report plan usage"), "unsupported note")
        try expect(choice.ranking[3].note.contains("not installed"), "notInstalled note")
    },

    Check(name: "orbital choice: no eligible seat returns no recommendation, exit-worthy") {
        let choice = OrbitalChoiceSelector.choose(
            candidates: [
                OrbitalChoiceCandidate(seat: "devin", registered: false, policy: AgentToolPolicy.allOff, usage: nil),
            ],
            now: choiceNow)
        try expectEqual(choice.recommended, nil as String?, "nothing recommended")
        try expect(choice.reason.contains("No seat is available"), "reason says why: \(choice.reason)")
        try expectEqual(choice.excluded.count, 1, "devin excluded once")
    },

    Check(name: "orbital choice: the command reads the fixture root and prints the report") {
        let root = fixtureRoot()
        try writePolicy(root, seat: "codex", subagents: true)
        try writePolicy(root, seat: "claude", subagents: true)
        try writeOwnerOrder(root, ["claude", "codex"])
        writeUsage(root, AccountUsage(
            seat: "codex", state: .ok, plan: "Pro",
            windows: [UsageWindow(label: "Weekly", usedPercent: 10, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-600)))
        let textOutcome = OrbitalChoiceCommand.run(
            ["--root", root.path, "--kinds", "codex,claude,devin"], now: choiceNow)
        guard case .recommended(let choice) = textOutcome else {
            throw CheckFailure(message: "expected a recommendation, got \(textOutcome)")
        }
        try expectEqual(choice.recommended, "codex", "fresh data beats owner order here")
        try expectEqual(choice.excluded.map(\.seat), ["devin"], "devin is not in --kinds")
        try expect(choice.reason.contains("90% left"), "reason quotes remaining: \(choice.reason)")

        let jsonOutcome = OrbitalChoiceCommand.run(
            ["--root", root.path, "--kinds", "codex,claude", "--json"], now: choiceNow)
        guard case .recommended = jsonOutcome else {
            throw CheckFailure(message: "expected a JSON recommendation, got \(jsonOutcome)")
        }

        // Nothing eligible: the command reports none.
        let empty = OrbitalChoiceCommand.run(["--root", root.path, "--kinds", "devin"], now: choiceNow)
        try expect(!empty.choiceRecommended, "devin alone has its switch off")
    },

    Check(name: "quota explanation: a stored snapshot keeps the selector's eligible, excluded, and reason text") {
        let claude = AccountUsage(
            seat: "claude", state: .ok, plan: "Max",
            windows: [UsageWindow(label: "Weekly", usedPercent: 20, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-3_600))
        let codex = AccountUsage(
            seat: "codex", state: .ok, plan: "Pro",
            windows: [UsageWindow(label: "5 hours", usedPercent: 55, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-3_600))
        let snapshot = [claude, codex]
        let candidates = [
            OrbitalChoiceCandidate(seat: "codex", registered: true, policy: onPolicy, usage: nil),
            OrbitalChoiceCandidate(seat: "claude", registered: true, policy: onPolicy, usage: nil),
            OrbitalChoiceCandidate(seat: "devin", registered: true, policy: AgentToolPolicy.allOff, usage: nil),
        ]
        let explanation = QuotaSelectorExplanation.make(
            snapshot: snapshot, candidates: candidates, ownerOrder: ["codex", "claude"], now: choiceNow)
        let bound = candidates.map { candidate in
            OrbitalChoiceCandidate(
                seat: candidate.seat, registered: candidate.registered, policy: candidate.policy,
                usage: snapshot.first { $0.seat == candidate.seat })
        }
        let choice = OrbitalChoiceSelector.choose(
            candidates: bound, ownerOrder: ["codex", "claude"], now: choiceNow)
        try expectEqual(explanation.recommendation?.reason, choice.reason, "reason is the selector's own sentence")
        try expectEqual(explanation.reasonText, choice.reason, "reason text matches")
        try expectEqual(explanation.recommendation?.eligible.map(\.seat), choice.ranking.map(\.seat), "eligible order is the selector ranking")
        try expectEqual(explanation.recommendation?.eligible.map(\.note), choice.ranking.map(\.note), "eligible notes are the selector's own")
        try expectEqual(explanation.eligibleText, choice.ranking.map { "\($0.seat) — \($0.note)" }.joined(separator: "\n"), "eligible text keeps the selector lines")
        try expectEqual(explanation.recommendation?.excluded.map(\.note), choice.excluded.map(\.note), "excluded notes are the selector's own")
        try expect(explanation.excludedText.contains("Sub-agents switch is off"), "devin keeps the selector's exclusion: \(explanation.excludedText)")
        try expectEqual(explanation.quotaWindowText, choice.ranking.first?.note ?? "", "quota window is the recommended seat's selector note")
        try expect(explanation.quotaWindowText.contains("Weekly"), "window name comes from the selector note")
        try expectEqual(explanation.liveDispatch, QuotaSelectorExplanation.unknownWord, "a computed seat is not the live dispatch")
        try expectEqual(explanation.reservedCapacity, QuotaSelectorExplanation.unknownWord, "no reserved capacity is stored")
        try expectEqual(explanation.policyOverride, QuotaSelectorExplanation.unknownWord, "no policy override is stored")
        try expect(explanation.liveDispatch != (choice.recommended ?? ""), "the recommended seat is not labeled as live dispatch")
    },

    Check(name: "quota explanation: stored decision, reserved capacity, and override stay separate from the selector") {
        let claude = AccountUsage(
            seat: "claude", state: .ok, plan: "Max",
            windows: [UsageWindow(label: "Weekly", usedPercent: 20, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-600))
        let candidates = [
            OrbitalChoiceCandidate(seat: "claude", registered: true, policy: onPolicy, usage: claude),
            OrbitalChoiceCandidate(seat: "codex", registered: true, policy: onPolicy, usage: nil),
        ]
        let plain = QuotaSelectorExplanation.make(snapshot: [claude], candidates: candidates, now: choiceNow)
        let stored = QuotaSelectorExplanation.make(
            snapshot: [claude], candidates: candidates, now: choiceNow,
            storedLiveDecision: "codex",
            storedReservedCapacity: "1 orbital held for the pilot",
            storedPolicyOverride: "prefer codex")
        try expectEqual(stored.liveDispatch, "codex", "stored decision is shown as stored")
        try expectEqual(stored.reservedCapacity, "1 orbital held for the pilot", "stored reserved capacity is shown")
        try expectEqual(stored.policyOverride, "prefer codex", "stored override is shown and not applied")
        try expectEqual(stored.recommendation?.eligible.map(\.seat), plain.recommendation?.eligible.map(\.seat), "override does not change the selector ranking")
        try expectEqual(stored.reasonText, plain.reasonText, "override does not rewrite the selector reason")
        try expectEqual(stored.recommendation?.recommended, "claude", "selector still recommends the quota seat")
        try expect(stored.liveDispatch != (stored.recommendation?.recommended ?? ""), "stored decision stays off the recommendation")
        try expectEqual(
            QuotaSelectorExplanation.make(snapshot: [claude], candidates: candidates, now: choiceNow, storedLiveDecision: "  ").liveDispatch,
            QuotaSelectorExplanation.unknownWord,
            "blank stored decision is Unknown")
    },

    Check(name: "quota explanation: no stored snapshot stays Unknown and is not a fresh choice") {
        let claude = AccountUsage(
            seat: "claude", state: .ok, plan: "Max",
            windows: [UsageWindow(label: "Weekly", usedPercent: 20, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-600))
        let explanation = QuotaSelectorExplanation.make(
            snapshot: [],
            candidates: [OrbitalChoiceCandidate(seat: "claude", registered: true, policy: onPolicy, usage: claude)],
            now: choiceNow)
        try expectEqual(explanation.recommendation?.recommended, nil as String?, "no recommendation without a snapshot")
        try expectEqual(explanation.reasonText, QuotaSelectorExplanation.unknownWord, "reason stays Unknown")
        try expectEqual(explanation.eligibleText, QuotaSelectorExplanation.unknownWord, "eligible stays Unknown")
        try expectEqual(explanation.excludedText, QuotaSelectorExplanation.unknownWord, "excluded stays Unknown")
        try expectEqual(explanation.quotaWindowText, QuotaSelectorExplanation.unknownWord, "quota window stays Unknown")
        try expectEqual(explanation.liveDispatch, QuotaSelectorExplanation.unknownWord, "live dispatch stays Unknown")
        try expect(!explanation.reasonText.localizedCaseInsensitiveContains("claude"), "the in-memory seat is not presented")
    },

    Check(name: "quota explanation: exclusion text and the Accounts view stay read-only") {
        let codex = AccountUsage(
            seat: "codex", state: .ok, plan: "Pro",
            windows: [UsageWindow(label: "Weekly", usedPercent: 10, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-30 * 3_600))
        let explanation = QuotaSelectorExplanation.make(
            snapshot: [codex],
            candidates: [OrbitalChoiceCandidate(seat: "codex", registered: false, policy: onPolicy, usage: nil)],
            now: choiceNow)
        try expect(explanation.excludedText.contains("no executor registered"), "excluded text is the selector's: \(explanation.excludedText)")
        try expect(explanation.reasonText.contains("No seat is available"), "reason is the selector's: \(explanation.reasonText)")
        try expectEqual(explanation.quotaWindowText, QuotaSelectorExplanation.unknownWord, "a stale excluded seat names no window")
        try expectEqual(explanation.eligibleText, "", "the selector ranked nobody")
        try expectEqual(explanation.liveDispatch, QuotaSelectorExplanation.unknownWord, "still not live dispatch")

        let root = fixtureRoot()
        try writePolicy(root, seat: "claude", subagents: true)
        try writePolicy(root, seat: "codex", subagents: true)
        try writeOwnerOrder(root, ["codex", "claude"])
        writeUsage(root, AccountUsage(
            seat: "claude", state: .ok, plan: "Max",
            windows: [UsageWindow(label: "Weekly", usedPercent: 20, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-3_600)))
        writeUsage(root, AccountUsage(
            seat: "codex", state: .ok, plan: "Pro",
            windows: [UsageWindow(label: "5 hours", usedPercent: 55, resetsAt: nil)],
            fetched: choiceNow.addingTimeInterval(-3_600)))
        let loaded = QuotaSelectorExplanation.load(
            root: root, now: choiceNow, kinds: ["codex", "claude", "devin"])
        try expectEqual(loaded.recommendation?.recommended, "claude", "load uses the stored snapshot")
        try expect(loaded.quotaWindowText.contains("tightest window (Weekly)"), "loaded window is the selector note")
        try expect(loaded.excludedText.contains("devin — Sub-agents switch is off"), "loaded exclusion is the selector note")
        try expectEqual(loaded.liveDispatch, QuotaSelectorExplanation.unknownWord, "load does not invent a live dispatch")

        let repo = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let view = try String(
            contentsOf: repo.appendingPathComponent("Sources/CommsDeck/QuotaSelectorExplanationView.swift"), encoding: .utf8)
        let accounts = try String(
            contentsOf: repo.appendingPathComponent("Sources/CommsDeck/AccountsScreen.swift"), encoding: .utf8)
        try expect(accounts.contains("QuotaSelectorExplanationView("), "Accounts includes the explanation")
        try expect(view.contains("recommendationLabel"), "the recommendation has its own label")
        try expect(view.contains("liveDispatchLabel"), "live dispatch is labeled separately")
        try expect(view.contains("explanation.liveDispatch"), "the decision row reads the stored dispatch")
        try expect(view.contains("line.note"), "eligible and excluded rows keep the selector note")
        try expect(view.contains("unknownWord"), "missing values use the shared Unknown word")
        try expect(!view.contains("explanation.recommendation?.recommended"), "the decision row does not show the selector seat")
        for marker in ["Toggle", "Slider", "Stepper", "TextField", "Button", "Picker", "save(", "setUsage", "raiseLimit"] {
            try expect(!view.contains(marker), "QuotaSelectorExplanationView.swift must not contain \(marker)")
        }
    },
]

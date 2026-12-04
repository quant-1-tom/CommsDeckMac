import CommsDeckCore
import Foundation

let pilotChecks: [Check] = [
    Check(name: "sidebar branches collapse after 60 idle seconds and reopen on activity") {
        var branch = SidebarBranchExpansion()
        branch.update(isWorking: true, now: 0)
        branch.update(isWorking: true, now: 90)
        try expectEqual(branch.isExpanded, true, "descendant work keeps the branch open")

        branch.update(isWorking: false, now: 100)
        branch.update(isWorking: false, now: 159)
        try expectEqual(branch.isExpanded, true, "open until a full minute of idle")
        branch.update(isWorking: false, now: 160)
        try expectEqual(branch.isExpanded, false, "collapse at the idle deadline")

        branch.toggle(now: 170)
        branch.update(isWorking: false, now: 171)
        try expectEqual(branch.isExpanded, true, "manual expansion remains open")
        branch.update(isWorking: true, now: 200)
        branch.update(isWorking: false, now: 210)
        branch.update(isWorking: false, now: 230)
        try expectEqual(branch.isExpanded, true, "resumed work cancels the previous deadline")
        branch.update(isWorking: false, now: 270)
        try expectEqual(branch.isExpanded, false, "new idle period gets its own deadline")
        branch.update(isWorking: true, now: 271)
        try expectEqual(branch.isExpanded, true, "work reopens the collapsed branch")
    },

    Check(name: "pilot election: ranks ready accounts by their most constrained window") {
        let usage = [
            "grok": electionUsage("grok", used: [3, 60]),
            "codex": electionUsage("codex", used: [25, 30]),
            "claude": electionUsage("claude", used: [1])
        ]
        try expectEqual(PilotElection.select(current: nil, readySeats: ["grok", "codex"], usage: usage),
                        "codex", "unready Claude is ineligible and Grok's weekly window limits its rank")
        try expectEqual(PilotElection.select(current: "grok", readySeats: ["grok", "codex"], usage: usage),
                        "grok", "more quota elsewhere does not displace a healthy pilot")
        try expectEqual(PilotElection.select(current: "claude", readySeats: ["grok", "codex"], usage: usage),
                        "codex", "unavailable incumbent is replaced")
    },

    Check(name: "pilot election: handles exhaustion, ties and unknown quota") {
        let usage = [
            "grok": electionUsage("grok", used: [10, 100]),
            "codex": AccountUsage(seat: "codex", state: .failed),
            "claude": electionUsage("claude", used: [85]),
            "signed-out": AccountUsage(seat: "signed-out", state: .signedOut),
            "missing-cli": AccountUsage(seat: "missing-cli", state: .notInstalled),
            "tie": electionUsage("tie", used: [85])
        ]
        let ready = ["grok", "codex", "signed-out", "missing-cli", "no-reading", "claude", "tie"]
        try expectEqual(PilotElection.select(current: "grok", readySeats: ready, usage: usage),
                        "claude", "exhaustion triggers failover and ties use stable seat order")
        try expectEqual(PilotElection.select(current: "codex", readySeats: ready, usage: usage),
                        "codex", "transient read failure keeps an otherwise ready incumbent")
        try expectEqual(PilotElection.select(current: "signed-out", readySeats: ready, usage: usage),
                        "claude", "usage can confirm that a seat became unavailable")
        try expectEqual(PilotElection.select(current: nil, readySeats: ["no-reading", "codex"], usage: usage),
                        "no-reading", "unknown readings are eligible as a fallback")
        try expectEqual(PilotElection.select(current: "grok", readySeats: ["grok", "signed-out", "missing-cli"],
                                             usage: usage),
                        nil, "clears when every ready seat is exhausted or unavailable")
    },

    Check(name: "pilot: choose, swap, handover and clear persist across store handles") {
        try withTemporaryMailbox { mailbox in
            let pilot = PilotStore(root: mailbox.root)
            let otherHandle = PilotStore(root: mailbox.root)
            let tree = SubagentTreeCounts(orbitals: 3, suborbitals: 2)
            try expectEqual(pilot.load(), PilotState(), "new store")

            let chosen = pilot.choose("claude", reason: "owner", tree: tree)
            try expectEqual(chosen.kind, .chosen, "first selection")
            try expectEqual(chosen.epoch, 1, "first epoch")
            try expectEqual(otherHandle.currentSeat(), "claude", "state is persisted")
            try expectEqual(otherHandle.choose("claude", reason: "owner", tree: tree), chosen, "same seat")
            try expect(!pilot.consumeHandover(for: "codex"), "wrong seat leaves handover pending")
            try expect(pilot.consumeHandover(for: "claude"), "correct seat gets handover")
            try expect(!otherHandle.consumeHandover(for: "claude"), "handover is consumed once")

            let swapped = otherHandle.choose("codex", reason: "owner", tree: tree)
            try expectEqual(swapped.kind, .swapped, "change of seat")
            try expectEqual(swapped.from, "claude", "former pilot")
            try expectEqual(swapped.to, "codex", "new pilot")
            try expectEqual(swapped.adoptedOrbitals, 3, "orbital count")
            try expectEqual(swapped.adoptedSuborbitals, 2, "suborbital count")
            try expectEqual(pilot.load().handoverPendingFor, "codex", "swap queues a new handover")

            let cleared = pilot.clear(reason: "signed out")
            try expectEqual(cleared?.reason, "signed out", "clear reason")
            try expectEqual(otherHandle.load(), PilotState(epoch: 3, lastSeat: "codex"), "cleared state")
            try expectEqual(otherHandle.clear(reason: "owner"), nil, "clearing an empty role is a no-op")
            try expectEqual(pilot.events().map(\.epoch), [1, 2, 3], "epoch increases on every change")
            try expectEqual(pilot.events().map(\.kind), [.chosen, .swapped, .cleared], "event order")
        }
    },

    Check(name: "pilot: launch clears the active seat and remembers the last pick") {
        try withTemporaryMailbox { mailbox in
            let pilot = PilotStore(root: mailbox.root)
            pilot.choose("grok", reason: "owner", tree: SubagentTreeCounts(orbitals: 0, suborbitals: 0))
            pilot.resetOnLaunch()
            pilot.resetOnLaunch()
            try expectEqual(pilot.load(), PilotState(epoch: 2, lastSeat: "grok"), "parked at launch")
            try expectEqual(pilot.events().count, 2, "reset only records an actual clear")
            try expectEqual(pilot.events().last?.reason, "app started", "launch reason")
        }
    },

    Check(name: "pilot: migration archives agent traffic and lets the owner forward or archive stranded notes") {
        try withTemporaryMailbox { mailbox in
            let owner = try mailbox.send(from: Seats.owner, to: "grok+claude", text: "Earlier request")
            let archive = try mailbox.send(from: Seats.owner, to: "codex", text: "No longer needed")
            let agent = try mailbox.send(from: "claude", to: "grok", text: "Legacy agent traffic")
            let hidden = try mailbox.send(from: Seats.owner, to: "grok", text: "Private", isPrivate: true)
            let session = mailbox.root.appendingPathComponent("config/sessions/grok.json")
            try FileManager.default.createDirectory(at: session.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sessionData = Data("legacy session".utf8)
            try sessionData.write(to: session)

            try PilotMigration.run(root: mailbox.root)
            try PilotMigration.run(root: mailbox.root)
            try expectEqual(try Data(contentsOf: session), sessionData, "session stays intact")
            let report = mailbox.deliveryReport(for: agent)
            try expectEqual(report.recipients.first?.takenBy, "migration", "archive event")
            try expectEqual(report.recipients.first?.events.map(\.stage), [.queued, .delivered], "archived once")
            try expectEqual(PilotMigration.strandedOwnerNotes(mailbox: mailbox), [owner, archive], "unique owner notes")
            try expectEqual(mailbox.configuredSeatIDs(), [], "migration does not check seats in")

            let forwarded = try PilotMigration.forward([owner], mailbox: mailbox)
            try expect(forwarded?.text.contains("> Earlier request") == true, "quoting note")
            try expectEqual(forwarded?.via, Seats.pilot, "forward uses the pilot role")
            try expectEqual(try PilotMigration.forward([owner], mailbox: mailbox), nil, "forward is safe to repeat")
            try expectEqual(mailbox.pendingCount(for: Seats.pilot), 1, "one forward across both legacy copies")
            try expectEqual(mailbox.deliveryReport(for: owner).deliveredCount, 2, "both copies archived")

            try PilotMigration.archive([archive], mailbox: mailbox)
            try PilotMigration.archive([archive], mailbox: mailbox)
            try expectEqual(PilotMigration.strandedOwnerNotes(mailbox: mailbox), [], "owner choices resolved")
            try expectEqual(mailbox.deliveryReport(for: archive).recipients.first?.takenBy, "migration", "owner archive event")
            try expectEqual(mailbox.pending(for: "grok"), [hidden], "private note stays queued")
        }
    },
]

private func electionUsage(_ seat: String, used: [Double]) -> AccountUsage {
    AccountUsage(seat: seat, state: .ok, windows: used.map {
        UsageWindow(label: "Limit", usedPercent: $0, resetsAt: nil)
    })
}

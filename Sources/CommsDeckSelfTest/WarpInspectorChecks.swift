import CommsDeckCore
import Foundation

// UI-02: the Warp Core inspector follows the selection, shows the run's Flight Log trace or
// Unknown, offers Stop through the UI-01 route, and never turns a missing context into a number.

private func inspectorAgent(_ id: String, parent: String = Seats.pilot, target: String = "codex",
                            status: Subagent.Status = .idle, task: String? = nil, token: String? = nil,
                            started: TimeInterval? = nil, level: Int = 1, path: String? = nil,
                            requestedBy: String = "grok", preview: String? = nil) -> Subagent {
    Subagent(id: id, parent: parent, target: target, name: id, status: status, sessionID: nil,
             replyTo: "owner", hops: 0, currentTask: task, token: token, created: 0, started: started,
             level: level, requestedBy: requestedBy, lastResultPreview: preview, path: path ?? id)
}

private func inspectorFlightEntry(_ id: String, task: String, steps: [String]) throws -> FlightLogEntry {
    let record: [String: Any] = [
        "id": id, "requester": "Grok", "destination": "Audit (Codex)", "task": task,
        "requestedAt": 0, "status": "Launched", "steps": steps,
    ]
    return try JSONDecoder().decode(FlightLogEntry.self, from: JSONSerialization.data(withJSONObject: record))
}

/// Pilot Grok (working, no turn clock); orbital Audit (working, run "run-audit"), its
/// suborbital Audit/Lint (working, no run ID), and idle orbital Helper.
private struct InspectorFixture {
    let now: TimeInterval = 1_000
    let agents: [Subagent]
    let graph: WarpOrbitGraph
    var contexts: [String: ContextUsage] = [:]
    var pending: Int? = 2
    var pilotSeat: String? = "grok"
    let tools: [String: AgentToolPolicy] = [
        // Switch groups, as the Accounts card saves them.
        "grok": AgentToolPolicy(enabled: AgentSwitch.administrator.capabilities.union([.useWeb, .subagents])),
        "codex": AgentToolPolicy(enabled: AgentSwitch.administrator.capabilities.union([.subagents])),
    ]
    var flightLog: [FlightLogEntry]

    init() throws {
        let audit = inspectorAgent("Audit", status: .working, task: "Review the diff", token: "run-audit",
                                   started: 875, preview: "Two findings")
        let lint = inspectorAgent("Lint", parent: SubagentStore.parentValue(forOrbital: "Audit"), target: "grok",
                                  status: .working, level: 2, path: "Audit/Lint", requestedBy: "codex")
        let helper = inspectorAgent("Helper")
        agents = [audit, lint, helper]
        graph = WarpOrbitGraph(
            pilot: .init(name: "Grok", working: true, turnStarted: nil),
            crew: WarpOrbitLayout.crewNodes(groups: [
                Seats.pilot: [audit, helper],
                SubagentStore.parentValue(forOrbital: "Audit"): [lint],
            ]),
            now: 1_000)
        flightLog = [
            try inspectorFlightEntry("run-other", task: "Someone else's run", steps: ["not this one"]),
            try inspectorFlightEntry("run-audit", task: "Review the diff", steps: ["read diff", "wrote notes"]),
        ]
    }

    func inspect(_ selected: String?) -> WarpInspector? {
        WarpInspector.snapshot(graph: graph, selected: selected, agents: agents, pilotSeat: pilotSeat,
                               pilotPendingNotes: pending, context: { contexts[$0] },
                               tools: { tools[$0] ?? .allOff }, flightLog: flightLog, now: now)
    }
}

private func inspectorUnwrap<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw CheckFailure(message: "\(message): missing") }
    return value
}

private func inspectorSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
}

let warpInspectorChecks: [Check] = [
    Check(name: "warp inspector: follows the Warp Core selection") {
        let fixture = try InspectorFixture()
        try expect(fixture.inspect(nil) == nil, "nothing selected shows no inspector")
        try expect(fixture.inspect("agent:Gone") == nil, "a vanished node shows no inspector")
        for node in fixture.graph.nodes {
            let inspector = try inspectorUnwrap(fixture.inspect(node.id), "inspector for \(node.id)")
            try expectEqual(inspector.nodeID, node.id, "inspector follows \(node.id)")
            try expectEqual(inspector.label, node.label, "\(node.id): label")
            try expectEqual(inspector.taskText, node.taskText, "\(node.id): task from the graph")
            try expectEqual(inspector.elapsedText, node.elapsedText, "\(node.id): elapsed from the graph")
        }
        try expectEqual(fixture.inspect("agent:Audit")?.runID, "run-audit", "run ID is the agent's task token")
        try expect(fixture.inspect("agent:Lint")?.runIDText.hasPrefix("Unknown") == true, "missing run ID is Unknown")
        try expect(fixture.inspect("agent:Helper")?.runIDText.hasPrefix("None") == true, "idle agent has no run")
        // The app wires the inspector to the one Warp Core selection, not to another mode.
        let model = try inspectorSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("func warpInspector(") && model.contains("selected: warpSelectedNodeID"),
                   "DeckViewModel builds the inspector from warpSelectedNodeID")
        let view = try inspectorSource("Sources/CommsDeck/WarpCoreView.swift")
        try expect(view.contains("WarpAgentInspector(model: model") && view.contains("model.warpInspector(graph:"),
                   "WarpCoreView shows the inspector built from the selection")
    },
    Check(name: "warp inspector: trace shows the run's Flight Log entries or Unknown") {
        var fixture = try InspectorFixture()
        guard case .entries(let lines) = try inspectorUnwrap(fixture.inspect("agent:Audit"), "Audit").trace else {
            throw CheckFailure(message: "Audit's run has Flight Log entries")
        }
        try expectEqual(lines.map(\.id), ["run-audit"], "only that run's entries")
        try expectEqual(lines.first?.steps, ["read diff", "wrote notes"], "steps from the Flight Log")
        for id in ["agent:Lint", "agent:Helper", WarpOrbitGraph.pilotNodeID] {
            let inspector = try inspectorUnwrap(fixture.inspect(id), id)
            guard case .unknown(let reason) = inspector.trace, reason.hasPrefix("Unknown") else {
                throw CheckFailure(message: "\(id): trace without a matching run says Unknown")
            }
            try expectEqual(inspector.traceText, reason, "\(id): trace text")
        }
        fixture.flightLog = []
        guard case .unknown(let reason) = try inspectorUnwrap(fixture.inspect("agent:Audit"), "Audit").trace else {
            throw CheckFailure(message: "a run with no Flight Log entry is Unknown")
        }
        try expect(reason.contains("run-audit"), "the Unknown names the run")
        let view = try inspectorSource("Sources/CommsDeck/WarpCoreView.swift")
        for marker in ["\"warp.inspector.trace\"", "\"warp.inspector.traceEntries\"", "\"warp.inspector.traceUnknown\""] {
            try expect(view.contains(marker), "the inspector view has the trace control \(marker)")
        }
    },
    Check(name: "warp inspector: Stop reuses the UI-01 route and stays disabled for the pilot") {
        let fixture = try InspectorFixture()
        let audit = try inspectorUnwrap(fixture.inspect("agent:Audit"), "Audit")
        try expect(audit.canStop, "a running orbital can be stopped")
        try expectEqual(fixture.graph.handle(WarpOrbitGraph.Click.stop, selected: audit.nodeID).effect,
                        .stop(agentID: "Audit"), "Stop goes through the graph route")
        let pilot = try inspectorUnwrap(fixture.inspect(WarpOrbitGraph.pilotNodeID), "pilot")
        try expect(!pilot.canStop, "the pilot's turn is not stoppable here")
        try expectEqual(pilot.stopUnavailableReason, fixture.graph.node("pilot")?.stopUnavailableReason,
                        "the pilot keeps the UI-01 reason")
        try expect(pilot.stopUnavailableReason?.isEmpty == false, "the disabled Stop says why")
        try expectEqual(fixture.inspect("agent:Helper")?.stopUnavailableReason, "Not running (idle)", "idle reason")
        let view = try inspectorSource("Sources/CommsDeck/WarpCoreView.swift")
        try expect(view.contains("\"warp.inspector.stop\""), "the inspector view has a Stop button")
        try expect(view.contains("graph.handle(WarpOrbitGraph.Click.stop, selected: inspector.nodeID)"),
                   "the inspector's Stop uses the UI-01 graph route")
        try expect(view.contains(".disabled(!inspector.canStop)"), "Stop is disabled when it cannot run")
    },
    Check(name: "warp inspector: missing context is Unknown, never a number") {
        var fixture = try InspectorFixture()
        let digits = CharacterSet.decimalDigits
        let pilot = try inspectorUnwrap(fixture.inspect("pilot"), "pilot")
        try expect(pilot.contextUsedTokens == nil && pilot.contextWindowTokens == nil, "no reading, no count")
        try expect(pilot.contextText.hasPrefix("Unknown"), "no reading says Unknown: \(pilot.contextText)")
        try expect(pilot.contextText.rangeOfCharacter(from: digits) == nil, "no number in a missing context")
        // A stored reading for the seat behind a sub-agent is not the sub-agent's context.
        fixture.contexts["codex"] = ContextUsage(seat: "codex", usedTokens: 50_000, windowTokens: 200_000,
                                                 model: nil, updated: Date(timeIntervalSince1970: 900))
        for id in ["agent:Audit", "agent:Helper"] {
            let agent = try inspectorUnwrap(fixture.inspect(id), id)
            try expect(agent.contextUsedTokens == nil, "\(id): no context count")
            try expect(agent.contextText.hasPrefix("Unknown")
                       && agent.contextText.rangeOfCharacter(from: digits) == nil, "\(id): context Unknown")
        }
        fixture.contexts["grok"] = ContextUsage(seat: "grok", usedTokens: 1_234, windowTokens: nil,
                                                model: nil, updated: Date(timeIntervalSince1970: 940))
        let stored = try inspectorUnwrap(fixture.inspect("pilot"), "pilot with a reading")
        try expectEqual(stored.contextUsedTokens, 1_234, "stored reading shown")
        try expectEqual(stored.contextWindowTokens, nil, "missing window stays missing")
        try expect(stored.contextText.contains("1234") && stored.contextText.contains("window Unknown"),
                   "window not reported is Unknown: \(stored.contextText)")
        fixture.pending = nil
        let uncounted = try inspectorUnwrap(fixture.inspect("pilot"), "pilot")
        try expect(uncounted.communications.contains { $0.hasSuffix("Unknown (not counted)") },
                   "uncounted notes are Unknown, not 0")
        fixture.pilotSeat = nil
        try expect(fixture.inspect("pilot")?.contextText.hasPrefix("Unknown") == true, "no pilot, context Unknown")
    },
    Check(name: "warp inspector: permissions and communications come from the switches and records") {
        let fixture = try InspectorFixture()
        let audit = try inspectorUnwrap(fixture.inspect("agent:Audit"), "Audit")
        let auditLines = try inspectorUnwrap(audit.permissions, "Audit permissions")
        for line in ["Read files: ON", "Start sub-agents: ON", "Run shell commands: ON",
                     "Search and fetch the web: OFF", "Remember across conversations: OFF"] {
            try expect(auditLines.contains(line), "Audit: \(line) in \(auditLines)")
        }
        try expectEqual(audit.permissionsText, WarpInspector.permissionsSource, "source shown, not a broker decision")
        let lint = try inspectorUnwrap(fixture.inspect("agent:Lint")?.permissions, "Lint permissions")
        try expect(lint.contains("Read files: ON") && lint.contains("Start sub-agents: OFF")
                   && lint.contains("Search and fetch the web: OFF"),
                   "suborbital narrows its orbital's tools: \(lint)")
        try expect(audit.communications.contains("Audit reports to Grok"), "reporting link")
        try expect(audit.communications.contains("Suborbitals: Audit/Lint (working)"), "its suborbitals")
        try expect(audit.communications.contains("Last result: Two findings"), "last result preview")
        let pilot = try inspectorUnwrap(fixture.inspect("pilot"), "pilot")
        try expect(pilot.communications.contains("Notes waiting for Grok: 2"), "pilot's waiting notes")
        try expect(pilot.permissions?.contains("Search and fetch the web: ON") == true, "pilot's own switches")
    },
]

import Foundation

// MARK: - Context-sensitive agent inspector (UI-02)

/// What the Warp Core inspector shows for the selected node. It is built only from records the
/// app already keeps: the orbit graph (UI-01), the sub-agent records, the saved tool switches,
/// the stored context reading for a seat, and the Flight Log. Anything the app does not hold is
/// written out as Unknown with the reason; a missing count is never turned into a number.
public struct WarpInspector: Equatable, Sendable {
    /// One Flight Log entry for the selected run.
    public struct TraceLine: Identifiable, Equatable, Sendable {
        public let id: String
        public let status: String
        public let requestedAt: Date
        public let requester: String
        public let destination: String
        public let task: String
        public let detail: String?
        public let steps: [String]
    }

    public enum Trace: Equatable, Sendable {
        /// The Flight Log entries recorded under this run ID.
        case entries([TraceLine])
        /// No entries can be shown; the text says why and starts with "Unknown".
        case unknown(String)
    }

    /// Where the permission list comes from. Shown beside the list so nobody reads it as a
    /// policy-broker decision.
    public static let permissionsSource =
        "From the saved tool switches as they are now (applied at the start of each turn); not a policy-broker decision."

    public let nodeID: String
    public let label: String
    public let role: String
    public let status: String
    public let taskText: String
    /// The run's ID (the sub-agent's task token), or nil when the app has none.
    public let runID: String?
    public let runIDText: String
    public let elapsedText: String
    /// Tokens in the stored context reading, or nil when no reading is stored.
    public let contextUsedTokens: Int?
    /// The context window from the stored reading, or nil when it was not reported.
    public let contextWindowTokens: Int?
    public let contextText: String
    /// "Read files: ON" lines from the tool switches, or nil when they cannot be worked out.
    public let permissions: [String]?
    public let permissionsText: String
    /// Who it reports to, who gave the task, its suborbitals and its last result.
    public let communications: [String]
    public let trace: Trace
    /// Stop reuses the UI-01 graph route; these mirror the selected node.
    public let canStop: Bool
    public let stopUnavailableReason: String?

    public var traceText: String {
        switch trace {
        case .entries(let lines): return "\(lines.count) Flight Log \(lines.count == 1 ? "entry" : "entries")"
        case .unknown(let reason): return reason
        }
    }

    /// The inspector for `selected`, or nil when nothing is selected or the node has gone.
    /// - Parameters:
    ///   - agents: every live crew record (orbitals and suborbitals).
    ///   - pilotSeat: the active pilot seat, if any.
    ///   - pilotPendingNotes: notes waiting for the pilot seat, if the deck knows.
    ///   - context: the stored context reading for a seat, if any.
    ///   - tools: the saved tool switches for a seat.
    ///   - flightLog: Flight Log entries, newest first.
    public static func snapshot(graph: WarpOrbitGraph, selected: String?, agents: [Subagent],
                                pilotSeat: String?, pilotPendingNotes: Int?,
                                context: (String) -> ContextUsage?,
                                tools: (String) -> AgentToolPolicy,
                                flightLog: [FlightLogEntry], now: TimeInterval) -> WarpInspector? {
        guard let node = graph.node(graph.resolve(selected)) else { return nil }
        let byID = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        if node.kind == .pilot {
            let pilotName = pilotSeat.map { Seats.descriptor(for: $0).displayName }
            var contextUsed: Int?
            var contextWindow: Int?
            let contextText: String
            if let pilotSeat, let pilotName {
                if let usage = context(pilotSeat) {
                    contextUsed = usage.usedTokens
                    contextWindow = usage.windowTokens
                    contextText = Self.contextText(usage, now: now)
                } else {
                    contextText = "Unknown (no context reading is stored for \(pilotName))"
                }
            } else {
                contextText = "Unknown (no pilot chosen)"
            }
            let permissions = pilotSeat.map { tools($0).summaryLines() }
            let orbitals = graph.nodes.filter { $0.kind == .orbital }
            var communications = [
                "Notes waiting for \(pilotName ?? "the pilot"): "
                    + (pilotSeat == nil ? "None (no pilot chosen)"
                        : pilotPendingNotes.map(String.init) ?? "Unknown (not counted)"),
                "Orbitals: " + (orbitals.isEmpty ? "None" : orbitals.map { "\($0.label) (\($0.status))" }.joined(separator: ", ")),
            ]
            communications.append("Reports to: the owner")
            return WarpInspector(
                nodeID: node.id, label: node.label, role: node.role, status: node.status,
                taskText: node.taskText, runID: nil,
                runIDText: "Unknown (the pilot's turn has no run ID in the app)",
                elapsedText: node.elapsedText,
                contextUsedTokens: contextUsed, contextWindowTokens: contextWindow, contextText: contextText,
                permissions: permissions,
                permissionsText: permissions == nil ? "Unknown (no pilot chosen)" : permissionsSource,
                communications: communications,
                trace: .unknown("Unknown (the Flight Log records sub-agent runs, not the pilot's turns)"),
                canStop: node.canStop, stopUnavailableReason: node.stopUnavailableReason
            )
        }

        guard let agentID = node.agentID, let agent = byID[agentID] else {
            return WarpInspector(
                nodeID: node.id, label: node.label, role: node.role, status: node.status,
                taskText: node.taskText, runID: nil, runIDText: "Unknown (no record for this agent)",
                elapsedText: node.elapsedText, contextUsedTokens: nil, contextWindowTokens: nil,
                contextText: "Unknown (no record for this agent)", permissions: nil,
                permissionsText: "Unknown (no record for this agent)", communications: [],
                trace: .unknown("Unknown (no record for this agent)"),
                canStop: node.canStop, stopUnavailableReason: node.stopUnavailableReason
            )
        }

        let working = agent.status == .working
        let runID = agent.token.flatMap { $0.isEmpty ? nil : $0 }
        let runIDText = runID ?? (working ? "Unknown (no run ID recorded)"
                                          : "None (not running; a finished run's ID is not kept)")

        let policy = Self.policy(for: agent, byID: byID, tools: tools)
        let permissions = policy?.summaryLines()

        var communications: [String] = []
        if let edge = graph.parentEdge(of: node.id) { communications.append(edge.label) }
        communications.append("Task given by: \(Seats.descriptor(for: agent.requestedBy).displayName)")
        if node.kind != .suborbital {
            let children = graph.nodes.filter { $0.parentID == node.id && $0.kind == .suborbital }
            communications.append("Suborbitals: " + (children.isEmpty ? "None"
                : children.map { "\($0.label) (\($0.status))" }.joined(separator: ", ")))
        }
        let preview = agent.lastResultPreview?.trimmingCharacters(in: .whitespacesAndNewlines)
        communications.append("Last result: " + ((preview?.isEmpty == false ? preview : nil) ?? "None recorded"))

        let trace: Trace
        if let runID {
            let lines = flightLog.filter { $0.id == runID }.map {
                TraceLine(id: $0.id, status: $0.status.rawValue, requestedAt: $0.requestedAt,
                          requester: $0.requester, destination: $0.destination, task: $0.task,
                          detail: $0.detail, steps: $0.steps)
            }
            trace = lines.isEmpty ? .unknown("Unknown (no Flight Log entry for run \(runID))") : .entries(lines)
        } else {
            trace = .unknown(working ? "Unknown (no run ID recorded, so no Flight Log entry can be matched)"
                                     : "Unknown (no current run; a finished run's ID is not kept)")
        }

        return WarpInspector(
            nodeID: node.id, label: node.label, role: node.role, status: node.status,
            taskText: node.taskText, runID: runID, runIDText: runIDText, elapsedText: node.elapsedText,
            // Context readings are stored per seat, for the seat's own conversation. A
            // sub-agent run has none, and the seat's reading is not its reading.
            contextUsedTokens: nil, contextWindowTokens: nil,
            contextText: "Unknown (no context reading is stored for sub-agent runs)",
            permissions: permissions,
            permissionsText: permissions == nil ? "Unknown (its orbital's record is gone)" : permissionsSource,
            communications: communications, trace: trace,
            canStop: node.canStop, stopUnavailableReason: node.stopUnavailableReason
        )
    }

    /// The tools a turn of `agent` would get from the switches now, worked out the same way
    /// the launcher does. Nil when its orbital's record is missing.
    static func policy(for agent: Subagent, byID: [String: Subagent],
                       tools: (String) -> AgentToolPolicy) -> AgentToolPolicy? {
        let target = tools(agent.target)
        switch agent.parentRef {
        case .pilot:
            return Subagents.orbitalPolicy(pilot: tools(agent.requestedBy), target: target)
        case .orbital(let orbitalID):
            guard let orbital = byID[orbitalID] else { return nil }
            let orbitalPolicy = Subagents.orbitalPolicy(pilot: tools(orbital.requestedBy), target: tools(orbital.target))
            return Subagents.suborbitalPolicy(orbital: orbitalPolicy, target: target)
        case .legacySeat(let seat):
            return Subagents.policy(caller: tools(seat), target: target)
        }
    }

    static func contextText(_ usage: ContextUsage, now: TimeInterval) -> String {
        let window = usage.windowTokens.map { "of \($0) tokens" } ?? "tokens (window Unknown: not reported)"
        let model = usage.model.map { ", \($0)" } ?? ""
        let age = WarpOrbitGraph.elapsedText(working: true, started: usage.updated.timeIntervalSince1970, now: now)
        return "\(usage.usedTokens) \(window)\(model), last reading \(age) ago"
    }
}

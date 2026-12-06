//
//  WarpCoreScene.swift
//  CommsDeckCore
//
//  The Warp Core as positions, not pixels. Planets sit on a unit circle (positive y
//  down, first seat at the top). Notes are comets through the core, or one broadcast
//  when a note has several recipients. The view draws this. It does not decide it.
//

import Foundation

/// A snapshot of the Warp Core. Coordinates use a unit orbit around (0, 0), with positive y down.
public struct WarpCoreScene: Equatable, Sendable {
    public struct Seat: Equatable, Sendable {
        public let id: String
        public let presence: SeatPresence
        public let pendingCount: Int

        public init(id: String, presence: SeatPresence, pendingCount: Int) {
            self.id = id
            self.presence = presence
            self.pendingCount = pendingCount
        }
    }

    public struct Point: Equatable, Sendable {
        public let x: Double
        public let y: Double

        public static let center = Point(x: 0, y: 0)
    }

    public struct Planet: Identifiable, Equatable, Sendable {
        public let id: String
        public let angle: Double
        public let position: Point
        public let brightness: Double
        public let moonCount: Int
        public let showsWorkingRing: Bool
    }

    public struct Comet: Identifiable, Equatable, Sendable {
        /// The source note ID.
        public let id: String
        public let senderID: String
        public let recipientID: String
        /// Ordered waypoints, from sender through the core to the recipient.
        public let path: [Point]
    }

    public struct Broadcast: Identifiable, Equatable, Sendable {
        /// The source note ID.
        public let id: String
        public let senderID: String
        public let recipientIDs: [String]
        public let origin: Point
    }

    public let planets: [Planet]
    public let comets: [Comet]
    public let broadcasts: [Broadcast]

    /// Seat order determines positions. Pass the recent notes in the desired playback order.
    /// Owner traffic starts or ends at the core.
    public init(seats: [Seat], recentNotes: [Note]) {
        var seenSeats: Set<String> = [Seats.owner]
        let agents = seats.filter { seenSeats.insert($0.id).inserted }
        planets = agents.enumerated().map { index, seat in
            let angle = -.pi / 2 + 2 * .pi * Double(index) / Double(agents.count)
            let brightness: Double
            switch seat.presence {
            case .active: brightness = 1
            case .idle: brightness = 0.65
            case .away: brightness = 0.25
            case .spent: brightness = 0.35
            }
            return Planet(
                id: seat.id,
                angle: angle,
                position: Point(x: cos(angle), y: sin(angle)),
                brightness: brightness,
                moonCount: max(0, seat.pendingCount),
                showsWorkingRing: seat.presence == .active
            )
        }

        var positions = Dictionary(uniqueKeysWithValues: planets.map { ($0.id, $0.position) })
        positions[Seats.owner] = .center

        var direct: [Comet] = []
        var broadcasts: [Broadcast] = []
        var seenNotes = Set<String>()
        for note in recentNotes {
            guard seenNotes.insert(note.id).inserted, let origin = positions[note.from] else { continue }

            var seenRecipients = Set<String>()
            let recipients = note.recipientSeats.filter { seenRecipients.insert($0).inserted }
            if recipients.count > 1 {
                broadcasts.append(Broadcast(
                    id: note.id, senderID: note.from, recipientIDs: recipients, origin: origin
                ))
            } else if let recipient = recipients.first, let destination = positions[recipient],
                      recipient != note.from {
                let path = origin == .center || destination == .center
                    ? [origin, destination]
                    : [origin, .center, destination]
                direct.append(Comet(id: note.id, senderID: note.from, recipientID: recipient, path: path))
            }
        }
        comets = direct
        self.broadcasts = broadcasts
    }
}

// MARK: - Actionable orbit graph (UI-01)

/// The Warp Core orbit graph as data the view can act on: stable node and edge IDs, labels,
/// status, task and elapsed time from records the app already keeps, and the routes from a
/// selection to a node's task or Stop. Unknown values stay explicit; nothing is guessed.
public struct WarpOrbitGraph: Equatable, Sendable {
    public static let pilotNodeID = "pilot"
    public static func nodeID(agent id: String) -> String { "agent:\(id)" }
    public static func edgeID(from: String, to: String) -> String { "edge:\(from)->\(to)" }
    /// Digits 1...9 pick the first nine crew nodes; 0 picks the pilot.
    public static let maxDigitShortcut = 9

    public enum Kind: String, Equatable, Sendable {
        case pilot, orbital, suborbital, seatCrew
    }

    /// What the pilot core knows. `name` is nil when no pilot is chosen.
    public struct PilotInfo: Equatable, Sendable {
        public let name: String?
        public let working: Bool
        /// Seconds since 1970 when the pilot's current turn started, if known.
        public let turnStarted: TimeInterval?

        public init(name: String?, working: Bool, turnStarted: TimeInterval?) {
            self.name = name
            self.working = working
            self.turnStarted = turnStarted
        }
    }

    public struct Node: Identifiable, Equatable, Sendable {
        public let id: String
        /// The sub-agent record behind the node. Nil for the pilot.
        public let agentID: String?
        public let parentID: String?
        public let label: String
        public let kind: Kind
        /// "Codex orbital", "Grok suborbital", "Pilot".
        public let role: String
        /// working, idle, failed, or "no pilot".
        public let status: String
        /// The current task as recorded, or nil when none is recorded.
        public let task: String?
        public let taskText: String
        /// Seconds the current task has run, or nil when not running or not known.
        public let elapsed: TimeInterval?
        public let elapsedText: String
        /// Whether a task view exists (the sub-agent's detail sheet).
        public let canOpenTask: Bool
        public let canStop: Bool
        /// Why Stop is not offered, shown next to the disabled button.
        public let stopUnavailableReason: String?
        /// 0 for the pilot, 1...9 for the first nine crew nodes, nil after that.
        public let digit: Int?

        public var accessibilityLabel: String {
            var parts = [label, role, status, "task: \(taskText)", "elapsed: \(elapsedText)"]
            if let digit { parts.append("shortcut \(digit)") }
            return parts.joined(separator: ", ")
        }
    }

    public struct Edge: Identifiable, Equatable, Sendable {
        public let id: String
        public let from: String
        public let to: String
        /// "Audit/Lint reports to Audit".
        public let label: String
    }

    /// What the view should do after an input.
    public enum Effect: Equatable, Sendable {
        case openTask(agentID: String)
        case stop(agentID: String)
        case openPilotPicker
    }

    /// Keyboard inputs while the graph has focus.
    public enum Key: Equatable, Sendable {
        case next, previous, digit(Int), activate, stop, clear
    }

    /// Pointer inputs: click a node, or a button in the selection bar.
    public enum Click: Equatable, Sendable {
        case node(String), openTask, stop
    }

    public enum Goal: Equatable, Sendable { case task, stop }

    /// Pilot first, then each orbital followed by its suborbitals.
    public let nodes: [Node]
    public let edges: [Edge]

    public init(pilot: PilotInfo, crew: [OrbitNode], now: TimeInterval) {
        var nodes: [Node] = []
        var edges: [Edge] = []
        let pilotLabel = pilot.name ?? "No pilot"
        let pilotStatus = pilot.name == nil ? "no pilot" : (pilot.working ? "working" : "idle")
        nodes.append(Node(
            id: Self.pilotNodeID, agentID: nil, parentID: nil, label: pilotLabel, kind: .pilot,
            role: "Pilot", status: pilotStatus, task: nil,
            taskText: pilot.name == nil ? "None (no pilot chosen)"
                : (pilot.working ? "Unknown (the pilot's current note is not tracked here)" : "None (idle)"),
            elapsed: Self.elapsed(working: pilot.working, started: pilot.turnStarted, now: now),
            elapsedText: Self.elapsedText(working: pilot.working, started: pilot.turnStarted, now: now),
            canOpenTask: false, canStop: false,
            stopUnavailableReason: "Warp Core cannot stop the pilot's own turn",
            digit: 0
        ))

        func add(_ agent: Subagent, kind: Kind, parentNode: String, parentLabel: String) {
            let id = Self.nodeID(agent: agent.id)
            let working = agent.status == .working
            let task = agent.currentTask.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            let taskText = task ?? (working ? "Unknown (no task recorded)" : "None (\(agent.status.rawValue))")
            let roleWord = kind == .suborbital ? "suborbital" : "orbital"
            let digit = nodes.count <= Self.maxDigitShortcut ? nodes.count : nil
            let label = agent.path.isEmpty ? agent.name : agent.path
            nodes.append(Node(
                id: id, agentID: agent.id, parentID: parentNode, label: label, kind: kind,
                role: "\(Seats.descriptor(for: agent.target).displayName) \(roleWord)",
                status: agent.status.rawValue, task: task, taskText: taskText,
                elapsed: Self.elapsed(working: working, started: agent.started, now: now),
                elapsedText: Self.elapsedText(working: working, started: agent.started, now: now),
                canOpenTask: true, canStop: working,
                stopUnavailableReason: working ? nil : "Not running (\(agent.status.rawValue))",
                digit: digit
            ))
            edges.append(Edge(id: Self.edgeID(from: id, to: parentNode), from: id, to: parentNode,
                              label: "\(label) reports to \(parentLabel)"))
        }

        for node in crew {
            let kind: Kind = node.agent.isInTree ? .orbital : .seatCrew
            let parentLabel = kind == .orbital ? pilotLabel : Seats.descriptor(for: node.agent.parent).displayName
            add(node.agent, kind: kind, parentNode: Self.pilotNodeID, parentLabel: parentLabel)
            let parentID = Self.nodeID(agent: node.agent.id)
            let parentLabelForChildren = nodes.last?.label ?? node.agent.name
            for child in node.children {
                add(child.agent, kind: .suborbital, parentNode: parentID, parentLabel: parentLabelForChildren)
            }
        }
        self.nodes = nodes
        self.edges = edges
    }

    public func node(_ id: String?) -> Node? {
        guard let id else { return nil }
        return nodes.first { $0.id == id }
    }

    /// The node for a stored selection, or nil when it has left the graph.
    public func resolve(_ selected: String?) -> String? { node(selected)?.id }

    /// The edge from a node to its parent, if any.
    public func parentEdge(of id: String) -> Edge? { edges.first { $0.from == id } }

    public func handle(_ key: Key, selected: String?) -> (selected: String?, effect: Effect?) {
        let current = resolve(selected)
        switch key {
        case .next, .previous:
            guard !nodes.isEmpty else { return (nil, nil) }
            let step = key == .next ? 1 : -1
            let index = current.flatMap { id in nodes.firstIndex { $0.id == id } }
                .map { ($0 + step + nodes.count) % nodes.count } ?? (step > 0 ? 0 : nodes.count - 1)
            return (nodes[index].id, nil)
        case .digit(let digit):
            return (nodes.first { $0.digit == digit }?.id ?? current, nil)
        case .activate:
            return (current, effect(.task, on: current))
        case .stop:
            return (current, effect(.stop, on: current))
        case .clear:
            return (nil, nil)
        }
    }

    public func handle(_ click: Click, selected: String?) -> (selected: String?, effect: Effect?) {
        switch click {
        case .node(let id):
            guard let node = node(id) else { return (resolve(selected), nil) }
            // A click only selects, the pilot included: the view shows the pilot's inspector as a
            // popup, and its Swap Pilot button (Click.openTask) opens the picker on purpose.
            return (node.id, nil)
        case .openTask:
            return (resolve(selected), effect(.task, on: resolve(selected)))
        case .stop:
            return (resolve(selected), effect(.stop, on: resolve(selected)))
        }
    }

    private func effect(_ goal: Goal, on id: String?) -> Effect? {
        guard let node = node(id) else { return nil }
        switch goal {
        case .task:
            if let agentID = node.agentID, node.canOpenTask { return .openTask(agentID: agentID) }
            return node.kind == .pilot ? .openPilotPicker : nil
        case .stop:
            if let agentID = node.agentID, node.canStop { return .stop(agentID: agentID) }
            return nil
        }
    }

    /// The pointer route from nothing selected to a node's task or Stop, or nil when the
    /// node has no such action.
    public func pointerRoute(to goal: Goal, node id: String) -> [Click]? {
        let route: [Click] = [.node(id), goal == .task ? .openTask : .stop]
        return reaches(goal, node: id, effects: Self.run(route, from: nil, handle: handle)) ? route : nil
    }

    /// The shortest keyboard route once the graph has focus and nothing is selected.
    public func keyboardRoute(to goal: Goal, node id: String) -> [Key]? {
        guard let index = nodes.firstIndex(where: { $0.id == id }) else { return nil }
        let select: [Key]
        if let digit = nodes[index].digit {
            select = [.digit(digit)]
        } else {
            let forward = index + 1
            let backward = nodes.count - index
            select = forward <= backward ? Array(repeating: .next, count: forward)
                : Array(repeating: .previous, count: backward)
        }
        let route = select + [goal == .task ? .activate : .stop]
        return reaches(goal, node: id, effects: Self.run(route, from: nil, handle: handle)) ? route : nil
    }

    private func reaches(_ goal: Goal, node id: String, effects: [Effect]) -> Bool {
        guard let node = node(id), let last = effects.last else { return false }
        switch (goal, last) {
        case (.task, .openTask(let agent)), (.stop, .stop(let agent)): return agent == node.agentID
        case (.task, .openPilotPicker): return node.kind == .pilot
        default: return false
        }
    }

    private static func run<Input>(_ inputs: [Input], from selected: String?,
                                   handle: (Input, String?) -> (selected: String?, effect: Effect?)) -> [Effect] {
        var selection = selected
        var effects: [Effect] = []
        for input in inputs {
            let result = handle(input, selection)
            selection = result.selected
            if let effect = result.effect { effects.append(effect) }
        }
        return effects
    }

    static func elapsed(working: Bool, started: TimeInterval?, now: TimeInterval) -> TimeInterval? {
        guard working, let started else { return nil }
        return max(0, now - started)
    }

    public static func elapsedText(working: Bool, started: TimeInterval?, now: TimeInterval) -> String {
        guard working else { return "Not running" }
        guard let seconds = elapsed(working: working, started: started, now: now) else {
            return "Unknown (no start time recorded)"
        }
        let total = Int(seconds)
        if total >= 3600 { return "\(total / 3600)h \(String(format: "%02d", total % 3600 / 60))m" }
        if total >= 60 { return "\(total / 60)m \(String(format: "%02d", total % 60))s" }
        return "\(total)s"
    }
}

import CommsDeckCore
import CoreGraphics
import Foundation

/// The first two gaps match. Each gap after that is one and a half times the gap inside it.
private func expectOuterRingsOpenWider(_ layout: WarpOrbitLayout, _ label: String) throws {
    for horizontal in [true, false] {
        var previousRadius: CGFloat = 0
        var previousGap: CGFloat = 0
        for (index, ring) in layout.rings.enumerated() {
            let radius = (horizontal ? ring.width : ring.height) / 2
            let gap = radius - previousRadius
            if index == 1 {
                try expect(abs(gap - previousGap) <= max(previousGap, 1) * 0.001,
                           "\(label): the first two rings share one pitch")
            } else if index >= 2 {
                try expect(abs(gap / previousGap - 1.5) < 0.02,
                           "\(label): ring \(index + 1) opens wider than the ring inside it")
            }
            previousRadius = radius
            previousGap = gap
        }
    }
}

private func sceneNote(_ id: String, from: String, to: String) -> Note {
    Note(id: id, from: from, to: to, time: "", machine: "", quiet: false, isPrivate: false, text: "")
}

private func layoutAgent(_ id: String, parent: String = Seats.pilot) throws -> Subagent {
    let record: [String: Any] = [
        "id": id, "parent": parent, "target": "codex", "name": id, "status": "idle",
        "replyTo": "owner", "hops": 0, "created": 0
    ]
    return try JSONDecoder().decode(Subagent.self, from: JSONSerialization.data(withJSONObject: record))
}

private func graphAgent(_ id: String, parent: String = Seats.pilot, target: String = "codex",
                        status: Subagent.Status = .idle, task: String? = nil,
                        started: TimeInterval? = nil, level: Int = 1, path: String? = nil) -> Subagent {
    Subagent(id: id, parent: parent, target: target, name: id, status: status, sessionID: nil,
             replyTo: "owner", hops: 0, currentTask: task, token: nil, created: 0, started: started,
             level: level, path: path ?? id)
}

/// Pilot Grok; orbital Audit (working, task, started 125 s ago) with suborbital Audit/Lint
/// (working, no task, no start time); a seat's crew member Helper (idle).
private func sampleGraph(now: TimeInterval = 1_000) -> WarpOrbitGraph {
    let audit = graphAgent("Audit", status: .working, task: "Review the diff", started: now - 125)
    let lint = graphAgent("Lint", parent: SubagentStore.parentValue(forOrbital: "Audit"), target: "grok",
                          status: .working, level: 2, path: "Audit/Lint")
    let helper = graphAgent("Helper", parent: "vibe")
    let crew = WarpOrbitLayout.crewNodes(groups: [
        Seats.pilot: [audit],
        SubagentStore.parentValue(forOrbital: "Audit"): [lint],
        "vibe": [helper],
    ])
    return WarpOrbitGraph(pilot: .init(name: "Grok", working: true, turnStarted: nil), crew: crew, now: now)
}

private func graphUnwrap<T>(_ value: T?, _ message: String, file: String = #fileID, line: Int = #line) throws -> T {
    guard let value else { throw CheckFailure(message: "\(message): missing (\(file):\(line))") }
    return value
}

let warpGraphChecks: [Check] = [
    Check(name: "warp core graph: nodes and edges have stable IDs and labels") {
        let graph = sampleGraph()
        try expectEqual(graph.nodes.map(\.id), ["pilot", "agent:Audit", "agent:Lint", "agent:Helper"],
                        "pilot first, then each orbital and its suborbitals")
        try expectEqual(graph.nodes.map(\.label), ["Grok", "Audit", "Audit/Lint", "Helper"], "every node is labelled")
        try expectEqual(graph.edges.map(\.id),
                        ["edge:agent:Audit->pilot", "edge:agent:Lint->agent:Audit", "edge:agent:Helper->pilot"],
                        "one edge per parent link")
        try expectEqual(graph.edges.map(\.label),
                        ["Audit reports to Grok", "Audit/Lint reports to Audit", "Helper reports to Vibe"],
                        "every edge is labelled")
        try expectEqual(sampleGraph(now: 9_999).nodes.map(\.id), graph.nodes.map(\.id), "IDs do not move with time")
        try expectEqual(graph.nodes.map(\.digit), [0, 1, 2, 3], "digit shortcuts follow node order")
        try expect(graph.nodes.allSatisfy { !$0.accessibilityLabel.isEmpty && $0.accessibilityLabel.contains($0.status) },
                   "accessibility labels carry status")
    },
    Check(name: "warp core graph: status, task and elapsed come from records, unknowns stay explicit") {
        let graph = sampleGraph()
        let audit = try graphUnwrap(graph.node("agent:Audit"), "Audit node")
        try expectEqual(audit.task, "Review the diff", "recorded task")
        try expectEqual(audit.elapsedText, "2m 05s", "elapsed from the recorded start")
        let lint = try graphUnwrap(graph.node("agent:Lint"), "Lint node")
        try expectEqual(lint.task, nil, "no task invented")
        try expectEqual(lint.taskText, "Unknown (no task recorded)", "missing task is explicit")
        try expectEqual(lint.elapsedText, "Unknown (no start time recorded)", "missing start is explicit")
        let pilot = try graphUnwrap(graph.node("pilot"), "pilot node")
        try expect(pilot.taskText.hasPrefix("Unknown"), "the pilot's note is not tracked, so it says unknown")
        try expectEqual(pilot.elapsedText, "Unknown (no start time recorded)", "pilot without turn clock")
        let helper = try graphUnwrap(graph.node("agent:Helper"), "Helper node")
        try expectEqual(helper.elapsedText, "Not running", "idle agents do not tick")
        try expectEqual(helper.status, "idle", "status")
        let empty = WarpOrbitGraph(pilot: .init(name: nil, working: false, turnStarted: nil), crew: [], now: 0)
        try expectEqual(empty.nodes.map(\.label), ["No pilot"], "an empty core still has a labelled node")
        try expectEqual(WarpOrbitGraph.elapsedText(working: true, started: 0, now: 3_725), "1h 02m", "hours")
    },
    Check(name: "warp core graph: every node reaches its task or Stop within three actions") {
        let graph = sampleGraph()
        for node in graph.nodes {
            let pointer = try graphUnwrap(graph.pointerRoute(to: .task, node: node.id), "\(node.id): pointer route to task")
            try expect(pointer.count <= 3, "\(node.id): task within three clicks")
            let keys = try graphUnwrap(graph.keyboardRoute(to: .task, node: node.id), "\(node.id): keyboard route to task")
            try expect(keys.count <= 3, "\(node.id): task within three keys")
            if node.canStop {
                try expect((graph.pointerRoute(to: .stop, node: node.id)?.count ?? 99) <= 3, "\(node.id): Stop within three clicks")
                try expect((graph.keyboardRoute(to: .stop, node: node.id)?.count ?? 99) <= 3, "\(node.id): Stop within three keys")
            } else {
                try expectEqual(graph.pointerRoute(to: .stop, node: node.id), nil, "\(node.id): no Stop when not running")
                try expect(node.stopUnavailableReason != nil, "\(node.id): disabled Stop says why")
            }
        }
        try expectEqual(graph.handle(WarpOrbitGraph.Key.stop, selected: "agent:Audit").effect, .stop(agentID: "Audit"), "Command-Period stops")
        try expectEqual(graph.handle(.activate, selected: "agent:Lint").effect, .openTask(agentID: "Lint"), "Return opens task")
        try expectEqual(graph.handle(.node("agent:Audit"), selected: nil).effect, nil, "a click only selects")
        let pilotClick = graph.handle(.node("pilot"), selected: nil)
        try expectEqual(pilotClick.selected, "pilot", "a pilot click selects the pilot")
        try expectEqual(pilotClick.effect, nil, "a pilot click opens the inspector popup, not the picker")
        try expectEqual(graph.handle(.openTask, selected: "pilot").effect, .openPilotPicker, "Swap Pilot opens the picker")
        try expectEqual(graph.handle(.activate, selected: "pilot").effect, .openPilotPicker, "Return on the pilot opens the picker")
        try expectEqual(graph.handle(WarpOrbitGraph.Key.stop, selected: "agent:Helper").effect, nil, "idle agent is not stopped")
    },
    Check(name: "warp core graph: keyboard selection cycles, clears and drops vanished nodes") {
        let graph = sampleGraph()
        try expectEqual(graph.handle(.next, selected: nil).selected, "pilot", "first Right selects the pilot")
        try expectEqual(graph.handle(.previous, selected: "pilot").selected, "agent:Helper", "Left wraps")
        try expectEqual(graph.handle(.next, selected: "agent:Helper").selected, "pilot", "Right wraps")
        try expectEqual(graph.handle(.digit(2), selected: nil).selected, "agent:Lint", "digit jumps")
        try expectEqual(graph.handle(.digit(8), selected: "agent:Lint").selected, "agent:Lint", "unused digit keeps selection")
        try expectEqual(graph.handle(.clear, selected: "agent:Lint").selected, nil, "Escape clears")
        try expectEqual(graph.resolve("agent:Gone"), nil, "a vanished node is no longer selected")
        try expectEqual(graph.handle(.activate, selected: "agent:Gone").effect, nil, "no action on a vanished node")
        let big = WarpOrbitGraph(pilot: .init(name: "Grok", working: false, turnStarted: nil),
                                 crew: (0..<12).map { OrbitNode(agent: graphAgent("A\($0)"), children: []) }, now: 0)
        try expectEqual(big.nodes.filter { $0.digit != nil }.count, 10, "0-9 cover the pilot and nine crew")
        try expect(big.keyboardRoute(to: .task, node: "agent:A11") != nil, "later nodes stay reachable by arrows")
    },
]

let warpCoreChecks: [Check] = [
    Check(name: "warp core: overflowing crews get wider rings and suborbitals circle their parents") {
        let nodes = try (0..<20).map { index in
            let orbital = try layoutAgent("Orbital\(index)")
            let children = try (0..<(index < 5 ? 10 : 0)).map { child in
                let agent = try layoutAgent("Child\(index)-\(child)",
                                            parent: SubagentStore.parentValue(forOrbital: orbital.id))
                return OrbitNode(agent: agent, children: [])
            }
            return OrbitNode(agent: orbital, children: children)
        }
        let expected = Dictionary(uniqueKeysWithValues: nodes.flatMap { node in
            node.children.map { ($0.id, node.id) }
        })
        for size in [CGSize(width: 720, height: 240), CGSize(width: 320, height: 84)] {
            for time in [0.0, 40.0, 100.0] {
                let layout = WarpOrbitLayout(nodes: nodes, size: size, time: time)
                try expectEqual(layout.rings.count, 3, "twenty orbitals use three pilot rings; suborbitals add none")
                try expectEqual(Set(layout.bodies.map(\.id)), Set(nodes.map(\.id) + Array(expected.keys)),
                                "each agent has its own body")
                let bodies = Dictionary(uniqueKeysWithValues: layout.bodies.map { ($0.id, $0) })
                for (inner, outer) in zip(layout.rings, layout.rings.dropFirst()) {
                    try expect(outer.width > inner.width && outer.height > inner.height, "each ring is wider")
                }
                try expectOuterRingsOpenWider(layout, "maximum crew")
                try expect(layout.moonRadius > 0 && layout.moonRadius <= WarpOrbitLayout.maxMoonRadius,
                           "moon path is small")
                for body in layout.bodies {
                    try expect(CGRect(origin: .zero, size: size).contains(body.center), "body fits in the viewport")
                    try expectEqual(body.parent?.id, expected[body.id], "connector belongs to the actual parent")
                    if let parent = body.parent.flatMap({ bodies[$0.id] }) {
                        let distance = hypot(body.center.x - parent.center.x, body.center.y - parent.center.y)
                        try expect(abs(distance - layout.moonRadius) < 0.0001, "suborbital sits on its parent's moon path")
                        try expectEqual(body.ring, parent.ring, "suborbital travels with its parent's ring")
                    } else {
                        let bounds = layout.rings[body.ring]
                        let x = (body.center.x - bounds.midX) / (bounds.width / 2)
                        let y = (body.center.y - bounds.midY) / (bounds.height / 2)
                        try expect(abs(x * x + y * y - 1) < 0.0001, "orbital remains on its pilot ring")
                    }
                }
            }
        }
        let size = CGSize(width: 720, height: 240)
        let small = WarpOrbitLayout(nodes: Array(nodes.prefix(1)), size: size, time: 0)
        try expectEqual(small.rings.count, 1, "one orbital with ten moons needs only one pilot ring")
        let two = WarpOrbitLayout(nodes: Array(nodes.prefix(7)), size: size, time: 0)
        try expectEqual(two.rings.count, 2, "seven orbitals spill onto the second ring")
        try expectOuterRingsOpenWider(two, "two inner rings")
        let overflow = WarpOrbitLayout(nodes: Array(nodes.prefix(20)), size: size, time: 0)
        try expectEqual(overflow.bodies.filter { $0.ring == 2 && $0.parent == nil }.count, 2,
                        "two orbitals spill onto the third ring")
        try expectOuterRingsOpenWider(overflow, "first outer ring")
    },

    Check(name: "warp core: a suborbital stays near its moving parent, siblings stay apart, orbitals circle the pilot") {
        let audit = try layoutAgent("Audit")
        let lone = try layoutAgent("Lone")
        let subParent = SubagentStore.parentValue(forOrbital: "Audit")
        let nodes = [OrbitNode(agent: audit, children: [OrbitNode(agent: try layoutAgent("Lint", parent: subParent), children: []),
                                                       OrbitNode(agent: try layoutAgent("Fetch", parent: subParent), children: [])]),
                     OrbitNode(agent: lone, children: [])]
        let size = CGSize(width: 900, height: 600)
        let group = WarpOrbitLayout.moonGroupKey(parentID: "Audit")
        var parentPositions: [CGPoint] = []
        var lonePhases: [Double] = []
        for step in 0..<24 {
            let turn = Double(step) * 0.27
            // The parent turns around the pilot; the moon group turns on its own momentum.
            let layout = WarpOrbitLayout(nodes: nodes, size: size, time: 0,
                                         extraAngles: ["Audit": turn, "Lone": turn * 0.5, group: turn * 1.7,
                                                       "Lint": turn * 3, "Fetch": 0])
            func body(_ id: String) throws -> WarpOrbitLayout.Body {
                try graphUnwrap(layout.bodies.first { $0.id == id }, "\(id) has a body")
            }
            let (parent, lint, fetch, loneBody) = (try body("Audit"), try body("Lint"), try body("Fetch"), try body("Lone"))
            parentPositions.append(parent.center)
            for moon in [lint, fetch] {
                let distance = hypot(moon.center.x - parent.center.x, moon.center.y - parent.center.y)
                try expect(abs(distance - layout.moonRadius) < 0.0001, "\(moon.id) stays on its parent's moon path")
                try expect(distance < layout.spacing, "\(moon.id) stays near its parent")
                try expect(moon.drawsLink && moon.parent?.id == "Audit", "\(moon.id) links to its parent, not the pilot")
            }
            let apart = hypot(lint.center.x - fetch.center.x, lint.center.y - fetch.center.y)
            try expect(abs(apart - 2 * layout.moonRadius) < 0.0001, "two moons of one parent stay opposite each other")
            let bounds = layout.rings[loneBody.ring]
            let x = (loneBody.center.x - bounds.midX) / (bounds.width / 2)
            let y = (loneBody.center.y - bounds.midY) / (bounds.height / 2)
            try expect(abs(x * x + y * y - 1) < 0.0001, "a parentless orbital still sits on a pilot ring")
            try expect(loneBody.parent == nil && loneBody.drawsLink, "a parentless orbital still links to the pilot")
            lonePhases.append(atan2(Double(y), Double(x)))
        }
        let travel = zip(parentPositions, parentPositions.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }.reduce(0, +)
        try expect(travel > 200, "the parent really moves around the pilot during the check")
        try expect(Set(lonePhases.map { ($0 * 1000).rounded() }).count > 20, "the parentless orbital keeps circling the pilot")
        // Reduce Motion passes no extra angles: moons rest on fixed even slots.
        let still = WarpOrbitLayout(nodes: nodes, size: size, time: 0, extraAngles: [:])
        let again = WarpOrbitLayout(nodes: nodes, size: size, time: 0, extraAngles: [:])
        try expectEqual(still.bodies.map(\.center), again.bodies.map(\.center), "no extra angles keep every body still")
        let rings = still.rings.count
        try expectEqual(rings, 1, "two orbitals and two moons use one pilot ring")
    },

    Check(name: "warp core: planets follow seat order, presence, and pending counts") {
        let seats: [WarpCoreScene.Seat] = [
            .init(id: "grok", presence: .active, pendingCount: 3),
            .init(id: "codex", presence: .idle, pendingCount: 1),
            .init(id: "claude", presence: .away, pendingCount: 0),
            .init(id: "lumo", presence: .spent, pendingCount: -1),
        ]
        let planets = WarpCoreScene(seats: seats, recentNotes: []).planets
        try expectEqual(planets.map(\.id), seats.map(\.id), "seat order")
        try expectEqual(planets.map(\.angle), [-.pi / 2, 0, .pi / 2, .pi], "even spacing clockwise from top")
        try expectEqual(planets.map(\.moonCount), [3, 1, 0, 0], "one moon per queued note")
        try expectEqual(planets.filter(\.showsWorkingRing).map(\.id), ["grok"], "one working ring")
        try expect(planets[0].brightness > planets[1].brightness, "active is brighter than idle")
        try expect(planets[1].brightness > planets[2].brightness, "idle is brighter than away")
        try expect(planets[1].brightness > planets[3].brightness, "spent is dim")
        let updated = WarpCoreScene(
            seats: seats.map { .init(id: $0.id, presence: .idle, pendingCount: 2) },
            recentNotes: []
        )
        try expectEqual(updated.planets.map(\.position), planets.map(\.position), "activity keeps the same layout")
    },

    Check(name: "warp core: direct routes pass through the core and owner traffic ends there") {
        let seats: [WarpCoreScene.Seat] = [
            .init(id: "grok", presence: .idle, pendingCount: 0),
            .init(id: "codex", presence: .idle, pendingCount: 0),
            .init(id: "claude", presence: .away, pendingCount: 0),
        ]
        let direct = sceneNote("1", from: "grok", to: "codex")
        let scene = WarpCoreScene(seats: seats, recentNotes: [
            direct,
            direct,
            sceneNote("2", from: "owner", to: "grok"),
            sceneNote("3", from: "codex", to: "owner"),
            sceneNote("4", from: "offline", to: "grok"),
            sceneNote("5", from: "grok", to: "offline"),
            sceneNote("6", from: "grok", to: "grok"),
        ])
        try expectEqual(scene.comets.map(\.id), ["1", "2", "3"], "unique routes with valid distinct endpoints")
        let grok = scene.planets[0].position
        let codex = scene.planets[1].position
        try expectEqual(scene.comets.map(\.path), [[grok, .center, codex], [.center, grok], [codex, .center]],
                        "ordered waypoints")
    },

    Check(name: "warp core: sub-agents a seat started while answering a note orbit the core") {
        func record(_ id: String, parent: String, target: String, created: TimeInterval) throws -> Subagent {
            let json: [String: Any] = [
                "id": id, "parent": parent, "target": target, "name": id, "status": "working",
                "replyTo": "owner", "hops": 0, "created": created,
            ]
            return try JSONDecoder().decode(Subagent.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let orbital = try record("Orbital", parent: Seats.pilot, target: "claude", created: 10)
        let suborbital = try record("Sub", parent: SubagentStore.parentValue(forOrbital: orbital.id), target: "grok", created: 11)
        // Vibe is never the pilot, so its sub-agents hang off the seat, not the tree.
        let vibeCrew = try record("VibeCrew", parent: "vibe", target: "codex", created: 12)
        let nodes = WarpOrbitLayout.crewNodes(groups: [
            Seats.pilot: [orbital],
            SubagentStore.parentValue(forOrbital: orbital.id): [suborbital],
            "vibe": [vibeCrew],
        ])
        try expectEqual(nodes.map(\.agent.id), ["Orbital", "VibeCrew"], "tree orbitals first, then the seat's crew")
        try expectEqual(nodes.first { $0.agent.id == "Orbital" }?.children.map(\.agent.id), ["Sub"],
                        "tree suborbitals stay under their orbital")
        try expect(nodes.contains { $0.agent.id == "VibeCrew" && $0.children.isEmpty },
                   "the seat's sub-agent orbits the core directly")
        // A key that is neither the pilot nor a sub: prefix is a seat, so nothing is dropped.
        let layout = WarpOrbitLayout(nodes: nodes, size: CGSize(width: 720, height: 240), time: 0)
        try expectEqual(Set(layout.bodies.map(\.id)), Set(["Orbital", "Sub", "VibeCrew"]),
                        "every record gets a body")
        try expectEqual(layout.bodies.first { $0.id == "VibeCrew" }?.parent?.id, nil,
                        "the seat's sub-agent has no tree parent, so it renders as a planet")
    },

    Check(name: "warp core: three fixed side pilots flank the crew rings") {
        func agent(_ id: String, name: String, parent: String = Seats.pilot, pinned: Bool = false) -> Subagent {
            Subagent(id: id, parent: parent, target: "codex", name: name, status: .idle, sessionID: nil,
                     replyTo: "owner", hops: 0, currentTask: nil, token: nil, created: 0, started: nil,
                     path: name, pinned: pinned)
        }
        // Research and SocialMedia are listed first to prove the sides follow PageSource, not the input.
        let research = agent("p3", name: "Research", pinned: true)
        let social = agent("p2", name: "SocialMedia", pinned: true)
        let browser = agent("p1", name: "Browser", pinned: true)
        let audit = agent("o1", name: "Audit")
        let review = agent("o2", name: "Review", pinned: true)
        let lint = agent("s1", name: "Lint", parent: SubagentStore.parentValue(forOrbital: "o1"))
        let fetch = agent("s2", name: "Fetch", parent: SubagentStore.parentValue(forOrbital: "p1"))
        let post = agent("s4", name: "Post", parent: SubagentStore.parentValue(forOrbital: "p2"))
        let nodes = WarpOrbitLayout.crewNodes(groups: [
            Seats.pilot: [research, social, audit, browser, review],
            SubagentStore.parentValue(forOrbital: "o1"): [lint],
            SubagentStore.parentValue(forOrbital: "p1"): [fetch],
            SubagentStore.parentValue(forOrbital: "p2"): [post],
            SubagentStore.parentValue(forOrbital: "p3"): [
                agent("s3", name: "Search", parent: SubagentStore.parentValue(forOrbital: "p3")),
            ],
        ])
        for size in [CGSize(width: 900, height: 600), CGSize(width: 720, height: 240), CGSize(width: 320, height: 84)] {
            for time in [0.0, 40.0] {
                let layout = WarpOrbitLayout(nodes: nodes, size: size, time: time,
                                             extraAngles: ["p1": 1.1, "p2": 2.3, "o1": 0.7,
                                                           WarpOrbitLayout.moonGroupKey(parentID: "p1"): 0.9])
                func body(_ id: String) throws -> WarpOrbitLayout.Body {
                    try graphUnwrap(layout.bodies.first { $0.id == id }, "\(id) has a body")
                }
                func occupants(_ ring: Int) -> [String] {
                    layout.bodies.filter { $0.ring == ring && $0.parent == nil }.map(\.id).sorted()
                }
                let label = "\(Int(size.width))x\(Int(size.height)) t\(Int(time))"
                let (browserBody, socialBody) = (try body("p1"), try body("p2"))
                let (auditBody, reviewBody, researchBody) = (try body("o1"), try body("o2"), try body("p3"))
                try expectEqual(browserBody.sidePilot, .browser, "\(label): Browser is a side pilot")
                try expectEqual(socialBody.sidePilot, .socialMedia, "\(label): SocialMedia is a side pilot")
                try expectEqual(researchBody.sidePilot, .research, "\(label): Research is a side pilot")
                try expectEqual(auditBody.sidePilot, nil, "\(label): an ordinary orbital is not a side pilot")
                try expectEqual(browserBody.ring, WarpOrbitLayout.sidePilotRing, "\(label): Browser is on no pilot ring")
                try expectEqual(socialBody.ring, WarpOrbitLayout.sidePilotRing, "\(label): SocialMedia is on no pilot ring")
                // Fixed left and right of the main pilot, level with it, mirrored, inside the canvas.
                try expectEqual(browserBody.center.y, layout.center.y, "\(label): Browser is level with the pilot")
                try expectEqual(socialBody.center.y, layout.center.y, "\(label): SocialMedia is level with the pilot")
                try expect(browserBody.center.x < layout.center.x, "\(label): Browser is left of the pilot")
                try expect(socialBody.center.x > layout.center.x, "\(label): SocialMedia is right of the pilot")
                try expect(abs((layout.center.x - browserBody.center.x) - (socialBody.center.x - layout.center.x)) < 0.0001,
                           "\(label): the side pilots mirror each other")
                try expectEqual(researchBody.ring, WarpOrbitLayout.sidePilotRing, "\(label): Research is on no pilot ring")
                try expectEqual(researchBody.center.x, layout.center.x, "\(label): Research is centered")
                try expect(researchBody.center.y > (layout.rings.last?.maxY ?? layout.center.y),
                           "\(label): Research sits below the rings")
                let moonReach = layout.moonRadius + min(5, layout.spacing * 0.23)
                try expect(CGRect(origin: .zero, size: size).insetBy(dx: moonReach, dy: moonReach).contains(researchBody.center),
                           "\(label): Research's moon fits at every angle")
                for side in [browserBody, socialBody, researchBody] {
                    let r = layout.sidePilotRadius
                    try expect(CGRect(origin: .zero, size: size).insetBy(dx: r, dy: r).contains(side.center),
                               "\(label): \(side.id) fits inside the canvas")
                    try expect(!side.drawsLink, "\(label): \(side.id) draws no line to the main pilot")
                }
                try expect(abs(layout.pilotRadius - min(20, layout.spacing * 0.48)) < 0.0001,
                           "\(label): the main pilot keeps its size")
                try expect(abs(layout.sidePilotRadius - layout.pilotRadius * 2 / 3) < 0.0001,
                           "\(label): a side pilot is two thirds of the main pilot")
                try expectEqual(auditBody.ring, reviewBody.ring, "\(label): ordinary orbitals still share an inner ring")
                try expectEqual(occupants(auditBody.ring), ["o1", "o2"], "\(label): the shared ring holds only ordinary orbitals")
                try expectEqual(layout.rings.count, 1, "\(label): side pilots add no rings")
                for ringBody in [auditBody, reviewBody] {
                    let bounds = layout.rings[ringBody.ring]
                    let x = (ringBody.center.x - bounds.midX) / (bounds.width / 2)
                    let y = (ringBody.center.y - bounds.midY) / (bounds.height / 2)
                    try expect(abs(x * x + y * y - 1) < 0.0001, "\(label): \(ringBody.id) stays on its pilot ring")
                }
                try expect(auditBody.drawsLink, "\(label): ordinary orbitals link to the pilot")
                // Suborbitals circle their own parent and link to it.
                for (childID, parentBody) in [("s1", auditBody), ("s2", browserBody), ("s4", socialBody), ("s3", researchBody)] {
                    let child = try body(childID)
                    try expectEqual(child.parent?.id, parentBody.id, "\(label): \(childID) hangs off \(parentBody.id)")
                    try expect(child.drawsLink, "\(label): \(childID) links to \(parentBody.id)")
                    try expectEqual(child.ring, parentBody.ring, "\(label): \(childID) travels with its parent")
                    try expectEqual(child.sidePilot, nil, "\(label): a suborbital is never a side pilot")
                    let distance = hypot(child.center.x - parentBody.center.x, child.center.y - parentBody.center.y)
                    try expect(abs(distance - layout.moonRadius) < 0.0001, "\(label): \(childID) circles its parent")
                }
            }
        }
        // The side pilots stay put while extra angles and time change; their moons keep turning.
        let size = CGSize(width: 900, height: 600)
        let a = WarpOrbitLayout(nodes: nodes, size: size, time: 0)
        let b = WarpOrbitLayout(nodes: nodes, size: size, time: 30,
                                extraAngles: ["p1": 2, "p2": 1, "p3": 0.5,
                                              WarpOrbitLayout.moonGroupKey(parentID: "p1"): 1.3,
                                              WarpOrbitLayout.moonGroupKey(parentID: "p3"): 0.8])
        for id in ["p1", "p2", "p3"] {
            try expectEqual(a.bodies.first { $0.id == id }?.center, b.bodies.first { $0.id == id }?.center,
                            "\(id) is fixed beside the pilot")
        }
        try expect(a.bodies.first { $0.id == "s2" }?.center != b.bodies.first { $0.id == "s2" }?.center,
                   "Browser's suborbital keeps circling it")
        try expect(a.bodies.first { $0.id == "s3" }?.center != b.bodies.first { $0.id == "s3" }?.center,
                   "Research's suborbital keeps circling it")
        // Unpinned agents with page names are ordinary crew.
        let plain = WarpOrbitLayout(nodes: [OrbitNode(agent: agent("x", name: "Browser"), children: []),
                                            OrbitNode(agent: agent("y", name: "Research"), children: []),
                                            OrbitNode(agent: audit, children: [])],
                                    size: size, time: 0)
        try expectEqual(Set(plain.bodies.map(\.ring)), [0], "unpinned Browser and Research share the crew ring")
        try expect(plain.bodies.allSatisfy { $0.sidePilot == nil }, "unpinned Browser and Research are ordinary crew")
    },

    Check(name: "warp core: standing page orbitals draw no line to the pilot, their suborbitals still link to them") {
        func agent(_ id: String, name: String, parent: String = Seats.pilot, pinned: Bool = false) -> Subagent {
            Subagent(id: id, parent: parent, target: "codex", name: name, status: .idle, sessionID: nil,
                     replyTo: "owner", hops: 0, currentTask: nil, token: nil, created: 0, started: nil,
                     path: name, pinned: pinned)
        }
        let browser = agent("p1", name: "Browser", pinned: true)
        let social = agent("p2", name: "SocialMedia", pinned: true)
        let research = agent("p3", name: "Research", pinned: true)
        let audit = agent("o1", name: "Audit")
        let fetch = agent("s2", name: "Fetch", parent: SubagentStore.parentValue(forOrbital: "p1"))
        let cite = agent("s3", name: "Cite", parent: SubagentStore.parentValue(forOrbital: "p3"))
        let nodes = WarpOrbitLayout.crewNodes(groups: [
            Seats.pilot: [browser, social, research, audit],
            SubagentStore.parentValue(forOrbital: "p1"): [fetch],
            SubagentStore.parentValue(forOrbital: "p3"): [cite],
        ])
        let layout = WarpOrbitLayout(nodes: nodes, size: CGSize(width: 900, height: 600), time: 0)
        func body(_ id: String) throws -> WarpOrbitLayout.Body {
            try graphUnwrap(layout.bodies.first { $0.id == id }, "\(id) has a body")
        }
        let (browserBody, socialBody, auditBody) = (try body("p1"), try body("p2"), try body("o1"))
        try expect(!browserBody.drawsLink, "Browser draws no center link")
        try expect(!socialBody.drawsLink, "SocialMedia draws no center link")
        try expect(auditBody.drawsLink, "an ordinary parentless orbital still links to the pilot")
        let child = try body("s2")
        try expectEqual(child.parent?.id, "p1", "Browser's suborbital hangs off Browser")
        try expect(child.drawsLink, "Browser's suborbital still links to Browser")
        let researchBody = try body("p3")
        try expect(!researchBody.drawsLink, "Research draws no center link")
        let researchChild = try body("s3")
        try expectEqual(researchChild.parent?.id, "p3", "Research's suborbital hangs off Research")
        try expect(researchChild.drawsLink, "Research's suborbital still links to Research")
    },

    Check(name: "warp core: a working orbital keeps speeding up with no cap") {
        var momentum = OrbitMomentum()
        try expectEqual(momentum.speed, 0, "a new body starts at rest")
        try expectEqual(OrbitMomentum.acceleration, 0.0025, "spin-up is 0.0025 rad/s²")
        try expectEqual(OrbitMomentum.maxStep, 0.1, "one frame step is at most 0.1 s")
        momentum.advance(by: 0.1, status: .working)
        try expect(abs(momentum.speed - 0.0025 * 0.1) < 1e-12, "working accelerates at 0.0025 rad/s²")
        var previous = momentum.speed
        for _ in 0..<100 {
            momentum.advance(by: 0.1, status: .working)
            try expect(momentum.speed > previous, "speed keeps rising while working")
            previous = momentum.speed
        }
        // 4,000 s of work: 0.0025 × 4,000 = 10 rad/s, far past the old 0.55 cap.
        var long = OrbitMomentum()
        for _ in 0..<40_000 { long.advance(by: 0.1, status: .working) }
        try expect(abs(long.speed - 10) < 1e-6, "long work reaches 0.0025 × elapsed (got \(long.speed))")
        try expect(long.speed > 0.55, "no longer stuck at 0.55 rad/s")
        let before = long.speed
        long.advance(by: 0.1, status: .working)
        try expect(long.speed > before, "still rising after a long stretch")
    },

    Check(name: "warp core: idle or failed orbitals decay to a standstill") {
        try expectEqual(OrbitMomentum.deceleration, 0.008, "spin-down is 0.008 rad/s²")
        for status in [Subagent.Status.idle, .failed] {
            var momentum = OrbitMomentum(speed: 0.3)
            momentum.advance(by: 0.1, status: status)
            try expect(abs(momentum.speed - (0.3 - 0.008 * 0.1)) < 1e-12, "\(status): decays at 0.008 rad/s²")
            for _ in 0..<5_000 { momentum.advance(by: 0.1, status: status) }
            try expectEqual(momentum.speed, 0, "\(status): settles at 0")
            let angle = momentum.angle
            momentum.advance(by: 0.1, status: status)
            try expectEqual(momentum.speed, 0, "\(status): never below 0")
            try expectEqual(momentum.angle, angle, "\(status): a body at rest does not move")
            var fast = OrbitMomentum(speed: 3)
            for _ in 0..<5_000 { fast.advance(by: 0.1, status: status) }
            try expectEqual(fast.speed, 0, "\(status): even a fast body comes to rest (3 / 0.008 = 375 s)")
        }
        try expectEqual(OrbitMomentum(speed: -1).speed, 0, "a negative start speed is treated as 0")
    },

    Check(name: "warp core: orbit angle advances by speed times the clamped step") {
        var idle = OrbitMomentum(speed: 0.2)
        idle.advance(by: 0.05, status: .idle)
        let idleSpeed = 0.2 - 0.008 * 0.05
        try expect(abs(idle.angle - idleSpeed * 0.05) < 1e-12, "angle moves by speed × dt")
        var stalled = OrbitMomentum(speed: 0.2)
        stalled.advance(by: 5, status: .idle)
        let stalledSpeed = 0.2 - 0.008 * 0.1
        try expect(abs(stalled.speed - stalledSpeed) < 1e-12, "a long frame is clamped to 0.1 s")
        try expect(abs(stalled.angle - stalledSpeed * 0.1) < 1e-12, "angle uses the clamped step")
        var working = OrbitMomentum(speed: 0.2, angle: 1)
        working.advance(by: 3, status: .working)
        let speed = 0.2 + 0.0025 * 0.1
        try expect(abs(working.speed - speed) < 1e-12, "speed also uses the clamped step")
        try expect(abs(working.angle - (1 + speed * 0.1)) < 1e-12, "angle uses the new speed × the clamped step")
        var backwards = OrbitMomentum(speed: 0.2)
        backwards.advance(by: -1, status: .working)
        try expectEqual(backwards, OrbitMomentum(speed: 0.2), "a negative step does nothing")

        var book: [String: OrbitMomentum] = ["gone": OrbitMomentum(speed: 0.4)]
        OrbitMomentum.advance(&book, statuses: ["a": .working, "b": .idle], by: 0.1)
        try expectEqual(Set(book.keys), ["a", "b"], "bodies that leave are dropped and new ones are added")
        try expectEqual(book["b"]?.speed, 0, "a new idle body stays at rest")
        try expect((book["a"]?.speed ?? 0) > 0, "suborbitals and orbitals share the rule")
    },

    Check(name: "warp core: a ring turns at its members' average speed; moons at their children's average") {
        func agent(_ id: String, name: String? = nil, parent: String = Seats.pilot,
                   status: Subagent.Status, pinned: Bool = false) -> Subagent {
            Subagent(id: id, parent: parent, target: "codex", name: name ?? id, status: status, sessionID: nil,
                     replyTo: "owner", hops: 0, currentTask: nil, token: nil, created: 0, started: nil,
                     path: name ?? id, pinned: pinned)
        }
        func nodes(_ fast: Subagent.Status, _ slow: Subagent.Status) -> [OrbitNode] {
            WarpOrbitLayout.crewNodes(groups: [
                Seats.pilot: [agent("A", status: fast), agent("B", status: slow),
                              agent("R", name: "Research", status: .working, pinned: true),
                              agent("W", name: "Browser", status: .working, pinned: true)],
                SubagentStore.parentValue(forOrbital: "A"): [
                    agent("m1", parent: SubagentStore.parentValue(forOrbital: "A"), status: fast),
                    agent("m2", parent: SubagentStore.parentValue(forOrbital: "A"), status: slow),
                ],
            ])
        }
        try expectEqual(WarpOrbitLayout.ringMembers(nodes: nodes(.idle, .idle)), [["A", "B"]],
                        "A and B share ring 0 and the side pilots join no ring")
        var spin = RingSpin()
        let moonKey = WarpOrbitLayout.moonGroupKey(parentID: "A")
        // A spins up for 20 s while B rests; then both work for 10 s, so their speeds differ.
        for _ in 0..<200 { _ = spin.advance(nodes: nodes(.working, .idle), by: 0.1) }
        for _ in 0..<100 { _ = spin.advance(nodes: nodes(.working, .working), by: 0.1) }
        for (dt, fast, slow) in [(0.05, Subagent.Status.working, Subagent.Status.idle), (5, .working, .working), (0.1, .idle, .working)] {
            let before = spin.advance(nodes: nodes(fast, slow), by: 0)
            let extra = spin.advance(nodes: nodes(fast, slow), by: dt)
            func speed(_ id: String) -> Double { spin.momenta[id]?.speed ?? -1 }
            let step = min(dt, 0.1)
            try expect(speed("A") != speed("B"), "A and B keep their own, different speeds")
            try expectEqual(extra["A"], extra["B"], "both orbitals on one ring get the same extra angle")
            let ringTurn = (extra["A"] ?? 0) - (before["A"] ?? 0)
            try expect(abs(ringTurn - (speed("A") + speed("B")) / 2 * step) < 1e-12,
                       "dt \(dt): the ring step is the average speed × the clamped step")
            try expectEqual(extra["R"], nil, "the Research mark takes no extra angle")
            try expect(speed("R") > 0, "Research has spun up")
            let moonTurn = (extra[moonKey] ?? 0) - (before[moonKey] ?? 0)
            try expect(abs(moonTurn - (speed("m1") + speed("m2")) / 2 * step) < 1e-12,
                       "dt \(dt): the moon group turns at its children's average speed")
            try expect(speed("m1") != speed("m2"), "the children keep their own speeds")
            try expectEqual(extra["W"], nil, "a side pilot gets no extra angle")
            try expect(speed("W") > 0, "a side pilot still keeps its own speed")
        }
        try expect(abs(OrbitMomentum.sharedStep(speeds: [0.2, 0.4], by: 0.05) - 0.3 * 0.05) < 1e-12, "mean speed × dt")
        try expect(abs(OrbitMomentum.sharedStep(speeds: [0.2, 0.4], by: 3) - 0.3 * 0.1) < 1e-12, "the step is clamped")
        try expect(abs(OrbitMomentum.sharedStep(speeds: [0.7], by: 0.1) - 0.7 * 0.1) < 1e-12, "a lone body turns at its own speed")
    },

    Check(name: "warp core: a drag adds to the shared angle and release leaves it") {
        func agent(_ id: String, name: String? = nil, parent: String = Seats.pilot,
                   status: Subagent.Status, pinned: Bool = false) -> Subagent {
            Subagent(id: id, parent: parent, target: "codex", name: name ?? id, status: status, sessionID: nil,
                     replyTo: "owner", hops: 0, currentTask: nil, token: nil, created: 0, started: nil,
                     path: name ?? id, pinned: pinned)
        }
        func nodes(ring: Subagent.Status, moon: Subagent.Status) -> [OrbitNode] {
            WarpOrbitLayout.crewNodes(groups: [
                Seats.pilot: [agent("A", status: ring), agent("B", status: ring),
                              agent("R", name: "Research", status: ring, pinned: true),
                              agent("W", name: "Browser", status: ring, pinned: true),
                              agent("S", name: "SocialMedia", status: ring, pinned: true)],
                SubagentStore.parentValue(forOrbital: "A"): [
                    agent("m1", parent: SubagentStore.parentValue(forOrbital: "A"), status: moon),
                    agent("m2", parent: SubagentStore.parentValue(forOrbital: "A"), status: moon),
                ],
                SubagentStore.parentValue(forOrbital: "W"): [
                    agent("b1", parent: SubagentStore.parentValue(forOrbital: "W"), status: moon),
                ],
                SubagentStore.parentValue(forOrbital: "S"): [
                    agent("s1", parent: SubagentStore.parentValue(forOrbital: "S"), status: moon),
                ],
                SubagentStore.parentValue(forOrbital: "R"): [
                    agent("r1", parent: SubagentStore.parentValue(forOrbital: "R"), status: moon),
                ],
            ])
        }
        let idle = nodes(ring: .idle, moon: .idle)
        let rings = WarpOrbitLayout.ringMembers(nodes: idle)
        try expectEqual(rings, [["A", "B"]],
                        "A and B share the main ring and the side pilots join no ring")
        let ringCount = rings.count
        let moonKey = WarpOrbitLayout.moonGroupKey(parentID: "A")
        let browserKey = WarpOrbitLayout.moonGroupKey(parentID: "W")
        let socialKey = WarpOrbitLayout.moonGroupKey(parentID: "S")
        let researchKey = WarpOrbitLayout.moonGroupKey(parentID: "R")
        let main = 0.4
        let research = 0.15
        let moon = 0.25
        let browser = 0.55
        let social = 0.2

        var spin = RingSpin()
        var twin = RingSpin()
        _ = spin.advance(nodes: idle, by: 0)
        _ = twin.advance(nodes: idle, by: 0)
        let speedsBefore = spin.momenta.mapValues(\.speed)
        spin.add(toRing: 0, delta: main, ringCount: ringCount)
        spin.add(toMoonGroup: researchKey, delta: research)
        spin.add(toMoonGroup: moonKey, delta: moon)
        spin.add(toMoonGroup: browserKey, delta: browser)
        spin.add(toMoonGroup: socialKey, delta: social)
        try expect(abs((spin.ringAngles[0] ?? 0) - main) < 1e-12, "the main ring stores the drag")
        try expect(abs((spin.moonAngles[researchKey] ?? 0) - research) < 1e-12, "Research's moon ring stores its own drag")
        try expect(abs((spin.moonAngles[moonKey] ?? 0) - moon) < 1e-12, "the moon ring stores the drag")
        try expect(abs((spin.moonAngles[browserKey] ?? 0) - browser) < 1e-12, "Browser's ring stores the drag")
        try expect(abs((spin.moonAngles[socialKey] ?? 0) - social) < 1e-12, "Social Media's ring stores the drag")
        try expectEqual(spin.momenta.mapValues(\.speed), speedsBefore, "the drag does not change speeds")

        // Release clears no angle. An idle step adds a zero mean-speed turn, so the drag remains.
        let held = spin.advance(nodes: idle, by: 0)
        _ = twin.advance(nodes: idle, by: 0)
        try expect(abs((held["A"] ?? 0) - main) < 1e-12, "release leaves the main ring angle")
        try expectEqual(held["A"], held["B"], "both bodies on the main ring still share one angle")
        try expect(abs((held[researchKey] ?? 0) - research) < 1e-12, "release leaves Research's moon ring angle")
        try expect(abs((held[moonKey] ?? 0) - moon) < 1e-12, "release leaves the moon ring angle")
        try expect(abs((held[browserKey] ?? 0) - browser) < 1e-12, "release leaves Browser's ring angle")
        try expect(abs((held[socialKey] ?? 0) - social) < 1e-12, "release leaves Social Media's ring angle")
        try expectEqual(held["W"], nil, "the Browser mark itself takes no extra angle")
        try expectEqual(held["S"], nil, "the Social Media mark itself takes no extra angle")
        try expectEqual(held["R"], nil, "the Research mark itself takes no extra angle")
        try expectEqual(spin.momenta, twin.momenta, "release does not change momentum")

        let size = CGSize(width: 720, height: 240)
        let still = WarpOrbitLayout(nodes: idle, size: size, time: 0)
        let dragged = WarpOrbitLayout(nodes: idle, size: size, time: 0, extraAngles: held)
        func phase(_ layout: WarpOrbitLayout, _ id: String) throws -> Double {
            let body = try graphUnwrap(layout.bodies.first { $0.id == id }, "\(id) has a body")
            if let parent = body.parent {
                let origin = try graphUnwrap(layout.bodies.first { $0.id == parent.id }, "\(id) has a parent")
                return atan2(body.center.y - origin.center.y, body.center.x - origin.center.x)
            }
            let bounds = layout.rings[body.ring]
            return atan2(Double((body.center.y - bounds.midY) / (bounds.height / 2)),
                         Double((body.center.x - bounds.midX) / (bounds.width / 2)))
        }
        func turned(_ id: String) throws -> Double {
            var delta = try phase(dragged, id) - phase(still, id)
            while delta < 0 { delta += 2 * .pi }
            while delta >= 2 * .pi { delta -= 2 * .pi }
            return delta
        }
        func gap(_ layout: WarpOrbitLayout, _ a: String, _ b: String) throws -> Double {
            var delta = try phase(layout, a) - phase(layout, b)
            while delta <= -.pi { delta += 2 * .pi }
            while delta > .pi { delta -= 2 * .pi }
            return delta
        }
        let turnA = try turned("A")
        let turnB = try turned("B")
        let turnR = try turned("r1")
        let turnM1 = try turned("m1")
        let turnM2 = try turned("m2")
        let turnB1 = try turned("b1")
        let turnS1 = try turned("s1")
        let mainGap = try gap(still, "A", "B") - gap(dragged, "A", "B")
        let moonGap = try gap(still, "m1", "m2") - gap(dragged, "m1", "m2")
        try expect(abs(turnA - main) < 1e-6, "A turns by the main ring drag")
        try expect(abs(turnB - main) < 1e-6, "B turns by the same drag")
        try expect(abs(mainGap) < 1e-6, "the main ring keeps its spacing")
        try expect(abs(turnR - research) < 1e-6, "Research's moon ring turns by its drag")
        try expect(abs(turnM1 - moon) < 1e-6, "a moon turns by the moon ring drag")
        try expect(abs(turnM2 - moon) < 1e-6, "its sibling turns by the same drag")
        try expect(abs(moonGap) < 1e-6, "the moon ring keeps its spacing")
        try expect(abs(turnB1 - browser) < 1e-6, "Browser's moon ring turns by its drag")
        try expect(abs(turnS1 - social) < 1e-6, "Social Media's moon ring turns by its drag")
        let stillBrowser = try graphUnwrap(still.bodies.first { $0.id == "W" }, "Browser has a body")
        let stillSocial = try graphUnwrap(still.bodies.first { $0.id == "S" }, "Social Media has a body")
        let draggedBrowser = try graphUnwrap(dragged.bodies.first { $0.id == "W" }, "Browser stays in the dragged layout")
        let draggedSocial = try graphUnwrap(dragged.bodies.first { $0.id == "S" }, "Social Media stays in the dragged layout")
        try expectEqual(stillBrowser.center, draggedBrowser.center, "Browser's mark stays fixed")
        try expectEqual(stillSocial.center, draggedSocial.center, "Social Media's mark stays fixed")

        // The average-speed step is added on top of the drag. It does not replace it.
        let step = 0.1
        let before = spin.ringAngles[0] ?? 0
        let spun = spin.advance(nodes: nodes(ring: .working, moon: .idle), by: step)
        _ = twin.advance(nodes: nodes(ring: .working, moon: .idle), by: step)
        let turn = OrbitMomentum.acceleration * step * step
        try expect(abs((spun["A"] ?? 0) - (before + turn)) < 1e-9,
                   "the main ring keeps the drag and then advances by the average-speed step")
        try expectEqual(spun["A"], spun["B"], "the spinning ring stays rigid")
        try expect(abs((spun[moonKey] ?? 0) - moon) < 1e-12, "an idle moon ring keeps the drag through the next step")
        try expect(abs((spun[browserKey] ?? 0) - browser) < 1e-12, "Browser's ring keeps the drag through the next step")
        try expect(abs((spun[socialKey] ?? 0) - social) < 1e-12, "Social Media's ring keeps the drag through the next step")
        try expectEqual(spun["W"], nil, "a side pilot still gets no extra angle while its ring keeps the drag")
        try expectEqual(spin.momenta, twin.momenta, "the drag does not change the average-speed spin")

        let kept = spin.ringAngles[0]
        let keptMoon = spin.moonAngles[moonKey]
        spin.add(toRing: 0, delta: .nan, ringCount: ringCount)
        spin.add(toRing: 0, delta: .infinity, ringCount: ringCount)
        spin.add(toRing: -1, delta: 1, ringCount: ringCount)
        spin.add(toRing: ringCount, delta: 1, ringCount: ringCount)
        spin.add(toMoonGroup: moonKey, delta: .nan)
        try expectEqual(spin.ringAngles[0], kept, "a non-finite or out-of-range drag is ignored")
        try expectEqual(spin.moonAngles[moonKey], keptMoon, "a non-finite moon drag is ignored")
        try expectEqual(spin.ringAngles[ringCount], nil, "a ring index past the crew is not stored")

        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard let view = try? String(contentsOf: root.appendingPathComponent("Sources/CommsDeck/WarpCoreView.swift"),
                                     encoding: .utf8) else {
            throw CheckFailure(message: "cannot read WarpCoreView.swift; run the self-checks from the package root")
        }
        try expect(view.contains("spin.add(toRing:"), "the view adds a drag to the pilot ring angle")
        try expect(view.contains("spin.add(toMoonGroup:"), "the view adds a drag to the moon group angle")
        try expect(view.contains("DragGesture(minimumDistance: 3, coordinateSpace: .named(\"warpCore\"))"),
                   "the drag is a click-hold on the core's coordinate space")
        try expect(view.contains(".allowsHitTesting(false)"), "the ring strokes do not receive hits")
        guard let end = view.range(of: "func dragEnded()") else {
            throw CheckFailure(message: "dragEnded is missing")
        }
        let after = view[end.upperBound...]
        let stop = after.range(of: "private func")?.lowerBound ?? after.endIndex
        let release = after[..<stop]
        try expect(!release.contains("add(") && !release.contains("ringAngles") && !release.contains("moonAngles"),
                   "release clears the gesture and does not reset the shared angle")
    },

    Check(name: "warp core: Reduce Motion does not advance the spin") {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard let view = try? String(contentsOf: root.appendingPathComponent("Sources/CommsDeck/WarpCoreView.swift"),
                                     encoding: .utf8) else {
            throw CheckFailure(message: "cannot read WarpCoreView.swift; run the self-checks from the package root")
        }
        guard let guardRange = view.range(of: "guard !reduceMotion else {"),
              let advanceRange = view.range(of: "ringSpin.advance(") else {
            throw CheckFailure(message: "OrbitSpin guards Reduce Motion before advancing momentum")
        }
        try expect(guardRange.lowerBound < advanceRange.lowerBound, "the Reduce Motion guard runs before any advance")
        let body = view[guardRange.upperBound...].prefix(120)
        try expect(body.contains("return [:]"), "Reduce Motion returns no extra angles")
        try expect(view.contains("paused: reduceMotion"), "the timeline pauses under Reduce Motion")
        try expect(!view.contains("OrbitMomentum.cap") && !view.contains("OrbitMomentum.floor"),
                   "the view uses no cap or floor")
    },

    Check(name: "warp core: a larger extra angle moves a body ahead of its ring sibling") {
        let nodes = [OrbitNode(agent: try layoutAgent("A"), children: []),
                     OrbitNode(agent: try layoutAgent("B"), children: [])]
        let size = CGSize(width: 720, height: 240)
        let still = WarpOrbitLayout(nodes: nodes, size: size, time: 0)
        let empty = WarpOrbitLayout(nodes: nodes, size: size, time: 0, extraAngles: [:])
        try expectEqual(still.bodies.map(\.center), empty.bodies.map(\.center), "no extra angle keeps the even slots")
        let spun = WarpOrbitLayout(nodes: nodes, size: size, time: 0, extraAngles: ["A": 0.4, "B": 0.1])
        func phase(_ layout: WarpOrbitLayout, _ id: String) throws -> Double {
            let body = try graphUnwrap(layout.bodies.first { $0.id == id }, "\(id) has a body")
            let bounds = layout.rings[body.ring]
            return atan2(Double((body.center.y - bounds.midY) / (bounds.height / 2)),
                         Double((body.center.x - bounds.midX) / (bounds.width / 2)))
        }
        func turned(_ id: String) throws -> Double {
            var delta = try phase(spun, id) - phase(still, id)
            while delta < 0 { delta += 2 * .pi }
            return delta
        }
        try expectEqual(spun.bodies.map(\.ring), still.bodies.map(\.ring), "extra angle never changes the ring")
        let (turnA, turnB) = (try turned("A"), try turned("B"))
        try expect(abs(turnA - 0.4) < 1e-9, "A turns by its own extra angle")
        try expect(abs(turnB - 0.1) < 1e-9, "B turns by its own extra angle")
        try expect(turnA > turnB, "the faster body moves ahead of its sibling")
    },

    Check(name: "warp core: multiple recipients produce one broadcast even if a recipient is offline") {
        let scene = WarpCoreScene(
            seats: [.init(id: "grok", presence: .idle, pendingCount: 0)],
            recentNotes: [
                sceneNote("1", from: "owner", to: "grok+offline"),
                sceneNote("2", from: "owner", to: "grok+grok"),
            ]
        )
        try expectEqual(scene.broadcasts.map(\.id), ["1"], "one streak for the original note")
        try expectEqual(scene.broadcasts.first?.recipientIDs, ["grok", "offline"], "original recipients")
        try expectEqual(scene.broadcasts.first?.origin, .center, "owner broadcast starts at core")
        try expectEqual(scene.comets.map(\.id), ["2"], "repeated recipient is still one seat")
        try expect(WarpCoreScene(seats: [], recentNotes: []).planets.isEmpty, "empty scene has no planets")
    },
]

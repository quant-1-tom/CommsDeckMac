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
    Check(name: "warp core: overflowing crews get wider rings with every parent link") {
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
                try expectEqual(layout.rings.count, 5, "a maximum-size crew uses five rings")
                try expectEqual(Set(layout.bodies.map(\.id)), Set(nodes.map(\.id) + Array(expected.keys)),
                                "each agent has its own body")
                let bodies = Dictionary(uniqueKeysWithValues: layout.bodies.map { ($0.id, $0) })
                for (inner, outer) in zip(layout.rings, layout.rings.dropFirst()) {
                    try expect(outer.width > inner.width && outer.height > inner.height, "each ring is wider")
                }
                try expectOuterRingsOpenWider(layout, "maximum crew")
                for body in layout.bodies {
                    let bounds = layout.rings[body.ring]
                    let x = (body.center.x - bounds.midX) / (bounds.width / 2)
                    let y = (body.center.y - bounds.midY) / (bounds.height / 2)
                    try expect(abs(x * x + y * y - 1) < 0.0001, "body remains on its assigned ring")
                    try expect(CGRect(origin: .zero, size: size).contains(body.center), "body fits in the viewport")
                    try expectEqual(body.parent?.id, expected[body.id], "connector belongs to the actual parent")
                    if let parent = body.parent.flatMap({ bodies[$0.id] }) {
                        try expect(body.ring > parent.ring, "child stays outside its parent's ring")
                    }
                }
            }
        }
        let size = CGSize(width: 720, height: 240)
        let small = WarpOrbitLayout(nodes: Array(nodes.prefix(1)), size: size, time: 0)
        try expectEqual(small.rings.count, 2, "one orbital with ten children needs only the two inner rings")
        try expectOuterRingsOpenWider(small, "two inner rings")
        let overflow = WarpOrbitLayout(nodes: Array(nodes.prefix(2)), size: size, time: 0)
        try expectEqual(overflow.rings.count, 3, "twenty children need one outer ring")
        try expectEqual(overflow.bodies.filter { $0.ring == 2 }.count, 8, "eight children spill onto the third ring")
        try expectOuterRingsOpenWider(overflow, "first outer ring")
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

    Check(name: "warp core: each standing page orbital sits alone on its own ring outside the shared crew rings") {
        func agent(_ id: String, name: String, parent: String = Seats.pilot, pinned: Bool = false) -> Subagent {
            Subagent(id: id, parent: parent, target: "codex", name: name, status: .idle, sessionID: nil,
                     replyTo: "owner", hops: 0, currentTask: nil, token: nil, created: 0, started: nil,
                     path: name, pinned: pinned)
        }
        // SocialMedia is listed first to prove the order follows PageSource, not the input.
        let social = agent("p2", name: "SocialMedia", pinned: true)
        let browser = agent("p1", name: "Browser", pinned: true)
        let audit = agent("o1", name: "Audit")
        let review = agent("o2", name: "Review", pinned: true)
        let lint = agent("s1", name: "Lint", parent: SubagentStore.parentValue(forOrbital: "o1"))
        let fetch = agent("s2", name: "Fetch", parent: SubagentStore.parentValue(forOrbital: "p1"))
        let nodes = WarpOrbitLayout.crewNodes(groups: [
            Seats.pilot: [social, audit, browser, review],
            SubagentStore.parentValue(forOrbital: "o1"): [lint],
            SubagentStore.parentValue(forOrbital: "p1"): [fetch],
        ])
        let layout = WarpOrbitLayout(nodes: nodes, size: CGSize(width: 900, height: 600), time: 0)
        func ring(_ id: String) throws -> Int {
            try graphUnwrap(layout.bodies.first { $0.id == id }?.ring, "\(id) has a body")
        }
        func occupants(_ ring: Int) -> [String] { layout.bodies.filter { $0.ring == ring }.map(\.id).sorted() }
        let (auditRing, reviewRing, lintRing) = (try ring("o1"), try ring("o2"), try ring("s1"))
        let (browserRing, socialRing, fetchRing) = (try ring("p1"), try ring("p2"), try ring("s2"))
        try expectEqual(auditRing, reviewRing, "ordinary orbitals still share an inner ring")
        try expectEqual(occupants(auditRing), ["o1", "o2"], "the shared ring holds only ordinary orbitals")
        try expect(browserRing != socialRing, "Browser and SocialMedia are on different rings")
        try expectEqual(occupants(browserRing), ["p1"], "Browser's ring holds only Browser")
        try expectEqual(occupants(socialRing), ["p2"], "SocialMedia's ring holds only SocialMedia")
        let crewOuter = max(auditRing, lintRing)
        try expect(browserRing > crewOuter && socialRing > crewOuter, "page rings sit outside the shared crew rings")
        try expect(browserRing < socialRing, "page rings follow PageSource order")
        try expectEqual(fetchRing, browserRing + 1, "a page orbital's suborbital is on the ring just outside it")
        try expectEqual(occupants(fetchRing), ["s2"], "the page suborbital does not share a page orbital's ring")
        try expectEqual(layout.rings.count, 5, "two crew rings, then Browser, its suborbital, SocialMedia")
        // An unpinned orbital that happens to be called Browser is ordinary crew.
        let plain = WarpOrbitLayout(nodes: [OrbitNode(agent: agent("x", name: "Browser"), children: []),
                                            OrbitNode(agent: audit, children: [])],
                                    size: CGSize(width: 900, height: 600), time: 0)
        try expectEqual(Set(plain.bodies.map(\.ring)), [0], "an unpinned Browser shares the crew ring")
    },

    Check(name: "warp core: a working orbital spins up toward the cap") {
        var momentum = OrbitMomentum()
        try expectEqual(momentum.speed, OrbitMomentum.floor, "a new body starts at the floor drift")
        try expectEqual(OrbitMomentum.floor, 0.035, "floor is today's drift")
        try expectEqual(OrbitMomentum.cap, 0.55, "cap is 0.55 rad/s")
        momentum.advance(by: 0.1, status: .working)
        try expect(abs(momentum.speed - (0.035 + 0.0025 * 0.1)) < 1e-12, "working accelerates at 0.0025 rad/s²")
        var previous = momentum.speed
        for _ in 0..<100 {
            momentum.advance(by: 0.1, status: .working)
            try expect(momentum.speed > previous, "speed keeps rising while working")
            previous = momentum.speed
        }
        for _ in 0..<3_000 { momentum.advance(by: 0.1, status: .working) }
        try expectEqual(momentum.speed, OrbitMomentum.cap, "long work reaches the cap and stops there")
        momentum.advance(by: 0.1, status: .working)
        try expectEqual(momentum.speed, OrbitMomentum.cap, "never above the cap")
    },

    Check(name: "warp core: idle or failed orbitals decay to the floor and not under it") {
        for status in [Subagent.Status.idle, .failed] {
            var momentum = OrbitMomentum(speed: 0.3)
            momentum.advance(by: 0.1, status: status)
            try expect(abs(momentum.speed - (0.3 - 0.008 * 0.1)) < 1e-12, "\(status): decays at 0.008 rad/s²")
            for _ in 0..<5_000 { momentum.advance(by: 0.1, status: status) }
            try expectEqual(momentum.speed, OrbitMomentum.floor, "\(status): settles at the floor")
            momentum.advance(by: 0.1, status: status)
            try expectEqual(momentum.speed, OrbitMomentum.floor, "\(status): never under the floor")
        }
    },

    Check(name: "warp core: orbit angle advances by speed times the clamped step") {
        var idle = OrbitMomentum()
        idle.advance(by: 0.05, status: .idle)
        try expect(abs(idle.angle - 0.035 * 0.05) < 1e-12, "angle moves by speed × dt")
        var stalled = OrbitMomentum()
        stalled.advance(by: 5, status: .idle)
        try expect(abs(stalled.angle - 0.035 * 0.1) < 1e-12, "a long frame is clamped to 0.1 s")
        var working = OrbitMomentum(speed: 0.2, angle: 1)
        working.advance(by: 3, status: .working)
        let speed = 0.2 + 0.0025 * 0.1
        try expect(abs(working.speed - speed) < 1e-12, "speed also uses the clamped step")
        try expect(abs(working.angle - (1 + speed * 0.1)) < 1e-12, "angle uses the new speed × the clamped step")
        var backwards = OrbitMomentum()
        backwards.advance(by: -1, status: .working)
        try expectEqual(backwards, OrbitMomentum(), "a negative step does nothing")

        var book: [String: OrbitMomentum] = ["gone": OrbitMomentum(speed: 0.4)]
        OrbitMomentum.advance(&book, statuses: ["a": .working, "b": .idle], by: 0.1)
        try expectEqual(Set(book.keys), ["a", "b"], "bodies that leave are dropped and new ones are added")
        try expect(abs((book["b"]?.speed ?? 0) - OrbitMomentum.floor) < 1e-12, "a new body starts at the floor")
        try expect((book["a"]?.speed ?? 0) > OrbitMomentum.floor, "suborbitals and orbitals share the rule")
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

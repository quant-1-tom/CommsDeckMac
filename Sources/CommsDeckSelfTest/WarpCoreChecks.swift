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

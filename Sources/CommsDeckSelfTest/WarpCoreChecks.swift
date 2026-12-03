import CommsDeckCore
import Foundation

private func sceneNote(_ id: String, from: String, to: String) -> Note {
    Note(id: id, from: from, to: to, time: "", machine: "", quiet: false, isPrivate: false, text: "")
}

let warpCoreChecks: [Check] = [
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

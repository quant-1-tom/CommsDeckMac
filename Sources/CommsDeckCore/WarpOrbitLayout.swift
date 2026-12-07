import CoreGraphics
import Foundation

/// Concentric tracks around the pilot, with each child on a ring outside its parent.
/// Ordinary orbitals share the inner rings; each standing page orbital (Browser, Social Media)
/// sits alone on its own ring outside them.
/// The first two rings share one pitch. Each ring after that steps farther out, so a
/// larger crew still shows which body belongs to which parent.
public struct WarpOrbitLayout {
    public struct Body: Identifiable {
        public let agent: Subagent
        public let parent: Subagent?
        public let ring: Int
        public let center: CGPoint
        public var id: String { agent.id }
    }

    public let center: CGPoint
    public let rings: [CGRect]
    public let bodies: [Body]
    public let spacing: CGFloat

    public init(nodes: [OrbitNode], size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var tracks: [[(agent: Subagent, parent: Subagent?)]] = []
        func addTracks(_ agents: [(agent: Subagent, parent: Subagent?)]) {
            var remaining = agents[...]
            while !remaining.isEmpty {
                // Capacity grows with circumference, keeping room for each body.
                let count = min(6 * (tracks.count + 1), remaining.count)
                tracks.append(Array(remaining.prefix(count)))
                remaining = remaining.dropFirst(count)
            }
        }

        // Ordinary orbitals and their suborbitals share the inner rings.
        let crew = nodes.filter { PageSource.standing($0.agent) == nil }
        addTracks(crew.map { ($0.agent, nil) })
        addTracks(crew.flatMap { node in node.children.map { ($0.agent, node.agent) } })

        // Each standing page orbital then gets a ring of its own, in page-source order, with its
        // suborbitals on the ring(s) just outside it.
        let pages = nodes.compactMap { node in PageSource.standing(node.agent).map { (source: $0, node: node) } }
            .sorted { ($0.source.order, $0.node.agent.id) < ($1.source.order, $1.node.agent.id) }
        for page in pages {
            tracks.append([(page.node.agent, nil)])
            addTracks(page.node.children.map { ($0.agent, page.node.agent) })
        }

        // Weights are the gap that reaches each ring, in units of the inner pitch.
        // Rings 0 and 1 stay on that pitch. Ring 2 and later each open by `outerRingGrowth`.
        let weights = (0..<tracks.count).map { Self.ringGapWeight(index: $0) }
        let total = weights.reduce(0, +) + 0.6
        let outerY = max(0, center.y - 5)
        let outerX = min(max(0, center.x - 5), 1.8 * outerY)
        let stepX = outerX / total
        let stepY = outerY / total
        self.center = center
        spacing = min(stepX, stepY)
        var covered: CGFloat = 0
        rings = weights.map { weight in
            covered += weight
            let rx = covered * stepX
            let ry = covered * stepY
            return CGRect(x: center.x - rx, y: center.y - ry, width: 2 * rx, height: 2 * ry)
        }
        let rotation = (time * 0.035).truncatingRemainder(dividingBy: 2 * .pi)
        bodies = zip(tracks, rings).enumerated().flatMap { ring, track in
            let (agents, bounds) = track
            return agents.enumerated().map { index, entry in
                let angle = -.pi / 2 + rotation + Double(ring) * 0.23 + 2 * .pi * Double(index) / Double(agents.count)
                return Body(agent: entry.agent, parent: entry.parent, ring: ring,
                            center: CGPoint(x: center.x + bounds.width / 2 * cos(angle),
                                            y: center.y + bounds.height / 2 * sin(angle)))
            }
        }
    }

    /// Each ring past the second opens this much wider than the gap before it.
    private static let outerRingGrowth: CGFloat = 1.5

    /// The crew the warp core shows: the pilot's tree, plus the sub-agents a seat started
    /// while answering a note. Those records hang off the seat (their parent is a seat id),
    /// not the pilot's tree — Vibe is never the pilot, so this is where its suborbitals
    /// live — and without this they would never appear in the core. They orbit the center
    /// like tree orbitals. Tree keys are `"pilot"` and `"sub:<orbitalID>"`; every other
    /// key is a seat.
    public static func crewNodes(groups: [String: [Subagent]]) -> [OrbitNode] {
        let tree = (groups[SubagentStore.pilotQueue] ?? []).map { parent in
            OrbitNode(
                agent: parent,
                children: (groups[SubagentStore.parentValue(forOrbital: parent.id)] ?? [])
                    .map { OrbitNode(agent: $0, children: []) }
            )
        }
        let seatCrew = groups
            .filter { $0.key != SubagentStore.pilotQueue && !$0.key.hasPrefix(SubagentStore.orbitalParentPrefix) }
            .values
            .flatMap { $0 }
            .sorted { ($0.created, $0.id) < ($1.created, $1.id) }
            .map { OrbitNode(agent: $0, children: []) }
        return tree + seatCrew
    }

    /// Pitch of the gap that reaches ring `index`. The first two rings share a pitch of 1.
    private static func ringGapWeight(index: Int) -> CGFloat {
        guard index >= 2 else { return 1 }
        var weight: CGFloat = 1
        for _ in 1...(index - 1) {
            weight *= outerRingGrowth
        }
        return weight
    }
}

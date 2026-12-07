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

    /// `time` turns every ring together at the floor drift (`time × 0.035`); the geometry checks
    /// use it. The live view passes `time: 0` and gives each body its own integrated angle in
    /// `extraAngles` (keyed by agent id, from `OrbitMomentum`), added on top of its even slot,
    /// so the shared drift is never applied on top of an integrated angle.
    public init(nodes: [OrbitNode], size: CGSize, time: TimeInterval, extraAngles: [String: Double] = [:]) {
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
                    + (extraAngles[entry.agent.id] ?? 0)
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

/// How fast one Warp Core body turns around the pilot. Working spins it up toward `cap`;
/// idle or failed lets it decay back to the `floor` drift, never below it.
public struct OrbitMomentum: Equatable, Sendable {
    /// Today's slow drift, in rad/s. A new body starts here.
    public static let floor: Double = 0.035
    /// The fastest a body turns, in rad/s.
    public static let cap: Double = 0.55
    /// Spin-up while working, in rad/s².
    public static let acceleration: Double = 0.0025
    /// Spin-down while idle or failed, in rad/s².
    public static let deceleration: Double = 0.008
    /// Longest step one frame may take, in seconds (a stalled frame does not jump the body).
    public static let maxStep: TimeInterval = 0.1

    public private(set) var speed: Double
    /// Extra angle accumulated so far, in radians, kept within one turn.
    public private(set) var angle: Double

    public init(speed: Double = OrbitMomentum.floor, angle: Double = 0) {
        self.speed = min(max(speed, Self.floor), Self.cap)
        self.angle = angle
    }

    /// Advances by `dt` seconds (clamped to `0...maxStep`): the speed changes first, then the
    /// angle moves by the new speed times the clamped step.
    public mutating func advance(by dt: TimeInterval, status: Subagent.Status) {
        let step = min(max(dt, 0), Self.maxStep)
        switch status {
        case .working: speed = min(Self.cap, speed + Self.acceleration * step)
        case .idle, .failed: speed = max(Self.floor, speed - Self.deceleration * step)
        }
        angle = (angle + speed * step).truncatingRemainder(dividingBy: 2 * .pi)
    }

    /// Advances one momentum per agent: new agents start at the floor, agents that left are
    /// dropped, and every remaining one takes the same step.
    public static func advance(_ momenta: inout [String: OrbitMomentum],
                               statuses: [String: Subagent.Status], by dt: TimeInterval) {
        momenta = momenta.filter { statuses[$0.key] != nil }
        for (id, status) in statuses {
            momenta[id, default: OrbitMomentum()].advance(by: dt, status: status)
        }
    }
}

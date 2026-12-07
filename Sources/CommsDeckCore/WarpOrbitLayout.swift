import CoreGraphics
import Foundation

/// Concentric tracks around the pilot for orbitals, with each suborbital on a small path
/// around its own parent body (a moon), never on a pilot ring of its own.
/// Ordinary orbitals share the inner rings. Browser and Social Media sit level with the
/// main pilot on its left and right, and Research Mode sits below it. These three smaller
/// pilots are fixed outside the shared rings, with suborbitals circling each of them.
/// The first two rings share one pitch. Each ring after that steps farther out, so a
/// larger crew still shows which body belongs to which parent.
public struct WarpOrbitLayout {
    public struct Body: Identifiable {
        public let agent: Subagent
        public let parent: Subagent?
        /// The pilot ring this body (or, for a suborbital, its parent) travels on;
        /// `WarpOrbitLayout.sidePilotRing` (-1) for a side pilot and its suborbitals.
        public let ring: Int
        public let center: CGPoint
        public var id: String { agent.id }
        /// The source represented by this smaller pilot mark.
        public var sidePilot: PageSource? {
            guard parent == nil, ring == WarpOrbitLayout.sidePilotRing else { return nil }
            return PageSource.standing(agent)
        }

        /// Whether the core draws a line to this body: from its parent, or from the pilot when
        /// it has none. A standing page agent with no parent gets no
        /// line to the pilot; its own suborbitals still link to it.
        public var drawsLink: Bool {
            !(parent == nil && PageSource.standing(agent) != nil)
        }
    }

    public let center: CGPoint
    public let rings: [CGRect]
    public let bodies: [Body]
    public let spacing: CGFloat
    /// Radius of the small path a suborbital follows around its parent body.
    public let moonRadius: CGFloat

    /// The `extraAngles` key that turns all suborbitals of one parent together, so siblings
    /// keep their even spacing however their own work changes.
    public static func moonGroupKey(parentID: String) -> String { "moons:\(parentID)" }

    /// Largest moon path, in points: wide enough to clear a full-size orbital plus a suborbital.
    public static let maxMoonRadius: CGFloat = 26

    /// The `ring` of a side pilot (and its suborbitals): it sits on no pilot ring.
    public static let sidePilotRing = -1

    /// The page sources drawn as side pilots, to the left, right, and below the main pilot.
    public static let sidePilotSources: [PageSource] = [.browser, .socialMedia, .research]

    /// Radius of the main pilot mark, in points (the Warp Core view draws it at this size).
    public var pilotRadius: CGFloat { min(20, spacing * 0.48) }

    /// Radius of a side pilot mark: two thirds of the main pilot's.
    public var sidePilotRadius: CGFloat { pilotRadius * 2 / 3 }

    /// Maximum room reserved at an edge for a side pilot and its moons.
    private static let sidePilotReach: CGFloat = 2 * (20 * 2 / 3 + maxMoonRadius + 5 + 4)

    /// `time` turns every ring together at a fixed drift (`time × 0.035`); the geometry checks
    /// use it. The live view passes `time: 0` and gives each body its own integrated angle in
    /// `extraAngles` (keyed by agent id, from `OrbitMomentum`), added on top of its even slot,
    /// so the shared drift is never applied on top of an integrated angle.
    public init(nodes: [OrbitNode], size: CGSize, time: TimeInterval, extraAngles: [String: Double] = [:]) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let (tracks, sides) = Self.assignTracks(nodes)

        // Weights are the gap that reaches each ring, in units of the inner pitch.
        // Rings 0 and 1 stay on that pitch. Ring 2 and later each open by `outerRingGrowth`.
        let weights = (0..<tracks.count).map { Self.ringGapWeight(index: $0) }
        let total = weights.reduce(0, +) + 0.6
        // Reserve room for the fixed pilots and their moons at the sides and bottom.
        let reservedX = sides[.browser] == nil && sides[.socialMedia] == nil
            ? 0 : min(Self.sidePilotReach, center.x * 0.5)
        let reservedY = sides[.research] == nil ? 0 : min(Self.sidePilotReach, center.y * 0.5)
        let availableY = max(0, center.y - 5)
        let outerX = min(max(0, center.x - 5 - reservedX), 1.8 * availableY)
        let outerY = max(0, availableY - reservedY)
        let stepX = outerX / total
        let stepY = outerY / total
        self.center = center
        spacing = min(stepX, stepY)
        moonRadius = min(spacing * 0.5, Self.maxMoonRadius)
        var covered: CGFloat = 0
        rings = weights.map { weight in
            covered += weight
            let rx = covered * stepX
            let ry = covered * stepY
            return CGRect(x: center.x - rx, y: center.y - ry, width: 2 * rx, height: 2 * ry)
        }
        let rotation = (time * 0.035).truncatingRemainder(dividingBy: 2 * .pi)
        let orbitals = zip(tracks, rings).enumerated().flatMap { ring, track in
            let (agents, bounds) = track
            return agents.enumerated().map { index, entry in
                let angle = -.pi / 2 + rotation + Double(ring) * 0.23 + 2 * .pi * Double(index) / Double(agents.count)
                    + (extraAngles[entry.id] ?? 0)
                return Body(agent: entry, parent: nil, ring: ring,
                            center: CGPoint(x: center.x + bounds.width / 2 * cos(angle),
                                            y: center.y + bounds.height / 2 * sin(angle)))
            }
        }

        // Fixed pilot marks sit outside the rings. Clamp Research inward for moon clearance.
        let ringReachX = rings.last.map { $0.width / 2 } ?? min(outerX, 40)
        let ringReachY = rings.last.map { $0.height / 2 } ?? min(outerY, 40)
        let sideOffset = max(0, min(ringReachX + reservedX / 2, center.x - reservedX / 2))
        let moonReach = moonRadius + min(5, spacing * 0.23)
        let researchClearance = max(min(20, spacing * 0.48) * 2 / 3, moonReach) + 4
        let bottomOffset = max(0, min(ringReachY + reservedY / 2, center.y - researchClearance))
        let sideBodies = Self.sidePilotSources.compactMap { source -> Body? in
            guard let agent = sides[source] else { return nil }
            let position: CGPoint
            switch source {
            case .browser: position = CGPoint(x: center.x - sideOffset, y: center.y)
            case .socialMedia: position = CGPoint(x: center.x + sideOffset, y: center.y)
            case .research: position = CGPoint(x: center.x, y: center.y + bottomOffset)
            }
            return Body(agent: agent, parent: nil, ring: Self.sidePilotRing, center: position)
        }

        // Suborbitals circle their parent body, evenly spaced, the whole group turning together.
        let placed = Dictionary(uniqueKeysWithValues: (orbitals + sideBodies).map { ($0.id, $0) })
        let moonRadius = self.moonRadius
        let moons = nodes.flatMap { node -> [Body] in
            guard let parent = placed[node.agent.id], !node.children.isEmpty else { return [] }
            let turn = extraAngles[Self.moonGroupKey(parentID: node.agent.id)] ?? 0
            return node.children.enumerated().map { index, child in
                let angle = -.pi / 2 + rotation + turn + 2 * .pi * Double(index) / Double(node.children.count)
                return Body(agent: child.agent, parent: node.agent, ring: parent.ring,
                            center: CGPoint(x: parent.center.x + moonRadius * cos(angle),
                                            y: parent.center.y + moonRadius * sin(angle)))
            }
        }
        bodies = orbitals + sideBodies + moons
    }

    /// Which orbitals ride each pilot ring (inner first), and which agent is each side pilot.
    /// Ordinary orbitals share the inner rings. The first standing agent for each side-pilot
    /// source gets a fixed position, and any additional standing agents get individual rings.
    private static func assignTracks(_ nodes: [OrbitNode]) -> (tracks: [[Subagent]], sides: [PageSource: Subagent]) {
        var tracks: [[Subagent]] = []
        var remaining = nodes.filter { PageSource.standing($0.agent) == nil }.map(\.agent)[...]
        while !remaining.isEmpty {
            // Capacity grows with circumference, keeping room for each body.
            let count = min(6 * (tracks.count + 1), remaining.count)
            tracks.append(Array(remaining.prefix(count)))
            remaining = remaining.dropFirst(count)
        }

        let standing = nodes.compactMap { node in PageSource.standing(node.agent).map { (source: $0, node: node) } }
            .sorted { ($0.source.order, $0.node.agent.id) < ($1.source.order, $1.node.agent.id) }
        var sides: [PageSource: Subagent] = [:]
        for page in standing {
            if sidePilotSources.contains(page.source), sides[page.source] == nil {
                sides[page.source] = page.node.agent
            } else {
                tracks.append([page.node.agent])
            }
        }
        return (tracks, sides)
    }

    /// Agent ids on each pilot ring, inner first, exactly as the layout places them. Side pilots
    /// and suborbitals ride no pilot ring and are not listed.
    public static func ringMembers(nodes: [OrbitNode]) -> [[String]] {
        assignTracks(nodes).tracks.map { $0.map(\.id) }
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

/// How fast one Warp Core body turns around the pilot. Working keeps spinning it up with no
/// ceiling; idle or failed lets it decay to a standstill (speed 0), never backwards.
public struct OrbitMomentum: Equatable, Sendable {
    /// Spin-up while working, in rad/s².
    public static let acceleration: Double = 0.0025
    /// Spin-down while idle or failed, in rad/s².
    public static let deceleration: Double = 0.008
    /// Longest step one frame may take, in seconds (a stalled frame does not jump the body).
    public static let maxStep: TimeInterval = 0.1

    public private(set) var speed: Double
    /// Extra angle accumulated so far, in radians, kept within one turn.
    public private(set) var angle: Double

    /// A new body starts at rest. A negative or non-finite speed is treated as 0.
    public init(speed: Double = 0, angle: Double = 0) {
        self.speed = speed.isFinite ? max(speed, 0) : 0
        self.angle = angle
    }

    /// Advances by `dt` seconds (clamped to `0...maxStep`): the speed changes first, then the
    /// angle moves by the new speed times the clamped step.
    public mutating func advance(by dt: TimeInterval, status: Subagent.Status) {
        let step = min(max(dt, 0), Self.maxStep)
        switch status {
        case .working: speed += Self.acceleration * step
        case .idle, .failed: speed = max(0, speed - Self.deceleration * step)
        }
        angle = (angle + speed * step).truncatingRemainder(dividingBy: 2 * .pi)
    }

    /// Advances one momentum per agent: new agents start at rest, agents that left are
    /// dropped, and every remaining one takes the same step.
    public static func advance(_ momenta: inout [String: OrbitMomentum],
                               statuses: [String: Subagent.Status], by dt: TimeInterval) {
        momenta = momenta.filter { statuses[$0.key] != nil }
        for (id, status) in statuses {
            momenta[id, default: OrbitMomentum()].advance(by: dt, status: status)
        }
    }

    /// The clamped frame step, in seconds: `dt` limited to `0...maxStep`.
    public static func step(_ dt: TimeInterval) -> TimeInterval { min(max(dt, 0), maxStep) }

    /// The angle a group of bodies sharing one track turns this frame: the mean of their
    /// speeds times the clamped step. An empty group does not turn.
    public static func sharedStep(speeds: [Double], by dt: TimeInterval) -> Double {
        guard !speeds.isEmpty else { return 0 }
        return speeds.reduce(0, +) / Double(speeds.count) * step(dt)
    }
}

/// Turns the Warp Core: every body keeps its own `OrbitMomentum` speed, but bodies that share
/// a pilot ring all advance by one angle, the mean of their speeds times the clamped step, so
/// they keep their even slots and can never overlap. A ring of one therefore
/// turns at its own speed. Suborbitals of one parent share the `moonGroupKey` angle, driven by
/// the mean of the children's own speeds. Side pilots keep a speed but never turn.
public struct RingSpin: Sendable {
    /// Each agent's own momentum (only its speed is used).
    public private(set) var momenta: [String: OrbitMomentum] = [:]
    /// Shared angle per pilot ring index and per moon group key, within one turn.
    public private(set) var ringAngles: [Int: Double] = [:]
    public private(set) var moonAngles: [String: Double] = [:]

    public init() {}

    /// Adds a pointer drag to one pilot ring's shared angle, in radians.
    /// Speeds are left alone. An index outside `0..<ringCount`, or a non-finite delta, is ignored
    /// so a stale ring cannot land on a later crew. The next `advance` keeps this angle and adds
    /// the mean-speed step. Releasing the drag does not call this again, so the angle stays.
    public mutating func add(toRing index: Int, delta: Double, ringCount: Int) {
        guard index >= 0, index < ringCount, delta.isFinite else { return }
        ringAngles[index] = ((ringAngles[index] ?? 0) + delta).truncatingRemainder(dividingBy: 2 * .pi)
    }

    /// Adds a pointer drag to one moon group's shared angle (`moonGroupKey`), in radians.
    /// This is the ring around a parent, including Browser and Social Media. Speeds are left
    /// alone. A non-finite delta is ignored. The next `advance` keeps this angle for a parent
    /// that still has moons and adds their mean-speed step.
    public mutating func add(toMoonGroup key: String, delta: Double) {
        guard delta.isFinite else { return }
        moonAngles[key] = ((moonAngles[key] ?? 0) + delta).truncatingRemainder(dividingBy: 2 * .pi)
    }

    /// Advances every body's own speed by `dt`, then each ring and moon group by the mean speed
    /// of its members times the clamped step. Returns the `extraAngles` for `WarpOrbitLayout`:
    /// each ring member gets its ring's angle; each parent with suborbitals gets a moon group angle.
    public mutating func advance(nodes: [OrbitNode], by dt: TimeInterval) -> [String: Double] {
        var statuses: [String: Subagent.Status] = [:]
        for node in nodes {
            statuses[node.agent.id] = node.agent.status
            for child in node.children { statuses[child.agent.id] = child.agent.status }
        }
        OrbitMomentum.advance(&momenta, statuses: statuses, by: dt)
        func speed(_ id: String) -> Double { momenta[id]?.speed ?? 0 }

        var extra: [String: Double] = [:]
        let rings = WarpOrbitLayout.ringMembers(nodes: nodes)
        ringAngles = ringAngles.filter { $0.key < rings.count }
        for (index, members) in rings.enumerated() {
            let turn = OrbitMomentum.sharedStep(speeds: members.map(speed), by: dt)
            let angle = ((ringAngles[index] ?? 0) + turn).truncatingRemainder(dividingBy: 2 * .pi)
            ringAngles[index] = angle
            for id in members { extra[id] = angle }
        }

        var moons: [String: Double] = [:]
        for node in nodes where !node.children.isEmpty {
            let key = WarpOrbitLayout.moonGroupKey(parentID: node.agent.id)
            let turn = OrbitMomentum.sharedStep(speeds: node.children.map { speed($0.agent.id) }, by: dt)
            let angle = ((moonAngles[key] ?? 0) + turn).truncatingRemainder(dividingBy: 2 * .pi)
            moons[key] = angle
            extra[key] = angle
        }
        moonAngles = moons
        return extra
    }
}

//
//  WarpCoreView.swift
//  CommsDeck
//
//  The Warp Core strip shows account usage and seats orbiting a pulsing core.
//  Open sub-agents orbit their parent planet.
//

import CommsDeckCore
import SwiftUI

/// Shows crew readiness and account usage above the Comms feed.
struct WarpCoreStrip: View {
    @ObservedObject var model: DeckViewModel
    @AppStorage("warpStripCollapsed") private var isCollapsed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    isCollapsed.toggle()
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCollapsed ? "Expand Warp Core" : "Collapse Warp Core")
                .help(isCollapsed ? "Expand Warp Core" : "Collapse Warp Core")

                Text("Warp Core")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("ONLINE \(model.onlineSeatCount)/\(model.seatSnapshots.count)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.green.opacity(0.16), in: Capsule())
                    .foregroundStyle(.green)
            }
            .frame(height: 28)

            if !isCollapsed {
                expandedContent
                    .padding(.bottom, 8)
                    .onAppear { model.refreshAccountUsage() }
                    .task {
                        while !Task.isCancelled {
                            do {
                                try await Task.sleep(nanoseconds: 300_000_000_000)
                            } catch {
                                break
                            }
                            guard !Task.isCancelled else { break }
                            model.refreshAccountUsage()
                        }
                    }
            }
        }
        .padding(.horizontal, 14)
    }

    private var expandedContent: some View {
        ViewThatFits {
            HStack(alignment: .top, spacing: 10) {
                WarpCoreReactor(model: model, height: 240)
                    .frame(minWidth: 180, idealWidth: 180, maxWidth: .infinity)
                accountUsage
                    .frame(width: 300, height: 240)
            }
            accountUsage
                .frame(height: 110)
        }
    }

    private var accountUsage: some View {
        ScrollView {
            AccountUsagePanel(model: model)
        }
    }
}

/// Draws the reactor and lets the user focus a seat by clicking its planet.
struct WarpCoreReactor: View {
    @ObservedObject var model: DeckViewModel
    let height: CGFloat

    @ObservedObject private var grok: AgentTurnModel
    @ObservedObject private var codex: AgentTurnModel
    @ObservedObject private var claude: AgentTurnModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: DeckViewModel, height: CGFloat) {
        self.model = model
        self.height = height
        self.grok = model.grok
        self.codex = model.codex
        self.claude = model.claude
    }

    private var scene: WarpCoreScene {
        let seats = model.seatSnapshots.map {
            WarpCoreScene.Seat(id: $0.id, presence: $0.state.presence, pendingCount: $0.pendingCount)
        }
        let notes = model.entries.suffix(8).map(\.note)
        return WarpCoreScene(seats: seats, recentNotes: Array(notes))
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            GeometryReader { geo in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let layout = ReactorLayout(scene: scene, size: geo.size, time: time)
                Canvas { context, _ in
                    drawStars(in: context, layout: layout)
                    drawCore(in: context, layout: layout, time: time)
                    drawSubagents(in: context, layout: layout, time: time)
                    drawPlanets(in: context, layout: layout, time: time)
                }
                .onTapGesture { location in
                    if let id = layout.planetID(near: location) {
                        model.toggleSidebarSeat(id)
                    }
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        model.hoverWarpSeat(layout.planetID(near: location))
                    case .ended:
                        model.hoverWarpSeat(nil)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let id = model.hoveredWarpSeatID, let snapshot = model.seatSnapshots.first(where: { $0.id == id }) {
                        hoverCard(snapshot)
                            .padding(10)
                    }
                }
            }
        }
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DeckTheme.canvasBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onDisappear { model.hoverWarpSeat(nil) }
    }

    private func hoverCard(_ snapshot: SeatSnapshot) -> some View {
        let planet = scene.planets.first { $0.id == snapshot.id }
        return VStack(alignment: .leading, spacing: 3) {
            Text(snapshot.descriptor.displayName)
                .font(.caption.weight(.semibold))
            Text(snapshot.state.statusText ?? snapshot.state.presence.label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("\(planet?.moonCount ?? snapshot.pendingCount) queued")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(DeckTheme.cardBackground.opacity(0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(DeckTheme.seatColor(snapshot.id).opacity(0.7), lineWidth: 1)
        )
    }

    private func drawStars(in context: GraphicsContext, layout: ReactorLayout) {
        for (index, star) in ReactorLayout.stars.enumerated() {
            let point = layout.place(x: star.x, y: star.y)
            let size = 1.2 + CGFloat(index % 3) * 0.6
            let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
            context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.35)))
        }
    }

    private func drawCore(in context: GraphicsContext, layout: ReactorLayout, time: TimeInterval) {
        let working = scene.planets.contains { $0.showsWorkingRing }
        let pulse = 1 + (working ? 0.08 : 0.035) * sin(time * (working ? 4.2 : 1.6))
        let radius = layout.coreRadius * pulse
        let rect = CGRect(
            x: layout.center.x - radius,
            y: layout.center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        context.fill(Path(ellipseIn: rect), with: .color(DeckTheme.brandPurple.opacity(working ? 0.95 : 0.72)))
        context.stroke(
            Path(ellipseIn: rect.insetBy(dx: -10 * layout.scale, dy: -10 * layout.scale)),
            with: .color(DeckTheme.brandPurple.opacity(0.35)),
            lineWidth: 6 * layout.scale
        )
    }

    private func drawSubagents(in context: GraphicsContext, layout: ReactorLayout, time: TimeInterval) {
        let radius = 29 * layout.scale
        let satelliteRadius = 5 * layout.scale
        let rotation = time.truncatingRemainder(dividingBy: 8) * (2 * Double.pi / 8)

        for planet in layout.planets {
            guard let agents = model.subagentsByParent[planet.id], !agents.isEmpty else { continue }
            let orbit = CGRect(x: planet.center.x - radius, y: planet.center.y - radius,
                               width: radius * 2, height: radius * 2)
            context.stroke(Path(ellipseIn: orbit), with: .color(DeckTheme.seatColor(planet.id).opacity(0.45)))

            for (index, agent) in agents.enumerated() {
                let angle = rotation + 2 * Double.pi * Double(index) / Double(agents.count)
                let x = planet.center.x + radius * CGFloat(cos(angle))
                let y = planet.center.y + radius * CGFloat(sin(angle))
                let satellite = Path { path in
                    path.move(to: CGPoint(x: x, y: y - satelliteRadius))
                    path.addLine(to: CGPoint(x: x + satelliteRadius, y: y))
                    path.addLine(to: CGPoint(x: x, y: y + satelliteRadius))
                    path.addLine(to: CGPoint(x: x - satelliteRadius, y: y))
                    path.closeSubpath()
                }
                context.fill(satellite, with: .color(DeckTheme.seatColor(agent.target)))
                context.stroke(satellite, with: .color(.white.opacity(0.8)), lineWidth: 1)
            }
        }
    }

    private func drawPlanets(in context: GraphicsContext, layout: ReactorLayout, time: TimeInterval) {
        let workingSeats = Set([grok, codex, claude].filter(\.isWorking).map(\.seat))
        for planet in scene.planets {
            guard let center = layout.planets.first(where: { $0.id == planet.id })?.center else { continue }
            let color = DeckTheme.seatColor(planet.id).opacity(0.35 + 0.65 * planet.brightness)
            let radius = 15 * layout.scale
            let body = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: body), with: .color(color))
            if workingSeats.contains(planet.id) || planet.showsWorkingRing {
                let progress = reduceMotion ? 0 : time.truncatingRemainder(dividingBy: 1.4) / 1.4
                let expansion = (6 + 12 * progress) * layout.scale
                context.stroke(
                    Path(ellipseIn: body.insetBy(dx: -expansion, dy: -expansion)),
                    with: .color(DeckTheme.seatColor(planet.id).opacity(1 - progress)),
                    lineWidth: 1.5
                )
            }
            if model.focusedSeatID == planet.id {
                context.stroke(Path(ellipseIn: body.insetBy(dx: -3 * layout.scale, dy: -3 * layout.scale)), with: .color(.white.opacity(0.8)), lineWidth: 1)
            }
        }
    }
}

/// Maps the unit orbit onto the reactor's pixel box.
private struct ReactorLayout {
    var center: CGPoint
    var orbit: CGFloat
    var scale: CGFloat
    var coreRadius: CGFloat
    var planets: [(id: String, center: CGPoint)]

    static let stars: [(x: Double, y: Double)] = (0..<40).map { index in
        let angle = Double(index) * 2.399963
        let radius = 0.22 + Double(index % 8) * 0.1
        return (cos(angle) * radius, sin(angle) * radius)
    }

    init(scene: WarpCoreScene, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let diameter = min(size.width, size.height)
        let orbit = diameter * 0.34
        self.center = center
        self.orbit = orbit
        scale = diameter / 420
        coreRadius = diameter * 0.045
        let count = scene.planets.count
        planets = scene.planets.enumerated().map { index, planet in
            // Wider orbits are slower, as with a body falling around a single mass.
            let span = Double(max(count - 1, 1))
            let semiMajor = 0.58 + 0.36 * Double(index) / span
            let eccentricity = 0.05 + 0.025 * Double(index % 3)
            let meanMotion = 0.22 / pow(semiMajor, 1.5)
            let anomaly = planet.angle + meanMotion * time
            let radius = semiMajor * (1 - eccentricity * cos(anomaly))
            return (
                planet.id,
                CGPoint(
                    x: center.x + CGFloat(cos(anomaly) * radius) * orbit,
                    y: center.y + CGFloat(sin(anomaly) * radius) * orbit
                )
            )
        }
    }

    func place(x: Double, y: Double) -> CGPoint {
        CGPoint(x: center.x + CGFloat(x) * orbit, y: center.y + CGFloat(y) * orbit)
    }

    func planetID(near location: CGPoint) -> String? {
        planets.first { hypot($0.center.x - location.x, $0.center.y - location.y) < 28 * scale }?.id
    }
}

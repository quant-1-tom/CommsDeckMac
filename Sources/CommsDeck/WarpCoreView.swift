//
//  WarpCoreView.swift
//  CommsDeck
//
//  The Warp Core screen: seats as planets around a pulsing core, waiting notes as
//  moons, and recent notes as comets. Positions come from `WarpCoreScene`. This
//  view only draws them and focuses a seat on click.
//

import CommsDeckCore
import SwiftUI

struct WarpCoreView: View {

    @ObservedObject var model: DeckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Warp Core")
                        .font(.title2.bold())
                    Text("Planets are agents. Moons are waiting notes. Comets are messages.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.hasConfiguredSeats {
                    Text("ONLINE • \(model.onlineSeatCount)/\(model.seatSnapshots.count) SEATS")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.16))
                        .foregroundStyle(.green)
                        .clipShape(Capsule())
                }
            }

            if !model.hasConfiguredSeats {
                emptyState
            } else {
                HStack(alignment: .top, spacing: 16) {
                    hud
                    reactor
                        .frame(maxWidth: .infinity, minHeight: 420)
                }
            }
        }
        .onAppear { model.system.start() }
        .onDisappear {
            model.hoverWarpSeat(nil)
            model.system.stop()
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No agents connected yet.")
                .font(.headline)
            Text("Agents appear here once they are set up. Connect Grok or Codex from Accounts, or let an agent check in over MCP.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Open Accounts") {
                model.selectedSection = .accounts
            }
            .buttonStyle(.borderedProminent)
            .tint(DeckTheme.brandPurple)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
    }

    private var hud: some View {
        let snapshot = model.system.snapshot
        return VStack(alignment: .leading, spacing: 12) {
            hudRow("CPU", snapshot.map { SystemFormat.percent($0.cpuPercent) } ?? "–")
            hudRow("Memory", snapshot.map { SystemFormat.percent($0.memoryPercent) } ?? "–")
            hudRow("Down", snapshot.map { SystemFormat.bitrate(bytesPerSecond: $0.downBytesPerSecond) } ?? "–")
            hudRow("Up", snapshot.map { SystemFormat.bitrate(bytesPerSecond: $0.upBytesPerSecond) } ?? "–")
            if scene.broadcasts.isEmpty == false {
                Text("WARP")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(DeckTheme.brandPurple)
            }
        }
        .padding(12)
        .frame(width: 108, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
    }

    private func hudRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
                .lineLimit(1)
        }
    }

    private var scene: WarpCoreScene {
        let seats = model.seatSnapshots.map {
            WarpCoreScene.Seat(id: $0.id, presence: $0.state.presence, pendingCount: $0.pendingCount)
        }
        let notes = model.entries.suffix(8).map(\.note)
        return WarpCoreScene(seats: seats, recentNotes: Array(notes))
    }

    private var reactor: some View {
        TimelineView(.animation) { timeline in
            GeometryReader { geo in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let layout = ReactorLayout(scene: scene, size: geo.size)
                Canvas { context, _ in
                    drawStars(in: context, layout: layout, time: time)
                    drawBroadcast(in: context, layout: layout, time: time)
                    drawComets(in: context, layout: layout, time: time)
                    drawCore(in: context, layout: layout, time: time)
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
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DeckTheme.canvasBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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

    private func drawStars(in context: GraphicsContext, layout: ReactorLayout, time: TimeInterval) {
        let warp = scene.broadcasts.isEmpty ? 0.0 : 1.0
        for (index, star) in ReactorLayout.stars.enumerated() {
            let stretch = 1 + warp * (0.35 + 0.15 * sin(time * 3 + Double(index)))
            let point = layout.place(x: star.x * stretch, y: star.y * stretch)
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
            Path(ellipseIn: rect.insetBy(dx: -10, dy: -10)),
            with: .color(DeckTheme.brandPurple.opacity(0.35)),
            lineWidth: 6
        )
    }

    private func drawPlanets(in context: GraphicsContext, layout: ReactorLayout, time: TimeInterval) {
        for planet in scene.planets {
            let center = layout.place(planet.position)
            let color = DeckTheme.seatColor(planet.id).opacity(0.35 + 0.65 * planet.brightness)
            let radius: CGFloat = 15
            if planet.moonCount > 0 {
                var arc = Path()
                let span = min(Double(planet.moonCount), 6) / 6 * 2 * Double.pi
                arc.addArc(
                    center: center,
                    radius: radius + 11,
                    startAngle: .radians(-.pi / 2),
                    endAngle: .radians(-.pi / 2 + span),
                    clockwise: false
                )
                context.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            if planet.showsWorkingRing {
                let ring = CGRect(x: center.x - radius - 7, y: center.y - radius - 7, width: (radius + 7) * 2, height: (radius + 7) * 2)
                context.stroke(
                    Path(ellipseIn: ring),
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 1.5, dash: [4, 4], dashPhase: CGFloat(time * 18))
                )
            }
            let body = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: body), with: .color(color))
            if model.focusedSeatID == planet.id {
                context.stroke(Path(ellipseIn: body.insetBy(dx: -3, dy: -3)), with: .color(.white.opacity(0.8)), lineWidth: 1)
            }
            let moons = min(planet.moonCount, 6)
            if moons > 0 {
                for index in 0..<moons {
                    let angle = time * 0.7 + (2 * Double.pi * Double(index) / Double(moons))
                    let orbit = radius + 18
                    let moon = CGPoint(
                        x: center.x + CGFloat(cos(angle)) * orbit,
                        y: center.y + CGFloat(sin(angle)) * orbit
                    )
                    let dot = CGRect(x: moon.x - 2.5, y: moon.y - 2.5, width: 5, height: 5)
                    context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.85)))
                }
            }
        }
    }

    private func drawComets(in context: GraphicsContext, layout: ReactorLayout, time: TimeInterval) {
        for (index, comet) in scene.comets.enumerated() {
            let points = comet.path.map { layout.place($0) }
            guard points.count >= 2 else { continue }
            var path = Path()
            path.move(to: points[0])
            for point in points.dropFirst() { path.addLine(to: point) }
            context.stroke(path, with: .color(.white.opacity(0.28)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
            let head = point(along: points, fraction: (time * 0.22 + Double(index) * 0.17).truncatingRemainder(dividingBy: 1))
            let dot = CGRect(x: head.x - 3, y: head.y - 3, width: 6, height: 6)
            context.fill(Path(ellipseIn: dot), with: .color(.white))
        }
    }

    private func drawBroadcast(in context: GraphicsContext, layout: ReactorLayout, time: TimeInterval) {
        guard let broadcast = scene.broadcasts.last else { return }
        let origin = layout.place(broadcast.origin)
        for index in 0..<16 {
            let angle = (2 * Double.pi * Double(index) / 16) + time * 0.4
            let length = layout.orbit * (0.55 + 0.2 * sin(time * 2 + Double(index)))
            var ray = Path()
            ray.move(to: origin)
            ray.addLine(to: CGPoint(
                x: origin.x + CGFloat(cos(angle)) * length,
                y: origin.y + CGFloat(sin(angle)) * length
            ))
            context.stroke(ray, with: .color(DeckTheme.brandPurple.opacity(0.28)), lineWidth: 1)
        }
    }

    private func point(along points: [CGPoint], fraction: Double) -> CGPoint {
        var lengths: [CGFloat] = [0]
        for index in 1..<points.count {
            let dx = points[index].x - points[index - 1].x
            let dy = points[index].y - points[index - 1].y
            lengths.append(lengths[index - 1] + hypot(dx, dy))
        }
        let total = lengths.last ?? 0
        guard total > 0 else { return points[0] }
        let target = total * CGFloat(fraction)
        for index in 1..<points.count where lengths[index] >= target {
            let span = lengths[index] - lengths[index - 1]
            let t = span > 0 ? (target - lengths[index - 1]) / span : 0
            return CGPoint(
                x: points[index - 1].x + (points[index].x - points[index - 1].x) * t,
                y: points[index - 1].y + (points[index].y - points[index - 1].y) * t
            )
        }
        return points[points.count - 1]
    }
}

/// Maps the unit orbit onto the reactor's pixel box.
private struct ReactorLayout {
    var center: CGPoint
    var orbit: CGFloat
    var coreRadius: CGFloat
    var planets: [(id: String, center: CGPoint)]

    static let stars: [(x: Double, y: Double)] = (0..<40).map { index in
        let angle = Double(index) * 2.399963
        let radius = 0.22 + Double(index % 8) * 0.1
        return (cos(angle) * radius, sin(angle) * radius)
    }

    init(scene: WarpCoreScene, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let orbit = min(size.width, size.height) * 0.34
        self.center = center
        self.orbit = orbit
        coreRadius = min(size.width, size.height) * 0.045
        planets = scene.planets.map { planet in
            (
                planet.id,
                CGPoint(
                    x: center.x + CGFloat(planet.position.x) * orbit,
                    y: center.y + CGFloat(planet.position.y) * orbit
                )
            )
        }
    }

    func place(_ point: WarpCoreScene.Point) -> CGPoint {
        place(x: point.x, y: point.y)
    }

    func place(x: Double, y: Double) -> CGPoint {
        CGPoint(x: center.x + CGFloat(x) * orbit, y: center.y + CGFloat(y) * orbit)
    }

    func planetID(near location: CGPoint) -> String? {
        planets.first { hypot($0.center.x - location.x, $0.center.y - location.y) < 28 }?.id
    }
}

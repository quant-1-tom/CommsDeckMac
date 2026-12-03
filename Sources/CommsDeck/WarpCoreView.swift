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
                    Text("Agents orbit the core. Closer ones lap the further ones.")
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
                reactor
                    .frame(maxWidth: .infinity, minHeight: 420)
            }
        }
        .onDisappear { model.hoverWarpSeat(nil) }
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
                let layout = ReactorLayout(scene: scene, size: geo.size, time: time)
                Canvas { context, _ in
                    drawStars(in: context, layout: layout)
                    drawCore(in: context, layout: layout, time: time)
                    drawPlanets(in: context, layout: layout)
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
            Path(ellipseIn: rect.insetBy(dx: -10, dy: -10)),
            with: .color(DeckTheme.brandPurple.opacity(0.35)),
            lineWidth: 6
        )
    }

    private func drawPlanets(in context: GraphicsContext, layout: ReactorLayout) {
        for planet in scene.planets {
            guard let center = layout.planets.first(where: { $0.id == planet.id })?.center else { continue }
            let color = DeckTheme.seatColor(planet.id).opacity(0.35 + 0.65 * planet.brightness)
            let radius: CGFloat = 15
            let body = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: body), with: .color(color))
            if model.focusedSeatID == planet.id {
                context.stroke(Path(ellipseIn: body.insetBy(dx: -3, dy: -3)), with: .color(.white.opacity(0.8)), lineWidth: 1)
            }
        }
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

    init(scene: WarpCoreScene, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let orbit = min(size.width, size.height) * 0.34
        self.center = center
        self.orbit = orbit
        coreRadius = min(size.width, size.height) * 0.045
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

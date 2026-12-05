import CommsDeckCore
import SwiftUI

struct WarpCoreStrip: View {
    @ObservedObject var model: DeckViewModel
    @ObservedObject var picker: PilotPickerPresentation
    @Binding var isCollapsed: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    if picker.anchor == .core { picker.anchor = nil }
                    isCollapsed.toggle()
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCollapsed ? "Expand Warp Core" : "Collapse Warp Core")
                Text("Warp Core").font(.caption.weight(.semibold))
                Spacer()
            }
            .frame(height: 28)

            if !isCollapsed {
                WarpCoreReactor(model: model, picker: picker)
                    .padding(.bottom, 8)
            }
        }
        .padding(.horizontal, 14)
    }
}

private struct WarpCoreReactor: View {
    @ObservedObject var model: DeckViewModel
    @ObservedObject var picker: PilotPickerPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var hover = OrbitHover()

    private final class OrbitHover: ObservableObject {
        @Published var bodyID: String?
    }

    private var pilotWorking: Bool {
        model.activePilotSeat.map { model.workingSeats.contains($0) } ?? false
    }

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                let nodes = WarpOrbitLayout.crewNodes(groups: model.subagentsByParent)
                let layout = WarpOrbitLayout(nodes: nodes, size: geo.size, time: time)
                ZStack {
                    Canvas { context, size in
                        drawOrbits(context, size: size, layout: layout)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    core(layout, orbitalCount: nodes.count, time: time)
                    ForEach(layout.bodies) { body in
                        planet(body, spacing: layout.spacing, time: time)
                    }
                    Color.clear
                        .frame(width: 1, height: 1)
                        .position(layout.center)
                        .allowsHitTesting(false)
                        .popover(isPresented: picker.binding(for: .core), arrowEdge: .bottom) {
                            PilotPickerView(model: model, picker: picker)
                        }
                }
            }
        }
        .background(DeckTheme.canvasBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(DeckTheme.subtleBorder, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func core(_ layout: WarpOrbitLayout, orbitalCount: Int, time: TimeInterval) -> some View {
        let pilot = model.pilotDescriptor
        let color = model.pilotAccent
        let radius = min(20, layout.spacing * 0.48)
        let hitRadius = min(radius + 4, layout.spacing * 0.52)
        let hovered = picker.coreHovered
        let roster = "\(orbitalCount) \(orbitalCount == 1 ? "orbital" : "orbitals")"
        return Button {
            picker.open(.core)
        } label: {
            ZStack {
                if let pilot {
                    ripples(color, radius: radius, reach: min(12, layout.spacing * 0.45),
                            time: time, working: pilotWorking)
                    Circle().fill(color.opacity(hovered ? 1 : 0.82))
                        .frame(width: radius * 2, height: radius * 2)
                    Image(systemName: pilot.symbolName)
                        .font(.system(size: radius, weight: .semibold))
                        .foregroundStyle(.white)
                } else {
                    Circle()
                        .stroke(DeckTheme.brandPurple.opacity(hovered ? 0.9 : 0.45),
                                style: StrokeStyle(lineWidth: 1.5, dash: hovered ? [] : [4, 4]))
                        .frame(width: radius * 2, height: radius * 2)
                    Image(systemName: "plus")
                        .font(.system(size: radius * 0.9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(width: hitRadius * 2, height: hitRadius * 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pilot.map { "\($0.displayName), pilot, \(pilotWorking ? "working" : "idle")" } ?? "Choose a pilot")
        .help(pilot.map { "\($0.displayName) is piloting · \(roster) · Click to swap" } ?? "Choose a pilot")
        .onHover { picker.coreHovered = $0 }
        .onDisappear { picker.coreHovered = false }
        .position(layout.center)
    }

    private func planet(_ body: WarpOrbitLayout.Body, spacing: CGFloat, time: TimeInterval) -> some View {
        let agent = body.agent
        let color = DeckTheme.seatColor(agent.target)
        let isChild = body.parent != nil
        let radius = min(isChild ? 5 : 12, spacing * (isChild ? 0.23 : 0.32))
        let hitRadius = min(radius + 5, spacing * 0.48)
        let parentName = body.parent?.name ?? model.pilotDescriptor?.displayName
        let failed = agent.status == .failed
        let border: Color = failed ? .red : .white.opacity(isChild || agent.target == "lumo" ? 0.65 : 0.25)

        return Button {
            model.selectedSubagentID = agent.id
        } label: {
            ZStack {
                ripples(color, radius: radius, reach: min(10, spacing * 0.42),
                        time: time, working: agent.status == .working)
                if isChild {
                    Diamond().fill(fill(for: agent))
                        .overlay { Diamond().stroke(border, lineWidth: 0.75) }
                        .frame(width: radius * 2, height: radius * 2)
                } else {
                    Circle().fill(fill(for: agent))
                        .overlay { Circle().strokeBorder(border, lineWidth: 1) }
                        .frame(width: radius * 2, height: radius * 2)
                    if radius >= 8 {
                        Image(systemName: Seats.descriptor(for: agent.target).symbolName)
                            .font(.system(size: radius, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.55))
                    }
                }
                selectionRing(id: agent.id, radius: radius)
            }
            .frame(width: hitRadius * 2, height: hitRadius * 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(agentSummary(agent, parent: parentName))
        .help(agentHelp(agent, parent: parentName))
        .onHover { hovering in
            if hovering { hover.bodyID = body.id }
            else if hover.bodyID == body.id { hover.bodyID = nil }
        }
        .onDisappear {
            if hover.bodyID == body.id { hover.bodyID = nil }
        }
        .position(body.center)
    }

    @ViewBuilder private func selectionRing(id: String, radius: CGFloat) -> some View {
        if model.selectedSubagentID == id {
            Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1)
                .frame(width: 2 * (radius + 3), height: 2 * (radius + 3))
        }
    }

    private func fill(for agent: Subagent) -> Color {
        let color = DeckTheme.seatColor(agent.target)
        switch agent.status {
        case .working: return color
        case .idle: return color.opacity(0.65)
        case .failed: return color.opacity(0.35)
        }
    }

    private func agentSummary(_ agent: Subagent, parent: String?) -> String {
        let kind = Seats.descriptor(for: agent.target).displayName
        let role = agent.level == 2 ? "suborbital" : "orbital"
        let parentage = parent.map { " of \($0)" } ?? ""
        return "\(agent.path), \(kind) \(role)\(parentage), \(agent.status.rawValue)"
    }

    private func agentHelp(_ agent: Subagent, parent: String?) -> String {
        [agentSummary(agent, parent: parent), agent.currentTask].compactMap { $0 }.joined(separator: "\n")
    }

    private func ripples(_ color: Color, radius: CGFloat, reach: CGFloat,
                         time: TimeInterval, working: Bool) -> some View {
        ZStack {
            if reduceMotion {
                Circle().strokeBorder(color.opacity(working ? 0.75 : 0.28), lineWidth: 1)
                    .frame(width: 2 * (radius + 2), height: 2 * (radius + 2))
            } else {
                ForEach(0..<2) { index in
                    let progress = (time / 1.6 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                    let diameter = 2 * (radius + 1 + reach * progress)
                    Circle().strokeBorder(color.opacity((working ? 0.8 : 0.32) * (1 - progress)), lineWidth: 1)
                        .frame(width: diameter, height: diameter)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawOrbits(_ context: GraphicsContext, size: CGSize, layout: WarpOrbitLayout) {
        for index in 0..<40 {
            let x = size.width * Double((index * 37 + 13) % 97) / 97
            let y = size.height * Double((index * 53 + 7) % 89) / 89
            let side = 1.2 + Double(index % 3) * 0.6
            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: side, height: side)), with: .color(.white.opacity(0.28)))
        }
        for ring in layout.rings {
            context.stroke(Path(ellipseIn: ring), with: .color(.white.opacity(0.13)))
        }

        let positions = Dictionary(uniqueKeysWithValues: layout.bodies.map { ($0.id, $0.center) })
        for body in layout.bodies {
            let origin = body.parent.flatMap { positions[$0.id] } ?? layout.center
            let color = body.parent.map { DeckTheme.seatColor($0.target) } ?? model.pilotAccent
            var link = Path()
            link.move(to: origin)
            link.addLine(to: body.center)
            let highlighted = hover.bodyID == body.id || body.parent.map { $0.id == hover.bodyID } == true
            context.stroke(link, with: .color(color.opacity(highlighted ? 0.95 : 0.4)),
                           lineWidth: highlighted ? 1.6 : 0.9)
        }
    }
}

private struct Diamond: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
        }
    }
}

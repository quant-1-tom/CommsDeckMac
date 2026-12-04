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
                let count = model.presentedOrbitals.count
                Text(model.pilotDescriptor.map {
                    "PILOT · \($0.displayName) · \(count) \(count == 1 ? "orbital" : "orbitals")"
                } ?? "NO PILOT")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(model.pilotAccent)
                    .background(model.pilotAccent.opacity(0.16), in: Capsule())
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

    private var pilotWorking: Bool {
        model.activePilotSeat.map { model.workingSeats.contains($0) } ?? false
    }

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                let layout = ReactorLayout(nodes: model.presentedOrbitals, size: geo.size, time: time)
                ZStack {
                    Canvas { context, size in
                        drawOrbits(context, size: size, layout: layout)
                    }
                    .allowsHitTesting(false)
                    core(layout, time: time, showName: geo.size.height >= 124)
                    ForEach(layout.systems) { system in
                        orbital(system, time: time, showName: geo.size.height >= 134)
                    }
                    ForEach(layout.systems) { system in
                        ForEach(system.satellites) { satellite in
                            satelliteButton(satellite, parent: system.node.agent, time: time, scale: layout.scale)
                        }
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

    private func core(_ layout: ReactorLayout, time: TimeInterval, showName: Bool) -> some View {
        let pilot = model.pilotDescriptor
        let color = model.pilotAccent
        let radius = max(pilot == nil ? 14 : 16, layout.scale * 420 * 0.045)
        let hovered = picker.coreHovered
        let halo = pilotWorking ? (reduceMotion ? 0.7 : 0.35 + 0.08 * sin(time * 4.2)) : 0.35
        return Button {
            picker.open(.core)
        } label: {
            ZStack {
                if let pilot {
                    Circle()
                        .strokeBorder(color.opacity(halo + (hovered ? 0.15 : 0)), lineWidth: 6 * layout.scale)
                        .frame(width: 2 * (radius + 11 * layout.scale), height: 2 * (radius + 11 * layout.scale))
                    if pilotWorking && !reduceMotion {
                        workingRing(color, radius: radius, time: time)
                    }
                    Circle().fill(DeckTheme.brandPurple.opacity(0.85))
                        .frame(width: radius * 2, height: radius * 2)
                    Circle().fill(color)
                        .frame(width: radius * 1.1, height: radius * 1.1)
                    Image(systemName: pilot.symbolName)
                        .font(.system(size: radius * 0.6, weight: .semibold))
                        .foregroundStyle(.white)
                } else {
                    Circle()
                        .stroke(DeckTheme.brandPurple.opacity(hovered ? 0.9 : 0.45),
                                style: StrokeStyle(lineWidth: hovered ? 2 : 1.5, dash: hovered ? [] : [4, 4],
                                                   dashPhase: time.truncatingRemainder(dividingBy: 1) * 8))
                        .frame(width: 2 * (radius + 10 * layout.scale), height: 2 * (radius + 10 * layout.scale))
                    Circle().fill(DeckTheme.brandPurple.opacity(hovered ? 0.55 : 0.35))
                        .frame(width: radius * 2, height: radius * 2)
                        .scaleEffect(1 + 0.035 * sin(time * 1.6))
                    Image(systemName: "plus")
                        .font(.system(size: radius * 0.9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(width: (radius + 6) * 2, height: (radius + 6) * 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pilot.map { "\($0.displayName), pilot, \(pilotWorking ? "working" : "idle")" } ?? "Choose a pilot")
        .help(pilot.map { "\($0.displayName) is piloting · Click to swap" } ?? "Choose a pilot")
        .onHover { picker.coreHovered = $0 }
        .onDisappear { picker.coreHovered = false }
        .overlay(alignment: .bottom) {
            if let pilot, showName {
                Text(pilot.displayName + (pilotWorking && reduceMotion ? " •••" : ""))
                    .font(.caption2.weight(.semibold))
                    .fixedSize()
                    .foregroundStyle(color)
                    .offset(y: 12)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .position(layout.center)
    }

    private func orbital(_ system: ReactorLayout.System, time: TimeInterval, showName: Bool) -> some View {
        let agent = system.node.agent
        let color = DeckTheme.seatColor(agent.target)
        let radius = system.radius
        let labelOffset = radius + 9 * system.scale
        return Button {
            model.selectedSubagentID = agent.id
        } label: {
            ZStack {
                if agent.status == .working {
                    if !reduceMotion { workingRing(color, radius: radius, time: time) }
                    HStack(spacing: 3) {
                        ForEach(0..<3) { index in
                            Circle().fill(color.opacity(reduceMotion ? 1 : 0.65 + 0.35 * sin(time * 4.2 - Double(index) * 0.9)))
                                .frame(width: 2, height: 2)
                                .offset(y: index == 1 ? -1 : 0)
                        }
                    }
                    .offset(y: -radius - 5)
                }
                Circle()
                    .fill(fill(for: agent, time: time))
                    .overlay {
                        let failed = agent.status == .failed
                        Circle().strokeBorder(failed ? Color.red : Color.white.opacity(agent.target == "lumo" ? 0.6 : 0.25),
                                              lineWidth: failed || agent.target == "lumo" ? 1.5 : 1)
                    }
                    .frame(width: radius * 2, height: radius * 2)
                if radius >= 9 {
                    Image(systemName: Seats.descriptor(for: agent.target).symbolName)
                        .font(.system(size: radius, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.55))
                }
                if agent.status == .failed {
                    Image(systemName: "xmark")
                        .font(.system(size: 5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 8, height: 8)
                        .background(.red, in: Circle())
                        .offset(x: radius * 0.7, y: -radius * 0.7)
                }
                selectionRing(id: agent.id, radius: radius)
            }
            .frame(width: (radius + 8) * 2, height: (radius + 8) * 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(agentSummary(agent, parent: model.pilotDescriptor?.displayName))
        .help(agentHelp(agent, parent: model.pilotDescriptor?.displayName))
        .overlay {
            if showName {
                Text(agent.name)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize()
                    .offset(y: system.labelsAbove ? -labelOffset - 5 : labelOffset + 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .position(system.center)
    }

    private func satelliteButton(_ satellite: ReactorLayout.Satellite, parent: Subagent, time: TimeInterval, scale: CGFloat) -> some View {
        let radius = max(3, 4.5 * scale)
        return Button {
            model.selectedSubagentID = satellite.agent?.id ?? parent.id
        } label: {
            ZStack {
                if let agent = satellite.agent {
                    let pulse = agent.status == .working && !reduceMotion
                        ? 1.125 + 0.125 * sin(time * 2 * .pi / 1.1 + Double(satellite.index)) : 1
                    Diamond().fill(fill(for: agent, time: time))
                        .overlay {
                            Diamond().stroke(agent.status == .failed ? Color.red : Color.white.opacity(0.7), lineWidth: 0.75)
                        }
                        .frame(width: radius * 2, height: radius * 2)
                        .scaleEffect(pulse)
                    selectionRing(id: agent.id, radius: radius)
                } else {
                    Text("+\(satellite.hidden.count)")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .frame(width: 2 * (radius + 6), height: 2 * (radius + 6))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(satellite.agent.map { agentSummary($0, parent: parent.name) }
                            ?? "\(satellite.hidden.count) more suborbitals of \(parent.name)")
        .help(satellite.agent.map { agentHelp($0, parent: parent.name) }
              ?? satellite.hidden.map { agentSummary($0, parent: nil) }.joined(separator: "\n"))
        .position(satellite.center)
    }

    @ViewBuilder private func selectionRing(id: String, radius: CGFloat) -> some View {
        if model.selectedSubagentID == id {
            Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1)
                .frame(width: 2 * (radius + 3), height: 2 * (radius + 3))
        }
    }

    private func fill(for agent: Subagent, time: TimeInterval) -> Color {
        let color = DeckTheme.seatColor(agent.target)
        switch agent.status {
        case .working: return color
        case .idle: return color.opacity(0.55 + (reduceMotion ? 0 : 0.05 * sin(time * .pi / 2)))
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

    private func workingRing(_ color: Color, radius: CGFloat, time: TimeInterval) -> some View {
        let progress = time.truncatingRemainder(dividingBy: 1.4) / 1.4
        let diameter = 2 * (radius + 6 + 12 * progress)
        return Circle().strokeBorder(color.opacity(1 - progress), lineWidth: 1)
            .frame(width: diameter, height: diameter)
    }

    private func drawOrbits(_ context: GraphicsContext, size: CGSize, layout: ReactorLayout) {
        for index in 0..<40 {
            let x = size.width * Double((index * 37 + 13) % 97) / 97
            let y = size.height * Double((index * 53 + 7) % 89) / 89
            let side = 1.2 + Double(index % 3) * 0.6
            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: side, height: side)), with: .color(.white.opacity(0.28)))
        }
        if !layout.systems.isEmpty {
            context.stroke(Path(ellipseIn: layout.orbit), with: .color(.white.opacity(0.06)))
        }
        for system in layout.systems where !system.satellites.isEmpty {
            let radius = system.satelliteOrbit
            let ring = CGRect(x: system.center.x - radius, y: system.center.y - radius,
                              width: radius * 2, height: radius * 2)
            context.stroke(Path(ellipseIn: ring),
                           with: .color(DeckTheme.seatColor(system.node.agent.target).opacity(0.25)), lineWidth: 0.75)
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

private struct ReactorLayout {
    struct Satellite: Identifiable {
        let index: Int
        let center: CGPoint
        let agent: Subagent?
        let hidden: [Subagent]
        var id: String { agent?.id ?? "overflow" }
    }

    struct System: Identifiable {
        let node: OrbitNode
        let center: CGPoint
        let radius: CGFloat
        let scale: CGFloat
        let labelsAbove: Bool
        let satelliteOrbit: CGFloat
        let satellites: [Satellite]
        var id: String { node.id }
    }

    let center: CGPoint
    let orbit: CGRect
    let scale: CGFloat
    let systems: [System]

    init(nodes: [OrbitNode], size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let diameter = min(size.width, size.height)
        let scale = diameter / 420
        let ry = diameter * 0.34
        let rx = min(size.width * 0.40, ry * 1.9)
        self.center = center
        self.scale = scale
        orbit = CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)

        let shrink = pow(0.85, Double(max(0, nodes.count - 5)))
        let radius = max(7, 13 * scale * shrink)
        let slots = nodes.indices.map { index in
            let angle = -Double.pi / 2 + 2 * Double.pi * Double(index) / Double(nodes.count) + 0.035 * time
            return (point: CGPoint(x: center.x + rx * cos(angle), y: center.y + ry * sin(angle)), angle: angle)
        }
        systems = nodes.enumerated().map { index, node in
            let slot = slots[index]
            let nearest = slots.enumerated().compactMap { otherIndex, other in
                otherIndex == index ? nil : hypot(other.point.x - slot.point.x, other.point.y - slot.point.y)
            }.min() ?? .infinity
            let satelliteOrbit = min(max(radius + 9 * scale, radius + 6), 0.42 * nearest)
            let collapse = node.children.count > 4 || (node.children.count > 3 && satelliteOrbit < radius + 4)
            let shown = collapse ? Array(node.children.prefix(3)) : node.children
            let count = shown.count + (collapse ? 1 : 0)
            let children = (0..<count).map { childIndex in
                let angle = 2 * Double.pi * Double(childIndex) / Double(count) + Double(index) * 0.7 + 0.5 * time
                let point = CGPoint(x: slot.point.x + satelliteOrbit * cos(angle), y: slot.point.y + satelliteOrbit * sin(angle))
                let agent = childIndex < shown.count ? shown[childIndex].agent : nil
                return Satellite(index: childIndex, center: point, agent: agent,
                                 hidden: agent == nil ? node.children.dropFirst(shown.count).map(\.agent) : [])
            }
            return System(node: node, center: slot.point, radius: radius, scale: scale,
                          labelsAbove: sin(slot.angle) > 0.3, satelliteOrbit: satelliteOrbit, satellites: children)
        }
    }
}

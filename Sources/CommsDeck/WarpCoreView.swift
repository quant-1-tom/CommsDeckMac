import CommsDeckCore
import SwiftUI

struct WarpCoreStrip: View {
    @ObservedObject var model: DeckViewModel
    @ObservedObject var picker: PilotPickerPresentation

    /// No title row: the drawing always stays open, with Hyperdrive inside its window.
    /// Nothing is drawn under it: the selection bar and inspector open as a popup on the
    /// selected node (the pilot core or the clicked orbital) instead.
    var body: some View {
        VStack(spacing: 0) {
            WarpCoreReactor(model: model, picker: picker)
                .overlay(alignment: .topLeading) {
                    WarpHyperdriveControl(model: model)
                        .padding(10)
                }
        }
        .padding(.top, 8)
        .padding(.horizontal, 14)
    }
}

/// The Hyperdrive button in the top-leading corner of the Warp Core drawing, off by default, with
/// the scheduler status beside it while it is on. It only flips the setting;
/// sending goes through the same view model route as the Build button.
private struct WarpHyperdriveControl: View {
    @ObservedObject var model: DeckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $model.isSchedulerEnabled) {
                Label("Hyperdrive", systemImage: "bolt.fill")
                    .font(.caption.weight(.semibold))
            }
            .toggleStyle(.button)
            .tint(DeckTheme.brandPurple)
            .help("Automatically offer the next To do tasks to the pilot in one message whenever the deck has been idle for a few seconds")
            .accessibilityLabel(Text("Hyperdrive: automatically offer the next To do tasks to the pilot when idle"))
            .accessibilityValue(Text(model.isSchedulerEnabled ? "On" : "Off"))
            if model.isSchedulerEnabled, !model.schedulerStatus.isEmpty {
                Text(model.schedulerStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("What Hyperdrive is doing right now")
                    .accessibilityLabel(Text("Hyperdrive status: \(model.schedulerStatus)"))
            }
        }
        .frame(maxWidth: 160, alignment: .leading)
    }
}

private struct WarpCoreReactor: View {
    @ObservedObject var model: DeckViewModel
    @ObservedObject var picker: PilotPickerPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var hover = OrbitHover()
    @StateObject private var spin = OrbitSpin()
    @FocusState private var graphFocused: Bool

    private final class OrbitHover: ObservableObject {
        @Published var bodyID: String?
    }

    /// Which ring a drag is turning, and the geometry it started on. The origin stays the one
    /// from the pointer-down layout, so the ring's own spin is not counted as more drag.
    struct RingDrag {
        enum Target {
            /// A main pilot ring. The rect is that ring's ellipse.
            case ring(Int, CGRect)
            /// A moon ring, including the rings around Browser and Social Media.
            /// The string is `moonGroupKey`. The point is the parent center.
            case moon(String, CGPoint)
        }
        var target: Target
        var lastTheta: Double?
        var moved = false
    }

    /// One `RingSpin` (each body's own speed, one shared angle per ring and moon group),
    /// advanced once per timeline frame. Not published: the timeline already redraws every
    /// frame, and this only feeds that redraw.
    private final class OrbitSpin: ObservableObject {
        private var ringSpin = RingSpin()
        private var lastFrame: Date?
        var latestLayout: WarpOrbitLayout?
        var latestRingCount = 0
        var drag: RingDrag?
        /// Set for the length of a drag and until the mouse-up click has been ignored.
        var suppressClick = false

        /// Each body's extra angle for this frame: bodies on one ring share the angle their
        /// mean speed gives. With Reduce Motion nothing advances and every body sits on its even slot.
        func angles(for nodes: [OrbitNode], at date: Date, reduceMotion: Bool) -> [String: Double] {
            guard !reduceMotion else {
                lastFrame = nil
                return [:]
            }
            let dt = lastFrame.map { date.timeIntervalSince($0) } ?? 0
            lastFrame = date
            return ringSpin.advance(nodes: nodes, by: dt)
        }

        @discardableResult
        func remember(_ layout: WarpOrbitLayout, ringCount: Int) -> WarpOrbitLayout {
            latestLayout = layout
            latestRingCount = ringCount
            return layout
        }

        func add(toRing index: Int, delta: Double, ringCount: Int) {
            ringSpin.add(toRing: index, delta: delta, ringCount: ringCount)
        }

        func add(toMoonGroup key: String, delta: Double) {
            ringSpin.add(toMoonGroup: key, delta: delta)
        }

        /// Drops the gesture. The shared angle is left where the drag put it.
        func dragEnded() {
            let moved = drag?.moved == true
            drag = nil
            guard moved else { return }
            suppressClick = true
            DispatchQueue.main.async { [weak self] in
                self?.suppressClick = false
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                let nodes = WarpOrbitLayout.crewNodes(groups: model.subagentsByParent)
                // Time 0: each body's turn comes only from its own momentum, never a shared drift too.
                let angles = spin.angles(for: nodes, at: timeline.date, reduceMotion: reduceMotion)
                let ringCount = WarpOrbitLayout.ringMembers(nodes: nodes).count
                let layout = spin.remember(
                    WarpOrbitLayout(nodes: nodes, size: geo.size, time: 0, extraAngles: angles),
                    ringCount: ringCount)
                let graph = model.warpOrbitGraph(now: timeline.date)
                ZStack {
                    Canvas { context, size in
                        drawOrbits(context, size: size, layout: layout)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    core(layout, graph: graph, orbitalCount: nodes.count)
                    ForEach(layout.bodies) { body in
                        planet(body, graph: graph, layout: layout)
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
        .coordinateSpace(name: "warpCore")
        .simultaneousGesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named("warpCore"))
                .onChanged { value in self.dragChanged(value) }
                .onEnded { _ in self.spin.dragEnded() }
        )
        .focusable()
        .focused($graphFocused)
        .modifier(WarpGraphKeys { key in
            let graph = model.warpOrbitGraph()
            WarpGraphActions.apply(graph.handle(key, selected: model.warpSelectedNodeID), model: model, picker: picker)
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Warp Core orbit graph")
        .accessibilityHint("Arrow keys move the selection, 0 to 9 pick a node, Return opens its task, Command-Period stops it, Escape clears.")
        .background(DeckTheme.canvasBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(DeckTheme.subtleBorder, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func core(_ layout: WarpOrbitLayout, graph: WarpOrbitGraph, orbitalCount: Int) -> some View {
        let node = graph.node(WarpOrbitGraph.pilotNodeID)
        let selected = model.warpSelectedNodeID == WarpOrbitGraph.pilotNodeID
        let pilot = model.pilotDescriptor
        let color = model.pilotAccent
        let radius = layout.pilotRadius
        let hitRadius = min(radius + 4, layout.spacing * 0.52)
        let hovered = picker.coreHovered
        let roster = "\(orbitalCount) \(orbitalCount == 1 ? "orbital" : "orbitals")"
        return Button {
            guard !spin.suppressClick else { return }
            graphFocused = true
            WarpGraphActions.apply(graph.handle(.node(WarpOrbitGraph.pilotNodeID), selected: model.warpSelectedNodeID),
                                   model: model, picker: picker)
        } label: {
            ZStack {
                if let pilot {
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
                if selected {
                    Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1.5)
                        .frame(width: 2 * (radius + 3), height: 2 * (radius + 3))
                }
            }
            .frame(width: hitRadius * 2, height: hitRadius * 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("warp.\(WarpOrbitGraph.pilotNodeID)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(pilot == nil ? "Choose a pilot" : (node?.accessibilityLabel ?? "Pilot"))
        .help(pilot.map { "\($0.displayName) is piloting · \(roster) · Click to inspect · Swap Pilot inside" }
              ?? "Inspect the pilot seat · Swap Pilot inside to choose one")
        .onHover { picker.coreHovered = $0 }
        .onDisappear { picker.coreHovered = false }
        .popover(isPresented: pilotInspectorBinding, arrowEdge: .bottom) {
            WarpPilotInspectorPopup(model: model, picker: picker)
        }
        .position(layout.center)
    }

    /// The pilot inspector popup is open while the pilot is the Warp Core selection; closing
    /// it clears that selection.
    private var pilotInspectorBinding: Binding<Bool> {
        Binding(
            get: { model.warpSelectedNodeID == WarpOrbitGraph.pilotNodeID },
            set: { showing in
                if !showing, model.warpSelectedNodeID == WarpOrbitGraph.pilotNodeID {
                    model.warpSelectedNodeID = nil
                }
            }
        )
    }

    private func planet(_ body: WarpOrbitLayout.Body, graph: WarpOrbitGraph, layout: WarpOrbitLayout) -> some View {
        let agent = body.agent
        let nodeID = WarpOrbitGraph.nodeID(agent: agent.id)
        let node = graph.node(nodeID)
        let selected = model.warpSelectedNodeID == nodeID
        let isChild = body.parent != nil
        // Side-pilot marks are two thirds of the main pilot's size.
        let sidePilot = body.sidePilot
        let radii = bodyRadii(body, layout: layout)
        let radius = radii.radius
        let hitRadius = radii.hit
        let parentName = body.parent?.name ?? model.pilotDescriptor?.displayName
        let failed = agent.status == .failed
        let border: Color = failed ? .red : .white.opacity(isChild || agent.target == "lumo" ? 0.65 : 0.25)

        return Button {
            guard !spin.suppressClick else { return }
            graphFocused = true
            WarpGraphActions.apply(graph.handle(.node(nodeID), selected: model.warpSelectedNodeID),
                                   model: model, picker: picker)
        } label: {
            ZStack {
                if let sidePilot {
                    sidePilotMark(sidePilot, agent: agent, radius: radius, hovered: hover.bodyID == body.id)
                } else if isChild {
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
                selectionRing(selected: selected, radius: radius)
            }
            .frame(width: hitRadius * 2, height: hitRadius * 2)
            .contentShape(Circle())
            .overlay(alignment: .top) {
                // Orbitals and the selected node carry a visible name.
                if !isChild || selected {
                    Text(sidePilot?.title ?? node?.label ?? agent.name)
                        .font(.system(size: 9, weight: selected ? .semibold : .regular))
                        .foregroundStyle(.white.opacity(selected ? 0.95 : 0.6))
                        .lineLimit(1)
                        .fixedSize()
                        .offset(y: hitRadius * 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("warp.\(nodeID)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(node?.accessibilityLabel ?? agentSummary(agent, parent: parentName))
        .accessibilityCustomContent("Link", graph.parentEdge(of: nodeID)?.label ?? "None")
        .help(agentHelp(agent, parent: parentName) + "\nClick to inspect · Open Task or Stop inside")
        .onHover { hovering in
            if hovering { hover.bodyID = body.id }
            else if hover.bodyID == body.id { hover.bodyID = nil }
        }
        .onDisappear {
            if hover.bodyID == body.id { hover.bodyID = nil }
        }
        .popover(isPresented: orbitalInspectorBinding(nodeID), arrowEdge: .bottom) {
            WarpOrbitalInspectorPopup(model: model, picker: picker)
        }
        .position(body.center)
    }

    /// An orbital's inspector popup is open while that orbital is the Warp Core selection;
    /// closing it clears that selection (the same rule as the pilot popup).
    private func orbitalInspectorBinding(_ nodeID: String) -> Binding<Bool> {
        Binding(
            get: { model.warpSelectedNodeID == nodeID },
            set: { showing in
                if !showing, model.warpSelectedNodeID == nodeID {
                    model.warpSelectedNodeID = nil
                }
            }
        )
    }

    /// A side pilot drawn like the main pilot core, smaller: a filled disc in its seat colour
    /// with the page's symbol in white and a faint halo, never an orbital dot.
    private func sidePilotMark(_ source: PageSource, agent: Subagent, radius: CGFloat, hovered: Bool) -> some View {
        let color = DeckTheme.seatColor(agent.target)
        let symbol: String
        switch source {
        case .browser: symbol = "globe"
        case .socialMedia: symbol = "bubble.left.and.bubble.right.fill"
        case .research: symbol = "magnifyingglass"
        }
        return ZStack {
            Circle().fill(color.opacity(hovered ? 1 : (agent.status == .failed ? 0.45 : 0.82)))
                .frame(width: radius * 2, height: radius * 2)
            Circle().strokeBorder(agent.status == .failed ? Color.red : color.opacity(0.5), lineWidth: 1)
                .frame(width: 2 * (radius + 2), height: 2 * (radius + 2))
            Image(systemName: symbol)
                .font(.system(size: radius, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    @ViewBuilder private func selectionRing(selected: Bool, radius: CGFloat) -> some View {
        if selected {
            Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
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

    /// Drawn radius and the circular hit disc. The drag hit-test uses the same disc as the button.
    private func bodyRadii(_ body: WarpOrbitLayout.Body, layout: WarpOrbitLayout) -> (radius: CGFloat, hit: CGFloat) {
        if body.sidePilot != nil {
            let radius = layout.sidePilotRadius
            return (radius, radius + 4)
        }
        let spacing = layout.spacing
        let isChild = body.parent != nil
        let radius = min(isChild ? 5 : 12, spacing * (isChild ? 0.23 : 0.32))
        return (radius, min(radius + 5, spacing * 0.48))
    }

    /// The topmost body disc under the point. Ring strokes are not bodies, so they are not hits.
    /// Later bodies are drawn above earlier ones; moons are last.
    private func hitBody(_ point: CGPoint, layout: WarpOrbitLayout) -> WarpOrbitLayout.Body? {
        for body in layout.bodies.reversed() {
            let hit = bodyRadii(body, layout: layout).hit
            if hypot(point.x - body.center.x, point.y - body.center.y) <= hit {
                return body
            }
        }
        return nil
    }

    /// The shared angle a disc turns: the pilot ring, or the moon group around its parent.
    /// A side-pilot mark turns the moon ring around itself. The main pilot core is not a body.
    private func dragTarget(for body: WarpOrbitLayout.Body, layout: WarpOrbitLayout) -> RingDrag.Target? {
        if let parent = body.parent {
            guard let origin = layout.bodies.first(where: { $0.id == parent.id })?.center else { return nil }
            return .moon(WarpOrbitLayout.moonGroupKey(parentID: parent.id), origin)
        }
        if body.sidePilot != nil {
            return .moon(WarpOrbitLayout.moonGroupKey(parentID: body.id), body.center)
        }
        guard body.ring >= 0, layout.rings.indices.contains(body.ring) else { return nil }
        return .ring(body.ring, layout.rings[body.ring])
    }

    /// Parametric angle of a point on the ring the drag started on. Nil within 2 pt of the origin,
    /// so a drag that begins on a side-pilot mark becomes stable once the pointer leaves the disc.
    private func theta(_ point: CGPoint, around target: RingDrag.Target) -> Double? {
        let origin: CGPoint
        let rx: CGFloat
        let ry: CGFloat
        switch target {
        case .ring(_, let bounds):
            origin = CGPoint(x: bounds.midX, y: bounds.midY)
            rx = bounds.width / 2
            ry = bounds.height / 2
        case .moon(_, let center):
            origin = center
            rx = 1
            ry = 1
        }
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        guard hypot(dx, dy) >= 2, rx > 0, ry > 0 else { return nil }
        return atan2(Double(dy / ry), Double(dx / rx))
    }

    private func dragChanged(_ value: DragGesture.Value) {
        if spin.drag == nil {
            guard let layout = spin.latestLayout,
                  let body = hitBody(value.startLocation, layout: layout),
                  let target = dragTarget(for: body, layout: layout) else { return }
            spin.drag = RingDrag(target: target)
        }
        guard var drag = spin.drag else { return }
        drag.moved = true
        spin.suppressClick = true
        // Reduce Motion keeps every body on its even slot. A drag must not store an angle that
        // would appear later, when motion is allowed again.
        if !reduceMotion, let theta = theta(value.location, around: drag.target) {
            if let last = drag.lastTheta {
                let delta = atan2(sin(theta - last), cos(theta - last))
                switch drag.target {
                case .ring(let index, _):
                    spin.add(toRing: index, delta: delta, ringCount: spin.latestRingCount)
                case .moon(let key, _):
                    spin.add(toMoonGroup: key, delta: delta)
                }
            }
            drag.lastTheta = theta
        }
        spin.drag = drag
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
        // A faint moon path around each parent that has suborbitals.
        let moonR = layout.moonRadius
        for parent in layout.bodies where layout.bodies.contains(where: { $0.parent?.id == parent.id }) {
            let path = CGRect(x: parent.center.x - moonR, y: parent.center.y - moonR, width: 2 * moonR, height: 2 * moonR)
            context.stroke(Path(ellipseIn: path), with: .color(.white.opacity(0.09)), lineWidth: 0.6)
        }

        let positions = Dictionary(uniqueKeysWithValues: layout.bodies.map { ($0.id, $0.center) })
        for body in layout.bodies where body.drawsLink {
            let origin = body.parent.flatMap { positions[$0.id] } ?? layout.center
            let color = body.parent.map { DeckTheme.seatColor($0.target) } ?? model.pilotAccent
            var link = Path()
            link.move(to: origin)
            link.addLine(to: body.center)
            let selectedAgent = model.warpSelectedNodeID
            let highlighted = hover.bodyID == body.id || body.parent.map { $0.id == hover.bodyID } == true
                || selectedAgent == WarpOrbitGraph.nodeID(agent: body.id)
                || body.parent.map { WarpOrbitGraph.nodeID(agent: $0.id) == selectedAgent } == true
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

/// Carries out a graph input's result: the selection, then any task, stop or picker effect.
@MainActor
enum WarpGraphActions {
    static func apply(_ result: (selected: String?, effect: WarpOrbitGraph.Effect?),
                      model: DeckViewModel, picker: PilotPickerPresentation) {
        if model.warpSelectedNodeID != result.selected { model.warpSelectedNodeID = result.selected }
        switch result.effect {
        case .openTask(let agentID): model.selectedSubagentID = agentID
        case .stop(let agentID): model.stopSubagent(id: agentID)
        case .openPilotPicker:
            // Swap Pilot from the pilot popup: close the popup first so only the picker shows.
            if model.warpSelectedNodeID == WarpOrbitGraph.pilotNodeID {
                model.warpSelectedNodeID = nil
                DispatchQueue.main.async { picker.open(.core) }
            } else {
                picker.open(.core)
            }
        case nil: break
        }
    }
}

/// Keyboard route into the graph while it has focus (macOS 14 and later). On macOS 13 the
/// selection bar's buttons are the keyboard route, reached with Tab.
private struct WarpGraphKeys: ViewModifier {
    let send: (WarpOrbitGraph.Key) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.onKeyPress(phases: .down) { press in
                guard let key = Self.map(press) else { return .ignored }
                send(key)
                return .handled
            }
        } else {
            content
        }
    }

    @available(macOS 14.0, *)
    private static func map(_ press: KeyPress) -> WarpOrbitGraph.Key? {
        switch press.key {
        case .rightArrow, .downArrow: return .next
        case .leftArrow, .upArrow: return .previous
        case .return, .space: return .activate
        case .escape: return .clear
        default: break
        }
        if press.modifiers.contains(.command) && press.characters == "." { return .stop }
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]),
              let digit = Int(press.characters), (0...WarpOrbitGraph.maxDigitShortcut).contains(digit)
        else { return nil }
        return .digit(digit)
    }
}

/// The pilot's selection bar (with Swap Pilot) and inspector, shown as a popup anchored to the
/// pilot core rather than inline under the drawing.
private struct WarpPilotInspectorPopup: View {
    @ObservedObject var model: DeckViewModel
    @ObservedObject var picker: PilotPickerPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WarpSelectionBar(model: model, picker: picker)
            WarpAgentInspector(model: model, picker: picker)
        }
        .padding(12)
        .frame(width: 340)
        .accessibilityIdentifier("warp.pilotPopup")
    }
}

/// An orbital's selection bar (Open Task, Stop) and inspector, shown as a popup anchored to the
/// clicked orbital, following the pilot popup's pattern.
private struct WarpOrbitalInspectorPopup: View {
    @ObservedObject var model: DeckViewModel
    @ObservedObject var picker: PilotPickerPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WarpSelectionBar(model: model, picker: picker)
            WarpAgentInspector(model: model, picker: picker)
        }
        .padding(12)
        .frame(width: 340)
        .accessibilityIdentifier("warp.orbitalPopup")
    }
}

/// What the selected node is and what can be done with it: status, task, elapsed time,
/// its link, and Open Task / Stop buttons. Unknown values are shown as unknown.
/// Nothing is drawn, and no padding is taken, while no node is selected.
private struct WarpSelectionBar: View {
    @ObservedObject var model: DeckViewModel
    @ObservedObject var picker: PilotPickerPresentation

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let graph = model.warpOrbitGraph(now: timeline.date)
            if let node = graph.node(graph.resolve(model.warpSelectedNodeID)) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(node.label) · \(node.role) · \(node.status)")
                            .font(.caption.weight(.semibold))
                        Text("Task: \(node.taskText)").font(.caption2).lineLimit(2)
                        Text("Elapsed: \(node.elapsedText)" + (graph.parentEdge(of: node.id).map { " · \($0.label)" } ?? ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("warp.selection")
                    Spacer(minLength: 4)
                    if node.kind == .pilot {
                        Button("Swap Pilot") { click(.openTask, graph) }
                            .help("Open the pilot picker (Return)")
                    } else {
                        Button("Open Task") { click(.openTask, graph) }
                            .disabled(!node.canOpenTask)
                            .help("Open this agent's task and transcript (Return)")
                            .accessibilityIdentifier("warp.openTask")
                    }
                    Button("Stop") { click(.stop, graph) }
                        .disabled(!node.canStop)
                        .help(node.stopUnavailableReason ?? "Stop this agent's task (Command-Period)")
                        .accessibilityHint(node.stopUnavailableReason ?? "Stops the running task")
                        .accessibilityIdentifier("warp.stop")
                    Button { send(.clear, graph) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear selection")
                }
                .controlSize(.small)
                .padding(.top, 6)
                .padding(.bottom, 8)
            }
        }
    }

    private func send(_ key: WarpOrbitGraph.Key, _ graph: WarpOrbitGraph) {
        WarpGraphActions.apply(graph.handle(key, selected: model.warpSelectedNodeID), model: model, picker: picker)
    }

    private func click(_ input: WarpOrbitGraph.Click, _ graph: WarpOrbitGraph) {
        WarpGraphActions.apply(graph.handle(input, selected: model.warpSelectedNodeID), model: model, picker: picker)
    }
}

/// UI-02: the inspector for the Warp Core selection. It follows `warpSelectedNodeID` and
/// shows the run ID, task, elapsed time, context (when a reading is stored), permissions from
/// the tool switches, communications, the run's Flight Log trace, and Stop through the same
/// UI-01 route. Values the app does not hold are written out as Unknown.
private struct WarpAgentInspector: View {
    @ObservedObject var model: DeckViewModel
    @ObservedObject var picker: PilotPickerPresentation
    /// The node whose trace is open. Selecting another node closes it. (An object rather
    /// than `@State`, which needs the SwiftUI macro plugin this package does not build with.)
    @StateObject private var traceState = TraceState()

    private final class TraceState: ObservableObject {
        @Published var nodeID: String?
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let graph = model.warpOrbitGraph(now: timeline.date)
            if let inspector = model.warpInspector(graph: graph, now: timeline.date) {
                content(inspector, graph: graph)
            }
        }
    }

    private func content(_ inspector: WarpInspector, graph: WarpOrbitGraph) -> some View {
        let showTrace = traceState.nodeID == inspector.nodeID
        let on = inspector.permissions?.filter { $0.hasSuffix(": ON") }.map { String($0.dropLast(4)) } ?? []
        let off = inspector.permissions?.filter { $0.hasSuffix(": OFF") }.map { String($0.dropLast(5)) } ?? []
        return VStack(alignment: .leading, spacing: 4) {
            Text("Inspector · \(inspector.label)").font(.caption.weight(.semibold))
            row("Task", inspector.taskText)
            row("Run ID", inspector.runIDText)
            row("Elapsed", inspector.elapsedText)
            row("Context", inspector.contextText)
            if inspector.permissions != nil {
                row("Permissions", "On: " + (on.isEmpty ? "None" : on.joined(separator: ", "))
                    + "\nOff: " + (off.isEmpty ? "None" : off.joined(separator: ", ")))
                    .help(inspector.permissionsText)
            } else {
                row("Permissions", inspector.permissionsText)
            }
            row("Comms", inspector.communications.isEmpty ? "Unknown (nothing recorded)"
                : inspector.communications.joined(separator: "\n"))
            HStack(spacing: 8) {
                Button(showTrace ? "Hide Trace" : "View Trace") {
                    traceState.nodeID = showTrace ? nil : inspector.nodeID
                }
                .help("Show this run's Flight Log entries")
                .accessibilityIdentifier("warp.inspector.trace")
                Button("Stop") {
                    WarpGraphActions.apply(graph.handle(WarpOrbitGraph.Click.stop, selected: inspector.nodeID),
                                           model: model, picker: picker)
                }
                .disabled(!inspector.canStop)
                .help(inspector.stopUnavailableReason ?? "Stop this agent's task (Command-Period)")
                .accessibilityHint(inspector.stopUnavailableReason ?? "Stops the running task")
                .accessibilityIdentifier("warp.inspector.stop")
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            if showTrace { trace(inspector.trace) }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspector for \(inspector.label)")
        .accessibilityIdentifier("warp.inspector")
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            Text(value).font(.caption2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func trace(_ trace: WarpInspector.Trace) -> some View {
        switch trace {
        case .unknown(let reason):
            Text(reason).font(.caption2).foregroundStyle(.secondary)
                .accessibilityIdentifier("warp.inspector.traceUnknown")
        case .entries(let lines):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines) { line in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(line.status) · \(line.requester) → \(line.destination) · \(line.requestedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2.weight(.semibold))
                        Text(line.task).font(.caption2).lineLimit(3)
                        if let detail = line.detail { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(4) }
                        ForEach(Array(line.steps.enumerated()), id: \.offset) { _, step in
                            Text("• \(step)").font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .accessibilityIdentifier("warp.inspector.traceEntries")
        }
    }
}

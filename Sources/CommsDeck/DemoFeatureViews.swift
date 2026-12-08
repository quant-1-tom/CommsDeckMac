import SwiftUI

/// The investor pack uses fixed sample data and keeps interaction state in this view.
struct DemoFeatureView: View {
    let section: DeckSection

    @State private var selectedTile: String?
    @State private var replayTime = 22.0

    private typealias Entry = (String, String)
    private let agents = ["Claude", "Codex", "Grok", "Vibe"]
    private let replayEvents = [
        (time: 0, agent: "User", event: "Input received", lane: "Input"),
        (time: 9, agent: "Claude", event: "Task delegated", lane: "Delegate"),
        (time: 18, agent: "Codex", event: "Tool requested", lane: "Tool request"),
        (time: 22, agent: "Codex", event: "Review started", lane: "Review"),
        (time: 36, agent: "Codex", event: "Merge recorded", lane: "Merge"),
        (time: 45, agent: "Vibe", event: "Sequence completed", lane: "Complete")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(section.title)
                .font(.title2.bold())
            Text("DEMO MODE — SIMULATED DATA")
                .font(.caption.weight(.bold))
                .foregroundStyle(.red)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.red.opacity(0.10), in: Capsule())
            fixture
        }
        .frame(maxWidth: 920, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var fixture: some View {
        switch section {
        // Agent Sandbox
        case .agentSandbox:
            graph([("Claude", "Agent tile"), ("Codex", "Agent tile"), ("Vibe", "Agent tile"),
                   ("Grok", "Agent tile"), ("+ Add agent", "New square")],
                  columns: 3, links: [(0, 1), (0, 2)],
                  initial: "Claude")
            details(selectedTile ?? "Claude", [
                ("State", "Ready (mock)"),
                ("Outgoing", selectedTile == nil || selectedTile == "Claude" ? "2 connections" : "0 connections"),
                ("Last packet", selectedTile == nil || selectedTile == "Claude" ? "Review request" : "—")
            ])
        // Systems Architect
        case .systemsArchitect:
            Text("Component palette").font(.headline)
            labels(["Task", "Agent", "Database", "Tool", "Artifact"])
            graph([("Input", "Task"), ("Planner", "Claude"), ("Research", "Vibe"),
                   ("Output", "Report"), ("Reviewer", "Codex"), ("Memory", "Database")],
                  columns: 3, links: [(0, 1), (1, 2), (2, 5), (5, 4), (4, 3)])
            details("Memory store", [("Type", "Data resource"), ("Access", "Read-only mock"),
                                     ("Input", "Evidence"), ("Output", "Context")])
        // Intelligence Refinery
        case .intelligenceRefinery:
            details("Project brief", [("Document", "Sample document")])
            tiles([("Claude", "Facts"), ("Codex", "Entities"), ("Grok", "Contradictions"),
                   ("Vibe", "Source quality"), ("Devin", "Summary")])
            Image(systemName: "arrow.down").foregroundStyle(DeckTheme.brandPurple)
            details("Merged review", [("Evidence", "12 sample excerpts"), ("Agents", "5 / 5 complete"),
                                      ("Conflict", "1 unresolved"), ("Output", "Cited synthesis")])
        // Node Explorer
        case .nodeExplorer:
            let node = selectedTile ?? "Claude"
            graph([("Claude", "Agent"), ("Warp Core", "Hub"), ("Codex", "Agent"),
                   ("Tools", "Capabilities"), ("Memory", "Data store"), ("Mac host", "Machine")],
                  columns: 3, links: [(1, 0), (1, 2), (1, 4), (0, 3), (2, 5)], initial: "Claude")
            details("Selected node", [("Name", node),
                                      ("Type", ["Warp Core": "Hub", "Tools": "Capabilities", "Memory": "Data store", "Mac host": "Machine"][node] ?? "Agent"),
                                      ("Access", "Mock scope"), ("Provenance", "Sample fixture")])
        // Agent Arena
        case .agentArena:
            Text("Synthetic code review").font(.headline)
            tiles([("Claude", "82 / 100"), ("Codex", "91 / 100"), ("Grok", "76 / 100"), ("Vibe", "85 / 100")])
            Text("Fictional scores • not a benchmark").foregroundStyle(.secondary)
            details("Evaluation rubric", [("Criteria", "Correctness · Clarity · Evidence"), ("Status", "Synthetic only")])
        // Memory Atlas
        case .memoryAtlas:
            let record = selectedTile ?? "Project"
            graph([("Shared", ""), ("Project", ""), ("Private", ""),
                   ("Long-term", ""), ("Short-term", ""), ("Evidence", "")],
                  columns: 3, links: [(0, 1), (1, 5), (1, 3)], initial: "Project")
            details("Memory record", [("Name", record), ("Type", "\(record) knowledge"),
                                      ("Access", "Mock scope"), ("Provenance", "Sample fixture")])
        // Network Observatory
        case .networkObservatory:
            graph([("London", "Example node"), ("Frankfurt", "Example node"), ("Example host", "Example node")],
                  columns: 3, links: [(0, 1), (1, 2)])
            details("Selected link", [("Route", "London → Frankfurt"), ("Latency", "24 ms (mock)"),
                                     ("Status", "Healthy (mock)"), ("Map", "Schematic")])
        // Security Operations Centre
        case .securityOperations:
            tiles([("DENIED", "Write outside workspace"), ("ALLOWED", "Read mock repository"),
                   ("PENDING", "External action approval")])
            details("Simulated permission matrix", [
                ("Agent", "Read      Write      Network"),
                ("Claude", "✓             —             ?"),
                ("Codex", "✓             —             ?"),
                ("Grok", "✓             —             ?")
            ])
            details("Audit event", [("Action", "Write file"), ("Policy", "Mock deny"),
                                   ("Reason", "Outside workspace"), ("Enforcement", "Not implemented")])
        // Compute Foundry
        case .computeFoundry:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                host("Host A", agents: "Claude · Codex", usage: [0.38, 0.65, 0.42])
                host("Host B", agents: "Vibe", usage: [0.24, 0.50, 0.36])
                host("Host C", agents: "Grok · Devin", usage: [0.52, 0.72, 0.58])
            }
            details("Host A", [("Allocation", "2 mock agents"), ("CPU", "38% example"),
                               ("RAM", "65% example"), ("Storage", "42% example")])
        // Context Inspector
        case .contextInspector:
            labels(agents)
            contextBar
            details("Claude context", [("Capacity", "100k mock tokens"), ("History", "22k mock tokens"),
                                      ("Free", "36k mock tokens"), ("Source", "Fixture only")])
        // Consensus Chamber
        case .consensusChamber:
            graph([("Claude", "Approve"), ("Codex", "Approve"), ("Grok", "Revise"),
                   ("Vibe", "Approve"), ("Proposal", "Architecture v2"), ("Devin", "Abstain")],
                  columns: 3, links: [(4, 0), (4, 1), (4, 2), (4, 3), (4, 5)])
            details("Vote tally", [("Approve", "3"), ("Request changes", "1"),
                                   ("Abstain", "1"), ("Decision", "Human review")])
        // Economic Engine
        case .economicEngine:
            VStack(alignment: .leading, spacing: 6) {
                Text("£12.40").font(.largeTitle.bold().monospacedDigit())
                Text("Synthetic spend · sample week").foregroundStyle(.secondary)
            }
            spendChart
            details("Spend ledger", [("Claude", "£5.00"), ("Codex", "£3.40"), ("Grok", "£2.50"), ("Vibe", "£1.50")])
            details("Sample budget", [("Budget", "£20.00"), ("Used", "62%"), ("Remaining", "£7.60")])
        // Time Machine
        case .timeMachine:
            timeline
        // Tool Forge
        case .toolForge:
            tiles([("GitHub", "Read-only scope"), ("Browser", "Search"),
                   ("Terminal", "Restricted"), ("Memory", "Read sample")])
            details("Agent assignments", [("Claude", "Browser"), ("Codex", "GitHub · Memory"), ("Grok", "No tools")])
            details("GitHub tool", [("Target", "Codex"), ("Scope", "Read only (mock)"), ("Status", "Assigned (mock)")])
        // Automation Studio
        case .automationStudio:
            labels(["Trigger", "Agent", "Condition", "Action"])
            graph([("Daily trigger", "Draft 09:00"), ("Research agent", "Vibe"),
                   ("Condition", "Evidence found?"), ("Draft report", "True branch"),
                   ("Notify user", "False branch")],
                  columns: 2, links: [(0, 1), (1, 2), (2, 3), (2, 4)])
            details("Draft trigger", [("Schedule", "Daily 09:00"), ("Timezone", "Europe/London"),
                                      ("State", "Not registered"), ("Test", "Simulation only")])
        default:
            EmptyView()
        }
    }

    private var contextBar: some View {
        let segments: [(String, Double, Color)] = [
            ("Instructions", 16, .indigo), ("History", 22, .purple), ("Documents", 18, .blue),
            ("Tools", 8, .teal), ("Free", 36, .gray)
        ]
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { area in
                HStack(spacing: 0) {
                    ForEach(segments.indices, id: \.self) { index in
                        let (_, share, color) = segments[index]
                        Rectangle().fill(color).frame(width: area.size.width * share / 100)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            }
            .frame(height: 22)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 95), alignment: .leading)], alignment: .leading) {
                ForEach(segments.indices, id: \.self) { index in
                    let (name, _, color) = segments[index]
                    Label {
                        Text(name)
                    } icon: {
                        Circle().fill(color).frame(width: 8, height: 8)
                    }
                    .font(.caption)
                }
            }
        }
    }

    private var spendChart: some View {
        let days = ["M", "T", "W", "T", "F", "S", "S"]
        let amounts: [Double] = [1.20, 1.65, 1.10, 2.85, 2.30, 1.85, 1.45]
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(days.indices, id: \.self) { index in
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(DeckTheme.brandPurple.opacity(0.7))
                        .frame(height: amounts[index] * 25)
                    Text(days[index]).font(.caption.monospaced())
                }
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Day \(index + 1), £\(amounts[index].formatted(.number.precision(.fractionLength(2))))")
            }
        }
        .padding(12)
        .background(panel)
    }

    private var timeline: some View {
        let seconds = Int(replayTime)
        let current = replayEvents.last { $0.time <= seconds } ?? replayEvents[0]
        return VStack(alignment: .leading, spacing: 12) {
            Slider(value: $replayTime, in: 0...45, step: 1) {
                Text("Replay position")
            }
            HStack {
                ForEach([0, 9, 18, 27, 36, 45], id: \.self) { tick in
                    if tick != 0 { Spacer() }
                    Text("\(tick)s").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            ForEach(replayEvents.indices, id: \.self) { index in
                let event = replayEvents[index]
                HStack {
                    Text("00:\(event.time.formatted(.number.precision(.integerLength(2))))")
                        .font(.caption.monospacedDigit())
                    Text(event.agent)
                    Spacer()
                    Text(event.lane)
                }
                .padding(8)
                .background(.purple.opacity(event.time == current.time ? 0.20 : 0.06), in: RoundedRectangle(cornerRadius: 5))
            }
            details("Current event", [("Time", "00:\(seconds.formatted(.number.precision(.integerLength(2)))) / 00:45"),
                                      ("Agent", current.agent), ("Event", current.event), ("Source", "Fixture timeline")])
        }
    }

    private func host(_ name: String, agents: String, usage: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(name, systemImage: "server.rack").font(.headline)
            Text(agents).font(.caption).foregroundStyle(.secondary)
            ForEach(usage.indices, id: \.self) { index in
                ProgressView(["CPU", "RAM", "Storage"][index], value: usage[index])
                    .font(.caption)
            }
        }
        .padding(12)
        .background(panel)
    }

    private func labels(_ names: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), alignment: .leading)], alignment: .leading) {
            ForEach(names, id: \.self) { name in
                Text(name).font(.caption.weight(.medium)).padding(8).background(panel)
            }
        }
    }

    private func tiles(_ entries: [Entry]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 8)], spacing: 8) {
            ForEach(entries.indices, id: \.self) { index in
                tile(entries[index])
            }
        }
    }

    private func graph(_ entries: [Entry], columns: Int, links: [(Int, Int)], initial: String? = nil) -> some View {
        let rows = (entries.count + columns - 1) / columns
        return GeometryReader { area in
            let cellWidth = area.size.width / CGFloat(columns)
            let rowHeight: CGFloat = 88
            let tileWidth = max(60, min(160, cellWidth - 28))
            let tileHeight: CGFloat = 60
            let center: (Int) -> CGPoint = { index in
                CGPoint(x: (CGFloat(index % columns) + 0.5) * cellWidth,
                        y: (CGFloat(index / columns) + 0.5) * rowHeight)
            }

            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    var guides = Path()
                    for x in stride(from: 0.0, to: area.size.width, by: 16) {
                        guides.move(to: CGPoint(x: x, y: 0))
                        guides.addLine(to: CGPoint(x: x, y: area.size.height))
                    }
                    for y in stride(from: 0.0, to: area.size.height, by: 16) {
                        guides.move(to: CGPoint(x: 0, y: y))
                        guides.addLine(to: CGPoint(x: area.size.width, y: y))
                    }
                    context.stroke(guides, with: .color(.secondary.opacity(0.08)))

                    for (source, target) in links {
                        let start = center(source)
                        let destination = center(target)
                        let dx = destination.x - start.x
                        let dy = destination.y - start.y
                        let inset = 1 / max(abs(dx) / (tileWidth / 2), abs(dy) / (tileHeight / 2))
                        let tip = CGPoint(x: destination.x - dx * inset, y: destination.y - dy * inset)
                        let angle = atan2(dy, dx)
                        var arrow = Path()
                        arrow.move(to: start)
                        arrow.addLine(to: tip)
                        for offset in [-0.5, 0.5] {
                            arrow.move(to: tip)
                            arrow.addLine(to: CGPoint(x: tip.x - 8 * cos(angle + offset),
                                                       y: tip.y - 8 * sin(angle + offset)))
                        }
                        context.stroke(arrow, with: .color(DeckTheme.brandPurple), lineWidth: 1.5)
                    }
                }
                .accessibilityHidden(true)

                ForEach(entries.indices, id: \.self) { index in
                    let entry = entries[index]
                    Group {
                        if let initial, entry.0 != "+ Add agent" {
                            let isSelected = (selectedTile ?? initial) == entry.0
                            Button {
                                selectedTile = entry.0
                            } label: {
                                tile(entry, selected: isSelected, height: tileHeight)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        } else {
                            tile(entry, height: tileHeight)
                        }
                    }
                    .frame(width: tileWidth)
                    .position(center(index))
                }
            }
        }
        .frame(height: CGFloat(rows) * 88)
        .background(panel)
    }

    private func tile(_ entry: Entry, selected: Bool = false, height: CGFloat = 68) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.0).font(.callout.weight(.semibold))
            if !entry.1.isEmpty {
                Text(entry.1).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        .background(DeckTheme.canvasBackground, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? DeckTheme.brandPurple : .secondary.opacity(0.25))
        }
    }

    private func details(_ title: String, _ entries: [Entry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                ForEach(entries.indices, id: \.self) { index in
                    GridRow {
                        Text(entries[index].0).foregroundStyle(.secondary)
                        Text(entries[index].1).fontWeight(.medium)
                    }
                }
            }
            .font(.callout)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel)
    }

    private var panel: some View {
        RoundedRectangle(cornerRadius: 9).fill(.secondary.opacity(0.08))
    }
}

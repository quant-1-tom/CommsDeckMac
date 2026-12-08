import Foundation

private let demoSections = [
    ("agentSandbox", "Agent Sandbox"),
    ("systemsArchitect", "Systems Architect"),
    ("intelligenceRefinery", "Intelligence Refinery"),
    ("nodeExplorer", "Node Explorer"),
    ("agentArena", "Agent Arena"),
    ("memoryAtlas", "Memory Atlas"),
    ("networkObservatory", "Network Observatory"),
    ("securityOperations", "Security Operations Centre"),
    ("computeFoundry", "Compute Foundry"),
    ("contextInspector", "Context Inspector"),
    ("consensusChamber", "Consensus Chamber"),
    ("economicEngine", "Economic Engine"),
    ("timeMachine", "Time Machine"),
    ("toolForge", "Tool Forge"),
    ("automationStudio", "Automation Studio")
]

let demoFeatureChecks: [Check] = [
    Check(name: "demo features: gallery order follows Inspire and preserves the existing section prefix") {
        let model = try String(contentsOfFile: "Sources/CommsDeck/DeckViewModel.swift", encoding: .utf8)
        let declaration = try model.slice(from: "enum DeckSection:", to: "var id: String")
        let cases = declaration.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("case ") }
        let existing = [
            ("comms", "Comms"), ("research", "Research Mode"), ("tasks", "Tasks"),
            ("flightLog", "Flight Log"), ("system", "System"), ("github", "GitHub"),
            ("memory", "Memory"), ("browser", "Browser"), ("socialMedia", "Social Media"),
            ("accounts", "Accounts"), ("settings", "Settings"), ("inspire", "Inspire")
        ]
        let expected = (existing + demoSections).map { "case \($0.0) = \"\($0.1)\"" }
        try expectEqual(cases, expected, "section declarations")
    },
    Check(name: "demo features: all fixtures are routed and share a visible simulation label") {
        let views = try String(contentsOfFile: "Sources/CommsDeck/DemoFeatureViews.swift", encoding: .utf8)
        let routes = try String(contentsOfFile: "Sources/CommsDeck/SecondarySurfaceViews.swift", encoding: .utf8)
        let demoRoute = try routes.slice(from: "case .agentSandbox", to: "case .inspire:")
        try expectEqual(views.contains("Text(\"DEMO MODE — SIMULATED DATA\")"), true, "visible simulation label")
        try expectEqual(demoRoute.contains("DemoFeatureView(section: section)"), true, "fixture router")
        try expectEqual(views.contains("Text(section.title)"), true, "visible section title")
        for (key, title) in demoSections {
            try expectEqual(demoRoute.contains(".\(key)"), true, "route for \(title)")
            try expectEqual(views.contains("// \(title)\n        case .\(key):"), true, "fixture for \(title)")
        }
    }
]

private extension String {
    func slice(from start: String, to end: String) throws -> Substring {
        guard let startRange = range(of: start),
              let endRange = range(of: end, range: startRange.upperBound..<endIndex) else {
            throw CheckFailure(message: "cannot find source between \(start) and \(end)")
        }
        return self[startRange.lowerBound..<endRange.lowerBound]
    }
}

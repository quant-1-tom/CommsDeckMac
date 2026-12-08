import Foundation

let sidebarOrderChecks: [Check] = [
    Check(name: "sidebar order: default follows visible DeckSection cases") {
        let model = try sidebarSource("DeckViewModel.swift")
        try expect(model.range(of: #"case comms = "Comms"\s+case research = "Research Mode"\s+case tasks = "Tasks""#,
                               options: .regularExpression) != nil,
                   "the default begins with Mission Control, Research Mode and Tasks")
        try expect(model.contains("DeckSection.allCases.filter { $0 != .system && $0 != .accounts }"),
                   "default order follows case order and hides System and Accounts")
    },

    Check(name: "sidebar: Inspire follows Settings and opens an empty page") {
        let model = try sidebarSource("DeckViewModel.swift")
        let center = try sidebarSource("SecondarySurfaceViews.swift")
        try expect(model.range(of: #"case settings = "Settings"\s+case inspire = "Inspire""#,
                               options: .regularExpression) != nil,
                   "Inspire is titled Inspire and follows Settings")
        try expect(model.range(of: #"case \.inspire:\s+return "sparkles""#,
                               options: .regularExpression) != nil,
                   "Inspire uses the sparkles symbol")
        try expect(center.range(of: #"case \.inspire:\s+EmptyView\(\)"#,
                                options: .regularExpression) != nil,
                   "Inspire has an empty center branch")
    },

    Check(name: "sidebar order: the Sources view uses persisted order and saves drops") {
        let view = try sidebarSource("SidebarView.swift")
        let model = try sidebarSource("DeckViewModel.swift")
        for expression in ["ForEach(model.sidebarSections)", ".draggable(", ".dropDestination(",
                           "model.moveSidebarSection(source, to: section)"] {
            try expect(view.contains(expression), "sidebar is missing \(expression)")
        }
        for expression in ["sidebarSections = SidebarOrder.load()", "defaults.stringArray(forKey: storageKey)",
                           "restored + visible.filter", "order.insert(section, at: targetIndex)",
                           "SidebarOrder.save(order)", #"defaults.set(order.map(\.rawValue), forKey: storageKey)"#] {
            try expect(model.contains(expression), "model is missing \(expression)")
        }
    },
]

private func sidebarSource(_ filename: String) throws -> String {
    try String(contentsOfFile: "Sources/CommsDeck/\(filename)", encoding: .utf8)
}

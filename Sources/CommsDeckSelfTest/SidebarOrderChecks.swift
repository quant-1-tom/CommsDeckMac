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

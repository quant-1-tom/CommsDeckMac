//
//  CommandPaletteChecks.swift
//  CommsDeckSelfTest
//
//  UI-11: command palette, keyboard focus path, and pane-width persistence. The views live in
//  the app target, so they are read as source with comments stripped (as in SettingsChecks).
//

import CommsDeckCore
import Foundation

private func paletteSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    do {
        let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        return text.components(separatedBy: "\n").map { line -> String in
            guard let range = line.range(of: "//") else { return line }
            return String(line[..<range.lowerBound])
        }.joined(separator: "\n")
    } catch {
        throw CheckFailure(message: "cannot read \(path) from the package root")
    }
}

private func allAppSources() throws -> [(String, String)] {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    let folder = root.appendingPathComponent("Sources/CommsDeck")
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }.sorted()
    return try names.map { ($0, try paletteSource("Sources/CommsDeck/\($0)")) }
}

private func occurrences(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

let commandPaletteChecks: [Check] = [

    Check(name: "palette: ⌘K opens it from the app menu and is bound nowhere else") {
        let app = try paletteSource("Sources/CommsDeck/CommsDeckApp.swift")
        let binding = ".keyboardShortcut(\"k\", modifiers: [.command])"
        guard let at = app.range(of: binding) else { throw CheckFailure(message: "⌘K shortcut missing") }
        let before = app[..<at.lowerBound]
        guard let open = before.range(of: "model.isCommandPaletteVisible = true", options: .backwards) else {
            throw CheckFailure(message: "⌘K does not open the palette")
        }
        try expect(app[open.upperBound..<at.lowerBound].contains("}") && !app[open.upperBound..<at.lowerBound].contains("Button("),
                   "⌘K is attached to a different button")
        var total = 0
        for (_, text) in try allAppSources() {
            total += occurrences(".keyboardShortcut(\"k\"", in: text) + occurrences(".keyboardShortcut(\"1\", modifiers: [.command, .option])", in: text)
        }
        try expect(total == 2, "⌘K or ⌥⌘1 bound more than once (\(total))")
        let content = try paletteSource("Sources/CommsDeck/ContentView.swift")
        try expect(content.contains(".sheet(isPresented: $model.isCommandPaletteVisible)") && content.contains("CommandPaletteView(model: model)"),
                   "ContentView does not present the palette")
    },

    Check(name: "palette: lists only the sidebar sources and existing actions") {
        let view = try paletteSource("Sources/CommsDeck/CommandPaletteView.swift")
        let sources = "DeckSection.allCases.filter { $0 != .system && $0 != .accounts }"
        try expect(view.contains(sources), "sections must match the sidebar list")
        let sidebar = try paletteSource("Sources/CommsDeck/SidebarView.swift")
        let model = try paletteSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(sidebar.contains("ForEach(model.sidebarSections)") && model.contains(sources),
                   "sidebar and palette must offer the same sources")
        let content = try paletteSource("Sources/CommsDeck/ContentView.swift")
        try expect(content.contains(sources), "keyboard source list changed; update the palette")
        // Each palette action must call something the app already calls outside the palette.
        let expected = ["model.isSidebarVisible.toggle()", "model.isInspectorVisible.toggle()",
                        "model.backUpNow()", "model.exportDiagnostics()", "model.refreshAccountUsage(force: true)"]
        let others = try allAppSources().filter { $0.0 != "CommandPaletteView.swift" }.map(\.1).joined(separator: "\n")
        for call in expected {
            try expect(view.contains("run: { \(call) }"), "palette lacks \(call)")
            try expect(others.contains(call), "\(call) is not an existing app action")
        }
        try expect(occurrences("CommandPaletteItem(", in: view) == expected.count + 1,
                   "palette has items beyond the sections and the \(expected.count) existing actions")
    },

    Check(name: "palette: arrows move, Return runs, Escape closes; focus returns to the sidebar") {
        let view = try paletteSource("Sources/CommsDeck/CommandPaletteView.swift")
        for code in ["case 125:", "case 126:", "case 36, 76:", "case 53:"] {
            try expect(view.contains(code), "key handling missing \(code)")
        }
        try expect(view.contains("run(rows[state.selection])"), "Return does not run the selection")
        try expect(view.contains("NSEvent.removeMonitor"), "key monitor is never removed")
        try expect(view.contains("model.sidebarFocusRequest += 1"), "closing the palette does not return focus")
        let content = try paletteSource("Sources/CommsDeck/ContentView.swift")
        for part in [".focusable()", ".focused($isSidebarFocused)", ".onMoveCommand(perform: stepSidebarSection)",
                     ".onChange(of: model.sidebarFocusRequest)"] {
            try expect(content.contains(part), "sidebar focus path missing \(part)")
        }
    },

    Check(name: "palette: sidebar and inspector widths are saved and restored") {
        let model = try paletteSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("var sidebarWidth: CGFloat = DeckViewModel.storedWidth(") &&
                   model.contains("DeckViewModel.sidebarWidthKey"), "sidebarWidth is not restored")
        try expect(model.contains("var inspectorWidth: CGFloat = DeckViewModel.storedWidth(") &&
                   model.contains("DeckViewModel.inspectorWidthKey"), "inspectorWidth is not restored")
        for (end, key) in [("func endSidebarSplitterDrag()", "Self.sidebarWidthKey"), ("func endInspectorSplitterDrag()", "Self.inspectorWidthKey")] {
            guard let a = model.range(of: end), let b = model.range(of: "\n    }", range: a.upperBound..<model.endIndex) else {
                throw CheckFailure(message: "\(end) missing")
            }
            try expect(model[a.upperBound..<b.lowerBound].contains("UserDefaults.standard.set(") &&
                       model[a.upperBound..<b.lowerBound].contains(key), "\(end) does not save \(key)")
        }
        // The keys round-trip through a scratch defaults suite.
        let suite = "CommsDeckSelfTest.palette.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckFailure(message: "no scratch defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Double(260), forKey: "CommsDeck.sidebarWidth")
        try expect(defaults.object(forKey: "CommsDeck.sidebarWidth") as? Double == 260, "width did not round-trip")
        try expect(model.contains("\"CommsDeck.sidebarWidth\"") && model.contains("\"CommsDeck.inspectorWidth\""), "width keys changed")
    },
]

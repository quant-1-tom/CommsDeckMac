//
//  BrowserChecks.swift
//  CommsDeckSelfTest
//
//  The Browser sidebar source. The views live in the app target, so they are read as source
//  with comments stripped (as in CommandPaletteChecks); the address rule is tested directly.
//

import CommsDeckCore
import Foundation

private func browserSource(_ path: String) throws -> String {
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

let browserChecks: [Check] = [

    Check(name: "browser: Browser is a sidebar source, right after Memory") {
        let model = try browserSource("Sources/CommsDeck/DeckViewModel.swift")
        guard let memory = model.range(of: "case memory = \"Memory\""),
              let browser = model.range(of: "case browser = \"Browser\"") else {
            throw CheckFailure(message: "DeckSection.browser titled Browser is missing")
        }
        let between = model[memory.upperBound..<browser.lowerBound]
        try expect(!between.contains("case "), "Browser does not come right after Memory")
        let sources = "DeckSection.allCases.filter { $0 != .system && $0 != .accounts }"
        for file in ["SidebarView.swift", "CommandPaletteView.swift"] {
            let text = try browserSource("Sources/CommsDeck/\(file)")
            try expect(text.contains(sources),
                       "\(file) no longer lists every source except System and Accounts, so Browser may be hidden")
        }
    },

    Check(name: "browser: the center view hosts a web view with address, back, forward and reload") {
        let center = try browserSource("Sources/CommsDeck/SecondarySurfaceViews.swift")
        try expect(center.contains("section == .browser") && center.contains("BrowserView(model: model)"),
                   "the center view does not show BrowserView for Browser")
        let view = try browserSource("Sources/CommsDeck/BrowserView.swift")
        for part in ["import WebKit", "WKWebView(frame:", "NSViewRepresentable", "BrowserWebView(page: page)",
                     "TextField(", ".onSubmit { loadAddress() }", "page.goBack()", "page.goForward()", "page.reload()",
                     "BrowserAddress.url(from:"] {
            try expect(view.contains(part), "BrowserView is missing \(part)")
        }
    },

    Check(name: "browser: opening it and ⌘L (only while Browser is selected) focus the address field") {
        let view = try browserSource("Sources/CommsDeck/BrowserView.swift")
        try expect(view.contains(".focused($isAddressFocused)"), "address field is not focusable")
        try expect(view.contains(".onAppear { focusAddress() }"), "opening Browser does not focus the address field")
        try expect(view.contains(".onChange(of: model.browserAddressFocusRequest)"), "⌘L request is not observed")
        let app = try browserSource("Sources/CommsDeck/CommsDeckApp.swift")
        let binding = ".keyboardShortcut(\"l\", modifiers: [.command])"
        guard let at = app.range(of: binding) else { throw CheckFailure(message: "⌘L shortcut missing") }
        let before = app[..<at.lowerBound]
        guard let bump = before.range(of: "model.browserAddressFocusRequest += 1", options: .backwards) else {
            throw CheckFailure(message: "⌘L does not request address focus")
        }
        try expect(!app[bump.upperBound..<at.lowerBound].contains("Button("), "⌘L is attached to a different button")
        let after = app[at.upperBound...].prefix(120)
        try expect(after.contains(".disabled(model.selectedSection != .browser)"), "⌘L is not limited to the Browser source")
    },

    Check(name: "browser: Return adds https:// when no scheme was typed and refuses non-web schemes") {
        try expect(BrowserAddress.url(from: "example.com")?.absoluteString == "https://example.com", "bare host")
        try expect(BrowserAddress.url(from: "  example.com/a?b=1  ")?.absoluteString == "https://example.com/a?b=1", "trimmed path")
        try expect(BrowserAddress.url(from: "localhost:8080")?.absoluteString == "https://localhost:8080", "host:port is not a scheme")
        try expect(BrowserAddress.url(from: "http://example.com")?.absoluteString == "http://example.com", "http kept")
        try expect(BrowserAddress.url(from: "HTTPS://Example.com")?.host?.lowercased() == "example.com", "uppercase scheme")
        for bad in ["", "   ", "file:///etc/hosts", "javascript://alert(1)", "two words", "ftp://example.com"] {
            try expect(BrowserAddress.url(from: bad) == nil, "\(bad) should not load")
        }
    },
]

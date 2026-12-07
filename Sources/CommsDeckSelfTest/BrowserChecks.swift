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
        let sidebar = try browserSource("Sources/CommsDeck/SidebarView.swift")
        let palette = try browserSource("Sources/CommsDeck/CommandPaletteView.swift")
        try expect(model.contains(sources) && sidebar.contains("ForEach(model.sidebarSections)"),
                   "the sidebar must include Browser in its reorderable sources")
        try expect(palette.contains(sources), "the command palette must include Browser")
    },

    Check(name: "browser: the center view hosts a web view with address, back, forward and reload") {
        let center = try browserSource("Sources/CommsDeck/SecondarySurfaceViews.swift")
        try expect(center.contains("section == .browser") && center.contains("BrowserView(model: model, page: model.browser)"),
                   "the center view does not show BrowserView for Browser")
        let view = try browserSource("Sources/CommsDeck/BrowserView.swift")
        for part in ["import WebKit", "WKWebView(frame:", "NSViewRepresentable", "BrowserWebView(page: page)",
                     "TextField(", ".onSubmit { loadAddress() }", "page.goBack()", "page.goForward()", "page.reload()",
                     "BrowserAddress.url(from:"] {
            try expect(view.contains(part), "BrowserView is missing \(part)")
        }
    },

    Check(name: "browser: the page lives on the view model, so it survives leaving the sidebar without a reload") {
        let model = try browserSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("let browser = BrowserPage()"), "DeckViewModel does not own the Browser page")
        let view = try browserSource("Sources/CommsDeck/BrowserView.swift")
        try expect(!view.contains("@StateObject"), "BrowserView still owns state that is lost when it leaves")
        try expect(view.components(separatedBy: "BrowserPage()").count == 1,
                   "BrowserView constructs a BrowserPage, so leaving the sidebar would lose the page")
        try expect(view.contains("@ObservedObject var page: BrowserPage"), "BrowserView does not take the page from the model")
        try expect(view.contains("websiteDataStore = .nonPersistent()"), "Browser data store must stay non-persistent")
        guard let host = view.range(of: "struct BrowserWebView"),
              let viewStart = view.range(of: "struct BrowserView") else {
            throw CheckFailure(message: "BrowserWebView or BrowserView is missing")
        }
        let hostAndView = view[host.lowerBound...]
        try expect(!hostAndView.contains("load(URLRequest"),
                   "hosting or showing the Browser loads a page")
        try expect(!view[viewStart.lowerBound...].contains(".onAppear { page."), "returning to Browser touches the page")
        try expect(hostAndView.contains("page.webView.superview !== nsView"),
                   "the same web view is not moved into the new host")
    },

    Check(name: "browser: the web view stays in the window and is sized from the host's real bounds, so it does not go blank") {
        let view = try browserSource("Sources/CommsDeck/BrowserView.swift")
        guard let hostStart = view.range(of: "final class BrowserWebHost"),
              let hostEnd = view.range(of: "struct BrowserWebView") else {
            throw CheckFailure(message: "BrowserWebHost is missing")
        }
        let host = view[hostStart.lowerBound..<hostEnd.lowerBound]
        let representable = view[hostEnd.lowerBound...]
        try expect(!representable.contains("NSView(frame: .zero)") && !view.contains("webView.frame = container.bounds"),
                   "the web view is still attached at a zero frame before the host has bounds")
        try expect(representable.contains("BrowserWebHost(webView: page.webView)"), "the representable does not use BrowserWebHost")
        try expect(host.contains("override func viewDidMoveToWindow()") && host.contains("guard window != nil else { return }"),
                   "the host takes the web view before it is in a window")
        try expect(host.contains("override func layout()") && host.contains("webView.frame = bounds"),
                   "the web view is not sized from the host's bounds on layout")
        try expect(host.contains("bounds.width > 0, bounds.height > 0"), "a zero-size host can still shrink the web view")
        try expect(representable.contains("static func dismantleNSView") && representable.contains("nsView.park()"),
                   "leaving Browser does not park the web view")
        try expect(host.contains("override func viewWillMove(toWindow") && host.contains("if newWindow == nil { park() }"),
                   "the web view can still leave the window with its host")
        try expect(host.contains("window?.contentView") && host.contains("webView.isHidden = true")
                   && host.contains("webView.isHidden = false"),
                   "the parked web view is not kept hidden in the window and shown again")
        try expect(!host.contains("removeFromSuperview()"), "moving the web view detaches it from the window first")
        try expect(!host.contains("load(") && !host.contains("reload("), "moving the web view loads the page")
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

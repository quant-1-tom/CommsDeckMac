//
//  BrowserView.swift
//  CommsDeck
//
//  The Browser sidebar source: an address field, back, forward, reload, and a WKWebView.
//  The owner types a URL; Return loads it (https:// is added when no scheme was typed).
//  This is the owner's own page. No agent drives it.
//

import AppKit
import CommsDeckCore
import SwiftUI
import WebKit

/// Holds the one web view for the Browser page and mirrors its navigation state.
@MainActor
final class BrowserPage: NSObject, ObservableObject, WKNavigationDelegate {

    let webView: WKWebView
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var currentURL: URL?
    @Published var problem: String?
    /// The text in the address field. Kept here because this toolchain has no `@State` macro plugin.
    @Published var address = ""

    private var observations: [NSKeyValueObservation] = []

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        observations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.canGoBack = view.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.canGoForward = view.canGoForward }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.isLoading = view.isLoading }
            },
            webView.observe(\.url, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.currentURL = view.url }
            },
        ]
    }

    /// Loads what the owner typed. Returns the URL loaded, or nil when the text is not a web address.
    @discardableResult
    func load(_ typed: String) -> URL? {
        guard let url = BrowserAddress.url(from: typed) else {
            problem = "Type a web address, such as example.com or https://example.com."
            return nil
        }
        problem = nil
        webView.load(URLRequest(url: url))
        return url
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.report(error) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.report(error) }
    }

    private func report(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        problem = "Could not load the page: \(nsError.localizedDescription)"
    }
}

/// The AppKit container for the page's one WKWebView.
/// WebKit tends to paint blank when its view leaves the window or is attached at a zero frame.
/// So the host only takes the web view once it is itself in a window, sizes it from its real
/// bounds on every layout, and when it is torn down (another sidebar section is shown) parks the
/// same web view, hidden, in the window's content view so it never leaves the window. Nothing
/// here calls load: the page, history and scroll position stay as they were.
final class BrowserWebHost: NSView {
    let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    private var hostsWebView: Bool { webView.superview === self }

    /// Moves the web view in once this host is in a window. `addSubview` moves it straight from
    /// the parking spot, so it stays in the same window the whole time.
    func claim() {
        guard window != nil else { return }
        if !hostsWebView { addSubview(webView) }
        webView.autoresizingMask = [.width, .height]
        if bounds.width > 0, bounds.height > 0 { webView.frame = bounds }
        webView.isHidden = false
        needsLayout = true
    }

    /// Keeps the web view in the window, hidden, while Browser is not the shown section.
    /// Its last frame is kept, so it never shrinks to zero.
    func park() {
        guard hostsWebView, let parking = window?.contentView, parking !== self else { return }
        webView.isHidden = true
        webView.autoresizingMask = []
        parking.addSubview(webView, positioned: .below, relativeTo: nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        claim()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        // Fallback when SwiftUI removes the host without dismantling it first.
        if newWindow == nil { park() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func layout() {
        super.layout()
        if hostsWebView, bounds.width > 0, bounds.height > 0, webView.frame != bounds {
            webView.frame = bounds
        }
    }
}

/// Hosts the page's one WKWebView in SwiftUI.
/// The web view lives on `DeckViewModel.browser`, so each new host gets a fresh `BrowserWebHost`
/// and the same web view is moved into it once that host is in the window.
struct BrowserWebView: NSViewRepresentable {
    let page: BrowserPage

    func makeNSView(context: Context) -> BrowserWebHost {
        BrowserWebHost(webView: page.webView)
    }

    func updateNSView(_ nsView: BrowserWebHost, context: Context) {
        if page.webView.superview !== nsView { nsView.claim() }
    }

    static func dismantleNSView(_ nsView: BrowserWebHost, coordinator: ()) {
        nsView.park()
    }
}

/// Center view for the Browser source.
struct BrowserView: View {

    @ObservedObject var model: DeckViewModel
    /// Owned by `DeckViewModel.browser` for the life of the app, so leaving the sidebar keeps the page.
    @ObservedObject var page: BrowserPage
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { page.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!page.canGoBack)
                    .help("Back")
                    .accessibilityLabel("Back")
                Button { page.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!page.canGoForward)
                    .help("Forward")
                    .accessibilityLabel("Forward")
                Button { page.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(page.currentURL == nil)
                    .help("Reload")
                    .accessibilityLabel("Reload")

                TextField("Enter a web address", text: $page.address)
                    .textFieldStyle(.roundedBorder)
                    .focused($isAddressFocused)
                    .onSubmit { loadAddress() }
                    .accessibilityLabel("Address")

                if page.isLoading {
                    ProgressView().controlSize(.small)
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            if let problem = page.problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }

            Divider().overlay(DeckTheme.subtleBorder)

            BrowserWebView(page: page)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { focusAddress() }
        .onChange(of: model.browserAddressFocusRequest) { _ in focusAddress() }
        .onChange(of: page.currentURL) { url in
            if let url, !isAddressFocused { page.address = url.absoluteString }
        }
    }

    private func loadAddress() {
        if let url = page.load(page.address) {
            page.address = url.absoluteString
            isAddressFocused = false
        }
    }

    private func focusAddress() {
        DispatchQueue.main.async { isAddressFocused = true }
    }
}

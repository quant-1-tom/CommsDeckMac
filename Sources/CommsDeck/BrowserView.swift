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

/// Hosts the page's WKWebView in SwiftUI.
struct BrowserWebView: NSViewRepresentable {
    let page: BrowserPage

    func makeNSView(context: Context) -> WKWebView { page.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// Center view for the Browser source.
struct BrowserView: View {

    @ObservedObject var model: DeckViewModel
    @StateObject private var page = BrowserPage()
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

//
//  ContentView.swift
//  CommsDeck
//
//  Root three-column workspace shell for Comms Deck on macOS.
//
//  Why a single-coordinate-space `HStack` with custom draggable splitters instead
//  of `NavigationSplitView`?
//  AppKit backs `NavigationSplitView`'s `sidebar:` column (and only the sidebar)
//  with `NSSplitViewItem(sidebarWithViewController:)`, which extends full-height
//  under the ~52pt window titlebar/toolbar and applies `safeAreaInsets.top` to
//  `NSScrollView` visuals without offsetting custom SwiftUI button hit-testing—
//  causing clicks in the left panel to land ~52pt (~1 inch) below the cursor.
//
//  Hosting all three panes inside one root `HStack` keeps Sidebar, Center Feed,
//  and Delivery Inspector in the exact same `NSHostingView` coordinate space
//  below the titlebar while supporting smooth window resizing and draggable
//  column dividers.
//

import AppKit
import CommsDeckCore
import SwiftUI

/// Root three-column layout: Sidebar | Active Surface | Delivery Inspector.
struct ContentView: View {

    @ObservedObject var model: DeckViewModel

    /// UI-11: keyboard focus path. ⌥⌘1 (and closing the palette) moves focus to the sidebar;
    /// with the sidebar focused, Up/Down step through its sources.
    @FocusState private var isSidebarFocused: Bool

    /// Sources in sidebar order, for Up/Down when the sidebar has keyboard focus.
    private var sidebarSections: [DeckSection] { DeckSection.allCases.filter { $0 != .system && $0 != .accounts } }

    private func stepSidebarSection(_ direction: MoveCommandDirection) {
        let sections = sidebarSections
        guard let index = sections.firstIndex(of: model.selectedSection) else {
            if let first = sections.first { model.selectSection(first) }
            return
        }
        switch direction {
        case .up where index > 0: model.selectSection(sections[index - 1])
        case .down where index < sections.count - 1: model.selectSection(sections[index + 1])
        default: break
        }
    }

    var body: some View {
        GeometryReader { proxy in
            // Automatically collapse side panes if the user shrinks the window very narrow,
            // while honoring manual toggles at normal desktop widths.
            let showSidebar = model.isSidebarVisible && proxy.size.width >= 560
            // The GitHub screen needs the width for its own two panes, so it has no inspector.
            let showInspector = model.isInspectorVisible && proxy.size.width >= 760 && model.selectedSection != .github

            HStack(spacing: 0) {
                if showSidebar {
                    SidebarView(model: model)
                        .frame(width: model.sidebarWidth)
                        .frame(maxHeight: .infinity)
                        .focusable()
                        .focused($isSidebarFocused)
                        .focusSection()
                        .onMoveCommand(perform: stepSidebarSection)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Sidebar")

                    VerticalSplitter(
                        onDrag: { deltaX in model.dragSidebarSplitter(translationX: deltaX) },
                        onEnd: { model.endSidebarSplitterDrag() }
                    )
                }

                Group {
                    if model.selectedSection == .comms {
                        CommsFeedView(model: model)
                    } else if model.selectedSection == .github {
                        GitHubScreen(
                            model: model.github,
                            accounts: model.githubAccounts,
                            toggleSidebar: { model.isSidebarVisible.toggle() },
                            openAccounts: { model.selectedSection = .accounts }
                        )
                    } else {
                        SecondarySurfaceCenterView(section: model.selectedSection, model: model)
                    }
                }
                .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)

                if showInspector {
                    VerticalSplitter(
                        onDrag: { deltaX in model.dragInspectorSplitter(translationX: deltaX) },
                        onEnd: { model.endInspectorSplitterDrag() }
                    )

                    // Browser, Social Media and Research Mode show their own lasting orbital; every other page keeps the inspector.
                    Group {
                        if let source = DeckViewModel.pageSource(for: model.selectedSection) {
                            PageAgentColumnView(model: model, source: source)
                                .id(source)
                        } else {
                            DeliveryInspectorView(model: model)
                        }
                    }
                    .frame(width: model.inspectorWidth)
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .sheet(isPresented: $model.isCommandPaletteVisible) {
                CommandPaletteView(model: model)
            }
        }
        .onChange(of: model.sidebarFocusRequest) { _ in
            if !model.isSidebarVisible { model.isSidebarVisible = true }
            DispatchQueue.main.async { isSidebarFocused = true }
        }
        .frame(minWidth: 520, idealWidth: 1040, minHeight: 380, idealHeight: 660)
        .background(DeckTheme.canvasBackground)
        .background(WindowChrome())
        .preferredColorScheme(.dark)
        .sheet(isPresented: Binding(
            get: { model.selectedSubagentID != nil },
            set: { if !$0 { model.selectedSubagentID = nil } }
        )) {
            if let id = model.selectedSubagentID {
                SubagentDetailView(model: model, id: id)
            }
        }
    }
}

/// Paints the title bar in the window's own dark canvas colour, with no separator line.
/// Only the title bar's look changes: the traffic-light buttons, dragging, resizing, and full
/// screen keep the standard style mask, and the title stays centred by AppKit.
private struct WindowChrome: NSViewRepresentable {

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { apply(to: view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(to: nsView.window) }
    }

    private func apply(to window: NSWindow?) {
        guard let window else { return }
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.titleVisibility = .visible
        window.backgroundColor = NSColor(DeckTheme.canvasBackground)
    }
}

/// Interactive 1pt vertical divider with a comfortable 7pt hit target and resize cursor.
private struct VerticalSplitter: View {

    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void

    var body: some View {
        ZStack {
            Color.clear
                .frame(width: 7)
            Rectangle()
                .fill(DeckTheme.subtleBorder)
                .frame(width: 1)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                NSCursor.resizeLeftRight.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    onDrag(value.translation.width)
                }
                .onEnded { _ in
                    onEnd()
                }
        )
    }
}

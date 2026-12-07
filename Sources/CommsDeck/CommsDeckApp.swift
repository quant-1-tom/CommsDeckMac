//
//  CommsDeckApp.swift
//  CommsDeck
//
//  The macOS application entry scene:
//    1. Primary resizable three-column workspace window
//    2. Native macOS MenuBarExtra surfacing waiting deliveries while you work in your IDE/terminal
//

import AppKit
import CommsDeckCore
import SwiftUI

/// AppKit lifecycle adapter ensuring clean foreground activation after SwiftUI
/// finishes configuring the `NSApplication` and window server connection.
final class CommsDeckAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

/// Native macOS application hosting the Comms Deck window and menu bar extra.
struct CommsDeckApp: App {

    @NSApplicationDelegateAdaptor(CommsDeckAppDelegate.self) private var appDelegate

    /// Shared view model kept alive for the lifetime of the app process.
    @StateObject private var model = DeckViewModel(mailbox: Mailbox.open())

    var body: some Scene {
        WindowGroup(DeckViewModel.windowTitle) {
            ContentView(model: model)
        }
        .defaultSize(width: 1040, height: 660)
        .commands {
            // UI-11: ⌘K and ⌥⌘1 were not bound anywhere in the app.
            CommandGroup(after: .toolbar) {
                Button("Command Palette\u{2026}") {
                    model.isCommandPaletteVisible = true
                }
                .keyboardShortcut("k", modifiers: [.command])

                Button("Move Focus to Sidebar") {
                    model.sidebarFocusRequest += 1
                }
                .keyboardShortcut("1", modifiers: [.command, .option])

                // ⌘L focuses the Browser address field, and only while Browser is selected.
                Button("Open Location\u{2026}") {
                    model.browserAddressFocusRequest += 1
                }
                .keyboardShortcut("l", modifiers: [.command])
                .disabled(model.selectedSection != .browser)
            }
        }

        // Slide 05 & Slide 10: "The menu bar surfaces decisions and stalled deliveries.
        // Open the full timeline when needed."
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.hasConfiguredSeats
                     ? "Comms Deck — \(model.onlineSeatCount)/\(model.seatSnapshots.count) seats ready"
                     : "Comms Deck — no agents connected")
                    .font(.caption.weight(.semibold))

                if model.totalWaitingNotes == 0 {
                    Text("All queued notes delivered.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(model.totalWaitingNotes) note(s) waiting in crew inboxes")
                        .font(.caption2)
                }

                Divider()

                ForEach(model.seatSnapshots.filter { $0.pendingCount > 0 }) { snapshot in
                    Button("\(snapshot.descriptor.displayName): \(snapshot.pendingCount) waiting") {
                        model.focusedSeatID = snapshot.id
                        model.selectedSection = .comms
                        model.activateMainWindow()
                    }
                }

                Button("Open Comms Deck") {
                    model.selectedSection = .comms
                    model.activateMainWindow()
                }
                .keyboardShortcut("o")

                Divider()

                Button("Quit Comms Deck") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: model.totalWaitingNotes > 0 ? "tray.full.fill" : "sparkles.rectangle.stack")
                if model.totalWaitingNotes > 0 {
                    Text("\(model.totalWaitingNotes)")
                        .monospacedDigit()
                }
            }
        }
    }
}

extension DeckViewModel {
    /// The app name the owner sees in the sidebar and window title.
    static let appDisplayName = "QUANTSHELL"

    /// Centred in the title bar, for example "QUANTSHELL - Version 0.21.2". The number is the
    /// bundle's CFBundleShortVersionString, which scripts/make-app.sh copies from the VERSION file.
    static var windowTitle: String {
        guard let number = AppVersion.number else { return "\(appDisplayName) - Development build" }
        return "\(appDisplayName) - Version \(number)"
    }

    /// Counts in-flight turns for built-in agents and sub-agents marked working in the local store.
    /// Idle seats, queued notes, and conversations saved for later resumption contribute zero.
    /// Still tracked, but no longer shown beside the app name.
    var localSessionCount: Int {
        let workingSubagents = subagentsByParent.values.joined().lazy.filter { $0.status == .working }.count
        return workingSeats.count + workingSubagents
    }
}

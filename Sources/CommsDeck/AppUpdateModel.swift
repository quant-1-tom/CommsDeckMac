//
//  AppUpdateModel.swift
//  CommsDeck
//
//  Checks GitHub for a newer Comms Deck and installs it in place of this app. The card on
//  the Accounts screen shows the state. Installing asks first, then restarts the app.
//

import AppKit
import CommsDeckCore
import Foundation

@MainActor
final class AppUpdateModel: ObservableObject {

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(AppRelease)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    /// The app bundle an update replaces. Outside an app (for example `swift run`) it is not an .app.
    let bundleURL: URL
    /// The version of this app, or nil outside an app bundle.
    let installedVersion: String?

    init(bundleURL: URL = Bundle.main.bundleURL, installedVersion: String? = AppVersion.number) {
        self.bundleURL = bundleURL
        self.installedVersion = installedVersion
    }

    /// Whether this copy runs from an app bundle, which is the only thing an update can replace.
    var isInstalledApp: Bool { bundleURL.pathExtension == "app" }

    var isBusy: Bool {
        switch state {
        case .checking, .installing: return true
        default: return false
        }
    }

    var availableRelease: AppRelease? {
        if case .available(let release) = state { return release }
        return nil
    }

    func checkForUpdates() {
        guard !isBusy else { return }
        state = .checking
        Task {
            do {
                let release = try await AppUpdate.latestRelease()
                if AppUpdate.isNewer(release.version, than: installedVersion ?? "0") {
                    state = .available(release)
                } else {
                    state = .upToDate
                }
            } catch {
                state = .failed("Could not check for updates. \(error.localizedDescription)")
            }
        }
    }

    /// Asks first, then installs the available release and restarts the app.
    func install() {
        guard case .available(let release) = state else { return }
        guard isInstalledApp else {
            state = .failed(AppUpdateError.notAnAppBundle.localizedDescription)
            return
        }

        let question = NSAlert()
        question.messageText = "Install Comms Deck \(release.version)?"
        question.informativeText = "The update replaces this app and then restarts Comms Deck. Your messages, sign-ins and settings are kept. A reply still being written may be cut off."
        question.addButton(withTitle: "Install and Restart")
        question.addButton(withTitle: "Cancel")
        guard question.runModal() == .alertFirstButtonReturn else { return }

        state = .installing(release.version)
        let bundle = bundleURL
        Task {
            do {
                try await Task.detached { try await AppUpdate.install(release, replacing: bundle) }.value
                AppRelauncher.restart(bundle: bundle)
            } catch {
                state = .failed("The update was not installed. \(error.localizedDescription)")
            }
        }
    }
}

/// Quits this copy of the app and opens the app bundle again once this copy has quit.
enum AppRelauncher {

    /// Returns false, and does nothing, when `bundle` is not an app bundle.
    @discardableResult
    @MainActor
    static func restart(bundle: URL) -> Bool {
        guard bundle.pathExtension == "app" else { return false }
        // Wait for this process to finish quitting, then open the bundle (which may be a new copy).
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = [
            "-c",
            "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"",
            String(ProcessInfo.processInfo.processIdentifier),
            bundle.path,
        ]
        try? relaunch.run()
        NSApp.terminate(nil)
        return true
    }
}

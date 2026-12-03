//
//  AccountsModel.swift
//  CommsDeck
//
//  UI state for the Accounts screen: whether the Grok CLI is installed and
//  signed in, the progress of a sign-in attempt, and sign-out.
//
//  All credential handling stays inside the Grok CLI. This model only asks it
//  for status and starts or stops its commands (see `GrokCLI`).
//

import AppKit
import CommsDeckCore
import Foundation

@MainActor
final class AccountsModel: ObservableObject {

    /// The CLI's signed-in state. `nil` while the first check is still running.
    @Published private(set) var status: GrokAuthStatus?

    /// Progress of the current or most recent sign-in attempt.
    @Published private(set) var login: GrokLoginState = .idle

    /// True while a sign-out is running.
    @Published private(set) var isSigningOut = false

    /// A message from the last failed sign-out, if any.
    @Published private(set) var signOutError: String?

    @Published private(set) var isInstalling = false
    @Published private(set) var installError: String?

    /// The CLI this model drives.
    let cli: any AgentCLI

    /// Called when the CLI is confirmed signed in. Used to add the Grok seat to the deck.
    var onSignedIn: (() -> Void)?

    /// Called after a sign-out that the CLI confirmed. Used to remove the Grok seat.
    var onSignedOut: (() -> Void)?

    private var session: GrokLoginSession?
    /// Identifies the current attempt so a late update from an older one is ignored.
    private var attemptID = 0

    init(cli: any AgentCLI) {
        self.cli = cli
    }

    // MARK: - Status

    /// Re-checks the account in the background. Skipped while a sign-in is running.
    func refresh() {
        guard !login.isInProgress, !isSigningOut, !isInstalling else { return }
        let cli = self.cli
        let attempt = attemptID
        Task.detached {
            let latest = cli.authStatus()
            await MainActor.run { [weak self] in
                guard let self, self.attemptID == attempt else { return }
                self.apply(latest)
            }
        }
    }

    private func apply(_ latest: GrokAuthStatus) {
        status = latest
        // Only ever *adds* the seat here. A failed or missing check must not remove a
        // Grok seat that was set up some other way, such as an agent checking in over MCP.
        if case .signedIn = latest {
            onSignedIn?()
        }
    }

    // MARK: - Install

    var canInstallCLI: Bool { cli is ClaudeCLI }

    func installCLI() {
        guard let claude = cli as? ClaudeCLI, case .cliMissing = status,
              !isInstalling, !isSigningOut, !login.isInProgress else { return }

        attemptID += 1
        isInstalling = true
        installError = nil
        Task.detached { [weak self] in
            do {
                try await claude.install()
                let latest = claude.authStatus()
                await self?.finishInstall(status: latest, error: nil)
            } catch {
                await self?.finishInstall(status: nil, error: error.localizedDescription)
            }
        }
    }

    private func finishInstall(status: GrokAuthStatus?, error: String?) {
        isInstalling = false
        installError = error
        if let status { apply(status) }
    }

    // MARK: - Sign In

    /// Set when sign-in was handed to Terminal, so the card can say what to do there.
    @Published private(set) var terminalSignInOpened = false

    /// Starts a sign-in attempt.
    func signIn() {
        guard !login.isInProgress else { return }
        if cli.signsInThroughTerminal {
            openTerminalSignIn()
            return
        }
        attemptID += 1
        let thisAttempt = attemptID
        login = .starting
        signOutError = nil

        let newSession = GrokLoginSession(cli: cli) { [weak self] state in
            Task { @MainActor in self?.handle(state, attempt: thisAttempt) }
        }
        session = newSession
        newSession.start()
    }

    /// Opens the CLI's own sign-in screen in Terminal. The CLI stores the key itself;
    /// the app only re-checks the status afterwards (the Accounts screen does on appear,
    /// and "Check again" does on demand).
    private func openTerminalSignIn() {
        signOutError = nil
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("commsdeck-signin-\(UUID().uuidString)", isDirectory: true)
        let script = folder.appendingPathComponent("Sign in.command")
        func quoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = ([cli.executableURL.path] + cli.loginArguments).map(quoted).joined(separator: " ")
        let text = "#!/bin/sh\ncd ~ || exit 1\n\(command)\necho\necho 'When you are done, go back to Comms Deck and click Check again.'\n"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: script.path, contents: Data(text.utf8),
                                                 attributes: [.posixPermissions: 0o700]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            login = .failed("Could not prepare the Terminal sign-in.")
            return
        }
        NSWorkspace.shared.open(script)
        terminalSignInOpened = true
    }

    /// Cancels a sign-in that is waiting for the browser.
    func cancelSignIn() {
        session?.cancel()
    }

    private func handle(_ state: GrokLoginState, attempt: Int) {
        guard attempt == attemptID else { return }
        login = state
        if case .signedIn(let summary) = state {
            status = .signedIn(summary: summary)
            onSignedIn?()
        }
    }

    /// Opens the sign-in page in the default browser.
    func openSignInPage() {
        guard case .awaitingBrowser(let url, _) = login else { return }
        NSWorkspace.shared.open(url)
    }

    /// Copies the sign-in link, for opening in a different browser or profile.
    func copySignInLink() {
        guard case .awaitingBrowser(let url, _) = login else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    // MARK: - Sign Out

    /// Signs out through the CLI, then confirms with a fresh status check.
    func signOut() {
        guard !isSigningOut, !login.isInProgress else { return }
        isSigningOut = true
        signOutError = nil
        let cli = self.cli
        Task.detached {
            _ = cli.signOut()
            let latest = cli.authStatus()
            await MainActor.run { [weak self] in self?.finishSignOut(latest) }
        }
    }

    private func finishSignOut(_ latest: GrokAuthStatus) {
        isSigningOut = false
        status = latest
        switch latest {
        case .signedOut, .cliMissing:
            login = .idle
            onSignedOut?()
        case .signedIn:
            signOutError = "The CLI is still signed in. Try again."
        case .unknown(let reason):
            signOutError = reason
        }
    }
}

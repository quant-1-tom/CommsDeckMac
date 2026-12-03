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
        guard !login.isInProgress, !isSigningOut else { return }
        let cli = self.cli
        Task.detached {
            let latest = cli.authStatus()
            await MainActor.run { [weak self] in self?.apply(latest) }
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

    // MARK: - Sign In

    /// Starts a sign-in attempt.
    func signIn() {
        guard !login.isInProgress else { return }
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
            signOutError = "The Grok CLI is still signed in. Try again."
        case .unknown(let reason):
            signOutError = reason
        }
    }
}

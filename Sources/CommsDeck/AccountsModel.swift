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
    private var openedBrowserForAttempt = false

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

    /// The install command from `CLIInstallCommands` for this CLI, when one is known.
    func installCommand(seat: String) -> String? {
        CLIInstallCommands.command(for: seat, home: cli.home)
    }

    /// A message from the last failed attempt to open Terminal, if any.
    @Published private(set) var terminalInstallError: String?

    /// Opens Terminal and runs the install command there, so the owner sees every step.
    /// Writes a private `.command` file that removes itself when Terminal starts it.
    func installInTerminal(seat: String, name: String) {
        terminalInstallError = nil
        guard let command = installCommand(seat: seat),
              let script = CLIInstallCommands.terminalScript(name: name, command: command) else {
            terminalInstallError = "No install command is known for \(name)."
            return
        }
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("commsdeck-install-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let file = directory.appendingPathComponent("Install \(seat).command")
            try Data(script.utf8).write(to: file, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
                ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([file], withApplicationAt: terminal,
                                    configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                guard let error else { return }
                Task { @MainActor [weak self] in
                    self?.terminalInstallError = "Terminal did not open: \(error.localizedDescription)"
                }
            }
        } catch {
            terminalInstallError = "Could not prepare the install: \(error.localizedDescription)"
        }
    }

    /// Copies the install command, for running it by hand.
    func copyInstallCommand(seat: String) {
        guard let command = installCommand(seat: seat) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }

    // MARK: - Sign In

    /// Starts a sign-in attempt.
    func signIn() {
        guard !login.isInProgress else { return }
        attemptID += 1
        let thisAttempt = attemptID
        openedBrowserForAttempt = false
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
        if case .awaitingBrowser = state,
           !openedBrowserForAttempt, cli is VibeCLI || cli is DevinCLI {
            openedBrowserForAttempt = true
            openSignInPage()
        }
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

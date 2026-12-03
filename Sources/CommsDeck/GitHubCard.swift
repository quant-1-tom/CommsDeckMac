//
//  GitHubCard.swift
//  CommsDeck
//
//  The GitHub card on the Accounts screen: install state, sign-in, and sign-out. Sign-in
//  opens GitHub in your browser and shows a one-time code to enter there. GitHub's own
//  command-line tool keeps the token in the macOS keychain. Comms Deck never sees it.
//

import CommsDeckCore
import SwiftUI

struct GitHubAccountCard: View {

    @ObservedObject var accounts: AccountsModel
    /// Whether GitHub full access is on for every agent.
    var allowAll: Bool = false
    /// Turns GitHub full access on or off for every agent at once.
    var setAllowAll: (Bool) -> Void = { _ in }

    /// Whether the card's contents are open. Remembered between launches.
    @AppStorage("accountsCardExpanded.github") private var isExpanded = true

    private let name = "GitHub"

    /// A sign-in in progress always shows, so its link and code are never hidden.
    private var showsContents: Bool {
        if isExpanded { return true }
        switch accounts.login {
        case .starting, .awaitingBrowser, .verifying: return true
        default: return false
        }
    }

    private var allowAllSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { allowAll }, set: { setAllowAll($0) })) {
                Text("Allow GitHub full access for all agents")
                    .font(.callout.weight(.medium))
            }
            .toggleStyle(.switch)
            Text("Sets the GitHub switch under Codex and Grok together. Each agent also has its own switch. With it on, an agent can use git and gh as you and change anything your GitHub account can, and nothing asks first.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .foregroundStyle(DeckTheme.brandPurple)
                    Text(name)
                        .font(.headline)
                    Spacer()
                    statusPill
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsContents ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(name) settings")
            .accessibilityValue(showsContents ? "expanded" : "collapsed")
            .accessibilityHint("Shows or hides the \(name) sign-in")

            if showsContents {
                content

                allowAllSection

                if let error = accounts.signOutError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: 520, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
    }

    // MARK: - Body for each state

    @ViewBuilder
    private var content: some View {
        switch accounts.login {
        case .starting:
            progressRow("Asking \(name) for a sign-in code…")
            Button("Cancel") { accounts.cancelSignIn() }

        case .awaitingBrowser(let url, let code):
            VStack(alignment: .leading, spacing: 10) {
                Text("Finish signing in with your browser")
                    .font(.subheadline.weight(.semibold))
                Text("Open the sign-in page on \(url.host ?? "the web"), enter the code below, and approve the sign-in. This screen updates by itself.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let code {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Enter this one-time code on that page:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(code)
                            .font(.title3.monospaced().weight(.semibold))
                            .textSelection(.enabled)
                    }
                }
                HStack(spacing: 10) {
                    Button("Open sign-in page") { accounts.openSignInPage() }
                        .buttonStyle(.borderedProminent)
                        .tint(DeckTheme.brandPurple)
                    Button("Copy link") { accounts.copySignInLink() }
                    Button("Cancel") { accounts.cancelSignIn() }
                }
                progressRow("Waiting for you to finish…")
            }

        case .verifying:
            progressRow("Confirming your account…")

        case .idle, .signedIn, .failed, .cancelled:
            restingContent
        }
    }

    @ViewBuilder
    private var restingContent: some View {
        if case .failed(let message) = accounts.login {
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
        } else if case .cancelled = accounts.login {
            Text("Sign-in cancelled.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }

        switch accounts.status {
        case .none:
            progressRow("Checking \(name)…")

        case .cliMissing:
            VStack(alignment: .leading, spacing: 6) {
                Text("The \(name) command-line tool is not installed.")
                    .font(.callout)
                Text("Run Set Up Comms Deck from the disk image to install it. It is expected at:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(accounts.cli.executableURL.path)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }

        case .signedOut:
            VStack(alignment: .leading, spacing: 10) {
                Text("Sign in so tools on this Mac can work with your GitHub repositories.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Sign in to \(name)") { accounts.signIn() }
                    .buttonStyle(.borderedProminent)
                    .tint(DeckTheme.brandPurple)
            }

        case .signedIn(let summary):
            VStack(alignment: .leading, spacing: 12) {
                Text(summary)
                    .font(.callout)
                Text("Comms Deck does not keep a GitHub token. GitHub\u{2019}s command-line tool stores it in your Mac\u{2019}s keychain.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("While you are signed in, anything that runs as you on this Mac can use this sign-in to read and change your repositories. That includes a shell command that Grok or Codex runs when you switch that tool on.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                if accounts.isSigningOut {
                    progressRow("Signing out…")
                } else {
                    Button("Sign out of \(name)") { accounts.signOut() }
                }
            }

        case .unknown(let reason):
            VStack(alignment: .leading, spacing: 10) {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Check again") { accounts.refresh() }
                    Button("Sign in to \(name)") { accounts.signIn() }
                }
            }
        }
    }

    // MARK: - Pieces

    private func progressRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var statusPill: some View {
        let (label, color) = pillContent
        return Text(label)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private var pillContent: (String, Color) {
        if accounts.login.isInProgress { return ("SIGNING IN", .orange) }
        switch accounts.status {
        case .none: return ("CHECKING", .secondary)
        case .cliMissing: return ("NOT INSTALLED", .red)
        case .signedOut: return ("SIGNED OUT", .secondary)
        case .signedIn: return ("CONNECTED", .green)
        case .unknown: return ("UNKNOWN", .orange)
        }
    }
}

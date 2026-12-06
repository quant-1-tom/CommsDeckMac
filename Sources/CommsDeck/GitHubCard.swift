//
//  GitHubCard.swift
//  CommsDeck
//
//  The GitHub card in the Settings Accounts group: install state, sign-in, and sign-out. Sign-in
//  opens GitHub in your browser and shows a one-time code to enter there. GitHub's own
//  command-line tool keeps the token in the macOS keychain. Comms Deck never sees it.
//

import CommsDeckCore
import SwiftUI

struct GitHubAccountCard: View {

    @ObservedObject var accounts: AccountsModel

    private let name = "GitHub"

    /// Agents get GitHub through their own switch, so the card says where it is.
    private var agentAccessNote: some View {
        Text("Agents can use GitHub only when \u{201C}Administrator Mode\u{201D} is on in their own card. With it on, an agent can use git and gh as you and change anything your GitHub account can, and nothing asks first.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    /// Whether the dropdown is open. Collapsed by default.
    @StateObject private var disclosure = AccountDisclosureState()

    /// A native disclosure dropdown styled like the other Settings cards: 14pt padding,
    /// full width, a faint rounded fill. The header row shows the name and status.
    var body: some View {
        DisclosureGroup(isExpanded: $disclosure.isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                content

                agentAccessNote

                if let error = accounts.signOutError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .foregroundStyle(DeckTheme.brandPurple)
                Text(name)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                statusLabel
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.15)) { disclosure.isExpanded.toggle() } }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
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
                    .font(.caption)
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
                .font(.caption)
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
                    .font(.caption)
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
                    .font(.caption)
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

    private var statusLabel: some View {
        let (label, color) = pillContent
        return Text(label)
            .font(.caption)
            .foregroundStyle(color)
            .accessibilityLabel("\(name) status: \(label)")
    }

    private var pillContent: (String, Color) {
        if accounts.login.isInProgress { return ("Signing in", .orange) }
        switch accounts.status {
        case .none: return ("Checking", .secondary)
        case .cliMissing: return ("Not installed", .red)
        case .signedOut: return ("Signed out", .secondary)
        case .signedIn: return ("Connected", .green)
        case .unknown: return ("Unknown", .orange)
        }
    }
}

//
//  AccountsScreen.swift
//  CommsDeck
//
//  The Accounts screen: one card per agent that answers notes (Grok and Codex). Each
//  card shows install state, sign-in and sign-out, the switches for what the agent may
//  do, and a preview of what it is told. The sign-in page opens in your own browser;
//  the app never sees your password or token.
//

import CommsDeckCore
import SwiftUI

/// A folder an agent works in, with the actions to change it.
struct AgentFolder {
    let path: String
    let isDefault: Bool
    let choose: () -> Void
    let reset: () -> Void
}

struct AccountsView: View {

    @ObservedObject var accounts: AccountsModel
    @ObservedObject var grok: AgentTurnModel
    @ObservedObject var codexAccounts: AccountsModel
    @ObservedObject var codex: AgentTurnModel
    @ObservedObject var claudeAccounts: AccountsModel
    @ObservedObject var claude: AgentTurnModel
    @ObservedObject var vibeAccounts: AccountsModel
    @ObservedObject var vibe: AgentTurnModel
    @ObservedObject var devinAccounts: AccountsModel
    @ObservedObject var devin: AgentTurnModel
    @ObservedObject var githubAccounts: AccountsModel
    /// Where Grok works. Shown on its card.
    let grokFolder: AgentFolder

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Accounts")
                        .font(.title2.bold())
                    Text("Connect agents to this Mac. An agent appears in the deck once it is connected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                AgentAccountCard(
                    name: "Grok",
                    seat: "grok",
                    accounts: accounts,
                    agent: grok,
                    signInNote: "Notes you send to Grok in the Comms feed are answered here. Each answer is posted back as a note from Grok.",
                    toolsFootnote: "Grok runs without a file sandbox, because its sign-in file must stay readable. If you turn on \u{201C}Read files\u{201D}, \u{201C}Create and edit files\u{201D} or \u{201C}Run shell commands\u{201D}, Grok can reach any file your Mac account can, including this app\u{2019}s messages and Grok\u{2019}s sign-in.",
                    workingFolder: grokFolder
                )

                AgentAccountCard(
                    name: "Codex",
                    seat: "codex",
                    accounts: codexAccounts,
                    agent: codex,
                    signInNote: "Notes you send to Codex in the Comms feed are answered here. Each answer is posted back as a note from Codex.",
                    toolsFootnote: "Codex reads and edits through its shell, so \u{201C}Read files\u{201D} and \u{201C}Create and edit files\u{201D} let it run commands inside its sandbox. \u{201C}Run shell commands\u{201D} also allows network access."
                )

                AgentAccountCard(
                    name: "Claude",
                    seat: "claude",
                    accounts: claudeAccounts,
                    agent: claude,
                    signInNote: "Notes you send to Claude in the Comms feed are answered here. Each answer is posted back as a note from Claude.",
                    toolsFootnote: "A switch that is on is allowed on the next note, with no prompt, because a headless turn cannot ask. Claude Code is not in the app\u{2019}s file sandbox, so file and shell tools can reach more of this Mac than Grok or Codex. Sub-agents and other connected tools stay off.",
                    detail: Self.claudeCapabilityDetail
                )

                AgentAccountCard(
                    name: "Vibe",
                    seat: "vibe",
                    accounts: vibeAccounts,
                    agent: vibe,
                    signInNote: "Notes you send to Vibe are answered by Mistral Vibe on this Mac. Each answer is posted back as a note from Vibe.",
                    toolsFootnote: "Vibe uses the sign-in from \u{201C}vibe --setup\u{201D}, the same one Terminal uses. Only the tools switched on are enabled for a turn, and they are approved without asking, because a headless turn cannot ask. Vibe is not in the app\u{2019}s file sandbox. Vibe has no long-term memory.",
                    signedOutNote: "Sign in opens Mistral Vibe\u{2019}s setup in Terminal. Choose your Mistral account or paste an API key there, then come back and click Check again. Vibe keeps the key in your keychain; Comms Deck never sees it.",
                    installHint: "Install it from Terminal with Mistral\u{2019}s installer (mistral.ai/vibe) or \u{201C}uv tool install mistral-vibe\u{201D}, then click Check again.",
                    supported: VibeCLI.supportedCapabilities,
                    detail: Self.cliSeatCapabilityDetail
                )

                AgentAccountCard(
                    name: "Devin",
                    seat: "devin",
                    accounts: devinAccounts,
                    agent: devin,
                    signInNote: "Notes you send to Devin are answered by Devin for Terminal on this Mac. Each answer is posted back as a note from Devin.",
                    toolsFootnote: "Each turn gets permission rules from the app: switches that are on are allowed without asking, everything else is denied. MCP tools are always denied. Devin is not in the app\u{2019}s file sandbox. Devin has no long-term memory switch.",
                    installHint: "Install it from Terminal with Cognition\u{2019}s installer (cli.devin.ai) or \u{201C}brew install --cask devin-cli\u{201D}, then click Check again.",
                    supported: DevinCLI.supportedCapabilities,
                    detail: Self.cliSeatCapabilityDetail
                )

                GitHubAccountCard(
                    accounts: githubAccounts,
                    allowAll: grok.grantsGitHub && codex.grantsGitHub && claude.grantsGitHub
                        && vibe.grantsGitHub && devin.grantsGitHub,
                    setAllowAll: { isOn in
                        grok.set(.githubAccess, to: isOn)
                        codex.set(.githubAccess, to: isOn)
                        claude.set(.githubAccess, to: isOn)
                        vibe.set(.githubAccess, to: isOn)
                        devin.set(.githubAccess, to: isOn)
                    }
                )
            }
            .padding(.bottom, 16)
        }
        .onAppear {
            accounts.refresh()
            codexAccounts.refresh()
            claudeAccounts.refresh()
            vibeAccounts.refresh()
            devinAccounts.refresh()
            githubAccounts.refresh()
        }
    }

    /// What each Claude switch actually does. Claude Code has no app sandbox.
    private static func claudeCapabilityDetail(_ capability: AgentCapability) -> String {
        switch capability {
        case .readFiles:
            return "Open files on this Mac. Claude Code is not in the app sandbox, so a path it can name is readable."
        case .editFiles:
            return "Create and change files. Claude is asked to stay in its workspace folder. Nothing forces that."
        case .runCommands:
            return "Run commands without asking. They can reach the internet and the rest of this Mac."
        case .githubAccess:
            return "Let it use git and gh as you, with your GitHub sign-in. It also turns on shell commands. Nothing asks first."
        case .useWeb:
            return "Look things up online. What it searches for leaves this Mac."
        case .remember:
            return "Claude is told it may keep notes between chats. Those notes live in Claude\u{2019}s own config folder."
        }
    }

    /// What each switch does for Vibe and Devin. Neither runs in the app sandbox.
    private static func cliSeatCapabilityDetail(_ capability: AgentCapability) -> String {
        switch capability {
        case .readFiles:
            return "Open and search files on this Mac. It starts in its workspace folder, but nothing stops it reading a path your account can."
        case .editFiles:
            return "Create and change files without asking. It starts in its workspace folder; nothing forces it to stay there."
        case .runCommands:
            return "Run commands without asking. They can reach the internet and the rest of this Mac."
        case .githubAccess:
            return "Let it use git and gh as you, with your GitHub sign-in. It also turns on shell commands. Nothing asks first."
        case .useWeb:
            return "Look things up and fetch pages online. What it searches for leaves this Mac."
        case .remember:
            return "Not available for this agent."
        }
    }
}

// MARK: - One agent's card

private struct AgentAccountCard: View {

    let name: String
    let seat: String

    @ObservedObject var accounts: AccountsModel
    @ObservedObject var agent: AgentTurnModel

    /// Shown under the signed-in summary.
    let signInNote: String

    /// Extra text under the switches, when the agent needs one.
    let toolsFootnote: String?
    let showsToolSettings: Bool
    /// Sentence under each switch. Defaults to the shared description.
    let detail: (AgentCapability) -> String
    /// Switches the agent's CLI can honour. The others are shown off and disabled.
    let supported: Set<AgentCapability>
    /// Shown while signed out, in place of the default line.
    let signedOutNote: String?
    /// Shown when the CLI is missing and the app cannot install it.
    let installHint: String?

    /// The folder the agent works in, when it has one to choose.
    var workingFolder: AgentFolder?

    /// Whether the card's settings are open. Remembered per agent between launches.
    @AppStorage private var isExpanded: Bool

    init(
        name: String,
        seat: String,
        accounts: AccountsModel,
        agent: AgentTurnModel,
        signInNote: String,
        toolsFootnote: String?,
        workingFolder: AgentFolder? = nil,
        showsToolSettings: Bool = true,
        signedOutNote: String? = nil,
        installHint: String? = nil,
        supported: Set<AgentCapability> = Set(AgentCapability.allCases),
        detail: @escaping (AgentCapability) -> String = { $0.detail }
    ) {
        self.supported = supported
        self.signedOutNote = signedOutNote
        self.installHint = installHint
        self.name = name
        self.seat = seat
        self.accounts = accounts
        self.agent = agent
        self.signInNote = signInNote
        self.toolsFootnote = toolsFootnote
        self.showsToolSettings = showsToolSettings
        self.detail = detail
        self.workingFolder = workingFolder
        _isExpanded = AppStorage(wrappedValue: true, "accountsCardExpanded.\(seat)")
    }

    /// A sign-in in progress always shows, so its link and code are never hidden.
    private var showsSettings: Bool {
        if isExpanded { return true }
        switch accounts.login {
        case .starting, .awaitingBrowser, .verifying: return true
        default: return false
        }
    }

    var body: some View {
        let accent = DeckTheme.seatColor(seat)
        return VStack(alignment: .leading, spacing: 14) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: Seats.descriptor(for: seat).symbolName)
                        .foregroundStyle(accent)
                    Text(name)
                        .font(.headline)
                    Spacer()
                    statusPill
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsSettings ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(name) settings")
            .accessibilityValue(showsSettings ? "expanded" : "collapsed")
            .accessibilityHint("Shows or hides \(name)'s sign-in and settings")

            if showsSettings {
                content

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

    /// The body of the card for the current state.
    @ViewBuilder
    private var content: some View {
        switch accounts.login {
        case .starting:
            progressRow("Starting \(name) sign-in…")
            if seat == "claude" || seat == "devin" {
                Text("If \(name) opened your browser, finish signing in there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            cancelButton

        case .awaitingBrowser(let url, let code):
            VStack(alignment: .leading, spacing: 10) {
                Text("Finish signing in with your browser")
                    .font(.subheadline.weight(.semibold))
                Text("Open the sign-in page on \(url.host ?? "the web"), sign in with your \(name) account, and come back here. This screen updates by itself.")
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
                    cancelButton
                }
                progressRow("Waiting for you to finish…")
            }

        case .verifying:
            progressRow("Confirming your account…")

        case .idle, .signedIn, .failed, .cancelled:
            restingContent
        }
    }

    /// What to show when no sign-in attempt is running.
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
                Text("The \(name) CLI is not installed.")
                    .font(.callout)
                if accounts.canInstallCLI {
                    if accounts.isInstalling {
                        progressRow("Installing Claude Code…")
                    } else {
                        Button("Install Claude Code") { accounts.installCLI() }
                            .buttonStyle(.borderedProminent)
                            .tint(DeckTheme.brandPurple)
                    }
                    if let error = accounts.installError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } else {
                    Text("Expected at:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(accounts.cli.executableURL.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    if let installHint {
                        Text(installHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Check again") { accounts.refresh() }
                    }
                }
            }

        case .signedOut:
            VStack(alignment: .leading, spacing: 10) {
                Text(signedOutNote ?? "Sign in to connect \(name) to this deck.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Sign in to \(name)") { accounts.signIn() }
                        .buttonStyle(.borderedProminent)
                        .tint(DeckTheme.brandPurple)
                    if accounts.cli.signsInThroughTerminal {
                        Button("Check again") { accounts.refresh() }
                    }
                }
                if accounts.terminalSignInOpened {
                    Text("Terminal is open. Finish there, then click Check again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        case .signedIn(let summary):
            VStack(alignment: .leading, spacing: 14) {
                Text(summary)
                    .font(.callout)
                Text(signInNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                turnStatus
                Divider()
                if let folder = workingFolder {
                    folderSection(folder)
                    Divider()
                }
                if showsToolSettings {
                    toolsSection
                    reasoningSection
                }
                briefingSection
                Divider()
                if !accounts.cli.canSignOut {
                    Text("\(name) has no sign-out command. To disconnect, remove its key with its own setup in Terminal or in Keychain Access.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if accounts.isSigningOut {
                    progressRow("Signing out…")
                } else {
                    Button("Sign out") { accounts.signOut() }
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

    // MARK: - Controls

    /// Where the agent works, and how to change it.
    private func folderSection(_ folder: AgentFolder) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Working folder")
                .font(.subheadline.weight(.semibold))
            Text(folder.path)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(name)\u{2019}s file and shell tools work in this folder when they are on. Nothing changes until you switch a tool on.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Choose folder\u{2026}") { folder.choose() }
                if !folder.isDefault {
                    Button("Use default folder") { folder.reset() }
                }
            }
        }
    }

    /// What the agent is doing, and how the last turn went.
    @ViewBuilder
    private var turnStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            if agent.isWorking {
                HStack(spacing: 10) {
                    ThinkingDots(color: DeckTheme.seatColor(seat))
                    Text("\(name) is answering a note…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let result = agent.lastResult {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(agent.lastFailed ? Color.red : Color.secondary)
            }
            if agent.heldPrivateCount > 0 {
                Text("\(agent.heldPrivateCount) private note\(agent.heldPrivateCount == 1 ? " is" : "s are") waiting and will not be sent to \(name), because \(name) runs in the cloud.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// One switch per thing the agent can do. All start off.
    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What \(name) may do")
                .font(.subheadline.weight(.semibold))
            Text("Everything starts off, so \(name) can only reply with text. A change applies from the next note.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(AgentCapability.allCases) { capability in
                // Shell commands are already on while GitHub full access is on, so the switch shows that.
                let includedByGitHub = capability == .runCommands && agent.grantsGitHub
                let isSupported = supported.contains(capability)
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(isOn: Binding(
                        get: { isSupported && (includedByGitHub || agent.isEnabled(capability)) },
                        set: { agent.set(capability, to: $0) }
                    )) {
                        HStack(spacing: 6) {
                            Text(capability.title)
                                .font(.callout.weight(.medium))
                            if capability.isHighImpact {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .help("This lets \(name) act on its own without asking each time.")
                            }
                        }
                    }
                    .toggleStyle(.switch)
                    .disabled(includedByGitHub || !isSupported)
                    Text(includedByGitHub ? "On because GitHub full access is on." : detail(capability))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 2)
                }
            }
            Text("Sub-agents, image and video generation, and other connected tools stay off.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let toolsFootnote {
                Text(toolsFootnote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The reasoning kept with each reply, and how to remove it. Shared by every agent.
    private var reasoningSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Saved reasoning")
                .font(.subheadline.weight(.semibold))
            Text("Each reply keeps how the agent got there, so you can open it from the feed. It stays on this Mac, and the agents cannot read it. It can quote files they read.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Text(agent.savedReasoningCount == 0
                     ? "Nothing saved yet."
                     : "\(agent.savedReasoningCount) repl\(agent.savedReasoningCount == 1 ? "y" : "ies") saved.")
                    .font(.caption)
                Button("Clear") { agent.clearSavedReasoning() }
                    .controlSize(.small)
                    .disabled(agent.savedReasoningCount == 0)
            }
        }
    }

    /// The exact text the agent is given, so nothing is hidden from you.
    private var briefingSection: some View {
        DisclosureGroup("What \(name) is told") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sent with every note. The second part is rewritten for each message.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(agent.briefingPreview)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
            }
            .padding(.top, 6)
        }
        .font(.callout)
        .onAppear { agent.refreshPreview() }
    }

    // MARK: - Pieces

    private var cancelButton: some View {
        Button("Cancel") { accounts.cancelSignIn() }
    }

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

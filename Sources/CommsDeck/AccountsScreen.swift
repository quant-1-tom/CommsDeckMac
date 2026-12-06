//
//  AccountsScreen.swift
//  CommsDeck
//
//  The Accounts group on the Settings page: a menu picker of agents and GitHub, and the
//  selected account's card. Each card shows install state, sign-in and sign-out, and, for
//  the agents that answer notes, the switches for what the agent may do and a preview of
//  what it is told. The sign-in page opens in your own browser; the app never sees your
//  password or token.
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

/// The Accounts group on the Settings page. A menu picker chooses one agent or GitHub,
/// and only that account's card is shown, styled like the other Settings cards.
struct AccountsSettingsGroup: View {

    let runtimes: [AgentRuntime]
    @ObservedObject var githubAccounts: AccountsModel
    /// Where Grok works. Shown on its card.
    let grokFolder: AgentFolder

    /// The account shown, by seat ID, or `github`. Remembered between launches.
    @AppStorage("settingsAccountSelection") private var storedSelection = ""

    private static let githubID = "github"

    /// The stored choice when it still names an account here, otherwise the first one.
    private var selection: Binding<String> {
        Binding(
            get: {
                let ids = runtimes.map(\.seat) + [Self.githubID]
                return ids.contains(storedSelection) ? storedSelection : (ids.first ?? Self.githubID)
            },
            set: { storedSelection = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Account", selection: selection) {
                ForEach(runtimes, id: \.seat) { runtime in
                    Text(Seats.descriptor(for: runtime.seat).displayName).tag(runtime.seat)
                }
                Text("GitHub").tag(Self.githubID)
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 320)
            .accessibilityHint("Chooses which account's sign-in and settings are shown.")

            if selection.wrappedValue == Self.githubID {
                GitHubAccountCard(accounts: githubAccounts)
            } else if let runtime = runtimes.first(where: { $0.seat == selection.wrappedValue }) {
                let name = Seats.descriptor(for: runtime.seat).displayName
                AgentAccountCard(
                    name: name,
                    seat: runtime.seat,
                    accounts: runtime.accounts,
                    agent: runtime.turn,
                    signInNote: Self.signInNote(for: runtime.seat, name: name),
                    toolsFootnote: Self.toolsFootnote(for: runtime.seat),
                    workingFolder: runtime.seat == "grok" ? grokFolder : nil,
                    showsToolSettings: Seats.answeringAgents.contains(runtime.seat),
                    detail: runtime.seat == "claude" ? Self.claudeCapabilityDetail : { $0.detail }
                )
                .id(runtime.seat)
            }

            QuotaSelectorExplanationView()
        }
        .onAppear {
            for runtime in runtimes {
                runtime.accounts.refresh()
            }
            githubAccounts.refresh()
        }
        // Coming back from a Terminal install re-checks, so a new CLI shows as installed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            for runtime in runtimes {
                if case .cliMissing = runtime.accounts.status { runtime.accounts.refresh() }
            }
        }
    }

    private static func signInNote(for seat: String, name: String) -> String {
        switch seat {
        case "vibe":
            return "Vibe’s setup opens a browser sign-in. Finish there, or open the link if one is shown here. The account stays in Vibe’s own files for Comms Deck, and this app never reads the key. Vibe answers notes and can work as an orbital or suborbital."
        case "gravity":
            return "This is the Gravity sign-in in the Mac keychain, the same one Terminal uses. Open the page and check that the code matches. This app never reads the token. Notes are not answered from here yet."
        case "devin":
            return "Devin opens a browser sign-in. Finish there, or open the link shown here. The account is kept for Comms Deck, separate from a Terminal sign-in, and this app never reads it. Devin answers notes and can work as an orbital or suborbital."
        default:
            return "Notes you send to \(name) in the Comms feed are answered here. Each answer is posted back as a note from \(name)."
        }
    }

    private static func toolsFootnote(for seat: String) -> String? {
        switch seat {
        case "vibe":
            return "Vibe runs outside the app’s file sandbox. Its file and shell tools use Vibe’s own access rules and may reach files outside the working folder."
        case "devin":
            return "Devin runs outside the app\u{2019}s file sandbox. Each turn passes Devin a rules file: switches that are on are allowed with no prompt, the rest are denied, and connected (MCP) tools are always denied. Devin has no long-term memory switch."
        case "grok":
            return "Grok runs without a file sandbox, because its sign-in file must stay readable. If you turn on \u{201C}Administrator Mode\u{201D}, Grok can reach any file your Mac account can, including this app\u{2019}s messages and Grok\u{2019}s sign-in."
        case "codex":
            return "Codex reads and edits through its shell, so \u{201C}Administrator Mode\u{201D} runs commands inside its sandbox, which can write only to its workspace and your Desktop, with network access."
        case "claude":
            return "A switch that is on is allowed on the next note, with no prompt, because a headless turn cannot ask. Claude Code is not in the app\u{2019}s file sandbox, so file and shell tools can reach more of this Mac than Grok or Codex. Claude Code\u{2019}s own sub-agent tool and other connected tools stay off; the Sub-agents switch goes through the app instead."
        default:
            return nil
        }
    }

    /// What each Claude switch actually does. Claude Code has no app sandbox.
    private static func claudeCapabilityDetail(_ toggle: AgentSwitch) -> String {
        switch toggle {
        case .administrator:
            return "Read, create and change files in its workspace folder and on your Desktop, run commands, reach the internet and the rest of this Mac, and use git and gh as you with your GitHub sign-in. Nothing asks first. Claude Code is not in the app sandbox, so a path it can name is readable. It cannot use sudo or your password."
        case .web:
            return "Look things up online. What it searches for leaves this Mac."
        case .memory:
            return "Claude is told it may keep notes between chats. Those notes live in Claude\u{2019}s own config folder."
        case .subagents:
            return AgentSwitch.subagents.detail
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
    let detail: (AgentSwitch) -> String

    /// The folder the agent works in, when it has one to choose.
    var workingFolder: AgentFolder?

    init(
        name: String,
        seat: String,
        accounts: AccountsModel,
        agent: AgentTurnModel,
        signInNote: String,
        toolsFootnote: String?,
        workingFolder: AgentFolder? = nil,
        showsToolSettings: Bool = true,
        detail: @escaping (AgentSwitch) -> String = { $0.detail }
    ) {
        self.name = name
        self.seat = seat
        self.accounts = accounts
        self.agent = agent
        self.signInNote = signInNote
        self.toolsFootnote = toolsFootnote
        self.showsToolSettings = showsToolSettings
        self.detail = detail
        self.workingFolder = workingFolder
    }

    /// Styled like the other Settings cards: 14pt padding, full width, a faint rounded fill.
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: Seats.descriptor(for: seat).symbolName)
                    .foregroundStyle(DeckTheme.seatColor(seat))
                Text(name)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                statusLabel
            }

            content

            if let error = accounts.signOutError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .buttonStyle(.bordered)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }

    /// The body of the card for the current state.
    @ViewBuilder
    private var content: some View {
        switch accounts.login {
        case .starting:
            progressRow("Starting \(name) sign-in…")
            if seat == "claude" {
                Text("If Claude Code opened your browser, finish signing in there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if seat == "devin" {
                Text("If Devin opened your browser, finish signing in there. Otherwise open the link when it appears.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if seat == "vibe" {
                Text("If Vibe opened your browser, finish signing in there. Otherwise open the link when it appears.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            cancelButton

        case .awaitingBrowser(let url, let code):
            VStack(alignment: .leading, spacing: 10) {
                Text("Finish signing in with your browser")
                    .font(.subheadline.weight(.semibold))
                Text("Open the sign-in page on \(url.host ?? "the web"), sign in with your \(name) account, and come back here. This screen updates by itself.")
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
                .font(.caption)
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
                }
                if let command = accounts.installCommand(seat: seat) {
                    terminalInstall(command)
                }
            }

        case .signedOut:
            VStack(alignment: .leading, spacing: 10) {
                Text("Sign in to connect \(name) to this deck.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Sign in to \(name)") { accounts.signIn() }
                    .buttonStyle(.borderedProminent)
                    .tint(DeckTheme.brandPurple)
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
                    briefingSection
                }
                Divider()
                if accounts.isSigningOut {
                    progressRow("Signing out…")
                } else {
                    Button("Sign out") { accounts.signOut() }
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
            ForEach(AgentSwitch.allCases) { capability in
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(isOn: Binding(
                        get: { agent.isOn(capability) },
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
                    Text(detail(capability))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("The CLI\u{2019}s own sub-agent tools, image and video generation, and other connected tools stay off.")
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

    /// The install command, with a button that runs it in Terminal and one that copies it.
    /// Shown only while the CLI is missing, so it disappears once the CLI is found.
    private func terminalInstall(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(accounts.canInstallCLI ? "Or install it in Terminal:" : "Install command:")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(command)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            HStack(spacing: 10) {
                if accounts.canInstallCLI {
                    Button("Install in Terminal") { accounts.installInTerminal(seat: seat, name: name) }
                } else {
                    Button("Install") { accounts.installInTerminal(seat: seat, name: name) }
                        .buttonStyle(.borderedProminent)
                        .tint(DeckTheme.brandPurple)
                }
                Button("Copy command") { accounts.copyInstallCommand(seat: seat) }
                Button("Check again") { accounts.refresh() }
            }
            .disabled(accounts.isInstalling)
            Text("Opens Terminal and runs the command above. When it finishes, come back here.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let error = accounts.terminalInstallError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.top, 4)
    }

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

    private var statusLabel: some View {
        let (label, color) = pillContent
        return Text(label)
            .font(.caption.weight(.medium))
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

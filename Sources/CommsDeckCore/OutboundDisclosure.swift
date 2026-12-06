//
//  OutboundDisclosure.swift
//  CommsDeckCore
//
//  What leaves this Mac when the owner sends a note or runs a GitHub action, shown on the
//  control the owner uses before they say yes (SEC-12).
//
//  Design notes
//  ------------
//  * Every agent seat answers through its provider's cloud model. Nothing in Comms Deck runs a
//    model on this Mac, so the app's own files (notes, tasks, receipts, step notes, the Flight
//    Log) are "stored on this Mac", never "local inference" or "runs locally".
//  * The disclosure is built here, without UI, so the self-check can prove the facts are
//    present for every seat and every attachment shape. The views only render `lines`.
//  * Attachment previews follow `AgentBriefing.attachmentLines`: a small UTF-8 text file is
//    quoted in the prompt; any other file reaches the model only if Read files is on and the
//    agent opens it; with Read files off only its name and size are sent.
//

import Foundation

/// The cloud service that runs one agent's model.
public struct InferenceProvider: Equatable, Sendable {
    /// Company name, e.g. "Anthropic".
    public let company: String
    /// Where the prompt goes, e.g. "Anthropic's cloud (api.anthropic.com)".
    public let destination: String

    /// The provider for a seat. Unknown seats are still described as a remote service, never local.
    public static func forSeat(_ seat: String) -> InferenceProvider {
        switch seat.lowercased() {
        case "claude": return InferenceProvider(company: "Anthropic", destination: "Anthropic\u{2019}s cloud (Claude Code)")
        case "codex": return InferenceProvider(company: "OpenAI", destination: "OpenAI\u{2019}s cloud (Codex CLI)")
        case "grok": return InferenceProvider(company: "xAI", destination: "xAI\u{2019}s cloud (Grok CLI)")
        case "vibe": return InferenceProvider(company: "Mistral AI", destination: "Mistral AI\u{2019}s cloud (Vibe CLI)")
        case "devin": return InferenceProvider(company: "Cognition", destination: "Cognition\u{2019}s cloud (Devin)")
        case "gravity": return InferenceProvider(company: "Google", destination: "Google\u{2019}s cloud (Antigravity)")
        case "lumo": return InferenceProvider(company: "Proton", destination: "Proton\u{2019}s cloud (Lumo)")
        default:
            let name = Seats.descriptor(for: seat).displayName
            return InferenceProvider(company: name, destination: "\(name)\u{2019}s remote service")
        }
    }
}

/// One file the owner is about to attach, as the disclosure shows it.
public struct AttachmentPreview: Equatable, Sendable {
    public enum Exposure: Equatable, Sendable {
        /// The file's text is quoted in the prompt, so it is sent to the provider.
        case quotedInPrompt
        /// The file is copied into the agent's workspace; its contents leave only if the agent opens it.
        case readableByAgent
        /// Only the name and size are sent: the agent cannot open it.
        case nameOnly
    }

    public let name: String
    public let size: Int64
    public let exposure: Exposure
    /// The first characters of a text file, for the owner to check before sending.
    public let snippet: String?

    public init(name: String, size: Int64, exposure: Exposure, snippet: String?) {
        self.name = name
        self.size = size
        self.exposure = exposure
        self.snippet = snippet
    }

    /// Longest snippet shown under a file.
    public static let snippetLength = 160

    /// Builds the preview from a draft file on disk, with the receiving seat's switches.
    public static func make(file: URL, policy: AgentToolPolicy, fileManager: FileManager = .default) -> AttachmentPreview {
        let size = (try? fileManager.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        var text: String?
        if size <= Int64(AttachmentStore.inlineByteLimit),
           let data = try? Data(contentsOf: file),
           data.count <= AttachmentStore.inlineByteLimit,
           !data.contains(0) {
            text = String(data: data, encoding: .utf8)
        }
        let exposure: Exposure
        if text != nil {
            exposure = .quotedInPrompt
        } else if policy.isEnabled(.readFiles) {
            exposure = .readableByAgent
        } else {
            exposure = .nameOnly
        }
        let snippet = text.map { raw -> String in
            let flat = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return flat.count > snippetLength ? String(flat.prefix(snippetLength)) + "\u{2026}" : flat
        }
        return AttachmentPreview(name: file.lastPathComponent, size: size, exposure: exposure, snippet: snippet)
    }

    public var sizeText: String { NoteAttachment(name: name, size: size).sizeText }

    /// The excerpt as a disclosure line, so the owner sees the text that is quoted before Send.
    public var excerptLine: String? {
        guard exposure == .quotedInPrompt, let snippet, !snippet.isEmpty else { return nil }
        return "Excerpt of \(name): \u{201C}\(snippet)\u{201D}"
    }

    /// One sentence on what happens to this file.
    public var summary: String {
        switch exposure {
        case .quotedInPrompt:
            return "\(name) (\(sizeText)): its text is quoted in the prompt and sent to the provider."
        case .readableByAgent:
            return "\(name) (\(sizeText)): copied to the agent\u{2019}s workspace; its contents are sent to the provider if the agent opens it."
        case .nameOnly:
            return "\(name) (\(sizeText)): only the name and size are sent; Read files is off, so the agent cannot open it."
        }
    }
}

/// What leaves this Mac for one action, as lines the owner reads before approving.
public struct OutboundDisclosure: Equatable, Sendable {

    public enum Kind: String, Equatable, Sendable, CaseIterable {
        /// Where the model runs.
        case cloudInference
        /// Where the agent's tools can reach.
        case toolDestination
        /// Files that go with the note.
        case attachment
        /// What stays on this Mac.
        case localOnly
        /// What the provider may do with what it receives.
        case providerCaveat
    }

    public struct Line: Equatable, Sendable, Identifiable {
        public let kind: Kind
        public let text: String
        public var id: String { kind.rawValue + ":" + text }
    }

    /// Short heading, e.g. "Leaves this Mac: Anthropic's cloud".
    public let headline: String
    public let lines: [Line]

    public func lines(_ kind: Kind) -> [Line] { lines.filter { $0.kind == kind } }

    // MARK: Shared wording

    /// How the app describes its own files. Storage, never inference.
    public static let localStorageSentence =
        "Stored on this Mac only: the note log, tasks, receipts, step notes and the Flight Log. This is local storage, not local inference; every agent\u{2019}s model runs in its provider\u{2019}s cloud."

    /// The caveat that applies to every provider.
    public static let providerCaveatSentence =
        "Once sent, the provider\u{2019}s own retention, logging and training terms apply, and Comms Deck cannot recall it."

    // MARK: Notes

    /// The disclosure for a note from the owner to `seat`.
    public static func note(
        to seat: String,
        policy: AgentToolPolicy,
        attachments: [AttachmentPreview],
        isPrivate: Bool
    ) -> OutboundDisclosure {
        let descriptor = Seats.descriptor(for: seat)
        let name = descriptor.displayName
        let provider = InferenceProvider.forSeat(seat)
        if isPrivate {
            return OutboundDisclosure(
                headline: "Stays on this Mac: private note",
                lines: [
                    Line(kind: .localOnly, text: "Private: this note is held on this Mac and is not given to \(name) or any provider. Nothing is sent while it is private."),
                    Line(kind: .localOnly, text: localStorageSentence),
                ]
            )
        }

        // A catalog seat with no turn runner and no pull path (Gravity: sign-in only, per
        // HANDOFF.md) is never sent anything by Comms Deck, so it must not claim cloud inference.
        if isSignInOnly(seat) {
            var lines: [Line] = [
                Line(kind: .localOnly, text: "Held on this Mac: Comms Deck has no turn runner for \(name) (sign-in only), so this note is not sent to \(name), \(provider.company) or any provider. It waits in \(name)\u{2019}s inbox on this Mac."),
            ]
            lines.append(Line(kind: .attachment, text: attachments.isEmpty
                ? "Attachments: none."
                : "Attachments: \(attachments.map(\.name).joined(separator: ", ")) stay on this Mac with the note; none is sent."))
            lines.append(Line(kind: .localOnly, text: localStorageSentence))
            return OutboundDisclosure(headline: "Stays on this Mac: \(name) has no turn runner", lines: lines)
        }

        let cloud: String
        if descriptor.deliveryMode == .pullOnlyMCP {
            // Pull-only seats (Lumo, per Seats.swift) read their inbox over MCP; Comms Deck does not push to them.
            cloud = "Cloud inference when \(name) pulls: Comms Deck does not push this note. It waits in \(name)\u{2019}s inbox on this Mac until \(name)\u{2019}s app reads it over MCP (read_messages); what it reads then goes to \(provider.destination)."
        } else {
            cloud = "Cloud inference: \(name) runs in \(provider.destination). Your message, recent conversation, task board summary and the agent\u{2019}s instructions are sent there."
        }
        var lines: [Line] = [Line(kind: .cloudInference, text: cloud)]
        lines += toolLines(policy: policy, agent: name)
        if attachments.isEmpty {
            lines.append(Line(kind: .attachment, text: "Attachments: none."))
        } else {
            for preview in attachments {
                lines.append(Line(kind: .attachment, text: "Attachment: " + preview.summary))
                if let excerpt = preview.excerptLine {
                    lines.append(Line(kind: .attachment, text: excerpt))
                }
            }
        }
        lines.append(Line(kind: .localOnly, text: localStorageSentence))
        lines.append(Line(kind: .providerCaveat, text: "\(provider.company): " + providerCaveatSentence))
        if policy.isEnabled(.subagents) {
            lines.append(Line(kind: .providerCaveat, text: "Sub-agents are on: \(name) may forward parts of this note to other providers (Anthropic, OpenAI, xAI, Mistral AI, Cognition)."))
        }
        return OutboundDisclosure(headline: "Leaves this Mac: \(provider.destination)", lines: lines)
    }

    /// A catalog agent seat that neither answers notes through a turn runner nor pulls them over MCP.
    public static func isSignInOnly(_ seat: String) -> Bool {
        let id = seat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Seats.agents.contains(id), !Seats.answeringAgents.contains(id) else { return false }
        return Seats.descriptor(for: id).deliveryMode == .cliHooksAndMCP
    }

    /// The headline and every line, one per line, for surfaces that can show only text (the merge alert).
    public var plainText: String {
        ([headline] + lines.map(\.text)).joined(separator: "\n")
    }

    /// Where the agent's switched-on tools can send data.
    static func toolLines(policy: AgentToolPolicy, agent: String) -> [Line] {
        var lines: [Line] = []
        if policy.isEnabled(.useWeb) {
            lines.append(Line(kind: .toolDestination, text: "Web search: search terms and fetched URLs go to the provider\u{2019}s search service and the sites it opens."))
        }
        if policy.isEnabled(.githubAccess) {
            lines.append(Line(kind: .toolDestination, text: "GitHub: \(agent) can push, comment and open pull requests on github.com as you."))
        }
        if policy.isEnabled(.runCommands) {
            lines.append(Line(kind: .toolDestination, text: "Shell: commands \(agent) runs can reach the internet."))
        }
        if policy.isEnabled(.readFiles) || policy.isEnabled(.desktop) {
            lines.append(Line(kind: .toolDestination, text: "Files: what \(agent) reads in its workspace\(policy.isEnabled(.desktop) ? " or on your Desktop" : "") is sent to the provider as part of the turn."))
        }
        if lines.isEmpty {
            lines.append(Line(kind: .toolDestination, text: "Tools: all off. \(agent) can only reply; nothing else is sent anywhere."))
        }
        return lines
    }

    // MARK: GitHub

    public enum GitHubAction: Equatable, Sendable {
        case push(commits: Int)
        case publish(branch: String)
        case approve(number: Int)
        case merge(number: Int, base: String)
        case markReady(number: Int)
    }

    /// The disclosure for a GitHub action the owner runs from the app.
    /// - Parameters:
    ///   - remote: the configured remote the action reaches (see `remoteLabel`).
    ///   - releaseTag: for a push or publish that also creates a GitHub release, the tag it creates.
    public static func github(_ action: GitHubAction, remote: String = "github.com", releaseTag: String? = nil) -> OutboundDisclosure {
        let what: String
        var isUpload = false
        switch action {
        case .push(let commits):
            isUpload = true
            what = "\(commits) commit\(commits == 1 ? "" : "s") (file contents, messages, author name and email) are uploaded to \(remote)."
        case .publish(let branch):
            isUpload = true
            what = "Branch \(branch) and all its commits (file contents, messages, author name and email) are uploaded to \(remote)."
        case .approve(let number):
            what = "An approving review on #\(number) is posted to \(remote) under your account."
        case .merge(let number, let base):
            what = "#\(number) is merged into \(base) on \(remote); everyone with access to the repository sees it."
        case .markReady(let number):
            what = "#\(number) is marked ready for review on \(remote); reviewers are notified."
        }
        var lines: [Line] = [Line(kind: .toolDestination, text: "Destination: " + what)]
        if isUpload, let releaseTag {
            lines.append(Line(kind: .toolDestination, text: "Release: the version is raised and committed first, then a GitHub release \(releaseTag) is created with generated notes (and built release files, if the repository has a release script)."))
        }
        lines += [
            Line(kind: .attachment, text: "Note attachments: none are sent. This action sends only the git data above, not your notes or their attached files."),
            Line(kind: .cloudInference, text: "No model is involved: this runs git or gh on this Mac with your sign-in."),
            Line(kind: .localOnly, text: "Stays on this Mac: unpushed branches, uncommitted changes, and the app\u{2019}s own notes and tasks."),
            Line(kind: .providerCaveat, text: "\(remote) keeps what is pushed, even after a later force-push or branch delete."),
        ]
        return OutboundDisclosure(headline: "Leaves this Mac: \(remote)", lines: lines)
    }

    /// A remote URL as the disclosure names it, without any user name, password or token.
    /// `nil` (no remote configured) falls back to github.com.
    public static func remoteLabel(_ remoteURL: String?) -> String {
        guard let raw = remoteURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return "github.com" }
        if raw.contains("://"), var parts = URLComponents(string: raw) {
            parts.user = nil
            parts.password = nil
            let host = parts.host ?? ""
            return host.isEmpty ? raw : host + parts.path
        }
        // scp-like `user@host:path`: drop the user.
        if let at = raw.firstIndex(of: "@"), let colon = raw.firstIndex(of: ":"), at < colon {
            return String(raw[raw.index(after: at)...]).replacingOccurrences(of: ":", with: "/")
        }
        return raw
    }

    // MARK: Wording guard

    /// Phrases that would describe the app's storage as running a model on this Mac.
    public static let misleadingStoragePhrases = [
        "local inference", "inference on this mac", "runs locally", "run locally", "on-device model",
        "local model", "strictly on this mac",
    ]

    /// Whether `text` calls storage or the app "local inference" without immediately saying it is not.
    /// Every occurrence is judged on its own: a denial elsewhere in the same text does not excuse
    /// a second, affirmative use of the phrase.
    public static func misdescribesStorage(_ text: String) -> Bool {
        let lower = text.lowercased()
        for phrase in misleadingStoragePhrases {
            var searchStart = lower.startIndex
            while let found = lower.range(of: phrase, range: searchStart..<lower.endIndex) {
                // The one allowed form is an explicit denial directly before the phrase ("not local inference").
                let before = lower[lower.startIndex..<found.lowerBound]
                if !before.hasSuffix("not ") { return true }
                searchStart = found.upperBound
            }
        }
        return false
    }
}

//
//  OutboundDisclosureChecks.swift
//  CommsDeckSelfTest
//
//  SEC-12: the owner sees what leaves this Mac before approving an action, and the app's
//  local storage is never described as local inference.
//
//  The model checks prove every fact is in the disclosure. The source checks prove the
//  disclosure is rendered on the approving control (composer Send, GitHub merge, approve,
//  push), and that no user-facing string calls storage "local inference". They read the
//  package sources, so run the suite from the package root (as `AgentMapChecks` does).
//

import CommsDeckCore
import Foundation

private func packageSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    let url = root.appendingPathComponent(path)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
        throw CheckFailure(message: "cannot read \(path); run the self-checks from the package root")
    }
    return text
}

/// The Swift string literals in `source`, without escapes resolved.
private func stringLiterals(_ source: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#) else { return [] }
    return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
        Range($0.range(at: 1), in: source).map { String(source[$0]) }
    }
}

/// `source` without full-line `//` comments, so design notes that quote a phrase are not scanned.
private func withoutLineComments(_ source: String) -> String {
    source.split(separator: "\n", omittingEmptySubsequences: false)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

/// The text of `source` from `start` up to `end` (exclusive), or a failure naming the anchors.
private func region(_ source: String, from start: String, to end: String) throws -> Substring {
    guard let head = source.range(of: start),
          let tail = source.range(of: end, range: head.upperBound..<source.endIndex) else {
        throw CheckFailure(message: "cannot find \(start) … \(end)")
    }
    return source[head.lowerBound..<tail.lowerBound]
}

/// How many times `needle` appears in `text`.
private func occurrences(_ needle: String, in text: some StringProtocol) -> Int {
    text.components(separatedBy: needle).count - 1
}

private func withTempFile(_ name: String, _ data: Data, _ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sec12-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(name)
    try data.write(to: file)
    try body(file)
}

let outboundDisclosureChecks: [Check] = [
    Check(name: "SEC-12: a note discloses cloud inference, tools, attachments, local-only state and caveats for every seat") {
        let preview = AttachmentPreview(name: "plan.md", size: 120, exposure: .quotedInPrompt, snippet: "Plan")
        for seat in Seats.agents {
            let disclosure = OutboundDisclosure.note(to: seat, policy: .allOff, attachments: [preview], isPrivate: false)
            if OutboundDisclosure.isSignInOnly(seat) {
                // No turn runner (HANDOFF.md): nothing is sent, so no cloud or tool line may claim otherwise.
                try expect(disclosure.headline.hasPrefix("Stays on this Mac"), "\(seat): sign-in-only seat stays on this Mac")
                try expect(disclosure.lines(.cloudInference).isEmpty && disclosure.lines(.toolDestination).isEmpty,
                           "\(seat): sign-in-only seat must not claim cloud inference or tool destinations")
                try expect(disclosure.lines(.localOnly).contains { $0.text.contains("no turn runner") && $0.text.contains("not sent") },
                           "\(seat): says it has no turn runner and nothing is sent")
                try expect(disclosure.lines(.attachment).contains { $0.text.contains("plan.md") && $0.text.contains("none is sent") },
                           "\(seat): attachments stay on this Mac")
                continue
            }
            for kind in OutboundDisclosure.Kind.allCases {
                try expect(!disclosure.lines(kind).isEmpty, "\(seat): disclosure lacks \(kind)")
            }
            let provider = InferenceProvider.forSeat(seat)
            let cloud = disclosure.lines(.cloudInference).map(\.text).joined()
            try expect(cloud.contains(provider.company) && cloud.lowercased().contains("cloud"), "\(seat): cloud line names the provider")
            try expect(disclosure.headline.hasPrefix("Leaves this Mac"), "\(seat): headline says it leaves the Mac")
            try expect(disclosure.lines(.attachment).contains { $0.text.contains("plan.md") && $0.text.contains("quoted in the prompt") },
                       "\(seat): attachment preview names the file and how it is sent")
            for line in disclosure.lines {
                try expect(!OutboundDisclosure.misdescribesStorage(line.text), "\(seat): line misdescribes storage: \(line.text)")
            }
            if Seats.descriptor(for: seat).deliveryMode == .pullOnlyMCP {
                // Pull-only (Seats.swift): Comms Deck does not push the note to the provider.
                try expect(cloud.contains("does not push") && cloud.contains("read_messages"),
                           "\(seat): pull-only seat says Comms Deck does not push and the app pulls over MCP")
            } else {
                try expect(cloud.contains("are sent there"), "\(seat): answering seat says what is sent")
            }
        }
        // The catalog facts the labels depend on (HANDOFF.md: Gravity is sign-in only; Seats.swift: Lumo is pull-only).
        try expect(OutboundDisclosure.isSignInOnly("gravity"), "Gravity has no turn runner")
        try expect(!OutboundDisclosure.isSignInOnly("lumo") && Seats.descriptor(for: "lumo").deliveryMode == .pullOnlyMCP, "Lumo is pull-only")
        for seat in Subagents.kinds {
            try expect(!OutboundDisclosure.isSignInOnly(seat), "\(seat) answers notes, so its disclosure names its cloud")
        }
    },

    Check(name: "SEC-12: switched-on tools list their destinations; a private note sends nothing") {
        let policy = AgentToolPolicy(enabled: [.useWeb, .githubAccess, .runCommands, .readFiles, .subagents])
        let open = OutboundDisclosure.note(to: "claude", policy: policy, attachments: [], isPrivate: false)
        let tools = open.lines(.toolDestination).map(\.text).joined(separator: "\n")
        for needle in ["Web search", "github.com", "internet", "Files"] {
            try expect(tools.contains(needle), "tool destinations mention \(needle)")
        }
        try expect(open.lines(.providerCaveat).contains { $0.text.contains("Sub-agents") }, "sub-agent forwarding caveat")
        try expect(open.lines(.attachment).contains { $0.text == "Attachments: none." }, "no attachments is stated")

        let held = OutboundDisclosure.note(to: "claude", policy: policy, attachments: [], isPrivate: true)
        try expect(held.lines(.cloudInference).isEmpty && held.lines(.toolDestination).isEmpty, "private note has no outbound lines")
        try expect(held.lines(.localOnly).contains { $0.text.contains("not given to") }, "private note says it is held")
    },

    Check(name: "SEC-12: attachment previews follow how the briefing sends each file") {
        try withTempFile("notes.txt", Data("hello\nworld".utf8)) { file in
            let preview = AttachmentPreview.make(file: file, policy: .allOff)
            try expectEqual(preview.exposure, .quotedInPrompt, "small text is quoted")
            try expectEqual(preview.snippet, "hello world", "snippet shows the text")
            // The excerpt must reach the lines the composer renders, not only the preview.
            let shown = OutboundDisclosure.note(to: "claude", policy: .allOff, attachments: [preview], isPrivate: false)
            try expect(shown.lines(.attachment).contains { $0.text.contains("notes.txt") && $0.text.contains("hello world") },
                       "Send disclosure lines include the attachment excerpt")
        }
        let long = String(repeating: "x", count: AttachmentPreview.snippetLength + 40)
        try withTempFile("long.txt", Data(long.utf8)) { file in
            let preview = AttachmentPreview.make(file: file, policy: .allOff)
            let lines = OutboundDisclosure.note(to: "codex", policy: .allOff, attachments: [preview], isPrivate: false).lines.map(\.text)
            let excerpt = String(repeating: "x", count: AttachmentPreview.snippetLength) + "\u{2026}"
            try expect(lines.contains { $0.contains(excerpt) }, "long excerpt is shown, cut at \(AttachmentPreview.snippetLength) characters")
        }
        try withTempFile("image.bin", Data([0, 1, 2, 3])) { file in
            try expectEqual(AttachmentPreview.make(file: file, policy: .allOff).exposure, .nameOnly, "binary, Read files off")
            let reader = AgentToolPolicy(enabled: [.readFiles])
            try expectEqual(AttachmentPreview.make(file: file, policy: reader).exposure, .readableByAgent, "binary, Read files on")
        }
    },

    Check(name: "SEC-12: GitHub actions disclose their destination and say no model is involved") {
        let actions: [OutboundDisclosure.GitHubAction] = [.push(commits: 2), .publish(branch: "x"), .approve(number: 1), .merge(number: 1, base: "main"), .markReady(number: 1)]
        for action in actions {
            let disclosure = OutboundDisclosure.github(action)
            try expect(disclosure.lines(.toolDestination).contains { $0.text.contains("github.com") }, "\(action) names github.com")
            try expect(!disclosure.lines(.localOnly).isEmpty && !disclosure.lines(.providerCaveat).isEmpty, "\(action) has local and caveat lines")
            try expect(disclosure.lines(.attachment).contains { $0.text.contains("none are sent") }, "\(action) states no note attachment is sent")
        }

        // Ready has its own wording: marked ready, reviewers notified; never Approve's review wording.
        let ready = OutboundDisclosure.github(.markReady(number: 7)).lines.map(\.text).joined(separator: "\n")
        try expect(ready.contains("marked ready for review") && ready.contains("reviewers are notified"), "Ready says the PR is marked ready and reviewers notified")
        try expect(!ready.lowercased().contains("approv"), "Ready must not use Approve's review wording")
        let approve = OutboundDisclosure.github(.approve(number: 7)).lines.map(\.text).joined(separator: "\n")
        try expect(approve.contains("approving review"), "Approve says an approving review is posted")

        // Push names the configured remote, without credentials, and the release it creates.
        let label = OutboundDisclosure.remoteLabel("https://user:secret@git.example.com/team/repo.git")
        try expectEqual(label, "git.example.com/team/repo.git", "remote label drops credentials")
        try expectEqual(OutboundDisclosure.remoteLabel("git@github.com:o/n.git"), "github.com/o/n.git", "scp remote label")
        try expectEqual(OutboundDisclosure.remoteLabel(nil), "github.com", "no remote falls back to github.com")
        let push = OutboundDisclosure.github(.push(commits: 1), remote: label, releaseTag: "v1.2.3")
        let pushText = push.plainText
        try expect(pushText.contains("uploaded to git.example.com/team/repo.git") && !pushText.contains("secret"), "push names the configured remote")
        try expect(push.lines(.toolDestination).contains { $0.text.contains("release v1.2.3 is created") }, "push names the release it creates")
        try expect(!OutboundDisclosure.github(.push(commits: 1)).plainText.contains("release"), "no release line without a release")
        try expect(push.plainText.hasPrefix(push.headline) && push.lines.allSatisfy { pushText.contains($0.text) }, "plain text carries every line")
    },

    Check(name: "SEC-12: the disclosure is rendered on the approving controls") {
        let feed = try packageSource("Sources/CommsDeck/CommsFeedView.swift")
        guard let panel = feed.range(of: "private var composerPanel"),
              let shown = feed.range(of: "OutboundDisclosureView(disclosure: disclosure)", range: panel.upperBound..<feed.endIndex),
              let send = feed.range(of: ".onSubmit", range: panel.upperBound..<feed.endIndex) else {
            throw CheckFailure(message: "composer must render OutboundDisclosureView alongside Return-to-send")
        }
        try expect(shown.lowerBound < send.lowerBound, "composer disclosure must come before the message field that sends on Return")
        try expect(feed.contains("model.draftDisclosure"), "composer reads the draft disclosure")

        let viewModel = try packageSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(viewModel.contains("OutboundDisclosure.note(") && viewModel.contains("AttachmentPreview.make("),
                   "draft disclosure uses the pilot's switches and previews the attachments")

        let branches = withoutLineComments(try packageSource("Sources/CommsDeck/GitHubBranchViews.swift"))
        // Merge (UX-03): Merge… opens the approval inspector, which renders the merge disclosure
        // the model builds for it, before any approval exists.
        try expect(branches.contains("model.requestMerge(review)"), "Merge… opens the approval inspector")
        let request = try region(withoutLineComments(try packageSource("Sources/CommsDeck/GitHubModel.swift")),
                                 from: "func requestApproval(", to: "func denyPendingAction()")
        try expect(request.contains("disclosure = .github(.merge(number: review.request.number, base: review.request.baseRef), remote: disclosureRemote)"),
                   "the merge inspector carries the merge disclosure")
        try expect(request.contains("disclosure = syncOutbound"), "the push inspector carries the push disclosure")
        let inspector = withoutLineComments(try packageSource("Sources/CommsDeck/ApprovalInspectorView.swift"))
        try expect(inspector.contains("if let disclosure = pending.disclosure {") && inspector.contains("OutboundDisclosureView(disclosure: disclosure)"),
                   "the inspector shows the disclosure lines")

        // Ready and Approve: each button's own disclosure is rendered in the detail view.
        let detail = try region(branches, from: "private func detail(", to: "Divider().overlay")
        try expect(detail.contains("OutboundDisclosureView(disclosure: OutboundDisclosure.github(.markReady("),
                   "Ready shows the markReady disclosure, not Approve's wording")
        try expect(detail.contains("OutboundDisclosureView(disclosure: OutboundDisclosure.github(.approve("), "Approve shows its destination")
        try expect(occurrences("OutboundDisclosureView(", in: detail) >= 2, "Ready and Approve each render a disclosure")

        // Push/Publish: rendered in the view, not only as hover help.
        let screen = withoutLineComments(try packageSource("Sources/CommsDeck/GitHubScreen.swift"))
        let body = try region(screen, from: "var body: some View", to: ".frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)")
        guard let toolbarUse = body.range(of: "toolbar\n"), let panelUse = body.range(of: "syncDisclosurePanel") else {
            throw CheckFailure(message: "GitHub screen must render syncDisclosurePanel with the toolbar")
        }
        try expect(toolbarUse.lowerBound < panelUse.lowerBound, "push disclosure sits under the toolbar")
        let syncPanel = try region(screen, from: "private var syncDisclosurePanel", to: "private var versionControl")
        try expect(syncPanel.contains("OutboundDisclosureView(disclosure: outbound)") && syncPanel.contains("model.syncOutbound"),
                   "push/publish disclosure panel renders the sync disclosure")
        for help in screen.components(separatedBy: ".help(").dropFirst() {
            let argument = help.prefix { $0 != "\n" }
            try expect(!argument.contains("OutboundDisclosure") && !argument.contains("syncOutbound") && !argument.contains(".lines"),
                       "push disclosure must not be tooltip-only: \(argument)")
        }
        let github = withoutLineComments(try packageSource("Sources/CommsDeck/GitHubModel.swift"))
        let outbound = try region(github, from: "var syncOutbound", to: "var currentBranchName")
        try expect(outbound.contains(".github(.push(commits:") && outbound.contains(".github(.publish(branch:"), "push and publish are disclosed")
        try expect(occurrences("remote: disclosureRemote, releaseTag: pendingReleaseTag", in: outbound) == 2,
                   "push and publish name the configured remote and the release")
        try expect(github.contains("OutboundDisclosure.remoteLabel(remoteURL)"), "the disclosed remote is the configured one")

        let view = withoutLineComments(try packageSource("Sources/CommsDeck/OutboundDisclosureView.swift"))
        let rendered = try region(view, from: "var body: some View", to: "static func symbol")
        try expect(rendered.contains("ForEach(disclosure.lines) { line in") && rendered.contains("Text(line.text)"),
                   "every disclosure line is rendered as text")
    },

    Check(name: "SEC-12: local task or note storage is never called local inference") {
        try expect(!OutboundDisclosure.misdescribesStorage(OutboundDisclosure.localStorageSentence), "storage sentence is allowed")
        try expect(OutboundDisclosure.localStorageSentence.contains("not local inference"), "storage sentence denies local inference")
        try expect(OutboundDisclosure.misdescribesStorage("Tasks and notes use local inference"), "guard catches the phrase")
        try expect(OutboundDisclosure.misdescribesStorage("Every note stays strictly on this Mac"), "guard catches the old Flight Log copy")
        try expect(OutboundDisclosure.misdescribesStorage("This is not local inference. Tasks use local inference."),
                   "guard catches a misleading phrase even when the same text also denies it")
        try expect(OutboundDisclosure.misdescribesStorage("Not strictly on this Mac? It runs locally, not runs locally elsewhere."),
                   "each occurrence is judged on its own")

        let surfaces = try packageSource("Sources/CommsDeck/SecondarySurfaceViews.swift")
        try expect(surfaces.contains("OutboundDisclosure.localStorageSentence"), "Flight Log uses the storage sentence")

        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        var offenders: [String] = []
        var scannedDisclosure = false
        for folder in ["Sources/CommsDeck", "Sources/CommsDeckCore"] {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? []
            try expect(!files.isEmpty, "\(folder) has sources")
            for file in files where file.hasSuffix(".swift") {
                var source = withoutLineComments(try packageSource("\(folder)/\(file)"))
                if file == "OutboundDisclosure.swift" {
                    // Scanned too: only the guard's own phrase list is set aside.
                    let list = try region(source, from: "public static let misleadingStoragePhrases = [", to: "]")
                    source.removeSubrange(list.startIndex..<list.endIndex)
                    scannedDisclosure = true
                }
                for literal in stringLiterals(source) where OutboundDisclosure.misdescribesStorage(literal) {
                    offenders.append("\(file): \(literal.prefix(80))")
                }
            }
        }
        try expect(scannedDisclosure, "OutboundDisclosure.swift is included in the wording scan")
        try expect(offenders.isEmpty, "user-facing text calls storage local inference: \(offenders.joined(separator: "; "))")
    },
]

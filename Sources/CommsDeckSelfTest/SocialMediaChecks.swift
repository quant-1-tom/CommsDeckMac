//
//  SocialMediaChecks.swift
//  CommsDeckSelfTest
//
//  The Social Media sidebar source. Views live in the app target, so they are read as source
//  with comments stripped (as in BrowserChecks); the local store is tested directly.
//

import CommsDeckCore
import Foundation

private func socialSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    do {
        let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        return text.components(separatedBy: "\n").map { line -> String in
            guard let range = line.range(of: "//") else { return line }
            return String(line[..<range.lowerBound])
        }.joined(separator: "\n")
    } catch {
        throw CheckFailure(message: "cannot read \(path) from the package root")
    }
}

let socialMediaChecks: [Check] = [

    Check(name: "social: Social Media is a sidebar source right after Browser (Memory, Browser, Social Media)") {
        let model = try socialSource("Sources/CommsDeck/DeckViewModel.swift")
        guard let memory = model.range(of: "case memory = \"Memory\""),
              let browser = model.range(of: "case browser = \"Browser\""),
              let social = model.range(of: "case socialMedia = \"Social Media\"") else {
            throw CheckFailure(message: "DeckSection is missing Memory, Browser or Social Media")
        }
        try expect(!model[memory.upperBound..<browser.lowerBound].contains("case "), "Browser is not right after Memory")
        try expect(!model[browser.upperBound..<social.lowerBound].contains("case "), "Social Media is not right after Browser")
        let center = try socialSource("Sources/CommsDeck/SecondarySurfaceViews.swift")
        guard let browserView = center.range(of: "section == .browser"),
              let socialView = center.range(of: "section == .socialMedia") else {
            throw CheckFailure(message: "the center view does not route Browser and Social Media")
        }
        try expect(browserView.lowerBound < socialView.lowerBound, "the center view checks Social Media before Browser")
        try expect(center.contains("SocialMediaView(model: model)"), "the center view does not show SocialMediaView")
    },

    Check(name: "social: views run in tab order on one store, and the model keeps that store") {
        try expect(SocialMediaPage.allCases.map(\.rawValue) ==
                   ["Needs review", "Drafts", "Scheduled", "History", "Channel map", "Accounts"], "tab order")
        let model = try socialSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("@Published var socialMedia = SocialMediaStore.sample()"), "model does not hold the store")
        let view = try socialSource("Sources/CommsDeck/SocialMediaView.swift")
        for part in ["ForEach(SocialMediaPage.allCases)", "SocialChannelMapView(model: model)", "accountsList",
                     "store.rows(for: store.page)", "SocialReviewSheet(model: model, post: post)",
                     "model.socialMedia.open(postID: id)"] {
            try expect(view.contains(part), "SocialMediaView is missing \(part)")
        }
    },

    Check(name: "social: @Quantshell is first, on X only, with no other identity or platform") {
        let store = SocialMediaStore.sample()
        try expect(store.identities.first == "@Quantshell", "@Quantshell is not the first identity")
        let quantshell = store.accounts.filter { $0.identity == "@Quantshell" }
        try expect(SocialProvider.allCases == [.x], "a platform other than X is offered")
        try expect(store.accounts.allSatisfy { $0.provider == .x }, "a sample account is not on X")
        try expect(quantshell.map(\.provider) == [.x], "@Quantshell is not on X")
        for name in ["@Fieldnotes", "@Studio"] {
            try expect(!store.accounts.contains { $0.identity == name }, "\(name) is seeded")
        }
        try expect(!store.accounts.contains { $0.connection == .connected }, "a sample profile claims to be connected")
        let states = Set(store.posts.filter { post in quantshell.contains { $0.id == post.accountID } }.map(\.state))
        try expect(states == Set(SocialPostState.allCases), "@Quantshell samples do not cover draft, needs review, scheduled and posted")
    },

    Check(name: "social: a Grok manager named for @Quantshell starts Codex, Vibe or Claude helpers on the sub-agent path") {
        var store = SocialMediaStore.sample()
        try expectEqual(store.managers.map(\.identity), ["@Quantshell"], "one manager per identity")
        guard let manager = store.manager(for: "@Quantshell"), let account = store.accounts.first else {
            throw CheckFailure(message: "no @Quantshell manager")
        }
        try expectEqual(manager.seat, "grok", "the manager is not Grok")
        try expectEqual(manager.name, "Quantshell", "the manager is not named for its identity")
        try expectEqual(manager.helperKinds.map(\.rawValue), ["codex", "vibe", "claude"], "helper kinds")
        try expect(manager.helperKinds.allSatisfy { Subagents.kinds.contains($0.rawValue) }, "a helper kind is not a crew kind")
        for job in SocialHelperJob.allCases {
            try expect(Subagents.isValidName(manager.helperName(for: job)), "\(job.rawValue) helper name is not valid")
        }
        for kind in SocialHelperKind.allCases {
            let tag = manager.helperTag(kind: kind, job: .draftPost, account: account, brief: "December recap")
            let parsed = Subagents.extract(from: "Starting a helper.\n" + tag)
            try expectEqual(parsed.commands, [manager.helperCommand(kind: kind, job: .draftPost, account: account,
                                                                    brief: "December recap")],
                            "\(kind.displayName) tag does not parse to the same start command")
            try expect(tag.contains("Draft only") && tag.contains("Do not post") && tag.contains("280"),
                       "\(kind.displayName) task does not limit the helper to drafting")
        }
        let before = store.posts.count
        guard let id = store.addHelperDraft(accountID: account.id, helper: .codex, title: "Helper draft", text: "Short.") else {
            throw CheckFailure(message: "helper draft not added")
        }
        try expectEqual(store.posts.count, before + 1, "helper draft count")
        try expectEqual(store.post(id)?.state, .draft, "a helper draft skipped review")
        try expectEqual(store.post(id)?.author, "Codex for the @Quantshell manager", "helper draft author")
        try expect(!store.approve(id), "a helper draft was approved without review")
        store.addStrategyNote(identity: "@Quantshell", helper: .claude, text: "Post the recap on Thursday.")
        try expectEqual(store.strategyNotes.map(\.helper), [.claude], "strategy note")
        let view = try socialSource("Sources/CommsDeck/SocialMediaView.swift")
        for part in ["managerCard(manager)", "manager.label", "manager.helperKinds", "Helpers draft only"] {
            try expect(view.contains(part), "SocialMediaView is missing \(part)")
        }
        for banned in ["SubagentHub", "runSubagentTurn", ".handle(reply"] {
            try expect(!view.contains(banned), "SocialMediaView starts agents (\(banned))")
        }
    },

    Check(name: "social: Accounts gives the helper command to the SocialMedia orbital; Pilot's note route is unchanged") {
        let store = SocialMediaStore.sample()
        guard let manager = store.manager(for: "@Quantshell"), let account = store.accounts.first else {
            throw CheckFailure(message: "no @Quantshell manager")
        }
        for kind in SocialHelperKind.allCases {
            let request = manager.helperRequest(kind: kind, job: .draftPost, account: account, brief: "December recap")
            let tag = manager.helperTag(kind: kind, job: .draftPost, account: account, brief: "December recap")
            try expect(request.hasPrefix("Draft request"), "\(kind.displayName) request is not a draft request")
            try expect(request.hasSuffix(tag), "\(kind.displayName) request does not end with helperTag")
            try expectEqual(Subagents.extract(from: request).commands.count, 1, "\(kind.displayName) request names one helper")
        }
        let view = try socialSource("Sources/CommsDeck/SocialMediaView.swift")
        try expect(view.contains("model.queueSocialHelperRequest("), "Accounts has no helper request action")
        let model = try socialSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("func queueSocialHelperRequest(") && model.contains("manager.orbitalHelperTask("),
                   "the view model does not build the SocialMedia task from orbitalHelperTask")
        try expect(model.contains("try mailbox.send(from: Seats.owner, to: Seats.pilot, text: text)"),
                   "the pilot note route changed")
        try expectEqual(model.components(separatedBy: "mailbox.send(from: Seats.owner, to: Seats.pilot").count - 1, 1,
                        "a second owner-to-pilot send was added")
        for banned in ["SubagentHub", "runSubagentTurn", ".handle(reply", "URLSession", "Bluesky", "Mastodon"] {
            try expect(!view.contains(banned), "SocialMediaView contains \(banned)")
        }
    },

    Check(name: "social: channel map lanes are provider feeds, grouped by managing identity, starting with @Quantshell") {
        let store = SocialMediaStore.sample()
        let lanes = store.channelLanes
        try expect(lanes.map(\.provider) == [.x], "the map does not show a single X lane")
        for lane in lanes {
            try expect(lane.groups.first?.identity == "@Quantshell", "\(lane.provider.rawValue) does not start with @Quantshell")
            for group in lane.groups {
                try expect(group.account.provider == lane.provider, "a group sits in the wrong lane")
                try expect(group.posts.allSatisfy { $0.accountID == group.account.id }, "a post sits under the wrong identity")
            }
        }
        try expect(lanes.flatMap(\.posts).count == store.posts.count, "the map does not show every record")
    },

    Check(name: "social: selecting a post on the map opens it in the matching view") {
        var store = SocialMediaStore.sample()
        store.search = "zzz"
        store.accountFilter = "local-sample-x-quantshell"
        for post in store.channelLanes.flatMap(\.posts) {
            store.open(postID: post.id)
            try expectEqual(store.page, post.state.view, "\(post.title) opened in the wrong view")
            try expectEqual(store.selectedPostID, post.id, "\(post.title) is not selected")
            try expect(store.rows(for: store.page).contains { $0.id == post.id }, "\(post.title) is hidden by filters")
        }
        try expectEqual(SocialPostState.draft.view, .drafts, "draft view")
        try expectEqual(SocialPostState.needsReview.view, .needsReview, "review view")
        try expectEqual(SocialPostState.scheduled.view, .scheduled, "scheduled view")
        try expectEqual(SocialPostState.posted.view, .history, "posted view")
    },

    Check(name: "social: map selection summarises a channel or an identity's work counts") {
        var store = SocialMediaStore.sample()
        store.mapSelection = .channel(.x)
        try expect(store.mapSummary.hasPrefix("X \u{00B7} Profile feed"), "channel summary label")
        for count in ["Needs review 1", "Draft 1", "Scheduled 1", "Posted 1"] {
            try expect(store.mapSummary.contains(count), "X channel counts miss \(count)")
        }
        store.mapSelection = .identity(accountID: "local-sample-x-quantshell")
        try expect(store.mapSummary.hasPrefix("@Quantshell \u{00B7} X \u{00B7} @Quantshell"), "identity summary label")
        try expect(store.mapSummary.contains("Scheduled 1") && store.mapSummary.contains("Posted 1"), "identity counts")
    },

    Check(name: "social: decisions move the same records the map shows, and approval sends nothing") {
        var store = SocialMediaStore.sample()
        try expectEqual(store.page, .needsReview, "opens on Needs review when a decision is pending")
        try expectEqual(store.pendingReviewCount, 1, "pending count")
        try expect(store.approve("sample-release-recap"), "approve failed")
        try expectEqual(store.post("sample-release-recap")?.state, .scheduled, "approved post is not Scheduled")
        try expect(store.status?.contains("Nothing was sent") == true, "approval does not say nothing was sent")
        try expect(store.channelLanes.flatMap(\.posts).first { $0.id == "sample-release-recap" }?.state == .scheduled,
                   "the map does not reflect the decision")
        try expect(store.cancelSchedule("sample-release-recap"), "cancel failed")
        try expectEqual(store.post("sample-release-recap")?.state, .draft, "cancelled post is not a draft")
        try expect(SocialMediaStore(accounts: store.accounts, posts: store.posts).page == .drafts,
                   "opens on Drafts when nothing is pending")
    },

    Check(name: "social: drafts check provider limits before review and keep edits when a save fails") {
        var store = SocialMediaStore.sample()
        store.open(postID: "sample-community-questions")
        store.composerText = String(repeating: "a", count: 281)
        try expect(store.composerProblem(for: "sample-community-questions")?.contains("280") == true, "X limit not checked")
        try expect(!store.submitForReview("sample-community-questions"), "over-limit draft went to review")
        try expectEqual(store.composerText.count, 281, "edits were lost")
        store.composerText = "Short and fine."
        try expect(store.submitForReview("sample-community-questions"), "valid draft did not go to review")
        try expectEqual(store.post("sample-community-questions")?.state, .needsReview, "state after submit")
        store.composerText = "edit"
        try expect(!store.saveDraft("sample-november-notes"), "a posted record was edited")
        try expectEqual(store.composerText, "edit", "edits were lost on a failed save")
        try expect(store.requestChanges("sample-community-questions", note: "Add a link"), "request changes failed")
        try expectEqual(store.post("sample-community-questions")?.ownerNote, "Add a link", "owner note")
    },

    Check(name: "social: search and account filter narrow the view; the source never calls a provider") {
        var store = SocialMediaStore.sample()
        store.show(.history)
        try expectEqual(store.rows(for: .history).count, 1, "history rows")
        store.accountFilter = "local-sample-x-quantshell"
        try expect(store.rows(for: .history).count == 1 && store.isFiltered, "account filter")
        store.accountFilter = "no-such-account"
        try expect(store.rows(for: .history).isEmpty && store.isFiltered, "account filter does not narrow")
        store.clearFilters()
        store.search = "november"
        try expectEqual(store.rows(for: .history).map(\.id), ["sample-november-notes"], "search")
        for path in ["Sources/CommsDeckCore/SocialMedia.swift", "Sources/CommsDeck/SocialMediaView.swift"] {
            let text = try socialSource(path)
            for banned in ["URLSession", "URLRequest", "api.x.com", "api.twitter.com", "/2/tweets", "CredentialBroker"] {
                try expect(!text.contains(banned), "\(path) mentions \(banned)")
            }
        }
    },
]

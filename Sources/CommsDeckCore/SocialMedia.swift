//
//  SocialMedia.swift
//  CommsDeckCore
//
//  The local record store behind the Social Media sidebar source. Needs review, Drafts,
//  Scheduled, History, Channel map and Accounts all read the same `SocialMediaStore`, so a
//  decision in one view shows in the others.
//
//  Each identity is run by a Grok manager (`SocialManager`) that can start Codex, Vibe or
//  Claude helpers through the existing sub-agent tags to draft a post or a strategy note.
//  Helpers draft only; the owner approves the exact public action.
//
//  Local records only. Nothing here talks to X or any provider, holds a
//  credential, or sends a post. "Approve" moves a local record to Scheduled; it does not
//  publish. Provider connection, the credential broker and the exact-action inspector are
//  separate work (see the Social Media Manager design proposal).
//

import Foundation

/// A provider feed. Each one is a lane on the channel map. X is the only platform in this
/// version; another platform is added as a new case with its own character limit.
public enum SocialProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case x = "X"

    public var id: String { rawValue }

    /// The provider's post length limit, checked before a draft can go to review.
    public var characterLimit: Int {
        switch self {
        case .x: return 280
        }
    }
}

/// Where a post is in its workflow. The label is always shown next to any colour.
public enum SocialPostState: String, CaseIterable, Codable, Sendable {
    case draft = "Draft"
    case needsReview = "Needs review"
    case scheduled = "Scheduled"
    case posted = "Posted"

    /// The Social Media view that opens a post in this state.
    public var view: SocialMediaPage {
        switch self {
        case .draft: return .drafts
        case .needsReview: return .needsReview
        case .scheduled: return .scheduled
        case .posted: return .history
        }
    }
}

/// The views of the Social Media source, in tab order.
public enum SocialMediaPage: String, CaseIterable, Identifiable, Codable, Sendable {
    case needsReview = "Needs review"
    case drafts = "Drafts"
    case scheduled = "Scheduled"
    case history = "History"
    case channelMap = "Channel map"
    case accounts = "Accounts"

    public var id: String { rawValue }

    /// The post state listed in this view, or nil for Channel map and Accounts.
    public var postState: SocialPostState? {
        SocialPostState.allCases.first { $0.view == self }
    }
}

/// How a profile is connected. Sample profiles are local records and are never shown as connected.
public enum SocialConnection: String, Codable, Sendable {
    case localSample = "Local sample, not connected"
    case connected = "Connected"
    case paused = "Paused"
    case needsReconnect = "Needs reconnect"
}

// MARK: - Identity managers and their helpers

/// The agent kinds a manager can start to draft. They draft only; they never post.
public enum SocialHelperKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case codex
    case vibe
    case claude

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .vibe: return "Vibe"
        case .claude: return "Claude"
        }
    }
}

/// What a helper is asked to write. Both come back as local text for the owner.
public enum SocialHelperJob: String, CaseIterable, Identifiable, Codable, Sendable {
    case draftPost = "Draft a post"
    case strategyNote = "Strategy note"

    public var id: String { rawValue }

    /// Suffix for the helper's sub-agent name, such as QuantshellDraft.
    var nameSuffix: String {
        switch self {
        case .draftPost: return "Draft"
        case .strategyNote: return "Plan"
        }
    }
}

/// The Grok agent that runs one identity, named for it ("@Quantshell" is run by Grok as
/// "Quantshell"). It starts helpers through the crew's existing sub-agent path: the
/// `[[subagent: kind as Name]]` tag parsed by `Subagents.extract`. Helpers draft only; the
/// owner still approves the exact public action in Needs review. Nothing here starts an agent.
public struct SocialManager: Identifiable, Equatable, Codable, Sendable {
    /// The seat kind that runs every identity manager.
    public static let seat = "grok"

    public let identity: String
    public var id: String { identity }
    public var seat: String { Self.seat }
    /// Sub-agent name: the identity without "@", such as "Quantshell".
    public var name: String {
        let letters = identity.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(letters).prefix(15))
    }
    public var helperKinds: [SocialHelperKind] { SocialHelperKind.allCases }
    public var label: String { "Grok manager \u{00B7} \(identity)" }

    public init(identity: String) {
        self.identity = identity
    }

    /// The helper's sub-agent name for a job, such as QuantshellDraft or QuantshellPlan.
    public func helperName(for job: SocialHelperJob) -> String { name + job.nameSuffix }

    /// The task a helper gets. It says the helper drafts only and the owner approves.
    public func helperTask(job: SocialHelperJob, account: SocialAccount, brief: String) -> String {
        let what = job == .draftPost
            ? "Draft one \(account.provider.rawValue) post of at most \(account.provider.characterLimit) characters"
            : "Write a short strategy note"
        return [
            "\(what) for \(identity) (\(account.provider.rawValue) \(account.handle)).",
            "Brief: \(brief.trimmingCharacters(in: .whitespacesAndNewlines))",
            "Draft only. Return the text in your answer. Do not post, schedule, or contact \(account.provider.rawValue), and use no credentials.",
            "The \(identity) manager adds your text to Drafts on this Mac; the owner reviews and approves the exact public action.",
        ].joined(separator: "\n")
    }

    /// The start command for a helper, as the existing sub-agent path reads it.
    public func helperCommand(kind: SocialHelperKind, job: SocialHelperJob, account: SocialAccount, brief: String) -> SubagentCommand {
        .start(target: kind.rawValue, name: helperName(for: job), turns: nil,
               task: helperTask(job: job, account: account, brief: brief))
    }

    /// The lines the manager ends its reply with to start the helper. Building them starts nothing.
    public func helperTag(kind: SocialHelperKind, job: SocialHelperJob, account: SocialAccount, brief: String) -> String {
        "[[subagent: \(kind.rawValue) as \(helperName(for: job))]]\n" + helperTask(job: job, account: account, brief: brief)
    }

    /// The task the standing SocialMedia orbital gets from Accounts: start the helper as its own
    /// suborbital with `helperTag`, then answer with only the helper's text. Nothing is posted.
    public func orbitalHelperTask(kind: SocialHelperKind, job: SocialHelperJob, account: SocialAccount, brief: String) -> String {
        [
            "Helper request from Social Media \u{00B7} Accounts for \(identity): start one \(kind.displayName) helper as your suborbital.",
            "It drafts only. Nothing is posted to \(account.provider.rawValue). End this reply with the lines in this block, without the ``` fence, to start it:",
            "```",
            helperTag(kind: kind, job: job, account: account, brief: brief),
            "```",
            "When you are woken with its result, answer with only the \(job == .draftPost ? "post" : "strategy note") text, then your result word.",
        ].joined(separator: "\n")
    }

    /// The owner → pilot note that Accounts queues: a draft request asking the pilot to start one
    /// helper with `helperTag`. Queuing it starts nothing; the pilot decides whether to send the tag.
    public func helperRequest(kind: SocialHelperKind, job: SocialHelperJob, account: SocialAccount, brief: String) -> String {
        [
            "Draft request from Social Media \u{00B7} Accounts: start one \(kind.displayName) helper for \(identity) if you agree.",
            "The helper drafts only. Nothing is posted to \(account.provider.rawValue). End your reply with this command to start it:",
            "",
            helperTag(kind: kind, job: job, account: account, brief: brief),
        ].joined(separator: "\n")
    }
}

/// A strategy note a helper wrote for an identity. Local text only; never published.
public struct SocialStrategyNote: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let identity: String
    public let helper: SocialHelperKind
    public var text: String
    public var createdAt: Date

    public init(id: String, identity: String, helper: SocialHelperKind, text: String, createdAt: Date) {
        self.id = id
        self.identity = identity
        self.helper = helper
        self.text = text
        self.createdAt = createdAt
    }
}

/// One provider profile, assigned to the agent identity that manages it.
public struct SocialAccount: Identifiable, Equatable, Codable, Sendable {
    /// Stable account ID. For a real connection this is the provider's verified account ID.
    public let id: String
    public let provider: SocialProvider
    public var handle: String
    /// The agent identity that manages this profile, such as "@Quantshell".
    public var identity: String
    public var connection: SocialConnection

    public init(id: String, provider: SocialProvider, handle: String, identity: String, connection: SocialConnection) {
        self.id = id
        self.provider = provider
        self.handle = handle
        self.identity = identity
        self.connection = connection
    }
}

/// One post record. Every Social Media view and the channel map read these.
public struct SocialPost: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public var title: String
    public var text: String
    public var accountID: String
    public var state: SocialPostState
    /// Who wrote or last edited the draft.
    public var author: String
    public var updatedAt: Date
    /// Proposed or approved execution time.
    public var scheduledAt: Date?
    public var timeZoneID: String
    /// Note from the owner when a review is returned.
    public var ownerNote: String?
    /// Recorded result for History.
    public var outcome: String?

    public init(id: String, title: String, text: String, accountID: String, state: SocialPostState,
                author: String, updatedAt: Date, scheduledAt: Date? = nil, timeZoneID: String = "Europe/London",
                ownerNote: String? = nil, outcome: String? = nil) {
        self.id = id
        self.title = title
        self.text = text
        self.accountID = accountID
        self.state = state
        self.author = author
        self.updatedAt = updatedAt
        self.scheduledAt = scheduledAt
        self.timeZoneID = timeZoneID
        self.ownerNote = ownerNote
        self.outcome = outcome
    }
}

/// An identity's work inside one channel lane.
public struct SocialIdentityGroup: Identifiable, Equatable, Sendable {
    public let identity: String
    public let account: SocialAccount
    public let posts: [SocialPost]
    public var id: String { account.id }
}

/// One provider feed on the channel map, with work grouped by managing identity.
public struct SocialChannelLane: Identifiable, Equatable, Sendable {
    public let provider: SocialProvider
    public let groups: [SocialIdentityGroup]
    public var id: String { provider.rawValue }
    public var posts: [SocialPost] { groups.flatMap(\.posts) }
}

/// What is selected on the channel map: a channel lane or an identity on one channel.
public enum SocialMapSelection: Equatable, Sendable {
    case channel(SocialProvider)
    case identity(accountID: String)
}

/// The single local store for the Social Media source, plus the owner's place in it
/// (view, filters, selection) so returning to the source restores where they were.
public struct SocialMediaStore: Equatable, Sendable {

    public private(set) var accounts: [SocialAccount]
    public private(set) var posts: [SocialPost]
    /// Strategy notes helpers wrote, newest last. Local text only.
    public private(set) var strategyNotes: [SocialStrategyNote] = []

    public var page: SocialMediaPage
    public var search = ""
    /// Account ID to filter by, or nil for all accounts.
    public var accountFilter: String?
    public private(set) var selectedPostID: String?
    public var selectedAccountID: String?
    public var mapSelection: SocialMapSelection
    /// Editable copy of the selected draft. Kept across navigation and on save failure.
    public var composerText = ""
    /// Last result message, for the status line and assistive technology.
    public private(set) var status: String?
    /// The post whose review sheet is open. Closing it leaves the request pending.
    public var reviewingPostID: String?

    public init(accounts: [SocialAccount], posts: [SocialPost]) {
        self.accounts = accounts
        self.posts = posts
        self.page = posts.contains { $0.state == .needsReview } ? .needsReview : .drafts
        self.mapSelection = .channel(accounts.first?.provider ?? .x)
        selectFirstRow()
    }

    // MARK: Lookups

    public func account(_ id: String) -> SocialAccount? { accounts.first { $0.id == id } }
    public func post(_ id: String) -> SocialPost? { posts.first { $0.id == id } }
    public var selectedPost: SocialPost? { selectedPostID.flatMap(post) }

    /// Distinct identities in the order their first account appears. "@Quantshell" comes first.
    public var identities: [String] {
        var seen: [String] = []
        for account in accounts where !seen.contains(account.identity) { seen.append(account.identity) }
        return seen
    }

    /// One Grok manager per identity, in identity order.
    public var managers: [SocialManager] { identities.map(SocialManager.init(identity:)) }

    public func manager(for identity: String) -> SocialManager? { managers.first { $0.identity == identity } }

    public var pendingReviewCount: Int { posts.filter { $0.state == .needsReview }.count }

    /// Whether search or the account filter is narrowing the active view.
    public var isFiltered: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty || accountFilter != nil }

    /// Rows for a post view after search and account filter.
    public func rows(for page: SocialMediaPage) -> [SocialPost] {
        guard let state = page.postState else { return [] }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return posts.filter { post in
            guard post.state == state else { return false }
            if let filter = accountFilter, post.accountID != filter { return false }
            guard !query.isEmpty else { return true }
            let account = account(post.accountID)
            let haystack = [post.title, post.text, account?.handle ?? "", account?.identity ?? "", post.author]
                .joined(separator: " ").lowercased()
            return haystack.contains(query)
        }
    }

    /// Number of posts in a view before filters, for counts on tabs and the map.
    public func count(_ state: SocialPostState, in posts: [SocialPost]? = nil) -> Int {
        (posts ?? self.posts).filter { $0.state == state }.count
    }

    /// Channel lanes: one per provider feed, work grouped by the identity that manages it.
    public var channelLanes: [SocialChannelLane] {
        SocialProvider.allCases.compactMap { provider in
            let laneAccounts = accounts.filter { $0.provider == provider }
            guard !laneAccounts.isEmpty else { return nil }
            let ordered = laneAccounts.sorted {
                (identities.firstIndex(of: $0.identity) ?? .max) < (identities.firstIndex(of: $1.identity) ?? .max)
            }
            let groups = ordered.map { account in
                SocialIdentityGroup(identity: account.identity, account: account,
                                    posts: posts.filter { $0.accountID == account.id })
            }
            return SocialChannelLane(provider: provider, groups: groups)
        }
    }

    /// Summary line for the selected channel or identity: label, context and work counts.
    public var mapSummary: String {
        let label: String
        let work: [SocialPost]
        switch mapSelection {
        case .channel(let provider):
            label = "\(provider.rawValue) \u{00B7} Profile feed"
            work = posts.filter { account($0.accountID)?.provider == provider }
        case .identity(let accountID):
            guard let account = account(accountID) else { return "Nothing selected" }
            label = "\(account.identity) \u{00B7} \(account.provider.rawValue) \u{00B7} \(account.handle)"
            work = posts.filter { $0.accountID == accountID }
        }
        let order: [SocialPostState] = [.needsReview, .draft, .scheduled, .posted]
        let counts = order.map { "\($0.rawValue) \(count($0, in: work))" }
        return ([label] + counts).joined(separator: " \u{00B7} ")
    }

    // MARK: Navigation

    /// Opens a view and selects its first row.
    public mutating func show(_ page: SocialMediaPage) {
        self.page = page
        selectFirstRow()
    }

    public mutating func select(postID: String?) {
        selectedPostID = postID
        composerText = postID.flatMap(post)?.text ?? ""
    }

    /// Opens a post in the view that matches its state (Drafts, Needs review, Scheduled or History).
    /// Clears search, and the account filter when it would hide the post.
    public mutating func open(postID: String) {
        guard let post = post(postID) else { return }
        page = post.state.view
        search = ""
        if let filter = accountFilter, filter != post.accountID { accountFilter = nil }
        select(postID: postID)
    }

    /// Keeps the selection valid after search, filter or a state change.
    public mutating func reconcileSelection() {
        let rows = rows(for: page)
        if let id = selectedPostID, rows.contains(where: { $0.id == id }) { return }
        select(postID: rows.first?.id)
    }

    public mutating func clearFilters() {
        search = ""
        accountFilter = nil
        reconcileSelection()
    }

    private mutating func selectFirstRow() {
        select(postID: rows(for: page).first?.id)
    }

    // MARK: Local decisions (no provider is called)

    /// Problem with the composer text for the selected draft's provider, or nil when it fits.
    public func composerProblem(for postID: String) -> String? {
        guard let post = post(postID), let account = account(post.accountID) else { return "Choose an account." }
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "Write the post text." }
        if text.count > account.provider.characterLimit {
            return "\(account.provider.rawValue) allows \(account.provider.characterLimit) characters; this has \(text.count)."
        }
        return nil
    }

    /// Saves the composer text into the draft. Returns false, keeping the edits, when the post is not a draft.
    @discardableResult
    public mutating func saveDraft(_ postID: String, now: Date = Date()) -> Bool {
        guard let index = posts.firstIndex(where: { $0.id == postID }), posts[index].state == .draft else {
            status = "Not saved. Only drafts can be edited; your edits are kept."
            return false
        }
        posts[index].text = composerText
        posts[index].author = "Owner"
        posts[index].updatedAt = now
        status = "Draft saved on this Mac."
        return true
    }

    /// Saves and sends a draft to Needs review after checking the provider limit.
    @discardableResult
    public mutating func submitForReview(_ postID: String, now: Date = Date()) -> Bool {
        if let problem = composerProblem(for: postID) {
            status = problem
            return false
        }
        guard saveDraft(postID, now: now), let index = posts.firstIndex(where: { $0.id == postID }) else { return false }
        posts[index].state = .needsReview
        posts[index].ownerNote = nil
        status = "Sent to Needs review."
        reconcileSelection()
        return true
    }

    /// Approves a pending request and moves it to Scheduled. Local record only: nothing is published.
    @discardableResult
    public mutating func approve(_ postID: String) -> Bool {
        guard let index = posts.firstIndex(where: { $0.id == postID }), posts[index].state == .needsReview else { return false }
        guard posts[index].scheduledAt != nil else {
            status = "Add a delivery time before approving. Publishing now is not available in this build."
            return false
        }
        posts[index].state = .scheduled
        reviewingPostID = nil
        status = "Moved to Scheduled on this Mac. Nothing was sent to \(account(posts[index].accountID)?.provider.rawValue ?? "the provider")."
        reconcileSelection()
        return true
    }

    /// Returns a pending request to Drafts with the owner's note.
    @discardableResult
    public mutating func requestChanges(_ postID: String, note: String) -> Bool {
        guard let index = posts.firstIndex(where: { $0.id == postID }), posts[index].state == .needsReview else { return false }
        posts[index].state = .draft
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        posts[index].ownerNote = trimmed.isEmpty ? nil : trimmed
        reviewingPostID = nil
        status = "Returned to Drafts."
        reconcileSelection()
        return true
    }

    /// Cancels a scheduled post and returns it to Drafts for fresh review.
    @discardableResult
    public mutating func cancelSchedule(_ postID: String) -> Bool {
        guard let index = posts.firstIndex(where: { $0.id == postID }), posts[index].state == .scheduled else { return false }
        posts[index].state = .draft
        posts[index].ownerNote = "Schedule cancelled. Submit again for a fresh review."
        status = "Schedule cancelled. Returned to Drafts."
        reconcileSelection()
        return true
    }

    /// Adds a helper's post text as a local Draft. It still goes through Needs review and
    /// the owner's approval; nothing is posted.
    @discardableResult
    public mutating func addHelperDraft(accountID: String, helper: SocialHelperKind, title: String, text: String,
                                        now: Date = Date()) -> String? {
        guard let account = account(accountID) else {
            status = "Choose an account."
            return nil
        }
        let id = "local-\(UUID().uuidString.prefix(8).lowercased())"
        posts.append(SocialPost(id: id, title: title, text: text, accountID: accountID, state: .draft,
                                author: "\(helper.displayName) for the \(account.identity) manager", updatedAt: now))
        open(postID: id)
        status = "\(helper.displayName) draft added to Drafts on this Mac. Review it before it can be scheduled."
        return id
    }

    /// Keeps a helper's strategy note for an identity. Local text only.
    public mutating func addStrategyNote(identity: String, helper: SocialHelperKind, text: String, now: Date = Date()) {
        strategyNotes.append(SocialStrategyNote(id: "note-\(UUID().uuidString.prefix(8).lowercased())",
                                                identity: identity, helper: helper, text: text, createdAt: now))
        status = "\(helper.displayName) strategy note saved for \(identity) on this Mac."
    }

    /// Shows the outcome of queuing a helper request to the pilot from Accounts.
    public mutating func reportHelperRequest(_ text: String) {
        status = text
    }

    /// Adds an empty draft for an account and opens it in Drafts.
    public mutating func newDraft(accountID: String, now: Date = Date()) {
        let id = "local-\(UUID().uuidString.prefix(8).lowercased())"
        posts.append(SocialPost(id: id, title: "Untitled draft", text: "", accountID: accountID,
                                state: .draft, author: "Owner", updatedAt: now))
        open(postID: id)
        status = "New draft created on this Mac."
    }
}

// MARK: - Local samples

extension SocialMediaStore {

    /// The local sample records: @Quantshell on X, with one post in each state.
    /// Sample profiles are not connected; no other identity is seeded.
    public static func sample() -> SocialMediaStore {
        let x = SocialAccount(id: "local-sample-x-quantshell", provider: .x,
                              handle: "@Quantshell", identity: "@Quantshell", connection: .localSample)
        func date(_ day: Int, _ month: Int, _ hour: Int) -> Date {
            var components = DateComponents()
            components.calendar = Calendar(identifier: .gregorian)
            components.timeZone = TimeZone(identifier: "Europe/London")
            components.year = 2026
            components.month = month
            components.day = day
            components.hour = hour
            return components.date ?? Date(timeIntervalSince1970: 0)
        }
        let posts = [
            SocialPost(id: "sample-release-recap", title: "Release recap",
                       text: "Our December recap is ready. Thanks to everyone who helped test the new workspace.",
                       accountID: x.id, state: .needsReview, author: "@Quantshell",
                       updatedAt: date(7, 12, 9), scheduledAt: date(10, 12, 14)),
            SocialPost(id: "sample-community-questions", title: "Community questions",
                       text: "What would make the weekly recap easier to use?",
                       accountID: x.id, state: .draft, author: "@Quantshell", updatedAt: date(6, 12, 16)),
            SocialPost(id: "sample-workspace-tips", title: "Workspace tips",
                       text: "Three shortcuts for reviewing workspace updates.",
                       accountID: x.id, state: .scheduled, author: "@Quantshell",
                       updatedAt: date(5, 12, 11), scheduledAt: date(12, 12, 10)),
            SocialPost(id: "sample-november-notes", title: "November notes",
                       text: "November notes are out: shorter review loops and the changes we made after testing.",
                       accountID: x.id, state: .posted, author: "@Quantshell",
                       updatedAt: date(26, 11, 10), scheduledAt: date(26, 11, 10),
                       outcome: "Posted \u{00B7} 26 Nov 2026 10:00 (local sample record, no provider receipt)"),
        ]
        return SocialMediaStore(accounts: [x], posts: posts)
    }
}

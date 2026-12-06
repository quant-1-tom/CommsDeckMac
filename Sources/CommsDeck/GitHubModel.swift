//
//  GitHubModel.swift
//  CommsDeck
//
//  State for the GitHub screen: which repositories were added, the open repository's
//  status, history, branches and pull requests, and every action the owner can take
//  (stage, commit, switch branch, fetch, pull, push, open a pull request, clone).
//
//  Every git command runs in the background through `GitRepository`; this model only
//  shows what came back. Only the owner's clicks start an action, and nothing here is
//  reachable from an agent. The GitHub sign-in stays with `gh` (see `GitRunner`).
//
//  SEC-08: push (with its version bump), pull-request merge, branch delete and fetch run
//  through `ActionPolicyBroker.run` as the owner, under a human `ActionApproval` made at
//  the click from what the screen showed. If the diff or destination changed since, the
//  grant was revoked (switching or removing the repository) or it expired, git is not run.
//

import AppKit
import CommsDeckCore
import Foundation

/// A message shown above the repository: a failure, or the result of an action.
struct GitNotice: Equatable {
    let text: String
    let isError: Bool
    var url: URL? = nil
}

/// UX-03: an owner Git action that runs only after the approval inspector.
enum OwnerGitAction: Equatable {
    case push, fetch
    case deleteBranch(String, force: Bool)
    case merge(Int)
}

/// UX-03: the action waiting in the approval inspector. No `ActionApproval` exists while
/// it waits; one is made only by `GitHubModel.approvePendingAction()`.
struct PendingOwnerApproval: Identifiable {
    let id = UUID()
    let action: OwnerGitAction
    var inspection: OwnerApprovalInspection
    /// SEC-12: what leaves this Mac, shown in the inspector. Nil when nothing is sent.
    let disclosure: OutboundDisclosure?
}

/// A sheet the screen can show.
enum GitSheet: String, Identifiable {
    case newBranch, clone, pullRequest
    var id: String { rawValue }
}

/// UI-07: wording for review facts the screen may not have. Missing data is the word Unknown;
/// nothing here guesses an agent, a check result, or a clean conflict state.
enum ReviewFact {
    static let unknown = "Unknown"

    static func isFullOID(_ text: String) -> Bool {
        (text.count == 40 || text.count == 64) && text.allSatisfy(\.isHexDigit)
    }

    /// A short form of a commit git reported, or Unknown.
    static func commit(_ oid: String?) -> String {
        guard let oid, isFullOID(oid) else { return unknown }
        return String(oid.prefix(12))
    }

    /// The existing check summary, with "unavailable" shown as Unknown.
    static func checks(_ checks: PullRequestReview.Checks) -> String {
        checks == .unknown ? unknown : checks.rawValue
    }

    /// A conflict git reports in `status`, or nil when git reports none (which is not proof of clean).
    static func conflict(in status: GitStatus) -> String? {
        let count = status.changes.filter(\.isConflicted).count
        guard count > 0 else { return nil }
        return "\(count) conflicted file\(count == 1 ? "" : "s") in this checkout"
    }

    /// No agent or patch attribution is recorded for git changes, so it is always Unknown.
    static let agent = unknown
}

/// Runs `work` on a background queue and hands back its result.
private func inBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(returning: Result { try work() })
        }
    }
}

@MainActor
final class GitHubModel: ObservableObject {

    enum Tab: String, CaseIterable, Identifiable {
        case changes = "Changes"
        case history = "History"
        case branches = "Branches"
        case pullRequests = "PRs"

        var id: String { rawValue }
    }

    /// What the main button does next, like GitHub Desktop's.
    enum SyncAction: Equatable {
        case none, publish, pull(Int), push(Int), fetch
    }

    // MARK: Repositories

    @Published private(set) var list: RepositoryList
    @Published var tab: Tab = .changes {
        didSet { if tab != oldValue { loadTab() } }
    }

    // MARK: Open repository

    @Published private(set) var status: GitStatus?
    @Published private(set) var remotes: [String] = []
    @Published private(set) var remoteURL: String?
    @Published private(set) var branches: [GitBranch] = []

    /// The version in the open repository's `VERSION` file, if it has one.
    @Published private(set) var repositoryVersion: String?
    /// What the next push does to the version. Set by the owner here, or by an agent's reply tag.
    @Published private(set) var releaseKind: VersionChange = .fix

    // Changes
    @Published private(set) var selectedChangePath: String?
    @Published private(set) var diff: ParsedDiff?
    @Published var summary = ""
    @Published var details = ""
    @Published var pendingDiscard: [GitChange]?

    // History
    @Published private(set) var commits: [GitCommit] = []
    @Published private(set) var activity: [String: Int] = [:]
    @Published private(set) var selectedCommitHash: String?
    @Published private(set) var commitMessage = ""
    @Published private(set) var commitFiles: [GitCommitFile] = []
    @Published private(set) var selectedCommitFile: String?
    @Published private(set) var commitDiff: ParsedDiff?

    // Branches
    @Published var selectedBranchID: String?

    // Pull requests
    @Published private(set) var pullRequests: [PullRequestReview] = []
    @Published private(set) var pullRequestsError: String?
    @Published private(set) var pullRequestViewerError: String?
    @Published private(set) var isLoadingPullRequests = false
    @Published var selectedPullRequest: Int?
    /// UI-07: the commit each pull request's base branch points at in this clone's remote-tracking
    /// ref, by PR number. Only what git already has locally; nothing is fetched, and a missing
    /// entry is shown as Unknown.
    @Published private(set) var pullRequestBaseOIDs: [Int: String] = [:]
    private var pullRequestViewer: String?
    private var pullRequestsRemote: GitHubRemote?
    private var pullRequestsLoadID = UUID()

    // Clone list
    @Published private(set) var myRepositories: [RemoteRepository] = []
    @Published private(set) var myRepositoriesError: String?
    @Published private(set) var isLoadingMyRepositories = false

    /// UX-03: the owner Git action shown in the approval inspector, if any.
    @Published private(set) var pendingApproval: PendingOwnerApproval?

    // Feedback
    /// The running action's label (empty for quick ones), or `nil` when idle.
    @Published private(set) var busy: String?
    @Published var notice: GitNotice?
    @Published var sheet: GitSheet? {
        didSet { if sheet != nil && sheet != oldValue { resetDrafts() } }
    }

    // Text typed into the sheets. Kept here because views in this app hold no state of their own.
    @Published var draftBranchName = ""
    @Published var draftPullRequestTitle = ""
    @Published var draftPullRequestBody = ""
    @Published var draftCloneInput = ""
    @Published var draftCloneFilter = ""
    @Published var draftCloneParent = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/GitHub", isDirectory: true)

    private func resetDrafts() {
        draftBranchName = ""
        draftPullRequestTitle = suggestedPullRequestTitle
        draftPullRequestBody = ""
        draftCloneInput = ""
        draftCloneFilter = ""
    }

    private let store: RepositoryStore
    private let versionStore: VersionChangeStore
    private let runner: GitRunner
    private var pollTask: Task<Void, Never>?
    private var lastHead: String?
    private var lastBranch: String?
    /// The broker the owner's gated Git actions run through.
    private let broker = ActionPolicyBroker.shared
    /// Grant IDs of approvals made from clicks on the open repository, revoked when it changes.
    private var ownerGrantIDs: [String] = []

    init(root: URL, runner: GitRunner = GitRunner()) {
        store = RepositoryStore(root: root)
        versionStore = VersionChangeStore(root: root)
        self.runner = runner
        list = store.load()
        releaseKind = versionStore.load()
    }

    // MARK: - Derived

    var repository: GitRepository? {
        list.selected.map { GitRepository(root: URL(fileURLWithPath: $0, isDirectory: true), runner: runner) }
    }

    var repositoryName: String {
        list.selected.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "No repository"
    }

    func name(of path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    var githubRemote: GitHubRemote? {
        remoteURL.flatMap(GitHubRemote.parse)
    }

    /// SEC-12: the configured remote as the disclosures name it (no credentials).
    var disclosureRemote: String {
        OutboundDisclosure.remoteLabel(remoteURL)
    }

    /// SEC-12: the release tag a push or publish will create, matching `sync()`'s `willRelease`.
    var pendingReleaseTag: String? {
        guard repositoryVersion != nil, githubRemote != nil, let next = nextVersion else { return nil }
        return "v\(next)"
    }

    /// SEC-12: what the sync button sends off this Mac, or nil when it sends nothing (fetch, pull).
    var syncOutbound: OutboundDisclosure? {
        switch syncAction {
        case .push(let count):
            return .github(.push(commits: count), remote: disclosureRemote, releaseTag: pendingReleaseTag)
        case .publish:
            return .github(.publish(branch: currentBranchName), remote: disclosureRemote, releaseTag: pendingReleaseTag)
        default:
            return nil
        }
    }

    var currentBranchName: String {
        if let branch = status?.branch { return branch }
        return status?.isDetached == true ? "Detached HEAD" : "No branch"
    }

    var localBranches: [GitBranch] {
        branches.filter { !$0.isRemote }
    }

    /// Remote branches that have no local branch of the same name yet.
    var remoteOnlyBranches: [GitBranch] {
        let local = Set(localBranches.map(\.name))
        return branches.filter { $0.isRemote && !local.contains($0.localName) }
    }

    var selectedBranch: GitBranch? {
        branches.first { $0.id == selectedBranchID }
    }

    var selectedChange: GitChange? {
        status?.changes.first { $0.path == selectedChangePath }
    }

    var selectedCommit: GitCommit? {
        commits.first { $0.hash == selectedCommitHash }
    }

    var syncAction: SyncAction {
        guard let status, !remotes.isEmpty, !status.isDetached else { return .none }
        if status.upstream == nil { return .publish }
        if status.behind > 0 { return .pull(status.behind) }
        if status.ahead > 0 { return .push(status.ahead) }
        return .fetch
    }

    var isWorking: Bool { busy != nil }

    /// The version the next push will give, or `nil` without a `VERSION` file.
    var nextVersion: String? {
        repositoryVersion.flatMap { releaseKind.bumped($0) }
    }

    func setReleaseKind(_ kind: VersionChange) {
        guard kind != releaseKind else { return }
        releaseKind = kind
        try? versionStore.save(kind)
        revalidatePendingApproval()
    }

    var canCommit: Bool {
        guard let status else { return false }
        return status.stagedCount > 0 && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isWorking
    }

    /// The last commit's subject, offered as the title of a new pull request.
    var suggestedPullRequestTitle: String {
        commits.first?.subject ?? ""
    }

    // MARK: - Lifecycle

    /// Watches the open repository so the screen and the sidebar change count stay current.
    func start() {
        guard pollTask == nil else { return }
        refreshAll()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if !self.isWorking { await self.loadStatus() }
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refreshAll() {
        Task {
            await loadStatus()
            await loadBranches()
            loadTab()
        }
    }

    private func loadTab() {
        switch tab {
        case .changes: break
        case .history: Task { await loadHistory() }
        case .branches: Task { await loadBranches() }
        case .pullRequests: Task { await loadPullRequests() }
        }
    }

    private func describe(_ error: Error) -> String {
        if error is ActionGateDenied {
            return "Not run: the repository changed since you clicked, or the approval ended. Review it and try again."
        }
        return (error as? GitError)?.message ?? error.localizedDescription
    }

    // MARK: - Approval inspector (UX-03)

    /// The owner Git action as the screen's state stands now. Nil when it no longer applies.
    func liveIntent(for action: OwnerGitAction) -> OwnerGitIntent? {
        guard let repo = repository else { return nil }
        switch action {
        case .push:
            guard let status, let branch = status.branch, !status.isDetached, !remotes.isEmpty else { return nil }
            return .push(root: repo.root, branch: branch, headOID: status.headOID, upstream: status.upstream,
                         remoteURL: remoteURL, version: repositoryVersion, kind: releaseKind)
        case .fetch:
            guard !remotes.isEmpty else { return nil }
            return .fetch(root: repo.root, remotes: remotes, remoteURL: remoteURL)
        case .deleteBranch(let name, let force):
            guard let branch = localBranches.first(where: { $0.name == name }), !branch.isCurrent else { return nil }
            return .deleteBranch(root: repo.root, name: name, tip: branch.shortHash, force: force)
        case .merge(let number):
            guard let remote = pullRequestsRemote, githubRemote == remote,
                  let review = pullRequests.first(where: { $0.id == number }) else { return nil }
            return .mergePullRequest(review, in: remote)
        }
    }

    /// Opens the inspector for `action`. Nothing is approved and nothing runs here.
    func requestApproval(_ action: OwnerGitAction) {
        guard busy == nil, pendingApproval == nil, let intent = liveIntent(for: action) else { return }
        let summary: String
        var risk: OwnerApprovalInspection.Risk? = nil
        var disclosure: OutboundDisclosure? = nil
        switch action {
        case .push:
            let target = status?.upstream ?? "\(remotes.first ?? "origin")/\(currentBranchName)"
            let bump = nextVersion.map { " and release version \($0)" } ?? ""
            summary = status?.upstream == nil ? "Publish \(currentBranchName) to \(target)\(bump)"
                                              : "Push \(currentBranchName) to \(target)\(bump)"
            disclosure = syncOutbound
        case .fetch:
            summary = "Fetch from \(disclosureRemote)"
        case .deleteBranch(let name, let force):
            summary = force ? "Force-delete the branch \(name). It has commits that are not in any other branch."
                            : "Delete the branch \(name) from this Mac"
            if force { risk = .high }
        case .merge(let number):
            let review = pullRequests.first { $0.id == number }
            summary = "Merge #\(number) “\(review?.request.title ?? "")” into \(review?.request.baseRef ?? "") on GitHub"
            if let review {
                disclosure = .github(.merge(number: review.request.number, base: review.request.baseRef), remote: disclosureRemote)
            }
        }
        pendingApproval = PendingOwnerApproval(
            action: action, inspection: OwnerApprovalInspection(intent: intent, summary: summary, risk: risk),
            disclosure: disclosure)
    }

    /// Deny or Cancel: closes the inspector. No approval was made and nothing runs.
    func denyPendingAction() {
        guard var pending = pendingApproval else { return }
        pending.inspection.deny()
        pendingApproval = nil
    }

    /// Approve: makes the human approval for exactly the shown intent and runs it, but only
    /// if the live intent still matches. A changed action is dropped and not run.
    func approvePendingAction() {
        guard var pending = pendingApproval else { return }
        pendingApproval = nil
        guard busy == nil, let approval = pending.inspection.approve(live: liveIntent(for: pending.action)) else {
            if case .invalidated(let reason) = pending.inspection.state {
                notice = GitNotice(text: "Not run: \(reason) Review it and try again.", isError: true)
            }
            return
        }
        ownerGrantIDs.append(approval.grantID)
        switch pending.action {
        case .push: runPush(approval: approval)
        case .fetch: runFetch(approval: approval)
        case .deleteBranch(let name, let force): runDeleteBranch(name, force: force, approval: approval)
        case .merge(let number):
            if let review = pullRequests.first(where: { $0.id == number }) {
                performPullRequestAction(.merge, on: review, approval: approval)
            }
        }
    }

    /// Drops the pending inspection if the action it shows changed while it was open.
    func revalidatePendingApproval() {
        guard var pending = pendingApproval else { return }
        if !pending.inspection.observe(live: liveIntent(for: pending.action)) {
            pendingApproval = nil
            if case .invalidated(let reason) = pending.inspection.state {
                notice = GitNotice(text: "Approval dropped: \(reason) Nothing was run.", isError: true)
            }
        }
    }

    /// Revokes every approval made on the repository that was open.
    private func revokeOwnerGrants() {
        for id in ownerGrantIDs { broker.revoke(grantID: id) }
        ownerGrantIDs = []
    }

    // MARK: - Loading

    private struct Snapshot: Sendable {
        let status: GitStatus
        let remotes: [String]
        let remoteURL: String?
        let version: String?
    }

    private func loadStatus() async {
        guard let repo = repository else {
            status = nil
            return
        }
        let path = repo.root.path
        let result = await inBackground {
            Snapshot(status: try repo.status(), remotes: try repo.remotes(), remoteURL: repo.remoteURL(), version: VersionChange.version(in: repo.root))
        }
        guard list.selected == path else { return }
        switch result {
        case .failure(let error):
            status = nil
            let text = "Could not read this repository. \(describe(error))"
            if notice?.text != text { notice = GitNotice(text: text, isError: true) }
        case .success(let snapshot):
            let moved = snapshot.status.headOID != lastHead || snapshot.status.branch != lastBranch
            lastHead = snapshot.status.headOID
            lastBranch = snapshot.status.branch
            if status != snapshot.status { status = snapshot.status }
            remotes = snapshot.remotes
            remoteURL = snapshot.remoteURL
            repositoryVersion = snapshot.version
            if let selected = selectedChangePath, !snapshot.status.changes.contains(where: { $0.path == selected }) {
                selectedChangePath = nil
            }
            if selectedChangePath == nil { selectedChangePath = snapshot.status.changes.first?.path }
            loadDiff()
            if moved {
                await loadBranches()
                if tab == .history { await loadHistory() }
            }
            revalidatePendingApproval()
        }
    }

    private func loadDiff() {
        guard let repo = repository, let change = selectedChange, let status else {
            diff = nil
            return
        }
        let path = repo.root.path
        let hasCommits = status.hasCommits
        Task {
            let result = await inBackground { try repo.diff(for: change, hasCommits: hasCommits) }
            guard list.selected == path, selectedChangePath == change.path else { return }
            switch result {
            case .success(let parsed): if diff != parsed { diff = parsed }
            case .failure(let error):
                diff = nil
                notice = GitNotice(text: describe(error), isError: true)
            }
        }
    }

    private func loadBranches() async {
        guard let repo = repository else {
            branches = []
            return
        }
        let path = repo.root.path
        let result = await inBackground { try repo.branches() }
        guard list.selected == path else { return }
        if case .success(let loaded) = result, loaded != branches { branches = loaded }
        revalidatePendingApproval()
    }

    private func loadHistory() async {
        guard let repo = repository else { return }
        let path = repo.root.path
        let result = await inBackground { (try repo.log(), try repo.activity()) }
        guard list.selected == path else { return }
        switch result {
        case .failure(let error):
            notice = GitNotice(text: describe(error), isError: true)
        case .success(let loaded):
            commits = loaded.0
            activity = loaded.1
            if selectedCommit == nil { selectCommit(loaded.0.first?.hash) }
        }
    }

    private func loadPullRequests() async {
        guard let repo = repository else { return }
        let loadID = UUID()
        pullRequestsLoadID = loadID
        guard let remote = githubRemote else {
            pullRequests = []
            pullRequestsError = "This repository does not have a GitHub remote."
            pullRequestViewerError = nil
            pullRequestsRemote = nil
            isLoadingPullRequests = false
            return
        }
        let path = repo.root.path
        let remoteName = remotes.contains("origin") ? "origin" : remotes.first
        isLoadingPullRequests = true
        let result = await inBackground {
            let reviews = try repo.pullRequestReviews(in: remote)
            let viewer = reviews.isEmpty ? nil : Result { try repo.pullRequestViewer() }
            var bases: [Int: String] = [:]
            for review in reviews {
                bases[review.id] = GitHubModel.localBaseOID(of: review.request.baseRef, remote: remoteName, in: repo)
            }
            return (reviews, viewer, bases)
        }
        guard pullRequestsLoadID == loadID, list.selected == path else { return }
        isLoadingPullRequests = false
        guard githubRemote == remote else {
            await loadPullRequests()
            return
        }
        pullRequestViewer = nil
        pullRequestViewerError = nil
        switch result {
        case .failure(let error):
            pullRequests = []
            pullRequestBaseOIDs = [:]
            pullRequestsError = describe(error)
            pullRequestsRemote = nil
        case .success(let (loaded, viewer, bases)):
            pullRequests = loaded
            pullRequestBaseOIDs = bases
            pullRequestsRemote = remote
            pullRequestsError = nil
            switch viewer {
            case .success(let login): pullRequestViewer = login
            case .failure(let error): pullRequestViewerError = describe(error)
            case nil: break
            }
            if selectedPullRequest == nil || !loaded.contains(where: { $0.id == selectedPullRequest }) {
                selectedPullRequest = loaded.first?.id
            }
        }
        revalidatePendingApproval()
    }

    // MARK: - Selection

    func selectChange(_ path: String?) {
        selectedChangePath = path
        diff = nil
        loadDiff()
    }

    func selectCommit(_ hash: String?) {
        selectedCommitHash = hash
        commitFiles = []
        selectedCommitFile = nil
        commitDiff = nil
        commitMessage = ""
        guard let repo = repository, let commit = selectedCommit else { return }
        let path = repo.root.path
        Task {
            let result = await inBackground { (try repo.files(in: commit), try repo.message(of: commit)) }
            guard list.selected == path, selectedCommitHash == commit.hash else { return }
            switch result {
            case .failure(let error):
                notice = GitNotice(text: describe(error), isError: true)
            case .success(let loaded):
                commitFiles = loaded.0
                commitMessage = loaded.1
                selectCommitFile(loaded.0.first?.path)
            }
        }
    }

    func selectCommitFile(_ filePath: String?) {
        selectedCommitFile = filePath
        commitDiff = nil
        guard let repo = repository, let commit = selectedCommit, let filePath else { return }
        let path = repo.root.path
        Task {
            let result = await inBackground { try repo.diff(in: commit, path: filePath) }
            guard list.selected == path, selectedCommitHash == commit.hash, selectedCommitFile == filePath else { return }
            if case .success(let parsed) = result { commitDiff = parsed }
        }
    }

    // MARK: - Running an action

    /// Runs `work` in the background, shows `label` while it runs, reports a failure, and refreshes.
    private func perform<T: Sendable>(
        _ label: String,
        success: String? = nil,
        handleFailure: ((Error) -> Bool)? = nil,
        then: @escaping @MainActor (T) -> Void = { _ in },
        _ work: @escaping @Sendable (GitRepository) throws -> T
    ) {
        guard let repo = repository, busy == nil else { return }
        busy = label
        notice = nil
        let path = repo.root.path
        Task {
            let result = await inBackground { try work(repo) }
            busy = nil
            guard list.selected == path else { return }
            switch result {
            case .failure(let error):
                if handleFailure?(error) != true {
                    notice = GitNotice(text: describe(error), isError: true)
                }
            case .success(let value):
                if let success { notice = GitNotice(text: success, isError: false) }
                then(value)
            }
            await loadStatus()
            await loadBranches()
            switch tab {
            case .history: await loadHistory()
            case .pullRequests: await loadPullRequests()
            default: break
            }
        }
    }

    // MARK: - Changes

    func toggleStaged(_ change: GitChange) {
        let hasCommits = status?.hasCommits ?? false
        let paths = change.paths
        if change.isFullyStaged {
            perform("") { try $0.unstage(paths, hasCommits: hasCommits) }
        } else {
            perform("") { try $0.stage(paths) }
        }
    }

    func setAllStaged(_ staged: Bool) {
        guard let status else { return }
        let hasCommits = status.hasCommits
        if staged {
            let paths = status.changes.flatMap(\.paths)
            perform("") { try $0.stage(paths) }
        } else {
            let paths = status.changes.filter(\.isStaged).flatMap(\.paths)
            perform("") { try $0.unstage(paths, hasCommits: hasCommits) }
        }
    }

    func requestDiscard(_ changes: [GitChange]) {
        pendingDiscard = changes
    }

    func confirmDiscard() {
        guard let changes = pendingDiscard else { return }
        pendingDiscard = nil
        perform("Discarding changes…") { repo in
            for change in changes { try repo.discard(change) }
        }
    }

    func commit() {
        guard canCommit else { return }
        let title = summary
        let body = details
        perform("Committing…", then: { [weak self] _ in
            self?.summary = ""
            self?.details = ""
        }) { try $0.commit(summary: title, description: body) }
    }

    func undoLastCommit() {
        perform("Undoing the commit…", success: "The commit was undone. Its changes are staged again.") { try $0.undoLastCommit() }
    }

    // MARK: - Branches

    func switchBranch(_ branch: GitBranch) {
        guard !branch.isCurrent else { return }
        perform("Switching to \(branch.name)…") { try $0.switchBranch(branch) }
    }

    func createBranch(_ name: String) {
        perform("Creating the branch…", success: "Created and switched to \(name).") { try $0.createBranch(name) }
    }

    /// Opens the inspector for deleting `name`. Runs only after Approve.
    func requestDeleteBranch(_ name: String, force: Bool = false) {
        requestApproval(.deleteBranch(name, force: force))
    }

    private func runDeleteBranch(_ name: String, force: Bool, approval: ActionApproval) {
        guard busy == nil else { return }
        let broker = self.broker
        perform(
            "Deleting \(name)…",
            success: "Deleted the branch \(name).",
            handleFailure: { [weak self] error in
                guard !force, (error as? GitError)?.message.contains("not fully merged") == true else { return false }
                Task { @MainActor in self?.requestDeleteBranch(name, force: true) }
                return true
            }
        ) { try $0.deleteBranch(name, force: force, approval: approval, broker: broker) }
    }

    // MARK: - Syncing

    /// The sync button. Fetch, push and publish open the approval inspector; pull runs.
    func sync() {
        guard status?.branch != nil, repository != nil, busy == nil else { return }
        switch syncAction {
        case .none:
            return
        case .fetch:
            requestApproval(.fetch)
        case .pull:
            perform("Pulling…", success: "Pulled the latest commits.") { try $0.pull() }
        case .push, .publish:
            requestApproval(.push)
        }
    }

    private func runFetch(approval: ActionApproval) {
        let broker = self.broker
        perform("Fetching…", success: "Up to date with the remote.") { try $0.fetch(approval: approval, broker: broker) }
    }

    /// Pushes (or publishes) under the inspector's approval of this HEAD, remote and version bump.
    private func runPush(approval: ActionApproval) {
        guard let branch = status?.branch, busy == nil else { return }
        let hasUpstream = status?.upstream != nil
        let broker = self.broker
        let kind = releaseKind
        let willRelease = repositoryVersion != nil && githubRemote != nil
        let busyLabel: String
        if willRelease {
            busyLabel = hasUpstream ? "Pushing and releasing…" : "Publishing and releasing…"
        } else {
            busyLabel = hasUpstream ? "Pushing…" : "Publishing…"
        }
        struct PushResult: Sendable {
            let version: String?
            let releaseURL: URL?
            let releaseError: String?
        }
        perform(busyLabel, then: { [weak self] (result: PushResult) in
            if let version = result.version, let releaseError = result.releaseError {
                self?.notice = GitNotice(
                    text: "Pushed version \(version), but the GitHub release failed: \(releaseError)",
                    isError: true
                )
            } else if let version = result.version, let url = result.releaseURL {
                self?.notice = GitNotice(text: "Pushed and released version \(version).", isError: false, url: url)
            } else if let version = result.version {
                self?.notice = GitNotice(text: "Pushed version \(version).", isError: false)
            } else {
                let done = hasUpstream ? "Pushed." : "Published \(branch) to GitHub."
                self?.notice = GitNotice(text: done, isError: false)
            }
        }) { repo in
            // The version is raised and committed first, so the push sends it too.
            let version = try repo.push(branch: branch, hasUpstream: hasUpstream, bumping: kind,
                                        approval: approval, broker: broker)
            guard let version else {
                return PushResult(version: nil, releaseURL: nil, releaseError: nil)
            }
            do {
                let url = try repo.publishRelease(version: version, branch: branch)
                return PushResult(version: version, releaseURL: url, releaseError: nil)
            } catch {
                let message = (error as? GitError)?.message ?? error.localizedDescription
                return PushResult(version: version, releaseURL: nil, releaseError: message)
            }
        }
    }

    // MARK: - Pull requests

    func reloadPullRequests() {
        Task { await loadPullRequests() }
    }

    func canReview(_ action: PullRequestAction, _ review: PullRequestReview) -> Bool {
        !isWorking && !isLoadingPullRequests && githubRemote == pullRequestsRemote &&
            review.allows(action, viewer: pullRequestViewer)
    }

    // MARK: - Review facts (UI-07)

    /// The full commit `refs/remotes/<remote>/<baseRef>` already points at in this clone, or nil.
    /// Reads local refs only, so it can be behind GitHub; it never fetches.
    nonisolated static func localBaseOID(of baseRef: String, remote: String?, in repo: GitRepository) -> String? {
        guard let remote, GitBranch.isPlausibleName(remote), GitBranch.isPlausibleName(baseRef) else { return nil }
        let output = repo.runner.run(
            ["rev-parse", "--verify", "--quiet", "refs/remotes/\(remote)/\(baseRef)^{commit}"], in: repo.root, timeout: 10
        )
        let oid = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard output.status == 0, !output.timedOut, ReviewFact.isFullOID(oid) else { return nil }
        return oid
    }

    /// What git already reports about conflicts for `review`: only the working tree's unmerged files,
    /// and only while the PR's head branch is checked out. Anything else is Unknown, never "clean".
    func pullRequestConflict(_ review: PullRequestReview) -> String {
        guard let status, status.branch == review.request.headRef else { return ReviewFact.unknown }
        return ReviewFact.conflict(in: status) ?? ReviewFact.unknown
    }

    /// Where the selected change sits in the list, for "2 of 5" and previous/next.
    var selectedChangePosition: (index: Int, count: Int)? {
        guard let changes = status?.changes, let path = selectedChangePath,
              let index = changes.firstIndex(where: { $0.path == path }) else { return nil }
        return (index, changes.count)
    }

    /// Moves the selection `step` files up or down the Changes list, stopping at either end.
    func selectAdjacentChange(_ step: Int) {
        guard let changes = status?.changes, !changes.isEmpty else { return }
        let current = selectedChangePosition?.index ?? (step > 0 ? -1 : changes.count)
        let next = current + step
        guard changes.indices.contains(next) else { return }
        selectChange(changes[next].path)
    }

    /// Opens the inspector for merging `review`. Runs only after Approve.
    func requestMerge(_ review: PullRequestReview) {
        guard canReview(.merge, review) else { return }
        requestApproval(.merge(review.id))
    }

    /// Ready and Approve run at once. Merge runs only with the inspector's `approval`.
    func performPullRequestAction(_ action: PullRequestAction, on review: PullRequestReview,
                                  approval: ActionApproval? = nil) {
        guard canReview(action, review), pullRequests.contains(review),
              let repo = repository, let remote = pullRequestsRemote else { return }
        if action == .merge && approval == nil { return }
        let success: String
        switch action {
        case .ready:
            busy = "Marking #\(review.id) ready…"
            success = "Marked #\(review.id) ready for review."
        case .approve:
            busy = "Approving #\(review.id)…"
            success = "Approved #\(review.id)."
        case .merge:
            busy = "Merging #\(review.id)…"
            success = "GitHub accepted the merge request for #\(review.id)."
        }
        notice = nil
        let path = repo.root.path
        // A merge runs only under the owner's approval of this PR head and base, from the inspector.
        let approval = action == .merge ? approval : nil
        let broker = self.broker
        Task {
            defer { busy = nil }
            let result = await inBackground {
                if let approval {
                    try repo.mergePullRequest(review, in: remote, approval: approval, broker: broker)
                } else {
                    try repo.performPullRequestAction(action, on: review, in: remote)
                }
            }
            guard list.selected == path, githubRemote == remote else { return }
            switch result {
            case .success:
                notice = GitNotice(text: success, isError: false)
            case .failure(let error):
                notice = GitNotice(text: describe(error), isError: true)
            }
            await loadPullRequests()
        }
    }

    func createPullRequest(title: String, body: String) {
        perform("Opening the pull request…", then: { [weak self] address in
            let url = URL(string: address).flatMap { $0.scheme == "https" ? $0 : nil }
            self?.notice = GitNotice(text: "Opened a pull request.", isError: false, url: url)
        }) { try $0.createPullRequest(title: title, body: body) }
    }

    func checkOutPullRequest(_ number: Int) {
        guard let remote = pullRequestsRemote, githubRemote == remote else { return }
        perform("Checking out #\(number)…", success: "Checked out pull request #\(number).") {
            try $0.checkOutPullRequest(number, in: remote)
        }
    }

    // MARK: - Repositories

    func select(_ path: String) {
        guard path != list.selected else { return }
        list.select(path)
        store.save(list)
        resetRepositoryState()
        refreshAll()
    }

    func removeSelected() {
        guard let path = list.selected else { return }
        list.remove(path)
        store.save(list)
        resetRepositoryState()
        refreshAll()
    }

    private func resetRepositoryState() {
        revokeOwnerGrants()
        status = nil; remotes = []; remoteURL = nil; branches = []
        selectedChangePath = nil; diff = nil
        commits = []; activity = [:]; selectedCommitHash = nil; commitFiles = []; commitDiff = nil; commitMessage = ""
        pullRequests = []; pullRequestsError = nil; selectedPullRequest = nil; pullRequestBaseOIDs = [:]
        pullRequestViewer = nil; pullRequestViewerError = nil; pendingApproval = nil
        pullRequestsRemote = nil; isLoadingPullRequests = false; pullRequestsLoadID = UUID()
        selectedBranchID = nil
        summary = ""; details = ""
        notice = nil
        lastHead = nil; lastBranch = nil
    }

    /// Asks for a folder and adds the repository in it.
    func chooseRepositoryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Repository"
        panel.message = "Choose a folder that is a Git repository."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addRepository(at: url)
    }

    func addRepository(at folder: URL) {
        let runner = self.runner
        Task {
            let result = await inBackground { try GitRepository.locate(folder, runner: runner) }
            switch result {
            case .failure(let error):
                notice = GitNotice(text: describe(error), isError: true)
            case .success(let repo):
                list.add(repo.root.path)
                store.save(list)
                resetRepositoryState()
                refreshAll()
            }
        }
    }

    // MARK: - Cloning

    func loadMyRepositories() {
        guard !isLoadingMyRepositories else { return }
        isLoadingMyRepositories = true
        let runner = self.runner
        Task {
            let result = await inBackground { try GitRepository.myRepositories(runner: runner) }
            isLoadingMyRepositories = false
            switch result {
            case .failure(let error):
                myRepositories = []
                myRepositoriesError = describe(error)
            case .success(let loaded):
                myRepositories = loaded
                myRepositoriesError = nil
            }
        }
    }

    /// Clones `input` (an `owner/name` or an https address) into `parent` and opens it.
    func clone(_ input: String, into parent: URL) {
        guard busy == nil else { return }
        guard let address = GitClone.address(from: input) else {
            notice = GitNotice(text: "Enter a repository as owner/name or as an https:// address.", isError: true)
            return
        }
        busy = "Cloning \(GitClone.folderName(for: address))…"
        notice = nil
        let runner = self.runner
        Task {
            let result = await inBackground {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                return try GitClone.clone(address: address, into: parent, runner: runner)
            }
            busy = nil
            switch result {
            case .failure(let error):
                notice = GitNotice(text: describe(error), isError: true)
            case .success(let folder):
                list.add(folder.path)
                store.save(list)
                resetRepositoryState()
                notice = GitNotice(text: "Cloned to \(folder.path).", isError: false)
                refreshAll()
            }
        }
    }

    // MARK: - Opening things

    func openOnGitHub() {
        if let remote = githubRemote { NSWorkspace.shared.open(remote.webURL) }
    }

    func open(_ url: URL) {
        guard url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }

    func showInFinder(_ change: GitChange) {
        guard let repo = repository else { return }
        NSWorkspace.shared.activateFileViewerSelecting([repo.root.appendingPathComponent(change.path)])
    }

    func copyPath(_ change: GitChange) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(change.path, forType: .string)
    }
}

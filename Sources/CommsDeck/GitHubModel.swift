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

import AppKit
import CommsDeckCore
import Foundation

/// A message shown above the repository: a failure, or the result of an action.
struct GitNotice: Equatable {
    let text: String
    let isError: Bool
    var url: URL? = nil
}

/// A sheet the screen can show.
enum GitSheet: String, Identifiable {
    case newBranch, clone, pullRequest
    var id: String { rawValue }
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
    @Published var pendingDeleteBranch: GitBranch?
    @Published var pendingForceDelete: String?

    // Pull requests
    @Published private(set) var pullRequests: [PullRequestReview] = []
    @Published private(set) var pullRequestsError: String?
    @Published private(set) var pullRequestViewerError: String?
    @Published private(set) var isLoadingPullRequests = false
    @Published var selectedPullRequest: Int?
    @Published var pendingMerge: PullRequestReview?
    private var pullRequestViewer: String?
    private var pullRequestsRemote: GitHubRemote?
    private var pullRequestsLoadID = UUID()

    // Clone list
    @Published private(set) var myRepositories: [RemoteRepository] = []
    @Published private(set) var myRepositoriesError: String?
    @Published private(set) var isLoadingMyRepositories = false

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
        (error as? GitError)?.message ?? error.localizedDescription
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
        isLoadingPullRequests = true
        let result = await inBackground {
            let reviews = try repo.pullRequestReviews(in: remote)
            let viewer = reviews.isEmpty ? nil : Result { try repo.pullRequestViewer() }
            return (reviews, viewer)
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
            pullRequestsError = describe(error)
            pullRequestsRemote = nil
        case .success(let (loaded, viewer)):
            pullRequests = loaded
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

    func deleteBranch(_ name: String, force: Bool) {
        perform(
            "Deleting \(name)…",
            success: "Deleted the branch \(name).",
            handleFailure: { [weak self] error in
                guard !force, (error as? GitError)?.message.contains("not fully merged") == true else { return false }
                Task { @MainActor in self?.pendingForceDelete = name }
                return true
            }
        ) { try $0.deleteBranch(name, force: force) }
    }

    // MARK: - Syncing

    func sync() {
        guard let branch = status?.branch else { return }
        let hasUpstream = status?.upstream != nil
        switch syncAction {
        case .none:
            return
        case .fetch:
            perform("Fetching…", success: "Up to date with the remote.") { try $0.fetch() }
        case .pull:
            perform("Pulling…", success: "Pulled the latest commits.") { try $0.pull() }
        case .push, .publish:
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
                let version = try repo.bumpVersion(kind)
                try repo.push(branch: branch, hasUpstream: hasUpstream)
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
    }

    // MARK: - Pull requests

    func reloadPullRequests() {
        Task { await loadPullRequests() }
    }

    func canReview(_ action: PullRequestAction, _ review: PullRequestReview) -> Bool {
        !isWorking && !isLoadingPullRequests && githubRemote == pullRequestsRemote &&
            review.allows(action, viewer: pullRequestViewer)
    }

    func confirmMerge() {
        guard let review = pendingMerge else { return }
        pendingMerge = nil
        performPullRequestAction(.merge, on: review)
    }

    func performPullRequestAction(_ action: PullRequestAction, on review: PullRequestReview) {
        guard canReview(action, review), pullRequests.contains(review),
              let repo = repository, let remote = pullRequestsRemote else { return }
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
        Task {
            defer { busy = nil }
            let result = await inBackground { try repo.performPullRequestAction(action, on: review, in: remote) }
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
        status = nil; remotes = []; remoteURL = nil; branches = []
        selectedChangePath = nil; diff = nil
        commits = []; activity = [:]; selectedCommitHash = nil; commitFiles = []; commitDiff = nil; commitMessage = ""
        pullRequests = []; pullRequestsError = nil; selectedPullRequest = nil
        pullRequestViewer = nil; pullRequestViewerError = nil; pendingMerge = nil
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

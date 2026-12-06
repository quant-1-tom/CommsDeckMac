//
//  GitHubBranchViews.swift
//  CommsDeck
//
//  The Branches and Pull Requests tabs of the GitHub screen, and the sheets for a new
//  branch, a new pull request and cloning a repository.
//

import AppKit
import CommsDeckCore
import SwiftUI

// MARK: - Branches

struct BranchesList: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Branches")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("New Branch…") { model.sheet = .newBranch }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider().overlay(DeckTheme.subtleBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    sectionTitle("On this Mac")
                    ForEach(model.localBranches) { branch in row(branch) }
                    if !model.remoteOnlyBranches.isEmpty {
                        sectionTitle("On GitHub only")
                        ForEach(model.remoteOnlyBranches) { branch in row(branch) }
                    }
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    private func row(_ branch: GitBranch) -> some View {
        HStack(spacing: 8) {
            Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : (branch.isRemote ? "cloud" : "arrow.triangle.branch"))
                .foregroundStyle(branch.isCurrent ? Color.green : Color.secondary)
                .frame(width: 16)
            Text(branch.name)
                .font(.subheadline.weight(branch.isCurrent ? .semibold : .regular))
                .lineLimit(1)
            Spacer(minLength: 4)
            if branch.ahead > 0 { Text("↑\(branch.ahead)").font(.caption2.monospacedDigit()).foregroundStyle(.orange) }
            if branch.behind > 0 { Text("↓\(branch.behind)").font(.caption2.monospacedDigit()).foregroundStyle(.blue) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(model.selectedBranchID == branch.id ? DeckTheme.brandPurple.opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedBranchID = branch.id }
        .contextMenu {
            if !branch.isCurrent {
                Button(branch.isRemote ? "Check Out" : "Switch to This Branch") { model.switchBranch(branch) }
            }
            if !branch.isRemote && !branch.isCurrent {
                Button("Delete…") { model.requestDeleteBranch(branch.name) }
            }
        }
    }
}

struct BranchDetail: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        if let branch = model.selectedBranch {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "arrow.triangle.branch")
                    Text(branch.name)
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                }
                if branch.isCurrent {
                    Label("This is the branch you are on.", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                }
                info("Last commit", branch.subject.isEmpty ? "—" : branch.subject)
                if let date = branch.date { info("When", date.formatted(date: .abbreviated, time: .shortened)) }
                info("Commit", branch.shortHash)
                if let upstream = branch.upstream {
                    info("Tracks", branch.isGone ? "\(upstream) (no longer on the remote)" : upstream)
                    if branch.ahead > 0 || branch.behind > 0 {
                        info("Compared with it", "\(branch.ahead) to push, \(branch.behind) to pull")
                    }
                } else if !branch.isRemote {
                    info("Tracks", "Nothing yet. Publish it to send it to GitHub.")
                }
                HStack {
                    if !branch.isCurrent {
                        Button(branch.isRemote ? "Check Out" : "Switch to This Branch") { model.switchBranch(branch) }
                            .buttonStyle(.borderedProminent)
                            .tint(DeckTheme.brandPurple)
                            .disabled(model.isWorking)
                    }
                    if !branch.isRemote && !branch.isCurrent {
                        Button("Delete…", role: .destructive) { model.requestDeleteBranch(branch.name) }
                            .disabled(model.isWorking)
                    }
                }
                Text("If you have unsaved changes that clash with the other branch, Git will refuse to switch and say which files. Commit or discard them first.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            Text("Select a branch to see its details.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func info(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
        }
    }
}

// MARK: - Pull requests

struct PullRequestsList: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Open pull requests")
                    .font(.caption.weight(.semibold))
                if model.isLoadingPullRequests { ProgressView().controlSize(.mini) }
                Spacer()
                Button {
                    model.reloadPullRequests()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .help("Reload")
                Button("Create…") { model.sheet = .pullRequest }
                    .controlSize(.small)
                    .disabled(model.githubRemote == nil || model.status?.branch == nil)
                    .help("Open a pull request for \(model.currentBranchName)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider().overlay(DeckTheme.subtleBorder)

            if let error = model.pullRequestsError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if model.pullRequests.isEmpty {
                Text(model.isLoadingPullRequests ? "Loading…" : "No open pull requests.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.pullRequests) { pullRequest in
                            row(pullRequest)
                        }
                    }
                }
            }
        }
    }

    private func row(_ review: PullRequestReview) -> some View {
        let pullRequest = review.request
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(pullRequest.title)
                    .font(.subheadline)
                    .lineLimit(1)
                if pullRequest.isDraft {
                    Text("Draft")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.gray.opacity(0.3)))
                }
            }
            Text("#\(pullRequest.number) · \(pullRequest.author.isEmpty ? ReviewFact.unknown : pullRequest.author) · \(pullRequest.headRef) → \(pullRequest.baseRef)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(ReviewFact.checks(review.checks) == ReviewFact.unknown ? "Checks: Unknown" : review.checks.rawValue)
                .font(.caption)
                .foregroundColor(review.checks == .failing ? .red : .secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(model.selectedPullRequest == pullRequest.number ? DeckTheme.brandPurple.opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedPullRequest = pullRequest.number }
    }
}

struct PullRequestDetail: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        Group {
            if let review = model.pullRequests.first(where: { $0.id == model.selectedPullRequest }) {
                detail(review)
            } else {
                // UI-07: separate empty states for nothing to review and nothing selected.
                Text(emptyText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // UX-03: Merge… opens the approval inspector (`ApprovalInspectorView`), which shows the
        // exact intent and, for SEC-12, the merge's outbound disclosure before any approval exists.
    }

    private var emptyText: String {
        if model.isLoadingPullRequests { return "Loading pull requests…" }
        if model.pullRequestsError != nil { return "Pull requests could not be read, so there is nothing to review." }
        if model.pullRequests.isEmpty { return "No open pull requests to review." }
        return "Select a pull request to read it."
    }

    /// UI-07: base commit, checks, conflict and agent, each the word Unknown when git or GitHub
    /// has not reported it.
    private func facts(_ review: PullRequestReview) -> some View {
        let base = model.pullRequestBaseOIDs[review.id]
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
            GridRow {
                Text("Base commit").foregroundStyle(.secondary)
                Text(ReviewFact.commit(base))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .help(base.map { "\(review.request.baseRef) in this clone is at \($0). It may be behind GitHub until you fetch." }
                          ?? "Git has no local copy of \(review.request.baseRef), so the base commit is unknown.")
            }
            GridRow {
                Text("Checks").foregroundStyle(.secondary)
                Text(ReviewFact.checks(review.checks))
                    .foregroundColor(review.checks == .failing ? .red : .primary)
            }
            GridRow {
                Text("Conflicts").foregroundStyle(.secondary)
                Text(model.pullRequestConflict(review))
            }
            GridRow {
                Text("Agent").foregroundStyle(.secondary)
                Text(ReviewFact.agent)
            }
        }
        .font(.caption)
    }

    private func detail(_ review: PullRequestReview) -> some View {
        let pullRequest = review.request
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(pullRequest.title) #\(pullRequest.number)")
                .font(.title3.weight(.semibold))
                .textSelection(.enabled)
            Text("\(pullRequest.author.isEmpty ? ReviewFact.unknown : pullRequest.author) wants to merge \(pullRequest.headRef) into \(pullRequest.baseRef)")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let updated = pullRequest.updated {
                Text("Updated \(updated.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            facts(review)
            HStack {
                Button("Open on GitHub") {
                    if let url = URL(string: pullRequest.url) { model.open(url) }
                }
                .buttonStyle(.borderedProminent)
                .tint(DeckTheme.brandPurple)
                Button("Check Out Branch") { model.checkOutPullRequest(pullRequest.number) }
                    .disabled(model.isWorking)
            }
            HStack {
                Button("Ready for Review") { model.performPullRequestAction(.ready, on: review) }
                    .disabled(!model.canReview(.ready, review))
                Button("Approve") { model.performPullRequestAction(.approve, on: review) }
                    .disabled(!model.canReview(.approve, review))
                Button("Merge…") { model.requestMerge(review) }
                    .disabled(!model.canReview(.merge, review))
            }
            // SEC-12: Ready and Approve act at once, so each one's own destination is shown beside them.
            if model.canReview(.ready, review) {
                OutboundDisclosureView(disclosure: OutboundDisclosure.github(.markReady(number: pullRequest.number), remote: model.disclosureRemote))
            }
            OutboundDisclosureView(disclosure: OutboundDisclosure.github(.approve(number: pullRequest.number), remote: model.disclosureRemote))
            if let error = model.pullRequestViewerError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Divider().overlay(DeckTheme.subtleBorder)
            ScrollView {
                Text(pullRequest.body.isEmpty ? "No description." : pullRequest.body)
                    .font(.callout)
                    .foregroundStyle(pullRequest.body.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Sheets

struct NewBranchSheet: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Branch")
                .font(.headline)
            TextField("Branch name", text: $model.draftBranchName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(create)
            Text("It starts from \(model.currentBranchName), and you switch to it. Use dashes instead of spaces.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.sheet = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Create Branch", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!GitBranch.isPlausibleName(model.draftBranchName))
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func create() {
        guard GitBranch.isPlausibleName(model.draftBranchName) else { return }
        let trimmed = model.draftBranchName.trimmingCharacters(in: .whitespaces)
        model.sheet = nil
        model.createBranch(trimmed)
    }
}

struct PullRequestSheet: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Pull Request")
                .font(.headline)
            Text("Open a pull request for \(model.currentBranchName).")
                .font(.callout)
                .foregroundStyle(.secondary)
            if model.status?.upstream == nil || (model.status?.ahead ?? 0) > 0 {
                Label("Push this branch first, so GitHub has your latest commits.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            TextField("Title", text: $model.draftPullRequestTitle)
                .textFieldStyle(.roundedBorder)
            TextEditor(text: $model.draftPullRequestBody)
                .font(.callout)
                .frame(height: 120)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(DeckTheme.subtleBorder, lineWidth: 1))
            HStack {
                Spacer()
                Button("Cancel") { model.sheet = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Create Pull Request") {
                    let name = model.draftPullRequestTitle
                    let body = model.draftPullRequestBody
                    model.sheet = nil
                    model.createPullRequest(title: name, body: body)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.draftPullRequestTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

struct CloneSheet: View {

    @ObservedObject var model: GitHubModel
    private var matches: [RemoteRepository] {
        let query = model.draftCloneFilter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return model.myRepositories }
        return model.myRepositories.filter { $0.nameWithOwner.lowercased().contains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Clone a Repository")
                .font(.headline)

            GroupBox("Your repositories on GitHub") {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Filter", text: $model.draftCloneFilter)
                        .textFieldStyle(.roundedBorder)
                    if let error = model.myRepositoriesError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if model.isLoadingMyRepositories {
                        ProgressView().controlSize(.small)
                    }
                    List(matches) { repository in
                        HStack {
                            Image(systemName: repository.isPrivate ? "lock.fill" : "book.closed")
                                .foregroundStyle(.secondary)
                            Text(repository.nameWithOwner)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.draftCloneInput = repository.nameWithOwner }
                        .listRowBackground(model.draftCloneInput == repository.nameWithOwner ? DeckTheme.brandPurple.opacity(0.2) : Color.clear)
                    }
                    .frame(height: 150)
                }
                .padding(4)
            }

            TextField("Or type owner/name, or an https:// address", text: $model.draftCloneInput)
                .textFieldStyle(.roundedBorder)

            HStack {
                Text("Into")
                    .foregroundStyle(.secondary)
                Text(model.draftCloneParent.path)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Button("Choose…", action: chooseParent)
            }

            HStack {
                Spacer()
                Button("Cancel") { model.sheet = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Clone") {
                    let address = model.draftCloneInput
                    let folder = model.draftCloneParent
                    model.sheet = nil
                    model.clone(address, into: folder)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(GitClone.address(from: model.draftCloneInput) == nil)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear { model.loadMyRepositories() }
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { model.draftCloneParent = url }
    }
}

//
//  GitHubScreen.swift
//  CommsDeck
//
//  The GitHub screen, in the manner of GitHub Desktop: a toolbar with the current
//  repository, branch and a Fetch / Pull / Push button, and below it a list on the left
//  (Changes, History, Branches, Pull Requests) with the file diff or details on the right.
//

import CommsDeckCore
import SwiftUI

struct GitHubScreen: View {

    @ObservedObject var model: GitHubModel
    @ObservedObject var accounts: AccountsModel
    let toggleSidebar: () -> Void
    let openAccounts: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider().overlay(DeckTheme.subtleBorder)
            if model.list.paths.isEmpty {
                emptyState
            } else {
                toolbar
                Divider().overlay(DeckTheme.subtleBorder)
                signInBanner
                noticeBar
                HStack(spacing: 0) {
                    leftPane
                        .frame(width: 310)
                    Divider().overlay(DeckTheme.subtleBorder)
                    rightPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DeckTheme.canvasBackground)
        .onAppear {
            model.start()
            model.refreshAll()
            accounts.refresh()
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .newBranch: NewBranchSheet(model: model)
            case .clone: CloneSheet(model: model)
            case .pullRequest: PullRequestSheet(model: model)
            }
        }
        .alert("Discard changes?", isPresented: discardBinding) {
            Button("Discard Changes", role: .destructive) { model.confirmDiscard() }
            Button("Cancel", role: .cancel) { model.pendingDiscard = nil }
        } message: {
            Text(discardMessage)
        }
        .alert("Delete this branch?", isPresented: deleteBinding) {
            Button("Delete Branch", role: .destructive) {
                if let branch = model.pendingDeleteBranch { model.deleteBranch(branch.name, force: false) }
                model.pendingDeleteBranch = nil
            }
            Button("Cancel", role: .cancel) { model.pendingDeleteBranch = nil }
        } message: {
            Text("\(model.pendingDeleteBranch?.name ?? "The branch") will be deleted from this Mac. Its commits stay on GitHub if it was pushed.")
        }
        .alert("Delete anyway?", isPresented: forceDeleteBinding) {
            Button("Delete Anyway", role: .destructive) {
                if let name = model.pendingForceDelete { model.deleteBranch(name, force: true) }
                model.pendingForceDelete = nil
            }
            Button("Cancel", role: .cancel) { model.pendingForceDelete = nil }
        } message: {
            Text("\(model.pendingForceDelete ?? "This branch") has commits that are not in any other branch. Deleting it makes them hard to get back.")
        }
    }

    // MARK: Alerts

    private var discardBinding: Binding<Bool> {
        Binding(get: { model.pendingDiscard != nil }, set: { if !$0 { model.pendingDiscard = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { model.pendingDeleteBranch != nil }, set: { if !$0 { model.pendingDeleteBranch = nil } })
    }

    private var forceDeleteBinding: Binding<Bool> {
        Binding(get: { model.pendingForceDelete != nil }, set: { if !$0 { model.pendingForceDelete = nil } })
    }

    private var discardMessage: String {
        let changes = model.pendingDiscard ?? []
        let untracked = changes.filter(\.isUntracked).count
        let tracked = changes.count - untracked
        var parts: [String] = []
        if tracked > 0 {
            parts.append("The edits to \(tracked == 1 ? "this file" : "\(tracked) files") will be lost. This cannot be undone.")
        }
        if untracked > 0 {
            parts.append("\(untracked == 1 ? "A new file" : "\(untracked) new files") will be moved to the Trash.")
        }
        return parts.joined(separator: " ")
    }

    // MARK: Title bar

    private var titleBar: some View {
        HStack {
            Button(action: toggleSidebar) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Toggle Left Sidebar")

            Text("GitHub")
                .font(.headline)

            if let account = accountText {
                Text(account)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let busy = model.busy, !busy.isEmpty {
                ProgressView().controlSize(.small)
                Text(busy)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var accountText: String? {
        if case .signedIn(let summary)? = accounts.status {
            // "Logged in to github.com account octocat" -> "octocat"
            return summary.components(separatedBy: " account ").last
        }
        return nil
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            repositoryMenu
            branchMenu
            syncButton
            versionControl
            Spacer(minLength: 8)
            if model.githubRemote != nil {
                Button {
                    model.openOnGitHub()
                } label: {
                    Label("View on GitHub", systemImage: "arrow.up.right.square")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Button {
                model.refreshAll()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Refresh")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var repositoryMenu: some View {
        Menu {
            ForEach(model.list.paths, id: \.self) { path in
                Button {
                    model.select(path)
                } label: {
                    if path == model.list.selected {
                        Label(model.name(of: path), systemImage: "checkmark")
                    } else {
                        Text(model.name(of: path))
                    }
                }
            }
            Divider()
            Button("Add Local Repository…") { model.chooseRepositoryFolder() }
            Button("Clone Repository…") { model.sheet = .clone }
            Divider()
            Button("Remove \(model.repositoryName) from the List") { model.removeSelected() }
        } label: {
            toolbarLabel(title: "Current Repository", value: model.repositoryName, symbol: "folder")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var branchMenu: some View {
        Menu {
            ForEach(model.localBranches) { branch in
                Button {
                    model.switchBranch(branch)
                } label: {
                    if branch.isCurrent {
                        Label(branch.name, systemImage: "checkmark")
                    } else {
                        Text(branch.name)
                    }
                }
            }
            Divider()
            Button("New Branch…") { model.sheet = .newBranch }
            Button("All Branches…") { model.tab = .branches }
        } label: {
            toolbarLabel(title: "Current Branch", value: model.currentBranchName, symbol: "arrow.triangle.branch")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func toolbarLabel(title: String, value: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(DeckTheme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(DeckTheme.subtleBorder, lineWidth: 1))
        .frame(maxWidth: 230)
    }

    private var syncButton: some View {
        let action = model.syncAction
        let isPush: Bool
        if case .push = action {
            isPush = true
        } else {
            isPush = false
        }

        return Button {
            model.sync()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: syncSymbol(action))
                VStack(alignment: .leading, spacing: 1) {
                    Text(syncTitle(action))
                        .font(.subheadline.weight(.semibold))
                    Text(syncDetail(action))
                        .font(.caption2)
                        .foregroundStyle(isPush ? Color.white.opacity(0.9) : Color.secondary)
                }
                .lineLimit(1)
            }
            .foregroundStyle(isPush ? Color.white : Color.primary)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(GitHubSyncButtonStyle(isPush: isPush))
        .disabled(action == .none || model.isWorking)
        .layoutPriority(1)
        .help(action == .none ? "This repository has no remote yet." : syncDetail(action))
    }

    /// The version and what the next push does to it, set by the owner here or by an agent.
    @ViewBuilder
    private var versionControl: some View {
        if let version = model.repositoryVersion {
            HStack(spacing: 8) {
                Text(model.nextVersion.map { "\(version) \u{2192} \($0)" } ?? version)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Picker("", selection: Binding(get: { model.releaseKind }, set: { model.setReleaseKind($0) })) {
                    ForEach(VersionChange.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("The next push raises the version. Fix raises the last number; feature raises the middle number and resets the last. An agent can also set this.")
            }
        }
    }

    private func syncSymbol(_ action: GitHubModel.SyncAction) -> String {
        switch action {
        case .none, .fetch: return "arrow.triangle.2.circlepath"
        case .publish: return "icloud.and.arrow.up"
        case .pull: return "arrow.down"
        case .push: return "arrow.up"
        }
    }

    private func syncTitle(_ action: GitHubModel.SyncAction) -> String {
        switch action {
        case .none: return "No remote"
        case .fetch: return "Fetch origin"
        case .publish: return "Publish branch"
        case .pull: return "Pull origin"
        case .push: return "Push origin"
        }
    }

    private func syncDetail(_ action: GitHubModel.SyncAction) -> String {
        switch action {
        case .none: return "Add one in Terminal"
        case .fetch: return "Check for new commits"
        case .publish: return "Send it to GitHub"
        case .pull(let count): return "\(count) new commit\(count == 1 ? "" : "s") to bring in"
        case .push(let count): return "\(count) commit\(count == 1 ? "" : "s") to send"
        }
    }

    // MARK: Banners

    @ViewBuilder
    private var signInBanner: some View {
        if model.githubRemote != nil, let status = accounts.status, status == .signedOut || status == .cliMissing {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .foregroundStyle(.orange)
                Text(status == .cliMissing
                     ? "GitHub's tool is not installed, so fetch, pull, push and pull requests will not work. Run Set Up Comms Deck."
                     : "You are not signed in to GitHub, so fetch, pull, push and pull requests will not work.")
                    .font(.caption)
                Spacer()
                Button("Open Accounts", action: openAccounts)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.12))
        }
    }

    @ViewBuilder
    private var noticeBar: some View {
        if let notice = model.notice {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.isError ? Color.red : Color.green)
                Text(notice.text)
                    .font(.caption)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let url = notice.url {
                    Button("Open") { model.open(url) }
                        .controlSize(.small)
                }
                Button {
                    model.notice = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background((notice.isError ? Color.red : Color.green).opacity(0.12))
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.secondary)
            Text("Add a repository to get started")
                .font(.title3.weight(.semibold))
            Text("Look at changes, commit, switch branches, fetch, pull, push and open pull requests, all without leaving Comms Deck.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button("Add Local Repository…") { model.chooseRepositoryFolder() }
                    .buttonStyle(.borderedProminent)
                    .tint(DeckTheme.brandPurple)
                Button("Clone Repository…") { model.sheet = .clone }
            }
            if let status = accounts.status, status == .signedOut {
                Button("Sign in to GitHub in Accounts", action: openAccounts)
                    .buttonStyle(.link)
            }
            if let notice = model.notice {
                Text(notice.text)
                    .font(.caption)
                    .foregroundStyle(notice.isError ? Color.red : Color.secondary)
                    .frame(maxWidth: 420)
            }
            if let busy = model.busy, !busy.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }

    // MARK: Panes

    private var leftPane: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.tab) {
                ForEach(GitHubModel.Tab.allCases) { tab in
                    Text(tabTitle(tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)

            Divider().overlay(DeckTheme.subtleBorder)

            switch model.tab {
            case .changes: ChangesList(model: model)
            case .history: HistoryList(model: model)
            case .branches: BranchesList(model: model)
            case .pullRequests: PullRequestsList(model: model)
            }
        }
        .background(DeckTheme.canvasBackground)
    }

    private func tabTitle(_ tab: GitHubModel.Tab) -> String {
        if tab == .changes, let count = model.status?.changes.count, count > 0 { return "Changes \(count)" }
        return tab.rawValue
    }

    @ViewBuilder
    private var rightPane: some View {
        switch model.tab {
        case .changes: ChangeDetail(model: model)
        case .history: CommitDetail(model: model)
        case .branches: BranchDetail(model: model)
        case .pullRequests: PullRequestDetail(model: model)
        }
    }
}

/// Sizes the bezel to both lines of the GitHub sync label.
private struct GitHubSyncButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let isPush: Bool

    func makeBody(configuration: Configuration) -> some View {
        let bezel = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(bezel.fill(isPush ? Color(red: 0.68, green: 0.17, blue: 0.21) : DeckTheme.cardBackground))
            .overlay(bezel.strokeBorder(DeckTheme.subtleBorder))
            .contentShape(bezel)
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.5)
    }
}

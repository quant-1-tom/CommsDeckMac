//
//  SocialMediaView.swift
//  CommsDeck
//
//  The Social Media sidebar source: Needs review, Drafts, Scheduled, History, Channel map and
//  Accounts, all over the one local `SocialMediaStore` held by the view model. The view, filters
//  and selection live in that store, so they are restored when the owner comes back.
//
//  Local records only. No view here calls X; approving moves a local record
//  to Scheduled and says that nothing was sent.
//

import CommsDeckCore
import SwiftUI

/// Center view for the Social Media source.
struct SocialMediaView: View {

    @ObservedObject var model: DeckViewModel
    /// The brief for a helper request queued from Accounts, keyed by identity.
    @StateObject private var helperBriefs = SocialHelperBriefs()

    private var store: SocialMediaStore { model.socialMedia }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            tabBar
            Divider().overlay(DeckTheme.subtleBorder)
            switch store.page {
            case .channelMap:
                ScrollView { SocialChannelMapView(model: model).padding(18) }
            case .accounts:
                ScrollView { accountsList.padding(18) }
            default:
                filters
                HStack(alignment: .top, spacing: 14) {
                    postList.frame(minWidth: 200, idealWidth: 260, maxWidth: 320)
                    ScrollView { detail.padding(18) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(DeckTheme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
            }
            if let status = store.status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: reviewSheetBinding) {
            if let id = store.reviewingPostID, let post = store.post(id) {
                SocialReviewSheet(model: model, post: post)
            }
        }
    }

    // MARK: Header and tabs

    private var header: some View {
        HStack {
            Text("Social Media").font(.title2.bold())
            Text("LOCAL RECORDS")
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(DeckTheme.brandPurple.opacity(0.22))
                .foregroundStyle(DeckTheme.brandPurple)
                .clipShape(Capsule())
                .help("Nothing here connects to or posts on X.")
            Spacer()
            Button("New draft") {
                let account = store.accountFilter ?? store.accounts.first?.id
                if let account { model.socialMedia.newDraft(accountID: account) }
            }
            .disabled(store.accounts.isEmpty)
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(SocialMediaPage.allCases) { page in
                let title = page == .needsReview ? "\(page.rawValue) (\(store.pendingReviewCount))" : page.rawValue
                Button(title) { model.socialMedia.show(page) }
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(store.page == page ? DeckTheme.selectedCardBackground : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .accessibilityAddTraits(store.page == page ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private var filters: some View {
        HStack(spacing: 8) {
            TextField("Search this view", text: Binding(
                get: { model.socialMedia.search },
                set: { model.socialMedia.search = $0; model.socialMedia.reconcileSelection() }
            ))
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Search this view")
            Picker("Account", selection: Binding(
                get: { model.socialMedia.accountFilter ?? "" },
                set: { model.socialMedia.accountFilter = $0.isEmpty ? nil : $0; model.socialMedia.reconcileSelection() }
            )) {
                Text("All accounts").tag("")
                ForEach(store.accounts) { account in
                    Text("\(account.provider.rawValue) \u{00B7} \(account.handle)").tag(account.id)
                }
            }
            .frame(maxWidth: 280)
            .accessibilityLabel("Filter by account")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    // MARK: List and detail

    private var postList: some View {
        let rows = store.rows(for: store.page)
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows) { post in
                    let account = store.account(post.accountID)
                    Button { model.socialMedia.select(postID: post.id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(post.title).font(.body.weight(.medium))
                            Text("\(account?.identity ?? "") \u{00B7} \(account?.handle ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(post.id == store.selectedPostID ? DeckTheme.selectedCardBackground : DeckTheme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(post.id == store.selectedPostID ? .isSelected : [])
                }
                if rows.isEmpty {
                    Text(store.isFiltered ? "No matching items" : emptyCopy)
                        .font(.callout).foregroundStyle(.secondary)
                    if store.isFiltered {
                        Button("Clear filters") { model.socialMedia.clearFilters() }
                    }
                }
            }
        }
    }

    private var emptyCopy: String {
        switch store.page {
        case .needsReview: return "No requests are waiting for review."
        case .drafts: return "No drafts. Use New draft to start one."
        case .scheduled: return "Nothing is scheduled."
        case .history: return "No posts have been recorded yet."
        default: return ""
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let post = store.selectedPost, let account = store.account(post.accountID) {
            VStack(alignment: .leading, spacing: 12) {
                SocialStateBadge(state: post.state)
                Text(post.title).font(.title3.bold())
                Text("\(account.identity) \u{00B7} \(account.provider.rawValue) \u{00B7} \(account.handle)")
                    .font(.callout).foregroundStyle(.secondary)
                Text("\(account.connection.rawValue)")
                    .font(.caption).foregroundStyle(.secondary)

                if post.state == .draft {
                    TextEditor(text: Binding(
                        get: { model.socialMedia.composerText },
                        set: { model.socialMedia.composerText = $0 }
                    ))
                    .font(.body)
                    .frame(minHeight: 110)
                    .accessibilityLabel("Post text")
                    Text("\(store.composerText.count) of \(account.provider.characterLimit) characters")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(post.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(DeckTheme.canvasBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Text("Author \(post.author) \u{00B7} last edit \(Self.format(post.updatedAt, post.timeZoneID))")
                    .font(.caption).foregroundStyle(.secondary)
                if let when = post.scheduledAt, post.state != .posted {
                    Text("\(post.state == .scheduled ? "Scheduled for" : "Proposed time") \(Self.format(when, post.timeZoneID))")
                        .font(.callout)
                }
                if let outcome = post.outcome { Text(outcome).font(.callout) }
                if let note = post.ownerNote { Text("Owner note: \(note)").font(.callout) }

                actions(for: post)
            }
        } else {
            Text(store.isFiltered ? "Clear search or account filters to see more." : "This view is empty.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func actions(for post: SocialPost) -> some View {
        HStack {
            switch post.state {
            case .needsReview:
                Button("Review action") { model.socialMedia.reviewingPostID = post.id }
                    .keyboardShortcut(.defaultAction)
            case .draft:
                Button("Save draft") { model.socialMedia.saveDraft(post.id) }
                Button("Submit for review") { model.socialMedia.submitForReview(post.id) }
                    .disabled(store.composerProblem(for: post.id) != nil)
                if let problem = store.composerProblem(for: post.id) {
                    Text(problem).font(.caption).foregroundStyle(.secondary)
                }
            case .scheduled:
                Button("Cancel schedule") { model.socialMedia.cancelSchedule(post.id) }
            case .posted:
                EmptyView()
            }
        }
    }

    // MARK: Accounts

    private var accountsList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Profiles are local sample records. Connecting a provider is not built yet.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(store.accounts) { account in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.handle).font(.body.weight(.medium))
                        Text("\(account.provider.rawValue) \u{00B7} managed by \(account.identity)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(account.connection.rawValue).font(.caption)
                }
                .padding(10)
                .background(DeckTheme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            ForEach(store.managers) { manager in
                managerCard(manager)
            }
        }
    }

    /// The Grok manager for an identity and the helpers it can start. Display only: this
    /// view starts no agent. Helpers draft; the owner approves the exact public action.
    private func managerCard(_ manager: SocialManager) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(manager.label).font(.body.weight(.medium))
            Text("Grok agent \(manager.name) runs \(manager.identity). It can start "
                 + manager.helperKinds.map(\.displayName).joined(separator: ", ")
                 + " helpers to draft a post or a strategy note.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Helpers draft only. You approve the exact post in Needs review. Nothing is posted to X.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(store.strategyNotes.filter { $0.identity == manager.identity }) { note in
                Text("\(note.helper.displayName) strategy note: \(note.text)").font(.caption)
            }
            if let account = store.accounts.first(where: { $0.identity == manager.identity }) {
                helperRequestRow(manager, account: account)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(DeckTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
    }

    /// Queues a draft request for one helper to the pilot, on the same note route as Build
    /// (`DeckViewModel.queueSocialHelperRequest`). It starts no agent and posts nothing.
    private func helperRequestRow(_ manager: SocialManager, account: SocialAccount) -> some View {
        let brief = Binding(
            get: { helperBriefs.text[manager.identity] ?? "" },
            set: { helperBriefs.text[manager.identity] = $0 }
        )
        let text = brief.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack {
            TextField("Brief for the helper", text: brief)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Brief for the \(manager.identity) helper")
            Menu("Ask Pilot for a helper") {
                ForEach(SocialHelperJob.allCases) { job in
                    Section(job.rawValue) {
                        ForEach(manager.helperKinds) { kind in
                            Button(kind.displayName) {
                                model.queueSocialHelperRequest(manager: manager, kind: kind, job: job,
                                                               account: account, brief: text)
                            }
                        }
                    }
                }
            }
            .fixedSize()
            .disabled(text.isEmpty)
            .help("Queues a draft request to Pilot. Nothing starts or posts until Pilot sends the command.")
        }
    }

    private var reviewSheetBinding: Binding<Bool> {
        Binding(
            get: { model.socialMedia.reviewingPostID != nil },
            set: { if !$0 { model.socialMedia.reviewingPostID = nil } }
        )
    }

    static func format(_ date: Date, _ zoneID: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy, HH:mm zzzz (xxxxx)"
        formatter.timeZone = TimeZone(identifier: zoneID) ?? .current
        return "\(formatter.string(from: date)) \(zoneID)"
    }
}

/// A state label with colour. The text is always shown.
struct SocialStateBadge: View {
    let state: SocialPostState

    var body: some View {
        Text(state.rawValue)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.2))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private var color: Color {
        switch state {
        case .draft: return .secondary
        case .needsReview: return .orange
        case .scheduled: return DeckTheme.brandPurple
        case .posted: return .green
        }
    }
}

// MARK: - Channel map

/// Provider feeds as lanes; inside each lane, work grouped by the identity that manages it.
/// Selecting a channel or identity shows its counts. Selecting a post opens it in its view.
struct SocialChannelMapView: View {

    @ObservedObject var model: DeckViewModel

    var body: some View {
        let store = model.socialMedia
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) { lanes(store) }
                VStack(alignment: .leading, spacing: 14) { lanes(store) }
            }
            Text(store.mapSummary)
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(DeckTheme.subtleBorder))
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    @ViewBuilder
    private func lanes(_ store: SocialMediaStore) -> some View {
        ForEach(store.channelLanes) { lane in
            VStack(alignment: .leading, spacing: 10) {
                selectButton("\(lane.provider.rawValue) \u{00B7} Profile feed", .channel(lane.provider), font: .headline)
                ForEach(lane.groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        selectButton(group.identity, .identity(accountID: group.account.id), font: .subheadline.weight(.semibold))
                        Text(group.account.handle).font(.caption2).foregroundStyle(.secondary)
                        if let manager = store.manager(for: group.identity) {
                            Text("\(manager.label) \u{00B7} helpers: "
                                 + manager.helperKinds.map(\.displayName).joined(separator: ", "))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        ForEach(group.posts) { post in
                            Button { openPost(post.id) } label: {
                                HStack {
                                    Text(post.title)
                                    Spacer()
                                    SocialStateBadge(state: post.state)
                                }
                                .padding(7)
                                .background(DeckTheme.canvasBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                            .help("Open in \(post.state.view.rawValue)")
                            .accessibilityLabel("\(post.title), \(post.state.rawValue). Opens in \(post.state.view.rawValue).")
                        }
                    }
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(DeckTheme.subtleBorder).frame(width: 2) }
                }
            }
            .padding(12)
            .frame(minWidth: 260, maxWidth: .infinity, alignment: .topLeading)
            .background(DeckTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private func selectButton(_ title: String, _ selection: SocialMapSelection, font: Font) -> some View {
        let isSelected = model.socialMedia.mapSelection == selection
        return Button { model.socialMedia.mapSelection = selection } label: {
            Text(title).font(font)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .background(isSelected ? DeckTheme.selectedCardBackground : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func openPost(_ id: String) {
        model.socialMedia.open(postID: id)
    }
}

// MARK: - Review sheet

/// The exact request for one post through one profile. Closing it leaves the request pending.
struct SocialReviewSheet: View {

    @ObservedObject var model: DeckViewModel
    let post: SocialPost
    @StateObject private var note = SocialReviewNote()

    var body: some View {
        let account = model.socialMedia.account(post.accountID)
        VStack(alignment: .leading, spacing: 10) {
            Text(post.scheduledAt == nil ? "Review post" : "Confirm scheduled post").font(.title3.bold())
            Text("Requested by \(post.author)").foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                row("Action", "Publish one post")
                row("Platform", account?.provider.rawValue ?? "Unknown")
                row("Account", account?.handle ?? "Unknown")
                row("Connection", account?.connection.rawValue ?? "Unknown")
                row("Destination", "Profile feed")
                row("Audience", "Public")
                row("Delivery", post.scheduledAt.map { SocialMediaView.format($0, post.timeZoneID) } ?? "No time set")
                row("Attachments", "None")
            }
            Text(post.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(DeckTheme.canvasBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text("Note for the agent").font(.caption)
            TextField("Optional", text: $note.text).textFieldStyle(.roundedBorder)
            Text("This build records the decision on this Mac only. Nothing is sent to \(account?.provider.rawValue ?? "the provider").")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Back to review") { model.socialMedia.reviewingPostID = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Request changes") { model.socialMedia.requestChanges(post.id, note: note.text) }
                Button("Schedule post") { model.socialMedia.approve(post.id) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(post.scheduledAt == nil)
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
        }
    }
}

/// The review note text. Held in an object because this toolchain has no `@State` macro plugin.
final class SocialReviewNote: ObservableObject {
    @Published var text = ""
}

/// Helper-request briefs on the Accounts page, keyed by identity. Held in an object because this
/// toolchain has no `@State` macro plugin.
final class SocialHelperBriefs: ObservableObject {
    @Published var text: [String: String] = [:]
}

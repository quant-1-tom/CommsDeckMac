//
//  GitHubChangesViews.swift
//  CommsDeck
//
//  The Changes and History tabs of the GitHub screen, and the diff viewer they share.
//

import CommsDeckCore
import SwiftUI

// MARK: - Diff viewer

struct GitDiffView: View {

    let diff: ParsedDiff?
    let emptyText: String

    var body: some View {
        if let diff {
            if diff.isBinary {
                placeholder("This is a binary file, so there is no text to show.")
            } else if diff.lines.isEmpty {
                placeholder(emptyText)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(diff.lines) { line in
                            GitDiffRow(line: line)
                        }
                        if diff.isTruncated {
                            Text("This diff is long, so only the first part is shown.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(10)
                        }
                    }
                }
            }
        } else {
            placeholder(emptyText)
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct GitDiffRow: View {

    let line: DiffLine

    private static let mono = Font.system(size: 12, design: .monospaced)

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(line.oldNumber.map(String.init) ?? "")
                .frame(width: 44, alignment: .trailing)
            Text(line.newNumber.map(String.init) ?? "")
                .frame(width: 44, alignment: .trailing)
            Text(marker + line.text)
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .font(Self.mono)
        .foregroundStyle(line.kind == .hunk ? Color.blue : Color.primary)
        .padding(.vertical, 1)
        .background(background)
    }

    private var marker: String {
        switch line.kind {
        case .added: return "+ "
        case .removed: return "- "
        case .context: return "  "
        case .hunk, .note: return ""
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: return Color.green.opacity(0.16)
        case .removed: return Color.red.opacity(0.16)
        case .hunk: return Color.blue.opacity(0.10)
        case .context, .note: return Color.clear
        }
    }
}

/// The count of lines added and removed, in green and red.
struct LineCounts: View {

    let added: Int?
    let removed: Int?

    var body: some View {
        HStack(spacing: 6) {
            if let added { Text("+\(added)").foregroundStyle(.green) }
            if let removed { Text("-\(removed)").foregroundStyle(.red) }
            if added == nil && removed == nil { Text("binary").foregroundStyle(.secondary) }
        }
        .font(.caption.monospacedDigit())
    }
}

// MARK: - Changes

struct ChangesList: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        VStack(spacing: 0) {
            if let status = model.status, !status.changes.isEmpty {
                header(status)
                Divider().overlay(DeckTheme.subtleBorder)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(status.changes) { change in
                            ChangeRow(
                                change: change,
                                isSelected: model.selectedChangePath == change.path,
                                toggle: { model.toggleStaged(change) },
                                select: { model.selectChange(change.path) }
                            )
                            .contextMenu {
                                Button("Discard Changes…") { model.requestDiscard([change]) }
                                Divider()
                                Button("Show in Finder") { model.showInFinder(change) }
                                Button("Copy File Path") { model.copyPath(change) }
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(model.status == nil ? "Reading the repository…" : "No local changes")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
            Divider().overlay(DeckTheme.subtleBorder)
            CommitBox(model: model)
        }
    }

    private func header(_ status: GitStatus) -> some View {
        let staged = status.stagedCount
        let total = status.changes.count
        let allStaged = staged == total
        return HStack(spacing: 8) {
            Button {
                model.setAllStaged(!allStaged)
            } label: {
                Image(systemName: allStaged ? "checkmark.square.fill" : (staged > 0 ? "minus.square.fill" : "square"))
                    .foregroundStyle(staged > 0 ? DeckTheme.brandPurple : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(allStaged ? "Unstage all files" : "Stage all files")
            Text("\(total) changed file\(total == 1 ? "" : "s")")
                .font(.caption.weight(.semibold))
            Spacer()
            Text("\(staged) staged")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

private struct ChangeRow: View {

    let change: GitChange
    let isSelected: Bool
    let toggle: () -> Void
    let select: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                Image(systemName: checkSymbol)
                    .foregroundStyle(change.isStaged ? DeckTheme.brandPurple : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(change.isFullyStaged ? "Unstage" : "Stage")

            VStack(alignment: .leading, spacing: 1) {
                Text(fileName)
                    .font(.subheadline)
                    .lineLimit(1)
                if !folder.isEmpty {
                    Text(folder)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 4)
            Text(String(change.badge))
                .font(.caption.monospaced().weight(.bold))
                .foregroundStyle(badgeColor)
                .frame(width: 16)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isSelected ? DeckTheme.brandPurple.opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
    }

    private var checkSymbol: String {
        if change.isFullyStaged { return "checkmark.square.fill" }
        if change.isStaged { return "minus.square.fill" }
        return "square"
    }

    private var fileName: String {
        (change.path as NSString).lastPathComponent
    }

    private var folder: String {
        let parent = (change.path as NSString).deletingLastPathComponent
        return parent
    }

    private var badgeColor: Color {
        switch change.badge {
        case "A", "?": return .green
        case "D", "U": return .red
        case "R", "C": return .blue
        default: return .orange
        }
    }
}

private struct CommitBox: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Summary (required)", text: $model.summary)
                .textFieldStyle(.roundedBorder)
            TextEditor(text: $model.details)
                .font(.callout)
                .frame(height: 64)
                .overlay(alignment: .topLeading) {
                    if model.details.isEmpty {
                        Text("Description")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(DeckTheme.subtleBorder, lineWidth: 1))
            Button {
                model.commit()
            } label: {
                Text(buttonTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(DeckTheme.brandPurple)
            .disabled(!model.canCommit)
            .help(helpText)
        }
        .padding(12)
    }

    private var buttonTitle: String {
        let staged = model.status?.stagedCount ?? 0
        return "Commit \(staged) file\(staged == 1 ? "" : "s") to \(model.currentBranchName)"
    }

    private var helpText: String {
        if (model.status?.stagedCount ?? 0) == 0 { return "Tick the files to include first." }
        if model.summary.trimmingCharacters(in: .whitespaces).isEmpty { return "Write a summary first." }
        return "Commit the ticked files"
    }
}

struct ChangeDetail: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        VStack(spacing: 0) {
            if let change = model.selectedChange {
                HStack(spacing: 8) {
                    Text(change.path)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if let diff = model.diff {
                        LineCounts(added: diff.addedCount, removed: diff.removedCount)
                    }
                    navigation
                    Button("Discard…") { model.requestDiscard([change]) }
                        .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                facts(change)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                Divider().overlay(DeckTheme.subtleBorder)
                GitDiffView(diff: model.diff, emptyText: "There are no line changes to show for this file.")
            } else {
                Text(emptyText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// UI-07: no repository read yet, no changes, or changes but none selected.
    private var emptyText: String {
        guard let status = model.status else { return "Reading the repository…" }
        if status.changes.isEmpty { return "No changes to review. Edit a file and it appears here." }
        return "Select a file to see its changes, or use the arrows to step through them."
    }

    /// UI-07: previous/next file, with the position in the list.
    private var navigation: some View {
        let position = model.selectedChangePosition
        return HStack(spacing: 4) {
            Button { model.selectAdjacentChange(-1) } label: { Image(systemName: "chevron.up") }
                .disabled((position?.index ?? 0) <= 0)
                .help("Previous file")
                .accessibilityLabel("Previous file")
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            if let position {
                Text("\(position.index + 1) of \(position.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button { model.selectAdjacentChange(1) } label: { Image(systemName: "chevron.down") }
                .disabled(position.map { $0.index + 1 >= $0.count } ?? true)
                .help("Next file")
                .accessibilityLabel("Next file")
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
        }
        .controlSize(.small)
    }

    /// UI-07: the commit this diff is against (HEAD as git reports it), conflict and agent.
    private func facts(_ change: GitChange) -> some View {
        HStack(spacing: 12) {
            Text("Base \(change.isUntracked ? "none (new file)" : ReviewFact.commit(model.status?.headOID))")
                .textSelection(.enabled)
                .help(model.status?.headOID.map { "The diff is against HEAD, \($0)." } ?? "There is no commit yet, so the base is unknown.")
            Text("Conflict: \(change.isConflicted ? "Conflicted in this checkout" : ReviewFact.unknown)")
                .foregroundColor(change.isConflicted ? .red : .secondary)
            Text("Agent: \(ReviewFact.agent)")
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

// MARK: - History

struct HistoryList: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        VStack(spacing: 0) {
            ActivityStrip(counts: model.activity)
                .padding(12)
            Divider().overlay(DeckTheme.subtleBorder)
            if model.commits.isEmpty {
                Text("No commits yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.commits.enumerated()), id: \.element.id) { index, commit in
                            CommitRow(
                                commit: commit,
                                isSelected: model.selectedCommitHash == commit.hash,
                                isUnpushed: model.status.map { $0.upstream != nil && index < $0.ahead } ?? false
                            )
                            .onTapGesture { model.selectCommit(commit.hash) }
                        }
                    }
                }
            }
        }
    }
}

private struct CommitRow: View {

    let commit: GitCommit
    let isSelected: Bool
    let isUnpushed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(commit.subject)
                    .font(.subheadline)
                    .lineLimit(1)
                if isUnpushed {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help("Not pushed yet")
                }
            }
            HStack(spacing: 6) {
                Text(commit.author)
                if let date = commit.date {
                    Text("·")
                    Text(date.formatted(.relative(presentation: .named)))
                }
                Spacer()
                Text(commit.shortHash)
                    .font(.caption2.monospaced())
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .modifier(HistoryRowStyle(isSelected: isSelected))
    }
}

/// Shared layout and selection treatment for list rows in GitHub and Memory.
struct HistoryRowStyle: ViewModifier {
    let isSelected: Bool
    var isFlagged = false

    func body(content: Content) -> some View {
        let background = isFlagged ? Color.red.opacity(isSelected ? 0.24 : 0.14)
            : isSelected ? DeckTheme.brandPurple.opacity(0.18) : Color.clear
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
            .contentShape(Rectangle())
    }
}

/// Commits per day over the last twelve weeks, as a small grid like GitHub's contribution graph.
private struct ActivityStrip: View {

    let counts: [String: Int]

    private static let weeks = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Commits, last 12 weeks")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("\(counts.values.reduce(0, +)) total")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 3) {
                ForEach(0..<Self.weeks, id: \.self) { week in
                    VStack(spacing: 3) {
                        ForEach(0..<7, id: \.self) { day in
                            cell(week: week, day: day)
                        }
                    }
                }
            }
        }
    }

    private func cell(week: Int, day: Int) -> some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        // Columns are weeks that end on this week's weekday row for today.
        let weekday = calendar.component(.weekday, from: today) - calendar.firstWeekday
        let todayRow = (weekday + 7) % 7
        let offset = (Self.weeks - 1 - week) * 7 + (todayRow - day)
        let date = calendar.date(byAdding: .day, value: -offset, to: today) ?? today
        let isFuture = offset < 0
        let count = counts[Self.key(date)] ?? 0
        return RoundedRectangle(cornerRadius: 2)
            .fill(color(count: count, isFuture: isFuture))
            .frame(width: 14, height: 14)
            .help(isFuture ? "" : "\(count) commit\(count == 1 ? "" : "s") on \(Self.key(date))")
    }

    private func color(count: Int, isFuture: Bool) -> Color {
        if isFuture { return Color.clear }
        switch count {
        case 0: return Color.white.opacity(0.07)
        case 1: return Color.green.opacity(0.35)
        case 2...3: return Color.green.opacity(0.6)
        default: return Color.green.opacity(0.9)
        }
    }

    private static func key(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }
}

struct CommitDetail: View {

    @ObservedObject var model: GitHubModel

    var body: some View {
        if let commit = model.selectedCommit {
            VStack(spacing: 0) {
                header(commit)
                Divider().overlay(DeckTheme.subtleBorder)
                HStack(spacing: 0) {
                    fileList
                        .frame(width: 210)
                    Divider().overlay(DeckTheme.subtleBorder)
                    GitDiffView(diff: model.commitDiff, emptyText: "Select a file to see what this commit changed.")
                }
            }
        } else {
            Text("Select a commit to see what it changed.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ commit: GitCommit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(model.commitMessage.isEmpty ? commit.subject : model.commitMessage)
                    .font(.subheadline.weight(.semibold))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canUndo(commit) {
                    Button("Undo Commit") { model.undoLastCommit() }
                        .controlSize(.small)
                        .disabled(model.isWorking)
                        .help("Take this commit back into the staged changes. It has not been pushed.")
                }
            }
            HStack(spacing: 6) {
                Text(commit.author)
                if let date = commit.date {
                    Text("·")
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                }
                Text("·")
                Text(commit.shortHash).font(.caption.monospaced())
                if !commit.decorations.isEmpty {
                    Text(commit.decorations)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(DeckTheme.brandPurple.opacity(0.2)))
                        .lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
    }

    /// Only the latest commit, and only while it has not been pushed.
    private func canUndo(_ commit: GitCommit) -> Bool {
        guard let status = model.status else { return false }
        return model.commits.first?.hash == commit.hash && status.ahead > 0
    }

    private var fileList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.commitFiles) { file in
                    HStack(spacing: 6) {
                        Text((file.path as NSString).lastPathComponent)
                            .font(.caption)
                            .lineLimit(1)
                            .help(file.path)
                        Spacer(minLength: 2)
                        LineCounts(added: file.added, removed: file.removed)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(model.selectedCommitFile == file.path ? DeckTheme.brandPurple.opacity(0.18) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { model.selectCommitFile(file.path) }
                }
            }
        }
    }
}

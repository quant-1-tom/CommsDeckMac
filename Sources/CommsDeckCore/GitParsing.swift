//
//  GitParsing.swift
//  CommsDeckCore
//
//  Turns the text git and gh print into values the GitHub screen shows. Everything here
//  is pure (text in, values out) so it is checked without running git.
//

import Foundation

// MARK: - Status

/// One changed file in the working folder.
public struct GitChange: Identifiable, Equatable, Sendable {

    public var path: String
    /// Where a renamed or copied file came from.
    public var originalPath: String?
    /// Change recorded in the index (staged). `.` means none.
    public var index: Character
    /// Change in the working folder (not staged). `.` means none.
    public var worktree: Character
    public var isUntracked: Bool
    public var isConflicted: Bool

    public var id: String { path }

    public init(
        path: String, originalPath: String? = nil, index: Character = ".", worktree: Character = ".",
        isUntracked: Bool = false, isConflicted: Bool = false
    ) {
        self.path = path
        self.originalPath = originalPath
        self.index = index
        self.worktree = worktree
        self.isUntracked = isUntracked
        self.isConflicted = isConflicted
    }

    /// Part of the change is staged for the next commit.
    public var isStaged: Bool { !isUntracked && !isConflicted && index != "." }

    /// Part of the change is not staged yet.
    public var hasUnstagedChanges: Bool { isUntracked || (!isConflicted && worktree != ".") }

    /// Everything about this file is staged.
    public var isFullyStaged: Bool { isStaged && !hasUnstagedChanges }

    /// The one-letter badge shown beside the file.
    public var badge: Character {
        if isUntracked { return "?" }
        if isConflicted { return "U" }
        if index == "A" || index == "R" || index == "C" { return index }
        if worktree != "." { return worktree }
        return index
    }

    /// The paths a stage, unstage or discard should name (a rename touches both).
    public var paths: [String] {
        if let originalPath { return [path, originalPath] }
        return [path]
    }
}

/// The branch and changed files, from `git status --porcelain=v2 --branch -z`.
public struct GitStatus: Equatable, Sendable {

    /// Current branch, or `nil` when HEAD is detached.
    public var branch: String?
    public var isDetached = false
    /// The commit HEAD points at, or `nil` before the first commit.
    public var headOID: String?
    /// The branch this one tracks, such as `origin/main`.
    public var upstream: String?
    public var ahead = 0
    public var behind = 0
    public var changes: [GitChange] = []

    public init() {}

    public var hasCommits: Bool { headOID != nil }

    public var stagedCount: Int { changes.filter { $0.isStaged }.count }

    public static func parse(_ text: String) -> GitStatus {
        var status = GitStatus()
        let fields = text.components(separatedBy: "\0")
        var position = 0
        while position < fields.count {
            let field = fields[position]
            position += 1
            if field.isEmpty { continue }

            if field.hasPrefix("# ") {
                let parts = field.dropFirst(2).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let value = String(parts[1])
                switch parts[0] {
                case "branch.oid":
                    status.headOID = value == "(initial)" ? nil : value
                case "branch.head":
                    if value == "(detached)" {
                        status.isDetached = true
                        status.branch = nil
                    } else {
                        status.branch = value
                    }
                case "branch.upstream":
                    status.upstream = value
                case "branch.ab":
                    for token in value.split(separator: " ") {
                        if token.hasPrefix("+") { status.ahead = Int(token.dropFirst()) ?? 0 }
                        if token.hasPrefix("-") { status.behind = Int(token.dropFirst()) ?? 0 }
                    }
                default:
                    break
                }
                continue
            }

            switch field.first {
            case "1":
                let parts = field.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                guard parts.count == 9 else { continue }
                let xy = Array(parts[1])
                guard xy.count == 2 else { continue }
                status.changes.append(GitChange(path: String(parts[8]), index: xy[0], worktree: xy[1]))
            case "2":
                let parts = field.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                guard parts.count == 10 else { continue }
                let xy = Array(parts[1])
                guard xy.count == 2 else { continue }
                // With -z the original path is the next NUL-separated field.
                let original = position < fields.count ? fields[position] : nil
                position += 1
                status.changes.append(GitChange(
                    path: String(parts[9]), originalPath: original, index: xy[0], worktree: xy[1]
                ))
            case "u":
                let parts = field.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard parts.count == 11 else { continue }
                status.changes.append(GitChange(path: String(parts[10]), isConflicted: true))
            case "?":
                status.changes.append(GitChange(path: String(field.dropFirst(2)), isUntracked: true))
            default:
                break
            }
        }
        status.changes.sort { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
        return status
    }
}

// MARK: - Diff

public struct DiffLine: Identifiable, Equatable, Sendable {

    public enum Kind: Equatable, Sendable {
        case context, added, removed, hunk, note
    }

    public let id: Int
    public let kind: Kind
    public let text: String
    public let oldNumber: Int?
    public let newNumber: Int?
}

/// A unified diff split into lines the screen can colour.
public struct ParsedDiff: Equatable, Sendable {

    public var lines: [DiffLine] = []
    public var isBinary = false
    /// True when the diff was longer than the line limit and was cut.
    public var isTruncated = false
    public var addedCount = 0
    public var removedCount = 0

    public init() {}

    public var isEmpty: Bool { lines.isEmpty && !isBinary }

    public static func parse(_ text: String, maxLines: Int = 5000) -> ParsedDiff {
        var diff = ParsedDiff()
        var inHunk = false
        var oldNumber = 0
        var newNumber = 0
        var nextID = 0

        func append(_ kind: DiffLine.Kind, _ text: String, old: Int?, new: Int?) {
            diff.lines.append(DiffLine(id: nextID, kind: kind, text: text, oldNumber: old, newNumber: new))
            nextID += 1
        }

        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("diff --git") || line.hasPrefix("diff --cc") {
                inHunk = false
                continue
            }
            if line.hasPrefix("Binary files") || line.hasPrefix("GIT binary patch") {
                diff.isBinary = true
                continue
            }
            if line.hasPrefix("@@") {
                if diff.lines.count >= maxLines { diff.isTruncated = true; break }
                let numbers = hunkStarts(line)
                oldNumber = numbers.old
                newNumber = numbers.new
                inHunk = true
                append(.hunk, line, old: nil, new: nil)
                continue
            }
            guard inHunk else { continue }
            if diff.lines.count >= maxLines { diff.isTruncated = true; break }
            switch line.first {
            case "+":
                append(.added, String(line.dropFirst()), old: nil, new: newNumber)
                newNumber += 1
                diff.addedCount += 1
            case "-":
                append(.removed, String(line.dropFirst()), old: oldNumber, new: nil)
                oldNumber += 1
                diff.removedCount += 1
            case " ":
                append(.context, String(line.dropFirst()), old: oldNumber, new: newNumber)
                oldNumber += 1
                newNumber += 1
            case "\\":
                append(.note, line, old: nil, new: nil)
            default:
                break
            }
        }
        return diff
    }

    /// `@@ -12,5 +14,7 @@ title` gives (12, 14).
    static func hunkStarts(_ header: String) -> (old: Int, new: Int) {
        var old = 1
        var new = 1
        for part in header.split(separator: " ") {
            if part.hasPrefix("-"), let number = Int(part.dropFirst().split(separator: ",").first ?? "") { old = number }
            if part.hasPrefix("+"), let number = Int(part.dropFirst().split(separator: ",").first ?? "") { new = number }
        }
        return (old, new)
    }
}

// MARK: - History

public struct GitCommit: Identifiable, Equatable, Sendable {
    public var hash: String
    public var shortHash: String
    public var author: String
    public var email: String
    public var date: Date?
    public var parents: [String]
    public var decorations: String
    public var subject: String

    public var id: String { hash }

    /// The text used with `git log --format=` so `parseLog` can read it back.
    public static let logFormat = "--format=%H%x1f%h%x1f%an%x1f%ae%x1f%aI%x1f%P%x1f%D%x1f%s%x1e"

    public static func parseLog(_ text: String) -> [GitCommit] {
        let formatter = ISO8601DateFormatter()
        return text.split(separator: "\u{1e}").compactMap { record in
            let fields = record.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 8 else { return nil }
            let hash = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hash.isEmpty else { return nil }
            return GitCommit(
                hash: hash,
                shortHash: fields[1],
                author: fields[2],
                email: fields[3],
                date: formatter.date(from: fields[4]),
                parents: fields[5].split(separator: " ").map(String.init),
                decorations: fields[6],
                subject: fields[7...].joined(separator: "\u{1f}")
            )
        }
    }
}

/// A file a commit changed, with the lines added and removed (`nil` for binary files).
public struct GitCommitFile: Identifiable, Equatable, Sendable {
    public var path: String
    public var added: Int?
    public var removed: Int?

    public var id: String { path }

    /// Reads `git diff --numstat` lines: `added<TAB>removed<TAB>path`.
    public static func parseNumstat(_ text: String) -> [GitCommitFile] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            return GitCommitFile(path: String(parts[2]), added: Int(parts[0]), removed: Int(parts[1]))
        }
    }
}

// MARK: - Branches

public struct GitBranch: Identifiable, Equatable, Sendable {
    /// Short name: `main`, or `origin/main` for a remote branch.
    public var name: String
    public var isCurrent: Bool
    public var isRemote: Bool
    public var upstream: String?
    public var ahead: Int
    public var behind: Int
    public var isGone: Bool
    public var shortHash: String
    public var date: Date?
    public var subject: String

    public var id: String { (isRemote ? "remote:" : "local:") + name }

    /// For `origin/feature` this is `feature`; a local name is returned as is.
    public var localName: String {
        guard isRemote, let slash = name.firstIndex(of: "/") else { return name }
        return String(name[name.index(after: slash)...])
    }

    /// The text used with `git for-each-ref --format=`.
    public static let listFormat =
        "--format=%(HEAD)%1f%(refname)%1f%(refname:short)%1f%(upstream:short)%1f%(upstream:track)%1f%(objectname:short)%1f%(committerdate:iso-strict)%1f%(subject)"

    public static func parseList(_ text: String) -> [GitBranch] {
        let formatter = ISO8601DateFormatter()
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 8 else { return nil }
            let ref = fields[1]
            if ref.hasSuffix("/HEAD") { return nil }
            let isRemote = ref.hasPrefix("refs/remotes/")
            guard isRemote || ref.hasPrefix("refs/heads/") else { return nil }
            let track = fields[4]
            return GitBranch(
                name: fields[2],
                isCurrent: fields[0].trimmingCharacters(in: .whitespaces) == "*",
                isRemote: isRemote,
                upstream: fields[3].isEmpty ? nil : fields[3],
                ahead: number(after: "ahead", in: track),
                behind: number(after: "behind", in: track),
                isGone: track.contains("gone"),
                shortHash: fields[5],
                date: formatter.date(from: fields[6]),
                subject: fields[7...].joined(separator: "\u{1f}")
            )
        }
    }

    private static func number(after word: String, in text: String) -> Int {
        guard let range = text.range(of: word + " ") else { return 0 }
        let digits = text[range.upperBound...].prefix { $0.isNumber }
        return Int(digits) ?? 0
    }

    /// Whether `name` can be used for a new branch. Names that git would read as an option are refused.
    public static func isPlausibleName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && !trimmed.hasPrefix("-") && !trimmed.contains(" ")
    }
}

// MARK: - GitHub remote

/// The owner and name of a repository on github.com.
public struct GitHubRemote: Equatable, Sendable {
    public var owner: String
    public var name: String

    public init(owner: String, name: String) {
        self.owner = owner
        self.name = name
    }

    public var webURL: URL { URL(string: "https://github.com/\(owner)/\(name)")! }

    /// Reads `https://github.com/o/n.git`, `git@github.com:o/n.git` and `ssh://git@github.com/o/n`.
    public static func parse(_ remote: String) -> GitHubRemote? {
        var text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "ssh://", "git://"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            if let at = text.firstIndex(of: "@"), at < (text.firstIndex(of: "/") ?? text.endIndex) {
                text = String(text[text.index(after: at)...])
            }
        }
        if text.hasPrefix("git@") { text = String(text.dropFirst(4)) }
        guard text.lowercased().hasPrefix("github.com") else { return nil }
        text = String(text.dropFirst("github.com".count))
        if text.hasPrefix(":") || text.hasPrefix("/") { text.removeFirst() }
        if text.hasSuffix(".git") { text.removeLast(4) }
        while text.hasSuffix("/") { text.removeLast() }
        let parts = text.split(separator: "/").map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return GitHubRemote(owner: parts[0], name: parts[1])
    }
}

// MARK: - Pull requests

public struct PullRequest: Identifiable, Equatable, Sendable {
    public var number: Int
    public var title: String
    public var body: String
    public var headRef: String
    public var baseRef: String
    public var author: String
    public var url: String
    public var isDraft: Bool
    public var updated: Date?

    public var id: Int { number }

    /// The fields to ask `gh pr list --json` for.
    public static let jsonFields = "number,title,body,headRefName,baseRefName,author,url,isDraft,updatedAt"

    public static func parseList(_ json: String) -> [PullRequest]? {
        guard let data = json.data(using: .utf8),
              let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        let formatter = ISO8601DateFormatter()
        return items.compactMap { item in
            guard let number = item["number"] as? Int, let title = item["title"] as? String else { return nil }
            let author = (item["author"] as? [String: Any])?["login"] as? String ?? ""
            return PullRequest(
                number: number,
                title: title,
                body: item["body"] as? String ?? "",
                headRef: item["headRefName"] as? String ?? "",
                baseRef: item["baseRefName"] as? String ?? "",
                author: author,
                url: item["url"] as? String ?? "",
                isDraft: item["isDraft"] as? Bool ?? false,
                updated: (item["updatedAt"] as? String).flatMap { formatter.date(from: $0) }
            )
        }
    }
}

/// A repository on GitHub that the signed-in account can see.
public struct RemoteRepository: Identifiable, Equatable, Sendable {
    public var nameWithOwner: String
    public var summary: String
    public var isPrivate: Bool

    public var id: String { nameWithOwner }

    public static let jsonFields = "nameWithOwner,description,isPrivate"

    public static func parseList(_ json: String) -> [RemoteRepository]? {
        guard let data = json.data(using: .utf8),
              let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        return items.compactMap { item in
            guard let name = item["nameWithOwner"] as? String else { return nil }
            return RemoteRepository(
                nameWithOwner: name,
                summary: item["description"] as? String ?? "",
                isPrivate: item["isPrivate"] as? Bool ?? false
            )
        }
    }
}

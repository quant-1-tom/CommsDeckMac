//
//  RepositoryContext.swift
//  CommsDeckCore
//
//  What the agents are told about the GitHub repositories the owner has loaded in the
//  GitHub tab: names, the GitHub address, the branch, and which one is open. Most of it is read
//  from the files git keeps. One `git status` per repository (with a short timeout, failing
//  silently) adds uncommitted files and ahead/behind, so it is cheap enough to read every turn.
//

import Foundation

public struct RepositoryContext: Equatable, Sendable {

    public var name: String
    /// The folder on this Mac. Shown only to agents that can read files.
    public var folder: String
    /// The GitHub address, such as `github.com/owner/name`, or `nil` if there is no GitHub remote.
    public var gitHubAddress: String?
    /// The checked-out branch, or `detached`.
    public var branch: String?
    /// Whether this is the repository open in the GitHub tab.
    public var isOpen: Bool
    /// The version in its `VERSION` file, if it has one.
    public var version: String?
    /// Branch, uncommitted files and ahead/behind, when `git status` answered in time.
    public var git: GitStatusSummary?
    /// The last self-check run in this repository, if it keeps one.
    public var selfCheck: SelfCheckRecord?

    public init(name: String, folder: String, gitHubAddress: String?, branch: String?, isOpen: Bool, version: String? = nil,
                git: GitStatusSummary? = nil, selfCheck: SelfCheckRecord? = nil) {
        self.name = name
        self.folder = folder
        self.gitHubAddress = gitHubAddress
        self.branch = branch
        self.isOpen = isOpen
        self.version = version
        self.git = git
        self.selfCheck = selfCheck
    }

    /// Reads the owner's saved list from `root` and describes each repository.
    /// `readGitStatus` runs one `git status` per repository; it fails silently.
    public static func load(root: URL, readGitStatus: Bool = true) -> [RepositoryContext] {
        let list = RepositoryStore(root: root).load()
        return list.paths.map { path in
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            let gitDirectory = folder.appendingPathComponent(".git", isDirectory: true)
            let config = (try? String(contentsOf: gitDirectory.appendingPathComponent("config"), encoding: .utf8)) ?? ""
            let head = (try? String(contentsOf: gitDirectory.appendingPathComponent("HEAD"), encoding: .utf8)) ?? ""
            let address = originURL(inConfig: config).flatMap { GitHubRemote.parse($0) }.map {
                "github.com/\($0.owner)/\($0.name)"
            }
            return RepositoryContext(
                name: folder.lastPathComponent,
                folder: path,
                gitHubAddress: address,
                branch: branch(inHead: head),
                isOpen: path == list.selected,
                version: VersionChange.version(in: folder),
                git: readGitStatus ? GitStatusSummary.read(folder: path) : nil,
                selfCheck: SelfCheckCache(folder: folder).load()
            )
        }
    }

    /// The URL of `origin` in a git config file. Pure, so it is unit-checked.
    public static func originURL(inConfig config: String) -> String? {
        var inOrigin = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inOrigin = line == "[remote \"origin\"]"
                continue
            }
            if inOrigin, line.hasPrefix("url") {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 { return parts[1] }
            }
        }
        return nil
    }

    /// The branch named in a `HEAD` file, or `detached` when HEAD is a commit. Pure.
    public static func branch(inHead head: String) -> String? {
        let text = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        let prefix = "ref: refs/heads/"
        if text.hasPrefix(prefix) { return String(text.dropFirst(prefix.count)) }
        return "detached"
    }

    /// Lines for the agent's status block.
    public static func statusLines(
        _ repositories: [RepositoryContext],
        showFolders: Bool,
        nextChange: VersionChange = .fix
    ) -> [String] {
        guard !repositories.isEmpty else {
            return ["GitHub repositories loaded in Comms Deck: none."]
        }
        var lines = ["GitHub repositories loaded in Comms Deck (the owner's list; the one marked open is open in the GitHub tab):"]
        for repository in repositories {
            var parts = [repository.name]
            if repository.isOpen { parts.append("open") }
            if let address = repository.gitHubAddress { parts.append(address) } else { parts.append("no GitHub remote") }
            if let branch = repository.branch { parts.append("branch \(branch)") }
            if let version = repository.version { parts.append("version \(version)") }
            if showFolders { parts.append("folder \(repository.folder)") }
            lines.append("- " + parts.joined(separator: ", "))
            if let git = repository.git { lines.append("  " + git.statusText + ".") }
            if let selfCheck = SelfCheckRecord.statusText(repository.selfCheck, current: repository.git) {
                lines.append("  " + selfCheck + ".")
            }
        }
        lines.append("Next push: the owner has set it to \(nextChange.title.lowercased()). A feature raises the middle number of the version and resets the last; a fix raises the last number.")
        lines.append("When you finish a change, you may end your reply with [[version-change: feature]] or [[version-change: fix]] to set that for the next push. Use feature for a new capability or a visible change in how the app works; use fix for a correction or a small improvement. The tag is removed before your reply is posted. Leave it out when it does not matter.")
        return lines
    }
}

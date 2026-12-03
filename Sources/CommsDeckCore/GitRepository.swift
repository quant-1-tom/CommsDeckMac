//
//  GitRepository.swift
//  CommsDeckCore
//
//  The things the GitHub screen does to one repository: read its status, stage and commit,
//  look at history, work with branches, fetch, pull and push, and manage pull requests.
//
//  Nothing here rewrites history or forces anything: pulls only fast-forward, pushes are
//  never forced, branches are deleted only when merged unless the owner confirms, and a
//  discard of an untracked file moves it to the Trash.
//
//  Every method blocks the calling thread while git runs, so call them off the main thread.
//

import Foundation

public struct GitRepository: Sendable {

    public let root: URL
    public let runner: GitRunner

    public init(root: URL, runner: GitRunner = GitRunner()) {
        self.root = root
        self.runner = runner
    }

    /// The empty tree, used as the base when a commit has no parent.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    // MARK: - Running

    @discardableResult
    func perform(_ arguments: [String], network: Bool = false, timeout: TimeInterval = 60) throws -> String {
        let output = runner.run(arguments, in: root, network: network, timeout: timeout)
        guard output.status == 0, !output.timedOut else { throw GitError.from(output) }
        return output.stdout
    }

    @discardableResult
    func performGitHub(_ arguments: [String], timeout: TimeInterval = 60) throws -> String {
        let output = runner.runGitHub(arguments, in: root, timeout: timeout)
        guard output.status == 0, !output.timedOut else { throw GitError.from(output) }
        return output.stdout
    }

    /// Finds the repository that contains `folder`.
    public static func locate(_ folder: URL, runner: GitRunner = GitRunner()) throws -> GitRepository {
        let output = runner.run(["rev-parse", "--show-toplevel"], in: folder)
        let top = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard output.status == 0, !top.isEmpty else {
            if !runner.isGitInstalled { throw GitError.from(output) }
            throw GitError("That folder is not a Git repository.")
        }
        return GitRepository(root: URL(fileURLWithPath: top, isDirectory: true), runner: runner)
    }

    // MARK: - Status and changes

    public func status() throws -> GitStatus {
        GitStatus.parse(try perform(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"]))
    }

    public func remotes() throws -> [String] {
        try perform(["remote"]).split(whereSeparator: \.isNewline).map(String.init)
    }

    /// The address of `origin`, or of the first remote.
    public func remoteURL() -> String? {
        guard let names = try? remotes(), let name = names.contains("origin") ? "origin" : names.first else { return nil }
        let value = (try? perform(["remote", "get-url", name]))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty ?? true) ? nil : value
    }

    /// The change to `change`, against the last commit (staged and unstaged together).
    public func diff(for change: GitChange, hasCommits: Bool) throws -> ParsedDiff {
        if change.isUntracked {
            // `--no-index` exits with 1 when it finds differences.
            let output = runner.run(["diff", "--no-color", "--no-index", "--", "/dev/null", change.path], in: root)
            guard output.status == 0 || output.status == 1, !output.timedOut else { throw GitError.from(output) }
            return ParsedDiff.parse(output.stdout)
        }
        var arguments = ["diff", "--no-color", "--no-ext-diff", hasCommits ? "HEAD" : "--cached", "--"]
        arguments += change.paths
        return ParsedDiff.parse(try perform(arguments))
    }

    public func stage(_ paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try perform(["add", "-A", "--"] + paths)
    }

    public func unstage(_ paths: [String], hasCommits: Bool) throws {
        guard !paths.isEmpty else { return }
        if hasCommits {
            try perform(["restore", "--staged", "--"] + paths)
        } else {
            try perform(["rm", "--cached", "-r", "-q", "-f", "--"] + paths)
        }
    }

    /// Throws away the changes to `change`. An untracked file goes to the Trash; the
    /// edits to a tracked file cannot be recovered, so the screen asks first.
    public func discard(_ change: GitChange) throws {
        if change.isUntracked {
            let url = root.appendingPathComponent(change.path)
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return
        }
        if change.isConflicted {
            throw GitError("Resolve the conflict in \(change.path) before discarding it.")
        }
        if change.index == "A" {
            try perform(["rm", "-f", "-q", "--", change.path])
        } else if let original = change.originalPath {
            try perform(["rm", "-f", "-q", "--", change.path])
            try perform(["restore", "--source=HEAD", "--staged", "--worktree", "--", original])
        } else {
            try perform(["restore", "--source=HEAD", "--staged", "--worktree", "--", change.path])
        }
    }

    /// Raises `VERSION` for a push of `kind` and commits only that file. Returns the new version,
    /// or `nil` when the repository has no `VERSION` file.
    public func bumpVersion(_ kind: VersionChange) throws -> String? {
        guard let current = VersionChange.version(in: root) else { return nil }
        guard let next = kind.bumped(current) else {
            throw GitError("VERSION holds \"\(current)\", which is not a number like 0.3.0, so it was not changed.")
        }
        try (next + "\n").write(to: root.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        try perform(["add", "--", "VERSION"])
        try perform(["commit", "-m", "Version \(next)", "--", "VERSION"], timeout: 120)
        return next
    }

    public func commit(summary: String, description: String) throws {
        let title = summary.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw GitError("Write a summary for the commit.") }
        var arguments = ["commit", "-m", title]
        let body = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { arguments += ["-m", body] }
        try perform(arguments, timeout: 180)
    }

    /// Takes the latest commit back into the staged changes. Used for a commit not pushed yet.
    public func undoLastCommit() throws {
        try perform(["reset", "--soft", "HEAD~1"])
    }

    // MARK: - History

    public func log(limit: Int = 200) throws -> [GitCommit] {
        let output = runner.run(["log", GitCommit.logFormat, "-n", String(limit)], in: root)
        if output.status != 0 {
            if output.stderr.contains("does not have any commits") { return [] }
            throw GitError.from(output)
        }
        return GitCommit.parseLog(output.stdout)
    }

    /// Commit counts per day (`yyyy-MM-dd`) over the last `days` days.
    public func activity(days: Int = 84) throws -> [String: Int] {
        let output = runner.run(
            ["log", "--since=\(days) days ago", "--date=short", "--format=%ad"], in: root
        )
        if output.status != 0 {
            if output.stderr.contains("does not have any commits") { return [:] }
            throw GitError.from(output)
        }
        var counts: [String: Int] = [:]
        for line in output.stdout.split(whereSeparator: \.isNewline) { counts[String(line), default: 0] += 1 }
        return counts
    }

    static func isHash(_ text: String) -> Bool {
        text.count >= 7 && text.count <= 64 && text.allSatisfy { $0.isHexDigit }
    }

    private func base(of commit: GitCommit) -> String {
        commit.parents.first ?? Self.emptyTree
    }

    public func files(in commit: GitCommit) throws -> [GitCommitFile] {
        guard Self.isHash(commit.hash) else { throw GitError("That is not a commit.") }
        return GitCommitFile.parseNumstat(
            try perform(["diff", "--numstat", "--no-renames", "--no-ext-diff", base(of: commit), commit.hash])
        )
    }

    public func diff(in commit: GitCommit, path: String) throws -> ParsedDiff {
        guard Self.isHash(commit.hash) else { throw GitError("That is not a commit.") }
        return ParsedDiff.parse(
            try perform(["diff", "--no-color", "--no-renames", "--no-ext-diff", base(of: commit), commit.hash, "--", path])
        )
    }

    /// The full message of a commit, subject and body.
    public func message(of commit: GitCommit) throws -> String {
        guard Self.isHash(commit.hash) else { throw GitError("That is not a commit.") }
        return try perform(["show", "-s", "--format=%B", commit.hash]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Branches

    public func branches() throws -> [GitBranch] {
        let output = try perform(["for-each-ref", GitBranch.listFormat, "refs/heads", "refs/remotes"])
        return GitBranch.parseList(output)
    }

    public func switchBranch(_ branch: GitBranch) throws {
        if branch.isRemote {
            try perform(["switch", "--track", branch.name])
        } else {
            try perform(["switch", branch.name])
        }
    }

    public func createBranch(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard GitBranch.isPlausibleName(trimmed) else { throw GitError("Choose a branch name without spaces that does not start with a dash.") }
        let check = runner.run(["check-ref-format", "--branch", trimmed], in: root)
        guard check.status == 0 else { throw GitError("\"\(trimmed)\" is not a valid branch name.") }
        try perform(["switch", "-c", trimmed])
    }

    /// Deletes a local branch. Without `force` git refuses when it has commits not merged elsewhere.
    public func deleteBranch(_ name: String, force: Bool) throws {
        guard GitBranch.isPlausibleName(name) else { throw GitError("That is not a branch name.") }
        try perform(["branch", force ? "-D" : "-d", name])
    }

    // MARK: - Syncing

    public func fetch() throws {
        try perform(["fetch", "--prune"], network: true, timeout: 180)
    }

    /// Brings in the remote's commits only when that is a fast-forward, so it never creates a merge.
    public func pull() throws {
        try perform(["pull", "--ff-only"], network: true, timeout: 180)
    }

    /// Pushes the current branch, creating the branch on the remote the first time.
    public func push(branch: String, hasUpstream: Bool, remote: String = "origin") throws {
        if hasUpstream {
            try perform(["push"], network: true, timeout: 300)
        } else {
            try perform(["push", "--set-upstream", remote, branch], network: true, timeout: 300)
        }
    }

    /// Publishes a GitHub release for `version` targeting `branch`.
    /// When `scripts/build-release.sh` is present, runs it first and attaches the built disk image
    /// and checksum so the in-app updater can install the release. Returns the release URL, or
    /// `nil` when the repository has no GitHub remote.
    public func publishRelease(version: String, branch: String) throws -> URL? {
        guard remoteURL().flatMap(GitHubRemote.parse) != nil else { return nil }
        let tag = "v\(version)"
        var assets: [String] = []

        let script = root.appendingPathComponent("scripts/build-release.sh")
        if FileManager.default.isExecutableFile(atPath: script.path) {
            try runReleaseBuildScript(script)
            assets = try releaseAssetPaths(version: version)
        }

        let title = assets.isEmpty ? tag : "Comms Deck \(version)"
        var arguments = ["release", "create", tag, "--target", branch, "--title", title, "--generate-notes"]
        arguments.append(contentsOf: assets)
        let output = try performGitHub(arguments, timeout: 300)
        let lastLine = output.split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return URL(string: lastLine).flatMap { $0.scheme == "https" ? $0 : nil }
    }

    private func runReleaseBuildScript(_ script: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        process.currentDirectoryURL = root
        var environment = ProcessInfo.processInfo.environment
        environment["SWIFTPM_FLAGS"] = "--disable-sandbox"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = ProcessRunner.run(process, timeout: 600)
        guard output.status == 0, !output.timedOut else {
            throw GitError.from(output)
        }
    }

    private func releaseAssetPaths(version: String) throws -> [String] {
        let dist = root.appendingPathComponent("dist", isDirectory: true)
        let dmg = dist.appendingPathComponent("CommsDeck-\(version).dmg")
        let sha = dist.appendingPathComponent("CommsDeck-\(version).dmg.sha256")
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: dmg.path), fileManager.fileExists(atPath: sha.path) else {
            throw GitError("The release build finished without creating CommsDeck-\(version).dmg and its checksum.")
        }
        return [dmg.path, sha.path]
    }

    // MARK: - Pull requests (through gh)

    public func pullRequests() throws -> [PullRequest] {
        let json = try performGitHub(["pr", "list", "--state", "open", "--limit", "40", "--json", PullRequest.jsonFields])
        guard let list = PullRequest.parseList(json) else { throw GitError("GitHub's answer could not be read.") }
        return list
    }

    /// Opens a pull request for the current branch and returns its address.
    public func createPullRequest(title: String, body: String) throws -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw GitError("Write a title for the pull request.") }
        let output = try performGitHub(["pr", "create", "--title", name, "--body", body], timeout: 120)
        return output.split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
    }

    public func checkOutPullRequest(_ number: Int) throws {
        try performGitHub(["pr", "checkout", String(number)], timeout: 180)
    }

    /// Repositories on GitHub that the signed-in account can see, for the clone list.
    public static func myRepositories(runner: GitRunner = GitRunner()) throws -> [RemoteRepository] {
        let output = runner.runGitHub(
            ["repo", "list", "--limit", "100", "--json", RemoteRepository.jsonFields],
            in: FileManager.default.homeDirectoryForCurrentUser
        )
        guard output.status == 0, !output.timedOut else { throw GitError.from(output) }
        guard let list = RemoteRepository.parseList(output.stdout) else { throw GitError("GitHub's answer could not be read.") }
        return list
    }
}

// MARK: - Cloning

public enum GitClone {

    /// Turns what the owner typed into an address git can clone, or `nil` if it is not acceptable.
    /// `owner/name` means a repository on github.com. Only `https://` addresses are otherwise accepted,
    /// so a value can never be read as an option or a command.
    public static func address(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return nil }
        if text.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil {
            return "https://github.com/\(text).git"
        }
        if text.hasPrefix("https://"), URL(string: text)?.host != nil { return text }
        return nil
    }

    /// The folder name git would use: `owner/name` and `.../name.git` both give `name`.
    public static func folderName(for address: String) -> String {
        var last = address.split(separator: "/").last.map(String.init) ?? "repository"
        if last.hasSuffix(".git") { last.removeLast(4) }
        return last.isEmpty ? "repository" : last
    }

    /// Clones into `parent/<name>` and returns the new folder.
    public static func clone(address: String, into parent: URL, runner: GitRunner = GitRunner()) throws -> URL {
        let destination = parent.appendingPathComponent(folderName(for: address), isDirectory: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw GitError("There is already a folder named \(destination.lastPathComponent) there.")
        }
        let output = runner.run(["clone", "--", address, destination.path], in: parent, network: true, timeout: 900)
        guard output.status == 0, !output.timedOut else { throw GitError.from(output) }
        return destination
    }
}

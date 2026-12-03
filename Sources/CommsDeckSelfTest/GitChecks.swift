//
//  GitChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the GitHub screen's engine: the readers for git's output, the credential
//  helper and environment git runs with, and a full run through real git in temporary
//  folders (stage, commit, branch, push, fetch, pull) against a local bare repository.
//  A shell script stands in for `gh`.
//

import CommsDeckCore
import Foundation

// MARK: - Helpers

private func makeTempFolder(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Keeps the checks independent of the user's own git settings and identity.
private func isolateGit() {
    setenv("GIT_CONFIG_GLOBAL", "/dev/null", 1)
    setenv("GIT_CONFIG_NOSYSTEM", "1", 1)
    setenv("GIT_AUTHOR_NAME", "Check Author", 1)
    setenv("GIT_AUTHOR_EMAIL", "author@example.com", 1)
    setenv("GIT_COMMITTER_NAME", "Check Committer", 1)
    setenv("GIT_COMMITTER_EMAIL", "committer@example.com", 1)
}

private func restoreGit() {
    for key in ["GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM", "GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL",
                "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL"] {
        unsetenv(key)
    }
}

private func writeExecutable(_ script: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try script.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

private func expectGitFailure(_ message: String, _ body: () throws -> Void) throws -> GitError {
    do {
        try body()
    } catch let error as GitError {
        return error
    }
    throw CheckFailure(message: "\(message): nothing was thrown")
}

/// Like `expect`, for conditions that can throw.
private func check(_ condition: @autoclosure () throws -> Bool, _ message: String, line: Int = #line) throws {
    guard try condition() else { throw CheckFailure(message: "\(message) (GitChecks.swift:\(line))") }
}

private func write(_ text: String, to name: String, in folder: URL) throws {
    try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
}

private func read(_ name: String, in folder: URL) -> String {
    (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
}

// MARK: - Checks

let gitChecks: [Check] = [

    // MARK: Readers

    Check(name: "git status: branch, tracking, renames, conflicts, untracked files and paths with spaces") {
        let text = "# branch.oid abc123\0# branch.head main\0# branch.upstream origin/main\0# branch.ab +2 -1\0"
            + "1 .M N... 100644 100644 100644 aaa bbb src/a b.swift\0"
            + "2 R. N... 100644 100644 100644 aaa bbb R100 new name.txt\0old name.txt\0"
            + "1 A. N... 000000 100644 100644 000 bbb added.txt\0"
            + "u UU N... 1 2 3 4 aaa bbb ccc conflict.txt\0"
            + "? notes/todo.md\0"
        let status = GitStatus.parse(text)
        try expectEqual(status.branch, "main", "branch")
        try expectEqual(status.upstream, "origin/main", "upstream")
        try expectEqual(status.ahead, 2, "ahead")
        try expectEqual(status.behind, 1, "behind")
        try expect(status.hasCommits, "has commits")
        try expectEqual(status.changes.count, 5, "five changes: \(status.changes.map(\.path))")

        let byPath = Dictionary(uniqueKeysWithValues: status.changes.map { ($0.path, $0) })
        let spaced = try byPath["src/a b.swift"].orThrow("spaced path")
        try expect(!spaced.isStaged && spaced.hasUnstagedChanges && spaced.badge == "M", "modified, not staged")
        let renamed = try byPath["new name.txt"].orThrow("renamed")
        try expectEqual(renamed.originalPath, "old name.txt", "rename source")
        try expect(renamed.isFullyStaged && renamed.badge == "R", "staged rename")
        try expectEqual(renamed.paths, ["new name.txt", "old name.txt"], "both paths for a rename")
        let added = try byPath["added.txt"].orThrow("added")
        try expect(added.isFullyStaged && added.badge == "A", "staged add")
        try check(try byPath["conflict.txt"].orThrow("conflict").isConflicted, "conflict")
        let untracked = try byPath["notes/todo.md"].orThrow("untracked")
        try expect(untracked.isUntracked && untracked.badge == "?" && !untracked.isStaged, "untracked")
    },

    Check(name: "git status: a new repository has no commits, and a detached HEAD has no branch") {
        let fresh = GitStatus.parse("# branch.oid (initial)\0# branch.head main\0")
        try expect(!fresh.hasCommits && fresh.branch == "main", "no commits yet")
        let detached = GitStatus.parse("# branch.oid abc\0# branch.head (detached)\0")
        try expect(detached.isDetached && detached.branch == nil, "detached")
    },

    Check(name: "diff: line numbers, counts, notes, binary files and the line limit") {
        let text = """
        diff --git a/f b/f
        index 111..222 100644
        --- a/f
        +++ b/f
        @@ -1,3 +1,4 @@ title
         one
        -two
        +TWO
        +three
         four
        \\ No newline at end of file
        """
        let diff = ParsedDiff.parse(text)
        try expectEqual(diff.addedCount, 2, "added")
        try expectEqual(diff.removedCount, 1, "removed")
        let kinds = diff.lines.map(\.kind)
        try expectEqual(kinds, [.hunk, .context, .removed, .added, .added, .context, .note], "line kinds")
        try expectEqual(diff.lines[1].oldNumber, 1, "context old number")
        try expectEqual(diff.lines[1].newNumber, 1, "context new number")
        try expectEqual(diff.lines[2].oldNumber, 2, "removed old number")
        try expectEqual(diff.lines[3].newNumber, 2, "added new number")
        try expectEqual(diff.lines[5].newNumber, 4, "last context new number")
        try expect(!diff.lines.contains { $0.text.hasPrefix("---") || $0.text.hasPrefix("+++") }, "file headers hidden")

        let binary = ParsedDiff.parse("diff --git a/x.png b/x.png\nBinary files a/x.png and b/x.png differ\n")
        try expect(binary.isBinary && binary.lines.isEmpty, "binary")

        let long = "@@ -1,200 +1,200 @@\n" + (0..<200).map { "+line \($0)" }.joined(separator: "\n")
        let cut = ParsedDiff.parse(long, maxLines: 50)
        try expect(cut.isTruncated && cut.lines.count == 50, "limited to 50 lines, got \(cut.lines.count)")
    },

    Check(name: "log, numstat and branch lists are read back from the formats the app asks for") {
        let log = "aaa111\u{1f}aaa1\u{1f}Ann\u{1f}ann@x.com\u{1f}2026-12-03T10:00:00-05:00\u{1f}bbb222 ccc333\u{1f}HEAD -> main, origin/main\u{1f}Fix: the thing\u{1e}\n"
            + "bbb222\u{1f}bbb2\u{1f}Bo\u{1f}bo@x.com\u{1f}2026-12-02T09:00:00+00:00\u{1f}\u{1f}\u{1f}First\u{1e}\n"
        let commits = GitCommit.parseLog(log)
        try expectEqual(commits.map(\.hash), ["aaa111", "bbb222"], "hashes")
        try expectEqual(commits[0].parents, ["bbb222", "ccc333"], "parents")
        try expectEqual(commits[0].subject, "Fix: the thing", "subject")
        try expect(commits[0].date != nil && commits[1].parents.isEmpty, "date and root commit")

        let files = GitCommitFile.parseNumstat("3\t1\tsrc/a.swift\n-\t-\timg/logo.png\n")
        try expectEqual(files.map(\.path), ["src/a.swift", "img/logo.png"], "paths")
        try expect(files[0].added == 3 && files[0].removed == 1 && files[1].added == nil, "counts, binary is nil")

        let list = "*\u{1f}refs/heads/main\u{1f}main\u{1f}origin/main\u{1f}[ahead 2, behind 1]\u{1f}abc1234\u{1f}2026-12-03T10:00:00-05:00\u{1f}Subject\n"
            + " \u{1f}refs/heads/old\u{1f}old\u{1f}origin/old\u{1f}[gone]\u{1f}def5678\u{1f}2026-11-01T10:00:00+00:00\u{1f}Old\n"
            + " \u{1f}refs/remotes/origin/main\u{1f}origin/main\u{1f}\u{1f}\u{1f}abc1234\u{1f}2026-12-03T10:00:00-05:00\u{1f}Subject\n"
            + " \u{1f}refs/remotes/origin/HEAD\u{1f}origin\u{1f}\u{1f}\u{1f}abc1234\u{1f}2026-12-03T10:00:00-05:00\u{1f}Subject\n"
            + " \u{1f}refs/remotes/origin/feature/x\u{1f}origin/feature/x\u{1f}\u{1f}\u{1f}999aaaa\u{1f}2026-12-01T10:00:00+00:00\u{1f}X\n"
        let branches = GitBranch.parseList(list)
        try expectEqual(branches.count, 4, "the remote HEAD alias is dropped")
        try expect(branches[0].isCurrent && branches[0].ahead == 2 && branches[0].behind == 1, "tracking counts")
        try expect(branches[1].isGone, "gone upstream")
        try expect(branches[2].isRemote && !branches[2].isCurrent, "remote branch")
        try expectEqual(branches[3].localName, "feature/x", "local name keeps later slashes")
    },

    Check(name: "github remote and clone addresses: shapes accepted, option-like and command-like input refused") {
        let expected = GitHubRemote(owner: "octo", name: "repo")
        for form in ["https://github.com/octo/repo.git", "https://github.com/octo/repo", "git@github.com:octo/repo.git",
                     "ssh://git@github.com/octo/repo.git", "https://user:secret@github.com/octo/repo.git"] {
            try expectEqual(GitHubRemote.parse(form), expected, "form \(form)")
        }
        try expect(GitHubRemote.parse("https://gitlab.com/octo/repo.git") == nil, "other hosts are not GitHub")
        try expectEqual(expected.webURL.absoluteString, "https://github.com/octo/repo", "web address")

        try expectEqual(GitClone.address(from: "octo/repo"), "https://github.com/octo/repo.git", "owner/name")
        try expectEqual(GitClone.address(from: " https://github.com/octo/repo.git "), "https://github.com/octo/repo.git", "https")
        for bad in ["--upload-pack=touch /tmp/x", "-x/y", "ext::sh -c touch% /tmp/x", "file:///etc", "git@github.com:o/r.git", "a b/c", "", "/local/path"] {
            try expect(GitClone.address(from: bad) == nil, "refused: \(bad)")
        }
        try expectEqual(GitClone.folderName(for: "https://github.com/octo/repo.git"), "repo", "folder name")
    },

    Check(name: "pull requests and repository lists are read from gh's JSON") {
        let json = """
        [{"number":12,"title":"Add feature","body":"Does a thing","headRefName":"feature","baseRefName":"main",
          "author":{"login":"octo"},"url":"https://github.com/o/r/pull/12","isDraft":true,"updatedAt":"2026-12-03T10:00:00Z"},
         {"number":7,"title":"Fix","headRefName":"fix","baseRefName":"main","author":{"login":"hub"},"url":"https://github.com/o/r/pull/7"}]
        """
        let list = try PullRequest.parseList(json).orThrow("parsed")
        try expectEqual(list.map(\.number), [12, 7], "numbers")
        try expect(list[0].isDraft && list[0].author == "octo" && list[0].updated != nil, "fields")
        try expect(!list[1].isDraft && list[1].body.isEmpty, "defaults")
        try expect(PullRequest.parseList("not json") == nil, "bad json is nil")

        let repos = try RemoteRepository.parseList(#"[{"nameWithOwner":"o/r","description":null,"isPrivate":true}]"#).orThrow("repos")
        try expect(repos.count == 1 && repos[0].isPrivate && repos[0].summary.isEmpty, "repo list")
    },

    Check(name: "git errors: hints dropped, credentials in addresses removed, sign-in problems explained") {
        let failure = GitError.from(CommandOutput(
            status: 1, stdout: "",
            stderr: "To https://user:tok3n@github.com/o/r.git\n ! [rejected]        main -> main (fetch first)\nerror: failed to push some refs\nhint: Updates were rejected\nhint: pull first\n"
        ))
        try expect(failure.message.contains("rejected") && failure.message.contains("failed to push"), "reason kept: \(failure.message)")
        try expect(!failure.message.contains("hint:") && !failure.message.contains("tok3n"), "no hints or credentials: \(failure.message)")

        let auth = GitError.from(CommandOutput(status: 128, stdout: "", stderr: "fatal: could not read Username for 'https://github.com': terminal prompts disabled\n"))
        try expect(auth.message.contains("sign in to GitHub"), "sign-in advice: \(auth.message)")
        try expect(GitError.from(CommandOutput(status: -1, stdout: "", stderr: "", timedOut: true)).message.contains("too long"), "timeout")
    },

    // MARK: Runner

    Check(name: "git runner: GitHub credentials only for network commands, prompts off, no token from the environment") {
        let folder = try makeTempFolder("runner")
        defer { try? FileManager.default.removeItem(at: folder) }
        try writeExecutable("#!/bin/sh\nexit 0\n", to: folder.appendingPathComponent("home/bin/gh"))
        let fakeGit = folder.appendingPathComponent("fake-git")
        try writeExecutable("""
        #!/bin/sh
        DIR="$(dirname "$0")"
        printf '%s\\n' "$@" > "$DIR/args"
        echo "${GH_TOKEN:-none}|$GIT_TERMINAL_PROMPT|$GIT_EDITOR" > "$DIR/env"
        exit 0
        """, to: fakeGit)
        setenv("GH_TOKEN", "should-not-reach-git", 1)
        defer { unsetenv("GH_TOKEN") }
        let runner = GitRunner(git: fakeGit, gh: GitHubCLI(home: folder.appendingPathComponent("home")))

        _ = runner.run(["fetch"], in: folder, network: true)
        let networkArgs = read("args", in: folder)
        let helper = "credential.https://github.com.helper=!'\(folder.path)/home/bin/gh' auth git-credential"
        try expect(networkArgs.contains(helper), "the gh credential helper is passed: \(networkArgs)")
        try expect(networkArgs.contains("credential.https://github.com.helper=\n"), "other helpers are cleared first")
        try expect(networkArgs.contains("protocol.ext.allow=never"), "ext transport refused")
        try expect(read("env", in: folder).hasPrefix("none|0|:"), "no token, no prompts, no editor: \(read("env", in: folder))")

        _ = runner.run(["status"], in: folder, network: false)
        try expect(!read("args", in: folder).contains("credential"), "no credential helper for local commands")

        let missing = GitRunner(git: folder.appendingPathComponent("nope"), gh: nil).run(["status"], in: folder)
        try expect(missing.status != 0 && missing.stderr.contains("not installed"), "missing git is explained")
    },

    // MARK: Whole flow with real git

    Check(name: "git flow: stage, unstage, commit, history, discard, with the text a person sees") {
        isolateGit(); defer { restoreGit() }
        let folder = try makeTempFolder("flow")
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = GitRunner(gh: nil)
        _ = runner.run(["init", "-q", "--template=", "-b", "main"], in: folder)
        let repo = try GitRepository.locate(folder, runner: runner)

        try write("one\ntwo\nthree\n", to: "a.txt", in: repo.root)
        var status = try repo.status()
        try expectEqual(status.branch, "main", "branch")
        try expect(!status.hasCommits, "no commits yet")
        try expectEqual(status.changes.map(\.path), ["a.txt"], "one untracked file")
        try expect(status.changes[0].isUntracked, "untracked")
        try expectEqual(try repo.diff(for: status.changes[0], hasCommits: false).addedCount, 3, "untracked diff shows the file")

        try repo.stage(["a.txt"])
        status = try repo.status()
        try expect(status.changes[0].isFullyStaged && status.changes[0].badge == "A", "staged add")
        try repo.unstage(["a.txt"], hasCommits: false)
        try check(try repo.status().changes[0].isUntracked, "unstaged before the first commit")
        try repo.stage(["a.txt"])

        _ = try expectGitFailure("empty summary") { try repo.commit(summary: "  ", description: "") }
        try repo.commit(summary: "First commit", description: "The body of it")
        status = try repo.status()
        try expect(status.hasCommits && status.changes.isEmpty, "clean after commit")

        let commits = try repo.log()
        try expectEqual(commits.map(\.subject), ["First commit"], "history")
        try expectEqual(commits[0].author, "Check Author", "author")
        try check(try repo.message(of: commits[0]).contains("The body of it"), "full message")
        let files = try repo.files(in: commits[0])
        try expect(files.count == 1 && files[0].path == "a.txt" && files[0].added == 3, "the root commit's files")
        try expectEqual(try repo.diff(in: commits[0], path: "a.txt").addedCount, 3, "the root commit's diff")
        try check(try repo.activity().values.reduce(0, +) == 1, "one commit counted today")

        try write("one\nTWO\nthree\n", to: "a.txt", in: repo.root)
        status = try repo.status()
        let change = status.changes[0]
        try expect(change.hasUnstagedChanges && !change.isStaged && change.badge == "M", "modified")
        let diff = try repo.diff(for: change, hasCommits: true)
        try expect(diff.addedCount == 1 && diff.removedCount == 1, "one line changed")
        try repo.stage(change.paths)
        try check(try repo.status().changes[0].isFullyStaged, "staged edit")
        try repo.unstage(change.paths, hasCommits: true)
        try check(try repo.status().changes[0].hasUnstagedChanges, "unstaged edit")

        try repo.discard(try repo.status().changes[0])
        try check(try repo.status().changes.isEmpty, "discarded")
        try expectEqual(read("a.txt", in: repo.root), "one\ntwo\nthree\n", "file restored")

        _ = try expectGitFailure("not a repository") { _ = try GitRepository.locate(try makeTempFolder("plain"), runner: runner) }
    },

    Check(name: "git flow: branches are created, switched and deleted, and unmerged work needs a forced delete") {
        isolateGit(); defer { restoreGit() }
        let folder = try makeTempFolder("branches")
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = GitRunner(gh: nil)
        _ = runner.run(["init", "-q", "--template=", "-b", "main"], in: folder)
        let repo = try GitRepository.locate(folder, runner: runner)
        try write("x\n", to: "a.txt", in: repo.root)
        try repo.stage(["a.txt"])
        try repo.commit(summary: "Base", description: "")

        try repo.createBranch("feature/x")
        try expectEqual(try repo.status().branch, "feature/x", "on the new branch")
        for bad in ["bad name", "-x", "a..b", ""] {
            _ = try expectGitFailure("bad name \(bad)") { try repo.createBranch(bad) }
        }
        var branches = try repo.branches()
        try expectEqual(branches.filter { !$0.isRemote }.map(\.name).sorted(), ["feature/x", "main"], "local branches")
        try expectEqual(branches.first { $0.isCurrent }?.name, "feature/x", "current marked")

        try repo.switchBranch(branches.first { $0.name == "main" }!)
        try expectEqual(try repo.status().branch, "main", "switched back")
        try repo.deleteBranch("feature/x", force: false)

        try repo.createBranch("other")
        try write("y\n", to: "b.txt", in: repo.root)
        try repo.stage(["b.txt"])
        try repo.commit(summary: "Only on other", description: "")
        try repo.switchBranch(try repo.branches().first { $0.name == "main" }!)
        let refused = try expectGitFailure("unmerged delete") { try repo.deleteBranch("other", force: false) }
        try expect(refused.message.contains("not fully merged"), "git explains: \(refused.message)")
        try repo.deleteBranch("other", force: true)
        branches = try repo.branches()
        try expectEqual(branches.map(\.name), ["main"], "only main is left")
    },

    Check(name: "git flow: publish, push, fetch, pull fast-forward only, and undoing an unpushed commit") {
        isolateGit(); defer { restoreGit() }
        let base = try makeTempFolder("sync")
        defer { try? FileManager.default.removeItem(at: base) }
        let runner = GitRunner(gh: nil)
        let remote = base.appendingPathComponent("remote.git")
        _ = runner.run(["init", "-q", "--template=", "--bare", "-b", "main", remote.path], in: base)

        let mine = base.appendingPathComponent("mine")
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        _ = runner.run(["init", "-q", "--template=", "-b", "main"], in: mine)
        let repo = try GitRepository.locate(mine, runner: runner)
        _ = runner.run(["remote", "add", "origin", remote.path], in: repo.root)
        try expectEqual(try repo.remotes(), ["origin"], "remote added")
        try expectEqual(repo.remoteURL(), remote.path, "remote address")

        try write("1\n", to: "a.txt", in: repo.root)
        try repo.stage(["a.txt"])
        try repo.commit(summary: "One", description: "")
        try check(try repo.status().upstream == nil, "not published yet")
        try repo.push(branch: "main", hasUpstream: false)
        var status = try repo.status()
        try expect(status.upstream == "origin/main" && status.ahead == 0 && status.behind == 0, "published and level")

        // Someone else adds a commit.
        let theirs = base.appendingPathComponent("theirs")
        _ = runner.run(["clone", "-q", remote.path, theirs.path], in: base)
        let other = try GitRepository.locate(theirs, runner: runner)
        try write("2\n", to: "b.txt", in: other.root)
        try other.stage(["b.txt"])
        try other.commit(summary: "Two", description: "")
        try other.push(branch: "main", hasUpstream: true)

        try repo.fetch()
        status = try repo.status()
        try expectEqual(status.behind, 1, "behind after fetch")
        try repo.pull()
        status = try repo.status()
        try expect(status.behind == 0 && status.ahead == 0, "level after pull")
        try expectEqual(read("b.txt", in: repo.root), "2\n", "their file arrived")

        // A local commit is ahead, and can be taken back into the staged changes.
        try write("3\n", to: "c.txt", in: repo.root)
        try repo.stage(["c.txt"])
        try repo.commit(summary: "Three", description: "")
        try expectEqual(try repo.status().ahead, 1, "ahead by one")
        try repo.undoLastCommit()
        status = try repo.status()
        try expect(status.ahead == 0 && status.changes.contains { $0.path == "c.txt" && $0.isFullyStaged }, "undone, change still staged")
        try repo.commit(summary: "Three again", description: "")

        // Both sides moved: a pull must refuse rather than create a merge.
        try write("4\n", to: "d.txt", in: other.root)
        try other.stage(["d.txt"])
        try other.commit(summary: "Four", description: "")
        try other.push(branch: "main", hasUpstream: true)
        try repo.fetch()
        status = try repo.status()
        try expect(status.ahead == 1 && status.behind == 1, "diverged")
        let refused = try expectGitFailure("diverged pull") { try repo.pull() }
        try expect(!refused.message.isEmpty, "the refusal is explained: \(refused.message)")
        try expect(!FileManager.default.fileExists(atPath: repo.root.appendingPathComponent("d.txt").path), "nothing was merged")
        try check(try repo.log().filter { $0.parents.count > 1 }.isEmpty, "no merge commit")
    },

    // MARK: gh

    Check(name: "pull requests: listed, created and checked out through gh, from the repository's folder") {
        let folder = try makeTempFolder("prs")
        defer { try? FileManager.default.removeItem(at: folder) }
        try writeExecutable("""
        #!/bin/sh
        DIR="$(cd "$(dirname "$0")/.." && pwd)"
        printf '%s\\n' "$@" > "$DIR/last-args"
        pwd > "$DIR/last-dir"
        if [ "$1" = "pr" ] && [ "$2" = "list" ]; then
          echo '[{"number":3,"title":"Hello","body":"","headRefName":"h","baseRefName":"main","author":{"login":"me"},"url":"https://github.com/o/r/pull/3","isDraft":false,"updatedAt":"2026-12-03T10:00:00Z"}]'
          exit 0
        fi
        if [ "$1" = "pr" ] && [ "$2" = "create" ]; then
          echo "Creating pull request for h into main in o/r"
          echo "https://github.com/o/r/pull/4"
          exit 0
        fi
        if [ "$1" = "pr" ] && [ "$2" = "checkout" ]; then exit 0; fi
        echo "unexpected: $*" >&2; exit 2
        """, to: folder.appendingPathComponent("gh-home/bin/gh"))
        let work = folder.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let repo = GitRepository(root: work, runner: GitRunner(gh: GitHubCLI(home: folder.appendingPathComponent("gh-home"))))

        let list = try repo.pullRequests()
        try expectEqual(list.map(\.title), ["Hello"], "listed")
        let listArgs = read("last-args", in: folder.appendingPathComponent("gh-home"))
        try expect(listArgs.contains("--json") && listArgs.contains("open"), "asks for open pull requests as JSON: \(listArgs)")
        try expect(read("last-dir", in: folder.appendingPathComponent("gh-home")).hasSuffix("/work\n"), "runs in the repository folder")

        try expectEqual(try repo.createPullRequest(title: "My title", body: "Why"), "https://github.com/o/r/pull/4", "address returned")
        let createArgs = read("last-args", in: folder.appendingPathComponent("gh-home"))
        try expect(createArgs.contains("My title") && createArgs.contains("Why"), "title and body passed as arguments: \(createArgs)")
        _ = try expectGitFailure("empty title") { _ = try repo.createPullRequest(title: " ", body: "") }

        try repo.checkOutPullRequest(3)
        try expect(read("last-args", in: folder.appendingPathComponent("gh-home")).contains("checkout"), "checkout asked")

        let noGH = GitRepository(root: work, runner: GitRunner(gh: nil))
        let missing = try expectGitFailure("no gh") { _ = try noGH.pullRequests() }
        try expect(missing.message.contains("not installed"), "explained: \(missing.message)")
    },

    // MARK: Saved repositories

    Check(name: "saved repositories: added once, selected, removed, and kept between runs") {
        let folder = try makeTempFolder("repolist")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RepositoryStore(root: folder)
        try expectEqual(store.load(), RepositoryList(), "empty to start")

        var list = RepositoryList()
        list.add("/a"); list.add("/b"); list.add("/a")
        try expectEqual(list.paths, ["/a", "/b"], "no duplicates")
        try expectEqual(list.selected, "/a", "the one added last is open")
        store.save(list)
        try expectEqual(store.load(), list, "round trip")

        list.remove("/a")
        try expectEqual(list.selected, "/b", "selection moves on")
        list.remove("/b")
        try expect(list.selected == nil && list.paths.isEmpty, "empty again")

        try "{ not json".write(to: store.fileURL, atomically: true, encoding: .utf8)
        try expectEqual(store.load(), RepositoryList(), "a damaged file reads as empty")
    },
]

private extension Optional {
    func orThrow(_ what: String) throws -> Wrapped {
        guard let value = self else { throw CheckFailure(message: "missing \(what)") }
        return value
    }
}

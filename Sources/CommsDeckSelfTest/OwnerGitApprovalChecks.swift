//
//  OwnerGitApprovalChecks.swift
//  CommsDeckSelfTest
//
//  SEC-08: the owner's push (with its version bump), pull-request merge, branch delete
//  and fetch run only under a human approval bound to the exact action captured at the
//  click. Real git in temporary folders; a shell script stands in for `gh`.
//

import CommsDeckCore
import Foundation

private func ownerTempFolder(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-owner-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func withIsolatedGit<T>(_ body: () throws -> T) rethrows -> T {
    let keys = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_AUTHOR_NAME": "Check Author", "GIT_AUTHOR_EMAIL": "author@example.com",
                "GIT_COMMITTER_NAME": "Check Committer", "GIT_COMMITTER_EMAIL": "committer@example.com"]
    for (key, value) in keys { setenv(key, value, 1) }
    defer { for key in keys.keys { unsetenv(key) } }
    return try body()
}

private func put(_ text: String, _ name: String, in folder: URL) throws {
    try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
}

private func contents(_ name: String, in folder: URL) -> String {
    (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
}

/// A clock the broker reads, so expiry can be tested exactly.
private final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

/// Runs `body`, expects the gate to refuse with `reason`, and returns nothing.
private func expectRefused(_ reason: ActionApprovalDenial, _ message: String,
                           line: Int = #line, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch let denied as ActionGateDenied {
        try expectEqual(denied.decision.result, .denied(.approval(reason)), "\(message) (line \(line))")
        return
    }
    throw CheckFailure(message: "\(message): the action ran (OwnerGitApprovalChecks.swift:\(line))")
}

/// A repository `mine` with a VERSION file, one commit, and a bare `remote.git`.
private func ownerFixture(_ base: URL, runner: GitRunner) throws -> (repo: GitRepository, remote: URL) {
    let remote = base.appendingPathComponent("remote.git")
    _ = runner.run(["init", "-q", "--template=", "--bare", "-b", "main", remote.path], in: base)
    let mine = base.appendingPathComponent("mine")
    try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
    _ = runner.run(["init", "-q", "--template=", "-b", "main"], in: mine)
    let repo = try GitRepository.locate(mine, runner: runner)
    _ = runner.run(["remote", "add", "origin", remote.path], in: repo.root)
    try put("1.2.3\n", "VERSION", in: repo.root)
    try put("1\n", "a.txt", in: repo.root)
    try repo.stage(["VERSION", "a.txt"])
    try repo.commit(summary: "One", description: "")
    return (repo, remote)
}

private func remoteHead(_ remote: URL, runner: GitRunner, ref: String = "refs/heads/main") -> String {
    runner.run(["rev-parse", "--verify", "-q", ref], in: remote).stdout
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// What the GitHub screen captures at the push click.
private func clickPush(_ repo: GitRepository, kind: VersionChange) throws -> OwnerGitIntent {
    let status = try repo.status()
    return .push(root: repo.root, branch: status.branch ?? "", headOID: status.headOID, upstream: status.upstream,
                 remoteURL: repo.remoteURL(), version: VersionChange.version(in: repo.root), kind: kind)
}

private let pullRequestJSON = """
{"number":7,"title":"Gate merges","body":"","headRefName":"feature","baseRefName":"main",
"author":{"login":"octocat"},"url":"https://github.com/owner/repo/pull/7","isDraft":false,
"updatedAt":"2026-12-01T00:00:00Z","headRefOid":"HEAD_OID","statusCheckRollup":[]}
"""

let ownerGitApprovalChecks: [Check] = [

    Check(name: "SEC-08 owner push: changed diff, destination, revoked, expired or non-human approval does not push or bump") {
        try withIsolatedGit {
            let base = try ownerTempFolder("push-deny")
            defer { try? FileManager.default.removeItem(at: base) }
            let runner = GitRunner(gh: nil)
            let (repo, remote) = try ownerFixture(base, runner: runner)
            let clock = TestClock()
            let broker = ActionPolicyBroker(now: { clock.now })
            let headAtClick = try repo.status().headOID

            // Changed diff: a commit lands after the click.
            let clicked = try clickPush(repo, kind: .fix)
            try put("2\n", "a.txt", in: repo.root)
            try repo.stage(["a.txt"])
            try repo.commit(summary: "Two", description: "")
            try expectRefused(.diffMismatch, "a new commit after the click") {
                try repo.push(branch: "main", hasUpstream: false, bumping: .fix,
                              approval: clicked.humanApproval(now: clock.now), broker: broker)
            }
            // Changed diff: the version change kind differs from the one approved.
            let fixClick = try clickPush(repo, kind: .fix)
            try expectRefused(.diffMismatch, "a feature bump under a fix approval") {
                try repo.push(branch: "main", hasUpstream: false, bumping: .feature,
                              approval: fixClick.humanApproval(now: clock.now), broker: broker)
            }
            // Changed destination: the remote moved after the click.
            let other = base.appendingPathComponent("other.git")
            _ = runner.run(["init", "-q", "--template=", "--bare", "-b", "main", other.path], in: base)
            _ = runner.run(["remote", "set-url", "origin", other.path], in: repo.root)
            try expectRefused(.destinationMismatch, "the remote changed after the click") {
                try repo.push(branch: "main", hasUpstream: false, bumping: .fix,
                              approval: fixClick.humanApproval(now: clock.now), broker: broker)
            }
            _ = runner.run(["remote", "set-url", "origin", remote.path], in: repo.root)

            let current = try clickPush(repo, kind: .fix)
            // Not a human grant.
            let model = current.humanApproval(now: clock.now)
            let notHuman = ActionApproval(actor: model.actor, action: model.action, diffFingerprint: model.diffFingerprint,
                                          destination: model.destination, grantID: model.grantID,
                                          expiresAt: model.expiresAt, human: false)
            try expectRefused(.humanRequired(.gitPush), "a non-human approval") {
                try repo.push(branch: "main", hasUpstream: false, bumping: .fix, approval: notHuman, broker: broker)
            }
            // Revoked grant.
            let revoked = current.humanApproval(grantID: "grant-revoked", now: clock.now)
            broker.revoke(grantID: "grant-revoked")
            try expectRefused(.revoked("grant-revoked"), "a revoked grant") {
                try repo.push(branch: "main", hasUpstream: false, bumping: .fix, approval: revoked, broker: broker)
            }
            // Expired, exactly at expiry.
            let expiring = current.humanApproval(now: clock.now, lifetime: 60)
            clock.now = expiring.expiresAt
            try expectRefused(.expired, "an approval at its expiry") {
                try repo.push(branch: "main", hasUpstream: false, bumping: .fix, approval: expiring, broker: broker)
            }

            try expectEqual(remoteHead(remote, runner: runner), "", "nothing reached the remote")
            try expectEqual(contents("VERSION", in: repo.root), "1.2.3\n", "VERSION was not bumped")
            let headNow = try repo.status().headOID
            try expect(headNow != headAtClick, "the post-click commit is the only new one")
            try expectEqual(broker.decisions.filter { $0.permit != nil }.count, 0, "no permit was issued")
            try expect(broker.decisions.allSatisfy { $0.actor == "owner" }, "every decision is the owner's")
        }
    },

    Check(name: "SEC-08 owner push: a matching human approval bumps VERSION and pushes, and stays valid until expiry") {
        try withIsolatedGit {
            let base = try ownerTempFolder("push-run")
            defer { try? FileManager.default.removeItem(at: base) }
            let runner = GitRunner(gh: nil)
            let (repo, remote) = try ownerFixture(base, runner: runner)
            let broker = ActionPolicyBroker()
            let approval = try clickPush(repo, kind: .fix).humanApproval()
            try expect(approval.human && approval.actor == "owner" && approval.action == .gitPush, "owner human push grant")
            let version = try repo.push(branch: "main", hasUpstream: false, bumping: .fix, approval: approval, broker: broker)
            try expectEqual(version, "1.2.4", "the approved bump")
            try expectEqual(contents("VERSION", in: repo.root), "1.2.4\n", "VERSION written")
            try expectEqual(remoteHead(remote, runner: runner), try repo.status().headOID ?? "?", "bump commit pushed")
            let allowed = broker.decisions.compactMap(\.permit)
            try expectEqual(allowed.map(\.approvalGrantID), [approval.grantID], "one permit naming the grant")
            // The pushed state now differs from the approved one, so reuse is refused.
            try expectRefused(.diffMismatch, "the same approval after the push") {
                try repo.push(branch: "main", hasUpstream: true, bumping: .fix, approval: approval, broker: broker)
            }
        }
    },

    Check(name: "SEC-08 owner fetch: a changed remote set or revoked grant does not fetch; a match fetches") {
        try withIsolatedGit {
            let base = try ownerTempFolder("fetch")
            defer { try? FileManager.default.removeItem(at: base) }
            let runner = GitRunner(gh: nil)
            let (repo, remote) = try ownerFixture(base, runner: runner)
            try repo.push(branch: "main", hasUpstream: false)
            // Someone else pushes a commit.
            let theirs = base.appendingPathComponent("theirs")
            _ = runner.run(["clone", "-q", remote.path, theirs.path], in: base)
            let other = try GitRepository.locate(theirs, runner: runner)
            try put("2\n", "b.txt", in: other.root)
            try other.stage(["b.txt"])
            try other.commit(summary: "Theirs", description: "")
            try other.push(branch: "main", hasUpstream: true)
            let theirHead = remoteHead(remote, runner: runner)
            let tracking = { runner.run(["rev-parse", "refs/remotes/origin/main"], in: repo.root).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines) }
            let before = tracking()
            let broker = ActionPolicyBroker()

            let clicked = OwnerGitIntent.fetch(root: repo.root, remotes: try repo.remotes(), remoteURL: repo.remoteURL())
            try expectEqual(clicked.action, .fetchURL, "fetch is network.fetch")
            _ = runner.run(["remote", "add", "extra", theirs.path], in: repo.root)
            try expectRefused(.diffMismatch, "a remote added after the click") {
                try repo.fetch(approval: clicked.humanApproval(), broker: broker)
            }
            _ = runner.run(["remote", "remove", "extra"], in: repo.root)
            let revoked = clicked.humanApproval(grantID: "fetch-grant")
            broker.revoke(grantID: "fetch-grant")
            try expectRefused(.revoked("fetch-grant"), "a revoked fetch grant") {
                try repo.fetch(approval: revoked, broker: broker)
            }
            try expectRefused(.actionMismatch, "a fetch approved for another action is not a fetch grant") {
                let push = try clickPush(repo, kind: .fix).humanApproval()
                try repo.fetch(approval: push, broker: broker)
            }
            try expectEqual(tracking(), before, "nothing was fetched")

            try repo.fetch(approval: clicked.humanApproval(), broker: broker)
            try expectEqual(tracking(), theirHead, "the matching approval fetched")
        }
    },

    Check(name: "SEC-08 owner branch delete: a moved tip, a forced delete or an expired grant keeps the branch; a match deletes") {
        try withIsolatedGit {
            let base = try ownerTempFolder("delete")
            defer { try? FileManager.default.removeItem(at: base) }
            let runner = GitRunner(gh: nil)
            let (repo, _) = try ownerFixture(base, runner: runner)
            try repo.createBranch("other")
            try repo.switchBranch(try repo.branches().first { $0.name == "main" }.orThrow("main"))
            let clock = TestClock()
            let broker = ActionPolicyBroker(now: { clock.now })
            let tip = { try repo.branches().first { !$0.isRemote && $0.name == "other" }?.shortHash }

            let clicked = OwnerGitIntent.deleteBranch(root: repo.root, name: "other", tip: try tip(), force: false)
            try expectRefused(.diffMismatch, "a force delete under a safe-delete approval") {
                try repo.deleteBranch("other", force: true, approval: clicked.humanApproval(now: clock.now), broker: broker)
            }
            let expiring = clicked.humanApproval(now: clock.now, lifetime: 10)
            clock.now = expiring.expiresAt.addingTimeInterval(1)
            try expectRefused(.expired, "an expired delete grant") {
                try repo.deleteBranch("other", force: false, approval: expiring, broker: broker)
            }
            // The branch tip moves after the click.
            try put("3\n", "c.txt", in: repo.root)
            try repo.stage(["c.txt"])
            try repo.commit(summary: "Three", description: "")
            _ = runner.run(["branch", "-f", "other", "HEAD"], in: repo.root)
            try expectRefused(.diffMismatch, "a branch whose tip moved after the click") {
                try repo.deleteBranch("other", force: false, approval: clicked.humanApproval(now: clock.now), broker: broker)
            }
            let kept = try tip()
            try expect(kept != nil, "the branch is still there")

            let now = OwnerGitIntent.deleteBranch(root: repo.root, name: "other", tip: try tip(), force: false)
            try repo.deleteBranch("other", force: false, approval: now.humanApproval(now: clock.now), broker: broker)
            let gone = try tip()
            try expect(gone == nil, "the matching approval deleted the branch")
        }
    },

    Check(name: "SEC-08 owner PR merge: a moved head or another PR's grant does not merge; a match merges at that head") {
        let base = try ownerTempFolder("merge")
        defer { try? FileManager.default.removeItem(at: base) }
        let home = base.appendingPathComponent("gh-home")
        let gh = home.appendingPathComponent("bin/gh")
        try FileManager.default.createDirectory(at: gh.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        DIR="\(base.path)"
        case "$2" in
          view) cat "$DIR/pr.json" ;;
          merge) printf '%s\\n' "$@" >> "$DIR/merged" ;;
          *) exit 1 ;;
        esac
        """.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
        let repo = GitRepository(root: base, runner: GitRunner(gh: GitHubCLI(home: home)))
        let remote = GitHubRemote(owner: "owner", name: "repo")
        try put(pullRequestJSON.replacingOccurrences(of: "HEAD_OID", with: "aaaa1111"), "pr.json", in: base)
        let review = try (PullRequestReview.parseList("[\(contents("pr.json", in: base))]")?.first).orThrow("review")
        let broker = ActionPolicyBroker()

        // What the screen captures at the Merge click.
        let clicked = OwnerGitIntent.mergePullRequest(review, in: remote)
        try expectEqual(clicked.action, .mergePullRequest, "merge is github.pr.merge")
        try expect(clicked.destination.contains("github.com/owner/repo#7"), "destination names the PR")
        try expectEqual(try repo.currentMergeIntent(7, in: remote), clicked, "live intent matches before any change")

        try put(pullRequestJSON.replacingOccurrences(of: "HEAD_OID", with: "bbbb2222"), "pr.json", in: base)
        try expectRefused(.diffMismatch, "a PR head pushed after the click") {
            try repo.mergePullRequest(review, in: remote, approval: clicked.humanApproval(), broker: broker)
        }
        try put(pullRequestJSON.replacingOccurrences(of: "HEAD_OID", with: "aaaa1111"), "pr.json", in: base)
        let otherRemote = OwnerGitIntent.mergePullRequest(review, in: GitHubRemote(owner: "owner", name: "fork"))
        try expectRefused(.destinationMismatch, "a grant for the same PR number in another repository") {
            try repo.mergePullRequest(review, in: remote, approval: otherRemote.humanApproval(), broker: broker)
        }
        try expectRefused(.actionMismatch, "a fetch grant used for a merge") {
            let fetch = OwnerGitIntent.fetch(root: base, remotes: [], remoteURL: nil).humanApproval()
            try repo.mergePullRequest(review, in: remote, approval: fetch, broker: broker)
        }
        try expectEqual(contents("merged", in: base), "", "gh pr merge never ran")

        try repo.mergePullRequest(review, in: remote, approval: clicked.humanApproval(), broker: broker)
        let merged = contents("merged", in: base)
        try expect(merged.contains("--match-head-commit\naaaa1111"), "merged at the approved head: \(merged)")
    },

    Check(name: "SEC-08 SubagentRole.legacyCaller is public to other modules") {
        let role = SubagentRole.suborbital(orbitalPath: "Pilot/Lint", orbitalKind: "claude")
        try expectEqual(role.legacyCaller, "claude", "read from the self-test module")
    },
]

private extension Optional {
    func orThrow(_ what: String) throws -> Wrapped {
        guard let value = self else { throw CheckFailure(message: "missing \(what)") }
        return value
    }
}

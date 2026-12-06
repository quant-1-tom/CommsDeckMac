import CommsDeckCore
import Foundation

let pullRequestReviewChecks: [Check] = [
    Check(name: "PR review parses gh list JSON and both check formats") {
        let review = try pullRequestFixture(checks: """
        [{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"},
         {"__typename":"StatusContext","state":"SUCCESS"}]
        """)
        try expectEqual(review.id, 42, "number")
        try expectEqual(review.request.title, "Handle retries", "title")
        try expectEqual(review.request.headRef, "fix/retry", "head branch")
        try expectEqual(review.request.baseRef, "main", "base branch")
        try expectEqual(review.request.author, "octocat", "author")
        try expectEqual(review.request.url, "https://github.com/owner/repo/pull/42", "link")
        try expectEqual(review.checks, .passed, "check summary")
        try expect(review.allows(.merge, viewer: nil), "a ready PR with passing checks can merge")
    },
    Check(name: "PR review blocks merge on draft, failed, pending, or unavailable checks") {
        let draft = try pullRequestFixture(checks: "[]", draft: true)
        try expect(draft.request.isDraft, "draft status")
        try expect(draft.allows(.ready, viewer: nil), "a draft can be marked ready")
        try expect(!draft.allows(.merge, viewer: nil), "draft cannot merge")

        let ready = try pullRequestFixture(checks: "[]")
        try expectEqual(ready.checks, .none, "empty rollup")
        try expect(!ready.allows(.ready, viewer: nil), "already ready")
        try expect(ready.allows(.merge, viewer: nil), "no checks is a valid rollup")

        let cases: [(String, PullRequestReview.Checks)] = [
            (#"[{"status":"IN_PROGRESS","conclusion":""}]"#, .pending),
            (#"[{"state":"FAILURE"},{"status":"QUEUED","conclusion":""}]"#, .failing),
            (#"[{"status":"COMPLETED","conclusion":"CANCELLED"}]"#, .failing),
            (#"[{"state":"ERROR"}]"#, .failing),
            ("null", .unknown),
            (#"[{"state":"FUTURE_VALUE"}]"#, .unknown)
        ]
        for (checks, expected) in cases {
            let review = try pullRequestFixture(checks: checks)
            try expectEqual(review.checks, expected, checks)
            try expect(!review.allows(.merge, viewer: nil), "merge blocked for \(checks)")
        }
    },
    Check(name: "PR review blocks self-approval and requires the signed-in login") {
        let review = try pullRequestFixture(checks: "[]")
        try expect(!review.allows(.approve, viewer: "OctoCat"), "same login, case-insensitive")
        try expect(!review.allows(.approve, viewer: nil), "identity unavailable")
        try expect(review.allows(.approve, viewer: "reviewer"), "another account can approve")
    },
    Check(name: "PR review rejects malformed list payloads and accepts an empty list") {
        try expect(PullRequestReview.parseList("{}") == nil, "malformed list")
        try expect(PullRequestReview.parseList(#"[{"number":1,"title":"Missing draft status"}]"#) == nil,
                   "required fields")
        try expectEqual(PullRequestReview.parseList("[]"), [], "no open PRs")
    },
    // UI-07: the review screen's base commit comes only from a ref git already has. The app's
    // `GitHubModel.localBaseOID` runs exactly this command; a missing ref must give nothing (Unknown).
    Check(name: "UI-07 base commit is read from a local remote-tracking ref only, else nothing") {
        try uiReviewWithGit { repo, runner in
            let head = runner.run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: repo.root)
                .stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            try expectEqual(head.count, 40, "fixture has a commit")
            let missing = runner.run(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/main^{commit}"], in: repo.root)
            try expect(missing.status != 0, "no local copy of the base ref")
            try expectEqual(missing.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "", "no SHA invented")
            _ = runner.run(["update-ref", "refs/remotes/origin/main", head], in: repo.root)
            let found = runner.run(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/main^{commit}"], in: repo.root)
            try expectEqual(found.status, 0, "base ref resolves")
            try expectEqual(found.stdout.trimmingCharacters(in: .whitespacesAndNewlines), head, "real base SHA")
        }
        try expect(!PullRequestReview.jsonFields.contains("baseRefOid"),
                   "GitHub's list is not a base SHA source; the screen reads git")
    },
    Check(name: "UI-07 conflicts come only from git's unmerged records; none reported is not clean") {
        let unmerged = GitStatus.parse(
            "# branch.oid 1111111111111111111111111111111111111111\0# branch.head fix/retry\0" +
            "u UU N... 100644 100644 100644 100644 aaaa bbbb cccc both.txt\0" +
            "1 .M N... 100644 100644 100644 dddd eeee edited.txt\0"
        )
        try expectEqual(unmerged.branch, "fix/retry", "head branch for the PR match")
        try expectEqual(unmerged.changes.filter(\.isConflicted).map(\.path), ["both.txt"], "git-reported conflict")
        try expectEqual(unmerged.changes.first { $0.path == "both.txt" }?.badge, "U", "conflict badge")
        let plain = GitStatus.parse("# branch.head fix/retry\0")
        try expect(plain.changes.isEmpty && !plain.changes.contains(where: \.isConflicted),
                   "no unmerged records: the screen shows Unknown, not clean")
    },
    Check(name: "UI-07 merge permission and the check summary are unchanged by the review screen") {
        let passed = try pullRequestFixture(checks: #"[{"state":"SUCCESS"}]"#)
        try expect(passed.allows(.merge, viewer: nil), "passing checks still merge")
        let unknown = try pullRequestFixture(checks: "null")
        try expectEqual(unknown.checks, .unknown, "missing rollup is unknown, not passed")
        try expect(!unknown.allows(.merge, viewer: nil), "unknown checks still block merge")
        let noHead = PullRequestReview.parseList(#"""
        [{"number":9,"title":"No head","headRefName":"x","baseRefName":"main","author":{"login":""},
        "url":"","isDraft":false,"statusCheckRollup":[]}]
        """#)?.first
        try expectEqual(noHead?.request.author, "", "missing author stays empty (shown as Unknown)")
        try expect(noHead.map { !$0.allows(.merge, viewer: nil) } ?? false, "missing head commit still blocks merge")
    }
]

private func uiReviewWithGit(_ body: (GitRepository, GitRunner) throws -> Void) throws {
    let keys = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_AUTHOR_NAME": "Check Author", "GIT_AUTHOR_EMAIL": "author@example.com",
                "GIT_COMMITTER_NAME": "Check Committer", "GIT_COMMITTER_EMAIL": "committer@example.com"]
    for (key, value) in keys { setenv(key, value, 1) }
    defer { for key in keys.keys { unsetenv(key) } }
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-ui07-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let runner = GitRunner(gh: nil)
    _ = runner.run(["init", "-q", "--template=", "-b", "main"], in: folder)
    let repo = try GitRepository.locate(folder, runner: runner)
    try "1\n".write(to: repo.root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try repo.stage(["a.txt"])
    try repo.commit(summary: "One", description: "")
    try body(repo, runner)
}

private func pullRequestFixture(checks: String, draft: Bool = false) throws -> PullRequestReview {
    let json = "[\(pullRequestFixtureJSON(checks: checks, draft: draft))]"
    guard let review = PullRequestReview.parseList(json)?.first else {
        throw CheckFailure(message: "Could not parse review fixture.")
    }
    return review
}

private func pullRequestFixtureJSON(checks: String, draft: Bool = false) -> String {
    """
    {"number":42,"title":"Handle retries","headRefName":"fix/retry","baseRefName":"main",
    "author":{"login":"octocat"},"url":"https://github.com/owner/repo/pull/42",
    "isDraft":\(draft),"headRefOid":"1234","statusCheckRollup":\(checks)}
    """
}

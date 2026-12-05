import CommsDeckCore
import Foundation

// Run with the shared self-check harness. The report includes the compile command.
@main
struct PullRequestReviewChecks {
    static func main() {
        exit(runChecks([
            Check(name: "PR review parses gh list JSON and both check formats") {
                let review = try fixture(checks: """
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
                let draft = try fixture(checks: "[]", draft: true)
                try expect(draft.request.isDraft, "draft status")
                try expect(draft.allows(.ready, viewer: nil), "a draft can be marked ready")
                try expect(!draft.allows(.merge, viewer: nil), "draft cannot merge")

                let ready = try fixture(checks: "[]")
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
                    let review = try fixture(checks: checks)
                    try expectEqual(review.checks, expected, checks)
                    try expect(!review.allows(.merge, viewer: nil), "merge blocked for \(checks)")
                }
            },
            Check(name: "PR review blocks self-approval and requires the signed-in login") {
                let review = try fixture(checks: "[]")
                try expect(!review.allows(.approve, viewer: "OctoCat"), "same login, case-insensitive")
                try expect(!review.allows(.approve, viewer: nil), "identity unavailable")
                try expect(review.allows(.approve, viewer: "reviewer"), "another account can approve")
            },
            Check(name: "PR review rejects malformed list payloads and accepts an empty list") {
                try expect(PullRequestReview.parseList("{}") == nil, "malformed list")
                try expect(PullRequestReview.parseList(#"[{"number":1,"title":"Missing draft status"}]"#) == nil,
                           "required fields")
                try expectEqual(PullRequestReview.parseList("[]"), [], "no open PRs")
            }
        ]) == 0 ? 0 : 1)
    }

    private static func fixture(checks: String, draft: Bool = false) throws -> PullRequestReview {
        let json = "[\(fixtureJSON(checks: checks, draft: draft))]"
        guard let review = PullRequestReview.parseList(json)?.first else {
            throw CheckFailure(message: "Could not parse review fixture.")
        }
        return review
    }

    private static func fixtureJSON(checks: String, draft: Bool = false) -> String {
        """
        {"number":42,"title":"Handle retries","headRefName":"fix/retry","baseRefName":"main",
        "author":{"login":"octocat"},"url":"https://github.com/owner/repo/pull/42",
        "isDraft":\(draft),"headRefOid":"1234","statusCheckRollup":\(checks)}
        """
    }
}

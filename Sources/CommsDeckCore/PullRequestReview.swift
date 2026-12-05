import Foundation

public enum PullRequestAction: Sendable {
    case ready, approve, merge
}

public struct PullRequestReview: Equatable, Identifiable, Sendable {
    public enum Checks: String, Sendable {
        case none = "No checks"
        case passed = "Checks passed"
        case pending = "Checks pending"
        case failing = "Checks failing"
        case unknown = "Checks unavailable"
    }

    public let request: PullRequest
    public let checks: Checks
    private let headOID: String

    public var id: Int { request.number }

    public static let jsonFields = PullRequest.jsonFields + ",headRefOid,statusCheckRollup"

    private struct Fields: Decodable {
        let number: Int
        let isDraft: Bool
        let headRefOid: String?
        let statusCheckRollup: [Check]?
    }

    private struct Check: Decodable {
        let state: String?
        let status: String?
        let conclusion: String?

        var result: Checks {
            if let status, status != "COMPLETED" { return .pending }
            switch (conclusion ?? state ?? "").uppercased() {
            case "SUCCESS", "NEUTRAL", "SKIPPED": return .passed
            case "ACTION_REQUIRED", "CANCELLED", "ERROR", "FAILURE", "STALE",
                 "STARTUP_FAILURE", "TIMED_OUT": return .failing
            case "EXPECTED", "PENDING": return .pending
            default: return .unknown
            }
        }
    }

    public static func parseList(_ json: String) -> [PullRequestReview]? {
        guard let requests = PullRequest.parseList(json),
              let fields = try? JSONDecoder().decode([Fields].self, from: Data(json.utf8)),
              fields.map(\.number) == requests.map(\.number) else { return nil }
        return zip(requests, fields).map { request, fields in
            PullRequestReview(
                request: request,
                checks: summarize(fields.statusCheckRollup),
                headOID: fields.headRefOid ?? ""
            )
        }
    }

    private static func summarize(_ checks: [Check]?) -> Checks {
        guard let checks else { return .unknown }
        let results = checks.map(\.result)
        if results.contains(.failing) { return .failing }
        if results.contains(.unknown) { return .unknown }
        if results.contains(.pending) { return .pending }
        return results.isEmpty ? .none : .passed
    }

    public func allows(_ action: PullRequestAction, viewer: String?) -> Bool {
        switch action {
        case .ready:
            return request.isDraft
        case .approve:
            guard let viewer, !viewer.isEmpty, !request.author.isEmpty else { return false }
            return viewer.caseInsensitiveCompare(request.author) != .orderedSame
        case .merge:
            return !request.isDraft && !headOID.isEmpty && (checks == .passed || checks == .none)
        }
    }

    fileprivate func arguments(for action: PullRequestAction) -> [String] {
        let number = String(request.number)
        switch action {
        case .ready: return ["pr", "ready", number]
        case .approve: return ["pr", "review", number, "--approve"]
        case .merge: return ["pr", "merge", number, "--merge", "--match-head-commit", headOID]
        }
    }

    fileprivate func matchesMergeTarget(_ review: PullRequestReview) -> Bool {
        id == review.id && headOID == review.headOID && request.baseRef == review.request.baseRef
    }
}

extension GitRepository {
    public func pullRequestReviews(in remote: GitHubRemote) throws -> [PullRequestReview] {
        let json = try performGitHub([
            "pr", "list", "--state", "open", "--limit", "40", "--json", PullRequestReview.jsonFields,
            "--repo", remote.reviewRepository
        ])
        guard let reviews = PullRequestReview.parseList(json) else {
            throw GitError("GitHub's pull request data could not be read.")
        }
        return reviews
    }

    public func pullRequestViewer() throws -> String {
        let login = try performGitHub(["api", "--hostname", "github.com", "user", "--jq", ".login"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !login.isEmpty else { throw GitError("GitHub did not return the signed-in username.") }
        return login
    }

    public func performPullRequestAction(
        _ action: PullRequestAction,
        on review: PullRequestReview,
        in remote: GitHubRemote
    ) throws {
        let viewer = action == .approve ? try pullRequestViewer() : nil
        guard review.allows(action, viewer: viewer) else {
            throw GitError("This action is unavailable for pull request #\(review.id).")
        }
        if action == .merge {
            let json = try performGitHub([
                "pr", "view", String(review.id), "--json", PullRequestReview.jsonFields,
                "--repo", remote.reviewRepository
            ])
            guard let current = PullRequestReview.parseList("[\(json)]")?.first,
                  current.matchesMergeTarget(review), current.allows(.merge, viewer: nil) else {
                throw GitError("Pull request #\(review.id) changed or its checks no longer allow merging. Review the refreshed details.")
            }
        }
        try performGitHub(review.arguments(for: action) + ["--repo", remote.reviewRepository])
    }

    public func checkOutPullRequest(_ number: Int, in remote: GitHubRemote) throws {
        try performGitHub(["pr", "checkout", String(number), "--repo", remote.reviewRepository], timeout: 180)
    }
}

private extension GitHubRemote {
    var reviewRepository: String { "github.com/\(owner)/\(name)" }
}

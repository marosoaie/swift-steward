import GitHubAPI

/// A host in memory for one pull request, for tests: it keeps the pull
/// request's summary comments and review comments, and records every
/// request a run sends.
///
/// It answers as `GitHubHost` does: comments oldest first, a comment
/// longer than `maximumSummarySize` refused as `.rejected` (GitHub takes
/// longer review comments; this host holds them to the limit a host
/// promises), an update of a comment that's gone as `.notFound`, and a
/// deletion of one as `false`.
/// Another pull request's number gets `.notFound`, as on GitHub. Comments
/// it posts are by `github-actions[bot]`, with ids counting up from 1, or
/// from above the review comments it starts with. Given the lines the
/// diff shows, it refuses a whole review for one comment on another line,
/// or on a file the diff doesn't show, as GitHub does; without them, it
/// takes a review comment on any line.
///
/// ```swift
/// let host = FakePullRequestHost(pullRequest: context.pullRequest)
/// let outcome = await Checks.run(on: context, postingTo: host)
/// #expect(await host.comments.map(\.body) == [outcome.summary])
/// ```
public actor FakePullRequestHost: PullRequestHost {
    /// A request a run sent, with what it asked for.
    ///
    /// Minor releases may add cases, so a `switch` over one needs an
    /// `@unknown default`.
    #if hasAttribute(nonexhaustive)
    @nonexhaustive
    #endif
    public enum Request: Sendable, Hashable {
        /// `pullRequest(number:)`, which a run sends before each write to
        /// check that the head hasn't moved.
        case pullRequest(number: Int)
        /// `summaryComments(onPullRequest:)`.
        case summaryComments(pullRequest: Int)
        /// `createSummaryComment(onPullRequest:body:)`.
        case createSummaryComment(pullRequest: Int, body: String)
        /// `updateSummaryComment(_:body:)`.
        case updateSummaryComment(SummaryComment.ID, body: String)
        /// `deleteSummaryComment(_:)`.
        case deleteSummaryComment(SummaryComment.ID)
        /// `reviewComments(onPullRequest:)`.
        case reviewComments(pullRequest: Int)
        /// `createReview(onPullRequest:commit:comments:)`.
        case createReview(pullRequest: Int, commit: String, comments: [ReviewComment.Draft])
        /// `updateReviewComment(_:body:)`.
        case updateReviewComment(ReviewComment.ID, body: String)
        /// `deleteReviewComment(_:)`.
        case deleteReviewComment(ReviewComment.ID)
    }

    /// What `GitHubHost` takes: 65,536 bytes less its marker line, for a
    /// run without an id.
    @usableFromInline
    static let gitHubMaximumSummarySize = GitHubHost.stewardMaximumSummarySize

    /// The most UTF-8 bytes a summary comment or a review comment may have.
    nonisolated public let maximumSummarySize: Int
    /// The pull request, with its head where the last `push(_:)` left it.
    public private(set) var pullRequest: PullRequest
    /// The summary comments on the pull request, oldest first.
    public private(set) var comments: [SummaryComment]
    /// The review comments on the pull request, oldest first.
    public private(set) var reviewComments: [ReviewComment]
    /// The lines a review comment may be on, by path, as the pull
    /// request's diff shows them at its head; nil for any line.
    public private(set) var reviewableLineNumbers: ChangedLineNumbers?
    /// Every request so far, in the order they came.
    public private(set) var requests: [Request] = []
    private var nextID: Int64
    private var nextReviewCommentID: Int64
    private var reviews = 0

    /// Creates a host for `pullRequest`, with summary comments already
    /// posted when `comments` has any, as after earlier runs.
    ///
    /// - Parameters:
    ///   - pullRequest: The pull request the host serves; a run's context
    ///     should have the same one, as `Context.fixture(diff:)`'s and
    ///     the default here do when neither is given.
    ///   - comments: The text of the summary comments already on the pull
    ///     request, oldest first: one for a pull request a run has
    ///     commented on, more after two runs raced.
    ///   - reviewComments: Steward's review comments already on the pull
    ///     request, oldest first, as earlier runs left them; one whose
    ///     `line` is nil is outdated.
    ///   - reviewableLineNumbers: The lines a review comment may be on, by
    ///     path; nil, the default, for any line. A context's
    ///     `git.changedLineNumbers` are lines a diff shows.
    ///   - maximumSummarySize: The most UTF-8 bytes a summary comment or a
    ///     review comment may have; by default what `GitHubHost` takes for
    ///     a run without `--id`, as a fixture run is, so a run cuts the
    ///     summary where it would on GitHub.
    public init(
        pullRequest: PullRequest = .fixture(),
        comments: [String] = [],
        reviewComments: [ReviewComment] = [],
        reviewableLineNumbers: ChangedLineNumbers? = nil,
        maximumSummarySize: Int = FakePullRequestHost.gitHubMaximumSummarySize,
    ) {
        self.pullRequest = pullRequest
        self.reviewableLineNumbers = reviewableLineNumbers
        self.maximumSummarySize = maximumSummarySize
        self.comments = comments.enumerated().map { offset, body in
            Self.comment(id: Int64(offset) + 1, body: body, on: pullRequest)
        }
        self.reviewComments = reviewComments
        nextID = Int64(comments.count) + 1
        nextReviewCommentID = (reviewComments.map(\.id.rawValue).max() ?? 0) + 1
    }

    /// Moves the pull request's head to `commit`, as a push does: a run
    /// for the old head then stops before writing.
    ///
    /// Given the lines the new head's diff shows, they replace the host's,
    /// and each review comment on a line they don't hold becomes outdated,
    /// with no line, as GitHub's do when a push changes their lines; the
    /// others keep their lines.
    public func push(_ commit: String, reviewableLineNumbers: ChangedLineNumbers? = nil) {
        pullRequest.head.commit = commit
        guard let reviewableLineNumbers else { return }
        self.reviewableLineNumbers = reviewableLineNumbers
        reviewComments = reviewComments.map { comment in
            var moved = comment
            if let line = comment.line, !reviewableLineNumbers.contains(line: line, in: comment.path) {
                moved.line = nil
            }
            return moved
        }
    }

    /// The pull request, when `number` is its number.
    public func pullRequest(number: Int) async throws -> PullRequest {
        requests.append(.pullRequest(number: number))
        try requirePullRequest(number, operation: "pulls/get")
        return pullRequest
    }

    /// The summary comments, when `number` is the pull request's number.
    public func summaryComments(onPullRequest number: Int) async throws -> [SummaryComment] {
        requests.append(.summaryComments(pullRequest: number))
        try requirePullRequest(number, operation: "issues/list-comments")
        return comments
    }

    /// Posts a summary comment, unless `body` is too long or `number`
    /// isn't the pull request's.
    public func createSummaryComment(onPullRequest number: Int, body: String) async throws -> SummaryComment {
        let operation = "issues/create-comment"
        requests.append(.createSummaryComment(pullRequest: number, body: body))
        try requirePullRequest(number, operation: operation)
        try requireFitting(body, operation: operation)
        let comment = Self.comment(id: nextID, body: body, on: pullRequest)
        nextID += 1
        comments.append(comment)
        return comment
    }

    /// Replaces a summary comment's text, unless it's gone or `body` is
    /// too long.
    public func updateSummaryComment(_ id: SummaryComment.ID, body: String) async throws -> SummaryComment {
        let operation = "issues/update-comment"
        requests.append(.updateSummaryComment(id, body: body))
        guard let index = comments.firstIndex(where: { $0.id == id }) else {
            throw PullRequestHostError(kind: .notFound, operation: operation, message: "No comment \(id).")
        }
        try requireFitting(body, operation: operation)
        comments[index].body = body
        return comments[index]
    }

    /// Deletes a summary comment, and returns whether it was there.
    @discardableResult
    public func deleteSummaryComment(_ id: SummaryComment.ID) async throws -> Bool {
        requests.append(.deleteSummaryComment(id))
        let count = comments.count
        comments.removeAll { $0.id == id }
        return comments.count < count
    }

    /// Steward's review comments, when `number` is the pull request's
    /// number.
    public func reviewComments(onPullRequest number: Int) async throws -> [ReviewComment] {
        requests.append(.reviewComments(pullRequest: number))
        try requirePullRequest(number, operation: "pulls/list-review-comments")
        return reviewComments
    }

    /// Posts the comments as one review, unless there are none, one is too
    /// long or on a line the diff doesn't show, or `number` isn't the pull
    /// request's, and returns the review: its page, and its author, always
    /// `github-actions[bot]`.
    @discardableResult
    public func createReview(
        onPullRequest number: Int,
        commit: String,
        comments: [ReviewComment.Draft],
    ) async throws -> PullRequestReview {
        let operation = "pulls/create-review"
        requests.append(.createReview(pullRequest: number, commit: commit, comments: comments))
        try requirePullRequest(number, operation: operation)
        guard !comments.isEmpty else {
            throw PullRequestHostError(kind: .rejected, operation: operation, message: "A review needs a comment.")
        }
        try comments.forEach { try requireFitting($0.body, operation: operation) }
        if
            let reviewableLineNumbers,
            let outside = comments.first(where: { !reviewableLineNumbers.contains(line: $0.line, in: $0.path) }) {
            let unresolved = reviewableLineNumbers.ranges(in: outside.path).isEmpty ? "Path" : "Line"
            throw PullRequestHostError(
                kind: .rejected,
                operation: operation,
                message: "Unprocessable Entity: \(unresolved) could not be resolved",
            )
        }
        reviewComments += comments.enumerated().map { offset, draft in
            let id = nextReviewCommentID + Int64(offset)
            return ReviewComment(
                id: ReviewComment.ID(rawValue: id),
                path: draft.path,
                line: draft.line,
                body: draft.body,
                author: "github-actions[bot]",
                webURL: "\(pullRequest.webURL)#discussion_r\(id)",
            )
        }
        nextReviewCommentID += Int64(comments.count)
        reviews += 1
        return PullRequestReview(
            webURL: "\(pullRequest.webURL)#pullrequestreview-\(reviews)",
            author: "github-actions[bot]",
        )
    }

    /// Replaces a review comment's text, unless it's gone or `body` is too
    /// long.
    public func updateReviewComment(_ id: ReviewComment.ID, body: String) async throws -> ReviewComment {
        let operation = "pulls/update-review-comment"
        requests.append(.updateReviewComment(id, body: body))
        guard let index = reviewComments.firstIndex(where: { $0.id == id }) else {
            throw PullRequestHostError(kind: .notFound, operation: operation, message: "No review comment \(id).")
        }
        try requireFitting(body, operation: operation)
        reviewComments[index].body = body
        return reviewComments[index]
    }

    /// Deletes a review comment, and returns whether it was there.
    @discardableResult
    public func deleteReviewComment(_ id: ReviewComment.ID) async throws -> Bool {
        requests.append(.deleteReviewComment(id))
        let count = reviewComments.count
        reviewComments.removeAll { $0.id == id }
        return reviewComments.count < count
    }

    private func requirePullRequest(_ number: Int, operation: String) throws {
        guard number == pullRequest.number else {
            throw PullRequestHostError(
                kind: .notFound,
                operation: operation,
                message: "No pull request #\(number); this host serves #\(pullRequest.number).",
            )
        }
    }

    private func requireFitting(_ body: String, operation: String) throws {
        guard body.utf8.count <= maximumSummarySize else {
            throw PullRequestHostError(
                kind: .rejected,
                operation: operation,
                message: "The comment has \(body.utf8.count) bytes, more than the \(maximumSummarySize) it may have.",
            )
        }
    }

    private static func comment(id: Int64, body: String, on pullRequest: PullRequest) -> SummaryComment {
        SummaryComment(
            id: SummaryComment.ID(rawValue: id),
            body: body,
            author: "github-actions[bot]",
            webURL: "\(pullRequest.webURL)#issuecomment-\(id)",
        )
    }
}

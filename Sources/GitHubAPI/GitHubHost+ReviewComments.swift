import OpenAPIRuntime
import PullRequestHosting

extension GitHubHost {
    public func reviewComments(onPullRequest number: Int) async throws -> [ReviewComment] {
        let operation = "pulls/list-review-comments"
        return try await pages(operation, keeping: reviewComment) { page in
            let output = try await client.pullsListReviewComments(
                path: .init(owner: owner, repo: repository, pullNumber: number),
                query: .init(perPage: commentsPerPage, page: page),
            )
            switch output {
            case let .ok(response):
                return try (response.body.json, response.headers.link)
            case let .undocumented(status, payload):
                throw await PullRequestHostError(operation: operation, status: status, undocumented: payload)
            }
        }
    }

    @discardableResult
    public func createReview(
        onPullRequest number: Int,
        commit: String,
        comments: [ReviewComment.Draft],
    ) async throws -> PullRequestReview {
        let operation = "pulls/create-review"
        // GitHub can't delete a submitted review, only its comments, so
        // an empty one would stay on the pull request for good.
        guard !comments.isEmpty else {
            throw PullRequestHostError(kind: .rejected, operation: operation, message: "A review needs a comment.")
        }
        return try await perform(operation) {
            let output = try await client.pullsCreateReview(
                path: .init(owner: owner, repo: repository, pullNumber: number),
                body: .json(.init(
                    commitId: commit,
                    event: .comment,
                    comments: comments.map { comment in
                        .init(
                            path: comment.path,
                            body: marker.marking(comment.body),
                            line: comment.line,
                            side: "RIGHT",
                        )
                    },
                )),
            )
            switch output {
            case let .ok(response):
                let review = try response.body.json
                return PullRequestReview(webURL: review.htmlUrl, author: review.user?.login)
            // The reason, such as "Line could not be resolved", is in
            // `errors`; `message` only says "Unprocessable Entity".
            case let .unprocessableContent(response):
                let error = try response.body.json
                throw PullRequestHostError(
                    operation: operation,
                    status: 422,
                    message: ([error.message] + (error.errors ?? [])).joined(separator: ": "),
                )
            case let .forbidden(response):
                throw try PullRequestHostError(operation: operation, status: 403, message: response.body.json.message)
            case let .undocumented(status, payload):
                throw await PullRequestHostError(operation: operation, status: status, undocumented: payload)
            }
        }
    }

    public func updateReviewComment(_ id: ReviewComment.ID, body: String) async throws -> ReviewComment {
        let operation = "pulls/update-review-comment"
        return try await perform(operation) {
            let output = try await client.pullsUpdateReviewComment(
                path: .init(owner: owner, repo: repository, commentId: id.rawValue),
                body: .json(.init(body: marker.marking(body))),
            )
            switch output {
            case let .ok(response):
                let comment = try response.body.json
                return ReviewComment(comment, body: marker.body(ofMarked: comment.body) ?? comment.body)
            // A comment that's gone answers 404, which the description
            // doesn't declare; it maps to `.notFound` all the same.
            case let .undocumented(status, payload):
                throw await PullRequestHostError(operation: operation, status: status, undocumented: payload)
            }
        }
    }

    @discardableResult
    public func deleteReviewComment(_ id: ReviewComment.ID) async throws -> Bool {
        let operation = "pulls/delete-review-comment"
        return try await perform(operation) {
            let output = try await client.pullsDeleteReviewComment(
                path: .init(owner: owner, repo: repository, commentId: id.rawValue),
            )
            switch output {
            case .noContent:
                return true
            // Already gone, as for a summary comment.
            case .notFound:
                return false
            case let .undocumented(status, payload):
                throw await PullRequestHostError(operation: operation, status: status, undocumented: payload)
            }
        }
    }

    /// The review comment `comment` is, or nil when it isn't one of
    /// Steward's: it lacks the marker line, or it's by someone other than
    /// `summaryAuthor`.
    func reviewComment(_ comment: Components.Schemas.PullRequestReviewComment) -> ReviewComment? {
        guard isBySummaryAuthor(comment.user?.login), let body = marker.body(ofMarked: comment.body) else {
            return nil
        }
        return ReviewComment(comment, body: body)
    }
}

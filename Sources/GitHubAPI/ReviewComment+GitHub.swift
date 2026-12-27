import PullRequestHosting

extension ReviewComment {
    /// The comment GitHub returned, with `body` in place of its text.
    init(_ comment: Components.Schemas.PullRequestReviewComment, body: String) {
        self.init(
            id: ID(rawValue: comment.id),
            path: comment.path,
            line: comment.line,
            body: body,
            author: comment.user?.login,
            webURL: comment.htmlUrl,
        )
    }
}

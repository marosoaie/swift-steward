/// A service that hosts pull requests, seen from one repository: it reads a
/// pull request and keeps Steward's summary comment and review comments on
/// it.
///
/// How a host tells Steward's comments from the others is its own business
/// (`GitHubHost` puts a hidden marker on the first line); callers see only
/// the text they posted. Every method throws `PullRequestHostError` when the
/// host fails or refuses, and `CancellationError` when the task is
/// cancelled.
public protocol PullRequestHost: Sendable {
    /// The most UTF-8 bytes a summary comment's text may have, whatever
    /// the host adds to it (such as its marker) already taken off. Longer
    /// text fails as `.rejected`.
    ///
    /// A review comment's text that's no longer always fits too; a host
    /// may take more.
    var maximumSummarySize: Int { get }

    /// The pull request with the given number.
    func pullRequest(number: Int) async throws -> PullRequest

    /// The summary comments on a pull request, oldest first.
    ///
    /// Usually none or one; more when two runs raced to create one. Reads
    /// every page of the pull request's comments.
    func summaryComments(onPullRequest number: Int) async throws -> [SummaryComment]

    /// Posts a new summary comment with the given text.
    func createSummaryComment(onPullRequest number: Int, body: String) async throws -> SummaryComment

    /// Replaces a summary comment's text.
    ///
    /// Throws a `.notFound` error when the comment is gone, for example
    /// deleted by hand since it was found.
    func updateSummaryComment(_ id: SummaryComment.ID, body: String) async throws -> SummaryComment

    /// Deletes a summary comment, and returns whether this call deleted it.
    ///
    /// Succeeds when the comment is already gone, for example deleted by
    /// another run since it was found, and returns false.
    @discardableResult
    func deleteSummaryComment(_ id: SummaryComment.ID) async throws -> Bool

    /// Steward's review comments on a pull request, oldest first.
    ///
    /// Reads every page of the pull request's review comments.
    func reviewComments(onPullRequest number: Int) async throws -> [ReviewComment]

    /// Posts one review of `commit` with the given comments, so the pull
    /// request's people get one notification for all of them, and returns
    /// the review: its page on the host's website, and who posted it.
    ///
    /// Each comment goes on its line in the head's version of the file.
    /// The host refuses the whole review, as `.rejected`, when there are no
    /// comments, when any comment's text is too long (never when it fits
    /// `maximumSummarySize`), or when any comment's line isn't in the pull
    /// request's diff at `commit`. On GitHub the review holds nothing but
    /// its comments: once they're all deleted, its page is gone too.
    @discardableResult
    func createReview(
        onPullRequest number: Int,
        commit: String,
        comments: [ReviewComment.Draft],
    ) async throws -> PullRequestReview

    /// Replaces a review comment's text.
    ///
    /// Throws a `.notFound` error when the comment is gone, and a
    /// `.rejected` one when `body` is too long (never when it fits
    /// `maximumSummarySize`).
    func updateReviewComment(_ id: ReviewComment.ID, body: String) async throws -> ReviewComment

    /// Deletes a review comment, and returns whether this call deleted it.
    ///
    /// Succeeds when the comment is already gone, and returns false.
    @discardableResult
    func deleteReviewComment(_ id: ReviewComment.ID) async throws -> Bool
}

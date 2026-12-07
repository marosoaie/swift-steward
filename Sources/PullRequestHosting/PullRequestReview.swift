/// A review a host posted on a pull request: its page, and who posted it.
public struct PullRequestReview: Sendable, Hashable {
    /// The review's page on the host's website.
    public var webURL: String
    /// The login of the account that posted the review, the one the
    /// credentials act as; nil when the host didn't say.
    public var author: String?

    /// Creates a review from its page and its author.
    public init(webURL: String, author: String?) {
        self.webURL = webURL
        self.author = author
    }
}

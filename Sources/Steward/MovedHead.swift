import PullRequestHosting

/// The head the pull request moved on to, which stops a posting.
struct MovedHead: Error {
    let head: String
}

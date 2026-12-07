import GitDiffKit
import PullRequestHosting

/// A run's review comments, kept in step with its findings through a host
/// (docs/danger.md, section 9).
///
/// A finding that asks for one (`Finding.postsReviewComment`) and is at a
/// line the pull request adds or rewrites gets a review comment on that
/// line: the first `limit` such findings, in the report's order. Posting
/// lists Steward's review comments, re-reads the pull request, and writes:
///
/// - A comment that already says what a finding says, on its line, stays.
/// - One on a finding's line that says something else is edited to say
///   it; when it was deleted since it was listed, it's posted again.
/// - The findings left get new comments, all in one review of the head
///   commit, so people get one notification.
/// - The comments left are deleted: those of findings that are gone, those
///   GitHub no longer shows on a line, and duplicates.
/// - When the pull request's head is no longer the commit the findings
///   are about, it writes nothing, or nothing more when a retry finds it
///   so: a newer run will post.
///
/// Edits go first and deletions last, so a failure part way leaves no
/// finding without the comment it had. A review that fails doesn't stop
/// the deletions, which only take away comments no finding wants: GitHub
/// refuses a whole review for one line its diff doesn't show, and
/// otherwise a run would keep the comments of fixed findings for as long
/// as that line's finding stays. A request that fails in a way waiting
/// can fix is tried once more after a pause, once the head is checked
/// again, as the summary comment's are. A review whose response was lost
/// can be posted twice; the next run deletes the duplicates.
struct ReviewComments: PullRequestPosting {
    /// What posting did.
    enum Outcome: Sendable {
        /// Brought the review comments in step with the findings.
        case posted(Changes)
        /// The pull request's head moved on to this commit, so posting
        /// stopped: before its first write, or before a write's retry.
        case stale(head: String)
        /// A request failed, even after its retry when it got one.
        case failed(any Error)
    }

    /// How many review comments posting left as they were, edited, posted,
    /// and deleted.
    struct Changes: Sendable, Hashable {
        var kept = 0
        var updated = 0
        var created = 0
        var deleted = 0
        /// The page of the review the new comments went in.
        var review: String?
    }

    /// The most review comments a run keeps on a pull request; the
    /// findings past it are in the summary and the annotations only.
    static let limit = 25

    var host: any PullRequestHost
    var pullRequest: Int
    /// The SHA of the head commit the findings are about.
    var headCommit: String
    var log: Log
    var sleep: @Sendable (Duration) async throws -> Void

    /// Brings Steward's review comments in step with `findings`, of which
    /// those at a line in `changedLineNumbers` get one, and logs what
    /// happened: a failure as a warning. Only cancellation throws; every
    /// other failure is the `failed` outcome.
    ///
    /// `changedLineNumbers` is read only when a finding asks for a review
    /// comment, since it walks the whole diff.
    func post(
        _ findings: [Finding],
        on changedLineNumbers: @autoclosure () -> ChangedLineNumbers
    ) async throws(CancellationError) -> Outcome {
        let outcome: Outcome
        do {
            let asking = findings.contains(where: \.postsReviewComment)
            outcome = try await write(asking ? drafts(for: findings, on: changedLineNumbers()) : [])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            outcome = .failed(error)
        }
        logOutcome(outcome)
        return outcome
    }

    /// The review comments `findings` ask for, and that the host can take:
    /// at a line in `changedLineNumbers`, since GitHub refuses a whole
    /// review for one line its diff doesn't show, no longer than
    /// `maximumSummarySize`, and at most `limit`. Logs how many it leaves
    /// out, and why.
    func drafts(for findings: [Finding], on changedLineNumbers: ChangedLineNumbers) -> [ReviewComment.Draft] {
        let asking = findings.filter(\.postsReviewComment)
        let placed = asking.compactMap { finding -> ReviewComment.Draft? in
            guard let path = finding.location?.path, let line = finding.location?.line,
                  changedLineNumbers.contains(line: line, in: path)
            else { return nil }
            return ReviewComment.Draft(path: path, line: line, body: Self.body(of: finding))
        }
        let fitting = placed.filter { $0.body.utf8.count <= host.maximumSummarySize }
        let drafts = Array(fitting.prefix(Self.limit))
        let reasons = [
            (asking.count - placed.count, "not at a line the pull request adds or rewrites"),
            (placed.count - fitting.count, "too long for a review comment"),
            (fitting.count - drafts.count, "past the \(Self.limit) a run posts"),
        ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        if !reasons.isEmpty {
            let left = asking.count - drafts.count
            log.write("""
                No review comment for \(left == 1 ? "1 finding that asks" : "\(left) findings that ask") \
                for one: \(reasons.joined(separator: ", ")).
                """)
        }
        return drafts
    }

    /// The comment's text: the finding's, after the icon of its table in
    /// the summary, if it has one.
    static func body(of finding: Finding) -> String {
        Summary.tables.first { $0.kind == finding.kind }.map { "\($0.icon) \(finding.text)" } ?? finding.text
    }

    /// What posting changes, from the comments posted and the ones wanted.
    struct Plan {
        var kept: [ReviewComment] = []
        var updates: [(draft: ReviewComment.Draft, comment: ReviewComment)] = []
        var creations: [ReviewComment.Draft]
        var deletions: [ReviewComment]

        init(drafts: [ReviewComment.Draft], comments: [ReviewComment]) {
            creations = drafts
            deletions = comments
            kept = takePairs { $0.path == $1.path && $0.line == $1.line && $0.body == $1.body }.map(\.comment)
            updates = takePairs { $0.path == $1.path && $0.line == $1.line }
        }

        var isEmpty: Bool {
            updates.isEmpty && creations.isEmpty && deletions.isEmpty
        }

        /// Takes each draft left, in order, out of `creations`, with the
        /// first comment left in `deletions` that `matches` it, and
        /// returns the pairs.
        private mutating func takePairs(
            where matches: (ReviewComment.Draft, ReviewComment) -> Bool
        ) -> [(draft: ReviewComment.Draft, comment: ReviewComment)] {
            var pairs: [(draft: ReviewComment.Draft, comment: ReviewComment)] = []
            var unpaired: [ReviewComment.Draft] = []
            // Imperative: a comment pairs with one draft at most, so each
            // pairing changes what the next draft can pair with.
            for draft in creations {
                if let index = deletions.firstIndex(where: { matches(draft, $0) }) {
                    pairs.append((draft, deletions.remove(at: index)))
                } else {
                    unpaired.append(draft)
                }
            }
            creations = unpaired
            return pairs
        }
    }

    private func write(_ drafts: [ReviewComment.Draft]) async throws -> Outcome {
        let comments = try await retrying { try await host.reviewComments(onPullRequest: pullRequest) }
        let plan = Plan(drafts: drafts, comments: comments)
        var changes = Changes(kept: plan.kept.count)
        guard !plan.isEmpty else { return .posted(changes) }
        do {
            // Checked just before writing: a run for an older commit that
            // finishes last mustn't undo a newer run's comments.
            try await checkHead()
            let gone = try await plan.updates.asyncReduce([ReviewComment.Draft]()) { gone, update in
                do {
                    _ = try await retrying(checking: checkHead) {
                        try await host.updateReviewComment(update.comment.id, body: update.draft.body)
                    }
                    return gone
                } catch let error as PullRequestHostError where error.kind == .notFound {
                    return gone + [update.draft]
                }
            }
            changes.updated = plan.updates.count - gone.count
            let creations = plan.creations + gone
            var reviewFailure: PullRequestHostError?
            if !creations.isEmpty {
                do {
                    changes.review = try await retrying(checking: checkHead) {
                        try await host.createReview(onPullRequest: pullRequest, commit: headCommit, comments: creations)
                    }
                    changes.created = creations.count
                } catch let error as PullRequestHostError {
                    reviewFailure = error
                }
            }
            changes.deleted = try await plan.deletions.asyncReduce(0) { count, comment in
                try await retrying(checking: checkHead) { try await host.deleteReviewComment(comment.id) }
                    ? count + 1
                    : count
            }
            if let reviewFailure { throw reviewFailure }
            return .posted(changes)
        } catch let moved as MovedHead {
            return .stale(head: moved.head)
        }
    }

    /// Logs what posting did: a failure as a warning.
    private func logOutcome(_ outcome: Outcome) {
        switch outcome {
        case .posted(let changes):
            let parts = [
                changes.created > 0 ? "posted \(changes.created)\(changes.review.map { " in \($0)" } ?? "")" : nil,
                changes.updated > 0 ? "edited \(changes.updated)" : nil,
                changes.deleted > 0 ? "deleted \(changes.deleted)" : nil,
                changes.kept > 0 ? "left \(changes.kept) unchanged" : nil,
            ].compactMap(\.self)
            log.write(parts.isEmpty
                ? "No review comments to post, and none to delete."
                : "Review comments: \(parts.joined(separator: ", ")).")
        case .stale(let head):
            log.write("""
                The pull request's head is \(head) now, not \(headCommit), so this run stops posting: \
                the run for the newer commit posts its review comments.
                """)
        case .failed(let error):
            log.warning(Self.warning(
                "Couldn't post the review comments",
                for: error,
                then: "Every finding is in the summary comment and this run's log."
            ))
        }
    }
}

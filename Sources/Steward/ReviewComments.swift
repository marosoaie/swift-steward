import GitDiffKit
import PullRequestHosting

/// A run's review comments, kept in step with its findings through a host
/// (docs/danger.md, section 9).
///
/// A finding that asks for one (`Finding.postsReviewComment`), has text,
/// and is at a line the pull request adds or rewrites gets a review
/// comment on that line, `limit` of them at most: first those that keep
/// or edit one of Steward's comments, paired as below, so a new finding
/// never takes the comment of one that's still there, then the rest in
/// the report's order. Posting lists Steward's review comments, re-reads
/// the pull request, and writes:
///
/// - A comment that already says what a finding says, on its line, stays.
/// - One on a finding's line that says something else is edited to say
///   it; when it was deleted since it was listed, it's posted again.
/// - The findings left get new comments, all in one review of the head
///   commit, so people get one notification. When GitHub refuses it for
///   a line or a file its diff doesn't show, as it does a whole review
///   for one, each file's go in a review of their own, a second apart,
///   so only the files with such a line go without; the log names them.
///   Their findings still count toward `limit`. Any other refusal of a
///   file's review stops the files left, and the warning gives it.
/// - The comments left are deleted: those of findings that are gone, those
///   GitHub no longer shows on a line, and duplicates.
/// - When the pull request's head is no longer the commit the findings
///   are about, it writes nothing, or nothing more when a retry finds it
///   so: a newer run will post.
///
/// Edits go first and deletions last, so a failure part way leaves no
/// finding without the comment it had, and the log says what was written
/// before it. A review GitHub refuses doesn't stop the deletions, once the
/// head is checked again: otherwise a run would keep the comments of fixed
/// findings for as long as a line GitHub won't take has a finding. The
/// deletions take away the comments at places no finding wants, so a
/// finding that moved to another line then loses its old comment without
/// getting the new one. A request that fails in a way waiting can fix is
/// tried once more after a pause, once the head is checked again, as the
/// summary comment's are. A review whose response was lost can be posted
/// twice; the next run deletes the duplicates. A review the host says
/// someone other than `summaryAuthor` posted gets a warning, since later
/// runs list only `summaryAuthor`'s comments, so they'd post them again.
struct ReviewComments: PullRequestPosting {
    /// What posting did.
    enum Outcome: Sendable {
        /// Brought the review comments in step with the findings.
        case posted(Changes)
        /// The pull request's head moved on to this commit, so posting
        /// stopped: before its first write, or before a write's retry.
        case stale(head: String)
        /// A request failed, even after its retry when it got one, once
        /// `posted` comments, new or edited, were in.
        case failed(any Error, posted: Int = 0)

        /// Whether `finding` asks for a review comment and has it on the
        /// pull request: posting brought every comment in step, and one of
        /// them is the finding's.
        func hasComment(for finding: Finding) -> Bool {
            guard case .posted(let changes) = self, finding.postsReviewComment,
                  let draft = ReviewComments.draft(of: finding)
            else { return false }
            return changes.inPlace.contains(draft)
        }
    }

    /// How many review comments posting left as they were, edited, posted,
    /// and deleted, and which ones it leaves in place.
    struct Changes: Sendable, Hashable {
        var kept = 0
        var updated = 0
        var created = 0
        var deleted = 0
        /// The pages of the reviews the new comments went in: one, or one
        /// per file after GitHub refused that.
        var reviews: [String] = []
        /// The comments a run that posted them all leaves on the pull
        /// request: those left as they were, edited, and posted.
        var inPlace: Set<ReviewComment.Draft> = []
    }

    /// The most review comments a run keeps on a pull request; the
    /// findings past it are in the summary and the annotations only, but
    /// for an exact duplicate of one within it, which has that one's
    /// comment and no annotation.
    static let limit = 25

    var host: any PullRequestHost
    var pullRequest: Int
    /// The SHA of the head commit the findings are about.
    var headCommit: String
    /// The login the host lists Steward's comments by: `--summary-author`.
    var summaryAuthor: String
    var log: Log
    var sleep: @Sendable (Duration) async throws -> Void

    /// Brings Steward's review comments in step with `findings`, of which
    /// those at a line in `changedLineNumbers` get one, and logs what
    /// happened: a failure as a warning when a finding asks for a comment.
    /// Only cancellation throws; every other failure is the `failed`
    /// outcome.
    ///
    /// `changedLineNumbers` is read only when a finding asks for a review
    /// comment, since it walks the whole diff.
    func post(
        _ findings: [Finding],
        on changedLineNumbers: @autoclosure () -> ChangedLineNumbers
    ) async throws(CancellationError) -> Outcome {
        let asking = findings.contains(where: \.postsReviewComment)
        let outcome: Outcome
        do {
            let comments = try await retrying { try await host.reviewComments(onPullRequest: pullRequest) }
            let drafts = asking ? drafts(for: findings, on: changedLineNumbers(), keeping: comments) : []
            outcome = try await write(Plan(drafts: drafts, comments: comments))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            outcome = .failed(error)
        }
        logOutcome(outcome, asking: asking)
        return outcome
    }

    /// The review comments `findings` ask for, and that the host can take:
    /// with text, at a line in `changedLineNumbers`, since GitHub refuses a
    /// whole review for one line its diff doesn't show, no longer than
    /// `maximumSummarySize`, and at most `limit`, those that pair with one
    /// of `comments` first. Logs how many it leaves out, and why.
    func drafts(
        for findings: [Finding],
        on changedLineNumbers: ChangedLineNumbers,
        keeping comments: [ReviewComment]
    ) -> [ReviewComment.Draft] {
        let asking = findings.filter(\.postsReviewComment)
        // Without text, its comment would say nothing.
        let written = asking.filter { !$0.text.allSatisfy(\.isWhitespace) }
        let placed = written.compactMap(Self.draft(of:)).filter {
            changedLineNumbers.contains(line: $0.line, in: $0.path)
        }
        let fitting = placed.filter { $0.body.utf8.count <= host.maximumSummarySize }
        // Paired before the cap, as posting pairs them, so the cap leaves
        // out drafts that would be new comments first.
        let pairing = Plan(drafts: fitting, comments: comments)
        let paired = pairing.kept.map(\.draft) + pairing.updates.map(\.draft)
        let drafts = Array((paired + pairing.creations).prefix(Self.limit))
        let reasons = [
            (asking.count - written.count, "with no text"),
            (written.count - placed.count, "not at a line the pull request adds or rewrites"),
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

    /// The review comment `finding` would get, at its line, or nil when its
    /// location has none.
    static func draft(of finding: Finding) -> ReviewComment.Draft? {
        guard let path = finding.location?.path, let line = finding.location?.line else { return nil }
        return ReviewComment.Draft(path: path, line: line, body: body(of: finding))
    }

    /// The comment's text: the finding's, after the icon of its table in
    /// the summary, if it has one.
    static func body(of finding: Finding) -> String {
        Summary.tables.first { $0.kind == finding.kind }.map { "\($0.icon) \(finding.text)" } ?? finding.text
    }

    /// What posting changes, from the comments posted and the ones wanted.
    struct Plan {
        var kept: [(draft: ReviewComment.Draft, comment: ReviewComment)] = []
        var updates: [(draft: ReviewComment.Draft, comment: ReviewComment)] = []
        var creations: [ReviewComment.Draft]
        var deletions: [ReviewComment]

        init(drafts: [ReviewComment.Draft], comments: [ReviewComment]) {
            creations = drafts
            deletions = comments
            kept = takePairs { $0.path == $1.path && $0.line == $1.line && $0.body == $1.body }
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

    private func write(_ plan: Plan) async throws -> Outcome {
        // Only `posted` carries them, once every write went in.
        let drafts = plan.kept.map(\.draft) + plan.updates.map(\.draft) + plan.creations
        var changes = Changes(kept: plan.kept.count, inPlace: Set(drafts))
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
                    changes.updated += 1
                    return gone
                } catch let error as PullRequestHostError where error.kind == .notFound {
                    return gone + [update.draft]
                }
            }
            let refusal = try await postReviews(plan.creations + gone, into: &changes)
            try await plan.deletions.asyncForEach { comment in
                let deleted = try await retrying(checking: checkHead) { try await host.deleteReviewComment(comment.id) }
                changes.deleted += deleted ? 1 : 0
            }
            if let refusal { throw refusal }
            return .posted(changes)
        } catch {
            // Before the outcome's line, which says only why posting stopped.
            if let line = Self.line(for: changes) { log.write(line) }
            if let moved = error as? MovedHead { return .stale(head: moved.head) }
            if error is CancellationError { throw error }
            return .failed(error, posted: changes.created + changes.updated)
        }
    }

    /// Posts `drafts` in one review. When GitHub refuses it for a line or a
    /// file its diff doesn't show, logs the file when they're all on one,
    /// and otherwise posts each file's in a review of their own, logging
    /// each file refused.
    /// Returns the refusal that stopped the files left, or else the first,
    /// unless every file's review went in.
    private func postReviews(
        _ drafts: [ReviewComment.Draft],
        into changes: inout Changes
    ) async throws -> PullRequestHostError? {
        guard let refusal = try await postReview(drafts, into: &changes) else { return nil }
        let paths = drafts.map(\.path).reduce(into: [String]()) { paths, path in
            if !paths.contains(path) { paths.append(path) }
        }
        // Any other refusal, such as a review sent too soon after another,
        // isn't about one file.
        guard Self.isUnresolved(refusal) else { return refusal }
        if paths.count == 1, let path = paths.first {
            logRefusal(of: path, comments: drafts.count, refusal)
            return refusal
        }
        log.write("""
            GitHub refused the review: \(String(errorDescription: refusal)). Each file's review comments go \
            in a review of their own.
            """)
        var refused = false
        // Imperative: a file's refusal that isn't about the file stops the
        // files left.
        for (index, path) in paths.enumerated() {
            // Spaced out, since each review notifies people. Edits and
            // deletions don't pause: one that trips GitHub's secondary rate
            // limit is retried.
            try await sleep(.seconds(1))
            try await checkHead()
            let file = drafts.filter { $0.path == path }
            guard let fileRefusal = try await postReview(file, into: &changes) else { continue }
            refused = true
            logRefusal(of: path, comments: file.count, fileRefusal)
            if !Self.isUnresolved(fileRefusal) {
                let left = paths.dropFirst(index + 1)
                if !left.isEmpty { log.write("The files after it get none either: \(left.joined(separator: ", ")).") }
                // The warning then says why the rest went without.
                return fileRefusal
            }
        }
        // The first, which is about a file, so the warning says why.
        return refused ? refusal : nil
    }

    private func logRefusal(of path: String, comments: Int, _ refusal: PullRequestHostError) {
        log.write("""
            GitHub refused \(path)'s \(comments == 1 ? "review comment" : "\(comments) review comments"): \
            \(String(errorDescription: refusal)).
            """)
    }

    /// Whether `error` is GitHub refusing a review for a line or a file its
    /// diff doesn't show: "Line could not be resolved", or "Path could not
    /// be resolved".
    private static func isUnresolved(_ error: any Error) -> Bool {
        guard let error = error as? PullRequestHostError, error.kind == .rejected else { return false }
        return error.message?.contains("could not be resolved") == true
    }

    /// Posts `drafts`, if there are any, in one review, and returns
    /// GitHub's refusal, once the head is checked again.
    private func postReview(
        _ drafts: [ReviewComment.Draft],
        into changes: inout Changes
    ) async throws -> PullRequestHostError? {
        guard !drafts.isEmpty else { return nil }
        do {
            let review = try await retrying(checking: checkHead) {
                try await host.createReview(onPullRequest: pullRequest, commit: headCommit, comments: drafts)
            }
            changes.reviews.append(review.webURL)
            changes.created += drafts.count
            // Once a run, at its first review.
            if changes.reviews.count == 1, let author = review.author,
               author.lowercased() != summaryAuthor.lowercased() {
                log.warning("""
                    GitHub says \(author) posted the review comments, but --summary-author is \(summaryAuthor), \
                    so Steward can't recognize them as its own: later runs won't edit or delete them, and post \
                    them again. Set --summary-author (with steward-action, the `summary-author` input) to \(author).
                    """)
            }
            return nil
        } catch let error as PullRequestHostError where error.kind == .rejected {
            // A review for a head that moved on can be refused too.
            try await checkHead()
            return error
        }
    }

    /// The log's line for what `changes` changed, or nil when nothing did.
    private static func line(for changes: Changes) -> String? {
        let reviews = changes.reviews.isEmpty ? "" : " in \(changes.reviews.joined(separator: " and "))"
        let parts = [
            changes.created > 0 ? "posted \(changes.created)\(reviews)" : nil,
            changes.updated > 0 ? "edited \(changes.updated)" : nil,
            changes.deleted > 0 ? "deleted \(changes.deleted)" : nil,
            changes.kept > 0 ? "left \(changes.kept) unchanged" : nil,
        ].compactMap(\.self)
        return parts.isEmpty ? nil : "Review comments: \(parts.joined(separator: ", "))."
    }

    /// Logs what posting did: a failure as a warning, and that nothing
    /// changed, only when `asking`.
    private func logOutcome(_ outcome: Outcome, asking: Bool) {
        switch outcome {
        case .posted(let changes):
            if let line = Self.line(for: changes) {
                log.write(line)
            } else if asking {
                log.write("No review comments to post, and none to delete.")
            }
        case .stale(let head):
            log.write("""
                The pull request's head is \(head) now, not \(headCommit), so this run stops posting: \
                the run for the newer commit posts its review comments.
                """)
        // Without findings that ask, a run only clears up after earlier
        // runs, and a Dangerfile that never opts in shows nothing of it.
        case .failed(let error, _) where !asking:
            log.write("Couldn't clear up the review comments of earlier runs: \(String(errorDescription: error)).")
        case .failed(let error, let posted):
            let rest = "Every finding is in the summary comment and this run's log."
            log.warning(Self.warning(
                // Once some were posted or edited, whichever request failed.
                "Couldn't \(posted > 0 ? "finish posting" : "post") the review comments",
                for: error,
                then: Self.isUnresolved(error) ? """
                    GitHub's diff doesn't show the line of a finding that asks for a review comment, as for a \
                    file git takes for binary: that finding's file gets none of its new review comments, which \
                    still count toward the \(Self.limit) a run posts. \(rest)
                    """ : rest
            ))
        }
    }
}

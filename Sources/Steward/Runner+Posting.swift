import Foundation
import PullRequestHosting

extension Runner {
    /// Shows the summary: in CI, in the log, appended to the job summary,
    /// and posted; in a dry run, on standard output. Says how the run
    /// should exit for it: broken when it was cancelled, or when posting
    /// failed with `--fail-on-post-error`; and which findings have their
    /// review comments on the pull request.
    ///
    /// Where the job summary or the comment is cut short, its last line
    /// sends readers to where all of it is: for the comment, the job
    /// summary when all of it went there; otherwise `fallback`.
    func publish(
        _ summary: Summary,
        in context: Context,
        options: Options,
        fallback: Summary.Elsewhere,
        log: Log,
    ) async -> (status: ExitStatus, commented: Set<Finding>) {
        let text = summary.text
        switch context.run.mode {
        case .dryRun:
            console.writeOutput(Log.readable(text))
            return (.clean, [])
        case .actions:
            await log.group("Summary") { log.write(text) }
            let isJobSummaryWhole = appendToJobSummary(summary, whole: text, fallback: fallback, log: log)
            return await post(
                summary,
                in: context,
                options: options,
                elsewhere: isJobSummaryWhole ? .jobSummary : fallback,
                log: log,
            )
        }
    }

    /// Appends the summary to the file at `GITHUB_STEP_SUMMARY`, which
    /// GitHub shows on the run's page, cut to fit in what's left of
    /// `jobSummaryLimit`, and says whether all of it went in. Without it,
    /// the findings are still in the log, so a failure here is only a
    /// warning.
    private func appendToJobSummary(
        _ summary: Summary,
        whole: String,
        fallback: Summary.Elsewhere,
        log: Log,
    ) -> Bool {
        guard let path = environment["GITHUB_STEP_SUMMARY"], !path.isEmpty else {
            log.warning("GITHUB_STEP_SUMMARY isn't set, so the findings are in this log only.")
            return false
        }
        do {
            if !FileManager.default.fileExists(atPath: path) {
                guard FileManager.default.createFile(atPath: path, contents: nil) else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
                }
            }
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            let existing = Int(clamping: try handle.seekToEnd())
            // A blank line ends whatever came before, even a table whose
            // last line has no line break.
            let separator = existing > 0 ? "\n\n" : ""
            let budget = Self.jobSummaryLimit - existing - separator.utf8.count
            let text = summary.text(fitting: budget, elsewhere: fallback)
            guard text.utf8.count <= budget else {
                log.warning("""
                    The job summary at \(path) already holds \(existing) bytes, so the summary doesn't fit \
                    in the 1 MiB GitHub shows, and Steward leaves it out. \(fallback.findingsSentence)
                    """)
                return false
            }
            try handle.write(contentsOf: Data((separator + text).utf8))
            return text == whole
        } catch {
            log.warning("Couldn't write the job summary to \(path): \(String(errorDescription: error))")
            return false
        }
    }

    /// Posts the summary as the pull request's summary comment, and then
    /// the review comments its findings ask for, unless the pull request
    /// comes from a fork or GitHub says another account than
    /// `--summary-author` posted the summary, and says how the run should
    /// exit for them, and which findings have their review comments on the
    /// pull request. A comment cut short sends readers to `elsewhere`.
    private func post(
        _ summary: Summary,
        in context: Context,
        options: Options,
        elsewhere: Summary.Elsewhere,
        log: Log,
    ) async -> (status: ExitStatus, commented: Set<Finding>) {
        let pullRequest = context.pullRequest
        guard !pullRequest.isFromFork else {
            // A fork's runs get a read-only token. Not a failure: the
            // findings still set the check's status and fill the job summary.
            let asks = summary.report.findings.contains(where: \.postsReviewComment)
            log.notice("""
                The pull request comes from \(pullRequest.head.repository), a fork, whose workflow runs get a \
                read-only token, so Steward doesn't post the summary comment\(asks ? " or the review comments" : ""). \
                \(elsewhere.findingsSentence)
                """)
            return (.clean, [])
        }
        let failed: ExitStatus = options.failsOnPostError ? .broken : .clean
        guard let host = postingHost(in: context, options: options, elsewhere: elsewhere, log: log) else {
            return (failed, [])
        }
        let comment = StickyComment(
            host: host,
            pullRequest: pullRequest.number,
            headCommit: context.git.head,
            log: log,
            sleep: sleep,
        )
        do {
            let outcome = try await log.group("Summary comment") { () async throws(CancellationError) in
                try await comment.post(summary, elsewhere: elsewhere)
            }
            switch outcome {
            case .failed: return (failed, [])
            // No summary comment and no findings: either the pull request
            // never had findings, and so has no review comments, or someone
            // deleted the summary, and its review comments stay until a run
            // has findings again. Not listing them spares a request on
            // every clean pull request. And after a stale summary, a newer
            // run posts the newer head's.
            case .nothingToPost, .stale: return (.clean, [])
            case .created(let posted), .updated(let posted, _):
                guard isBySummaryAuthor(posted, of: summary, options: options, log: log) else { return (failed, []) }
            }
            return try await postReviewComments(
                summary.report.findings,
                through: host,
                in: context,
                options: options,
                log: log,
            )
        } catch {
            log.error("The run was cancelled while posting the summary comment or the review comments.")
            return (.broken, [])
        }
    }

    private func postingHost(
        in context: Context,
        options: Options,
        elsewhere: Summary.Elsewhere,
        log: Log,
    ) -> (any PullRequestHost)? {
        let pullRequest = context.pullRequest
        guard let token = environment["GITHUB_TOKEN"], !token.isEmpty else {
            log.warning("""
                GITHUB_TOKEN isn't set, so Steward can't post the summary comment: give the step \
                `env: GITHUB_TOKEN: ${{ github.token }}`, or, with steward-action, a `token` input that \
                isn't empty. \(elsewhere.findingsSentence)
                """)
            return nil
        }
        guard let repository = RepositoryName(pullRequest.base.repository) else {
            log.warning("""
                The event names the repository "\(pullRequest.base.repository)", which isn't owner/name, \
                so Steward can't post the summary comment. \(elsewhere.findingsSentence)
                """)
            return nil
        }
        return makeHost(
            context.run.apiURL,
            repository.owner,
            repository.name,
            token,
            options.summaryAuthor,
            options.id,
        )
    }

    /// Whether GitHub says `--summary-author` posted `comment`, the summary
    /// comment this run wrote, or names no one. When it names another
    /// account, a run with that token can't find its own comments, so each
    /// run would post another summary and its review comments again: it
    /// warns, naming the account to set.
    private func isBySummaryAuthor(
        _ comment: SummaryComment,
        of summary: Summary,
        options: Options,
        log: Log,
    ) -> Bool {
        guard let author = comment.author, author.lowercased() != options.summaryAuthor.lowercased() else {
            return true
        }
        let asks = summary.report.findings.contains(where: \.postsReviewComment)
        let reviewComments = asks ? ", and would post the review comments again, so this run posts none" : ""
        log.warning("""
            GitHub says \(author) posted the summary comment, but --summary-author is \(options.summaryAuthor), \
            so Steward can't recognize it as its own: each run posts another\(reviewComments). Set \
            --summary-author (with steward-action, the `summary-author` input) to \(author).
            """)
        return false
    }

    /// Posts the review comments `findings` ask for, in a group of the log
    /// when one does, and says how the run should exit for them: broken
    /// with `--fail-on-post-error` when posting failed and a finding asks
    /// for one; and which of `findings` have their comments on the pull
    /// request.
    private func postReviewComments(
        _ findings: [Finding],
        through host: any PullRequestHost,
        in context: Context,
        options: Options,
        log: Log,
    ) async throws(CancellationError) -> (status: ExitStatus, commented: Set<Finding>) {
        let reviewComments = ReviewComments(
            host: host,
            pullRequest: context.pullRequest.number,
            headCommit: context.git.head,
            summaryAuthor: options.summaryAuthor,
            log: log,
            sleep: sleep,
        )
        let post = { () async throws(CancellationError) in
            try await reviewComments.post(findings, on: context.git.changedLineNumbers)
        }
        // A run whose findings ask for none only clears up after earlier
        // runs, so a Dangerfile that never opts in shows no more of review
        // comments than what it deletes, and can't fail for them.
        let asking = findings.contains(where: \.postsReviewComment)
        let outcome = asking ? try await log.group("Review comments", post) : try await post()
        let commented = Set(findings.filter(outcome.hasComment(for:)))
        guard case .failed = outcome, asking, options.failsOnPostError else { return (.clean, commented) }
        return (.broken, commented)
    }
}

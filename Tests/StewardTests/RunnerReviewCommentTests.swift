import Foundation
import Testing
@testable import Steward

/// Whole CI runs whose findings ask for review comments, in-process, over
/// `PullRequestFixture` and `FakeGitHub`.
@Suite("A CI run's review comments")
struct RunnerReviewCommentTests {
    static let marker = RunnerPostingTests.marker
    static let list = RunnerPostingTests.list
    static let read = RunnerPostingTests.read
    static let listReviewComments = RunnerPostingTests.listReviewComments
    static let review = "POST /repos/marosoaie/swift-steward/pulls/21/reviews"

    /// A warning on a line the fixture's pull request rewrites, and one on
    /// a line it doesn't, both asking for a review comment through their
    /// rule.
    static let inline = [Rule("Inline") { _ in [
        .warning("Here", at: Location(path: "a.swift", line: 10)),
        .warning("Not here", at: Location(path: "a.swift", line: 11)),
    ] }.postingReviewComments()]

    @Test("a run posts review comments after the summary, and a run without the findings deletes them")
    func postAndDelete() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        let first = try await RunnerTests.run(Self.inline, ["--report", "report.json"], on: fixture, github: github)
        #expect(first.status == .clean)
        #expect(first.requests == [
            Self.list,
            Self.read,
            RunnerPostingTests.create,
            Self.listReviewComments,
            Self.read,
            Self.review,
        ])
        #expect(await github.reviewComments == [FakeGitHub.ReviewComment(
            id: 1_002,
            path: "a.swift",
            line: 10,
            body: Self.marker + ":warning: Here",
            login: "github-actions[bot]",
        )])
        #expect(first.log.contains("""
            ::group::Review comments
            No review comment for 1 finding that asks for one: 1 not at a line the pull request adds or rewrites.
            Review comments: posted 1 in https://github.com/marosoaie/swift-steward/pull/21#pullrequestreview-1003.
            ::endgroup::

            """))
        #expect(first.report?.findings.allSatisfy(\.postsReviewComment) == true)

        let second = try await RunnerTests.run([], on: fixture, github: github)
        #expect(second.status == .clean)
        #expect(second.requests.dropFirst(first.requests.count) == [
            Self.list,
            Self.read,
            RunnerPostingTests.edit,
            Self.listReviewComments,
            Self.read,
            "DELETE /repos/marosoaie/swift-steward/pulls/comments/1002",
        ])
        #expect(await github.reviewComments.isEmpty)
        #expect(second.log.contains("::endgroup::\nReview comments: deleted 1.\n"))
        #expect(!second.log.contains("::group::Review comments"))
    }

    @Test("a tool's message is on one line in its review comment and its summary row, its line breaks spaces")
    func toolTextOnOneLine() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        // Line 13 of the merge the log refers to is line 10 of the head,
        // which the pull request rewrites. GitHub reads a carriage return as
        // a line break, so two would end the paragraph, and the text after
        // them would be a heading.
        try Data("a.swift:13:1: warning: Fix this.\r\r# Heading\u{2028}- item\n".utf8)
            .write(to: fixture.repository.url.appendingPathComponent("build.log"))
        let github = FakeGitHub(head: fixture.head)
        let rules = [Rule.diagnosticsOnChangedLines(in: [.xcodebuild("build.log")]).postingReviewComments()]

        let outcome = try await RunnerTests.run(rules, on: fixture, github: github)
        let text = "Fix this.  # Heading - item"
        #expect(await github.reviewComments.map(\.body) == [Self.marker + ":warning: " + text])
        let rows = outcome.comments.flatMap { $0.body.split(separator: "\n") }.filter { $0.hasPrefix("| :warning:") }
        #expect(rows.count == 1)
        #expect(rows.first?.hasPrefix("| :warning: | \(text)<br>") == true)
    }

    @Test("a summary comment GitHub says another account posted leaves the review comments out, and says so")
    func otherSummaryAuthor() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head, login: "steward-app[bot]")
        let outcome = try await RunnerTests.run(Self.inline, ["--fail-on-post-error"], on: fixture, github: github)
        #expect(outcome.status == .broken)
        #expect(outcome.requests == [Self.list, Self.read, RunnerPostingTests.create])
        #expect(await github.reviewComments.isEmpty)
        #expect(Self.annotations(of: Self.here, in: outcome.log) == 1)
        #expect(outcome.log.contains("""
            ::endgroup::
            ::warning title=Steward::GitHub says steward-app[bot] posted the summary comment, but --summary-author \
            is github-actions[bot], so Steward can't recognize it as its own: each run posts another, and would \
            post the review comments again, so this run posts none. Set --summary-author (with steward-action, \
            the `summary-author` input) to steward-app[bot].

            """))
    }

    @Test(
        "review comments that can't be posted warn, and fail the run only with --fail-on-post-error",
        arguments: [false, true],
        [403, 422],
    )
    func unposted(failsOnPostError: Bool, status: Int) async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        await github.fail(
            "pulls/create-review",
            with: status == 403
                ? .status(403, message: "Resource not accessible by integration")
                : .status(422, message: "Unprocessable Entity", errors: ["Line could not be resolved"]),
        )
        let outcome = try await RunnerTests.run(
            Self.inline,
            failsOnPostError ? ["--fail-on-post-error"] : [],
            on: fixture,
            github: github,
        )
        #expect(outcome.status == (failsOnPostError ? .broken : .clean))
        #expect(outcome.comments.count == 1)
        #expect(await github.reviewComments.isEmpty)
        #expect(outcome.log.contains(status == 403 ? """
            ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (forbidden): \
            HTTP 403
            """ : """
                ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (rejected): \
                HTTP 422: Unprocessable Entity: Line could not be resolved. GitHub's diff doesn't show
                """))
    }

    @Test("a run whose findings ask for no review comment neither warns nor fails when it can't list them")
    func cleanUpFails() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        let badGateway = FakeGitHub.Failure.status(502, message: "Bad Gateway")
        await github.fail("pulls/list-review-comments", with: badGateway, badGateway)
        let outcome = try await RunnerTests.run(
            RunnerPostingTests.passing,
            ["--fail-on-post-error"],
            on: fixture,
            github: github,
        )
        #expect(outcome.status == .clean)
        #expect(outcome.comments.count == 1)
        #expect(outcome.log.contains("""
            Couldn't clear up the review comments of earlier runs: pulls/list-review-comments failed \
            (serverError): HTTP 502
            """))
        #expect(!outcome.log.contains("::warning"))
    }

    @Test("a run cancelled while it pauses to retry a review comment's request exits 2, after the summary")
    func cancelled() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        await github.fail("pulls/list-review-comments", with: .status(502, message: "Bad Gateway"))
        let outcome = try await RunnerTests.run(
            Self.inline,
            on: fixture,
            github: github,
            sleep: { _ in throw CancellationError() },
        )
        #expect(outcome.status == .broken)
        #expect(outcome.comments.count == 1)
        #expect(await github.reviewComments.isEmpty)
        #expect(outcome.log.contains(
            "::error title=Steward::The run was cancelled while posting the summary comment or the review comments.",
        ))
    }

    @Test("a pull request from a fork gets no review comment, and its run sends no request")
    func fork() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let environment = try RunnerTests.environment(for: fixture)
        try EventPayload.recorded("pull-request-event.opened")
            .setting(base: fixture.base, head: fixture.head)
            .repository("contributor/swift-steward", of: "head")
            .write(to: fixture.repository.eventURL)
        let github = FakeGitHub(head: fixture.head)
        let outcome = try await RunnerTests.run(Self.inline, on: fixture, environment: environment, github: github)
        #expect(outcome.status == .clean)
        #expect(outcome.requests.isEmpty)
        #expect(outcome.log.contains("""
            a fork, whose workflow runs get a read-only token, so Steward doesn't post the summary comment or the \
            review comments.
            """))
        #expect(!outcome.log.contains("Review comments"))
    }
}

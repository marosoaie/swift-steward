import Foundation
import GitDiffKit
import PullRequestHosting
import StewardTesting
import Testing
@testable import Steward

/// Reviews GitHub refuses for a line or a file its diff doesn't show, and
/// who GitHub says posted a review.
extension ReviewCommentsTests {
    @Test("a refused review goes again a file at a time, so only the file with the line goes without")
    func perFile() async throws {
        let fixed = ReviewComment(
            id: .init(rawValue: 9),
            path: "a.swift",
            line: 3,
            body: ":warning: Fixed",
            author: Self.bot,
            webURL: "",
        )
        // b.swift's line 7 is among the changed lines, but not the diff's.
        let host = FakePullRequestHost(
            reviewComments: [fixed],
            reviewableLineNumbers: ChangedLineNumbers(files: [
                "a.swift": LineRangeSet([1...40]),
                "b.swift": LineRangeSet([1...1]),
            ]),
        )
        let pauses = StickyCommentTests.Pauses()
        let (outcome, log) = try await Self.post([
            Finding.warning("One", at: Location(path: "a.swift", line: 1)),
            .warning("Two", at: Location(path: "b.swift", line: 7)),
            .warning("Three", at: Location(path: "a.swift", line: 2)),
        ], through: host) { await pauses.take($0) }
        guard case .failed = outcome else { Issue.record("\(outcome)"); return }

        let (one, two, three) = (
            ReviewComment.Draft(path: "a.swift", line: 1, body: ":warning: One"),
            ReviewComment.Draft(path: "b.swift", line: 7, body: ":warning: Two"),
            ReviewComment.Draft(path: "a.swift", line: 2, body: ":warning: Three"),
        )
        let pullRequest = await host.pullRequest
        let number = pullRequest.number
        let review = { (comments: [ReviewComment.Draft]) in
            FakePullRequestHost.Request.createReview(
                pullRequest: number,
                commit: pullRequest.head.commit,
                comments: comments,
            )
        }
        // The head is read again after each refusal and each pause.
        let requests: [FakePullRequestHost.Request] = [
            .reviewComments(pullRequest: number),
            .pullRequest(number: number),
            review([one, two, three]),
            .pullRequest(number: number),
            .pullRequest(number: number),
            review([one, three]),
            .pullRequest(number: number),
            review([two]),
            .pullRequest(number: number),
            .deleteReviewComment(fixed.id),
        ]
        #expect(await host.requests == requests)
        #expect(await pauses.taken == [.seconds(1), .seconds(1)])
        #expect(await host.reviewComments.map(\.body) == [one.body, three.body])
        #expect(log.contains("""
            Each file's review comments go in a review of their own.
            GitHub refused b.swift's review comment: pulls/create-review failed (rejected): Unprocessable Entity: \
            Line could not be resolved.
            Review comments: posted 2 in \(pullRequest.webURL)#pullrequestreview-1, deleted 1.
            ::warning title=Steward::Couldn't finish posting the review comments: pulls/create-review failed \
            (rejected): Unprocessable Entity: Line could not be resolved. \(Self.unresolvedHint) Every finding is \
            in the summary comment and this run's log.
            """))
    }

    /// What the warning adds when GitHub refused a review for a line.
    static let unresolvedHint = """
        GitHub's diff doesn't show the line of a finding that asks for a review comment, as for a file git takes \
        for binary: that finding's file gets none of its new review comments, which still count toward the 25 a \
        run posts.
        """

    @Test("a head that moves on while the reviews a file at a time pause gets none of them")
    func perFileStale() async throws {
        // b.swift isn't in the diff, so the one review is refused.
        let host = FakePullRequestHost(reviewableLineNumbers: ChangedLineNumbers(files: ["a.swift": [1]]))
        let newer = String(repeating: "f", count: 40)
        let (outcome, log) = try await Self.post([
            Finding.warning("A", at: Location(path: "a.swift", line: 1)),
            .warning("B", at: Location(path: "b.swift", line: 7)),
        ], through: host) { _ in await host.push(newer) }
        guard case .stale(let head) = outcome else { Issue.record("\(outcome)"); return }
        #expect(head == newer)
        #expect(await host.requests.filter { if case .createReview = $0 { true } else { false } }.count == 1)
        #expect(await host.requests.last == .pullRequest(number: 1))
        #expect(await host.reviewComments.isEmpty)
        #expect(log.contains("so this run stops posting"))
    }

    @Test("a file's review refused for another reason than a line stops the files left, and the warning gives it")
    func perFileStops() async throws {
        let github = FakeGitHub(head: Self.head)
        await github.fail(
            "pulls/create-review",
            with: .status(422, message: "Unprocessable Entity", errors: ["Line could not be resolved"]),
            .status(422, message: "Unprocessable Entity", errors: ["was submitted too quickly"]),
        )
        let changed = ChangedLineNumbers(files: ["a.swift": [1], "b.swift": [7], "c.swift": [1]])
        let findings = [("a.swift", 1), ("b.swift", 7), ("c.swift", 1)].map { path, line in
            Finding.warning(path, at: Location(path: path, line: line)).postingReviewComment()
        }
        let posting = try await Self.post(findings, to: github, changedLineNumbers: { changed })
        guard case .failed = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        #expect(posting.paths == [Self.list, Self.read, Self.review, Self.read, Self.read, Self.review, Self.read])
        #expect(posting.pauses == [.seconds(1)])
        #expect(posting.comments.isEmpty)
        #expect(posting.log.contains("""
            GitHub refused a.swift's review comment: pulls/create-review failed (rejected): HTTP 422: \
            Unprocessable Entity: was submitted too quickly.
            The files after it get none either: b.swift, c.swift.
            ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (rejected): \
            HTTP 422: Unprocessable Entity: was submitted too quickly. Every finding is in the summary comment and \
            this run's log.
            """))
        #expect(!posting.log.contains(Self.unresolvedHint))
    }

    @Test("a review refused for a line on its only file goes once, still deletes, and the warning says why")
    func oneFileRefused() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [Self.posted(603, "a.swift", 3, ":warning: Fixed")])
        await github.fail("pulls/create-review", with: .status(
            422,
            message: "Unprocessable Entity",
            errors: ["Line could not be resolved"],
        ))
        let findings = [
            Finding.warning("One", at: Location(path: "b.swift", line: 7)),
            .warning("Two", at: Location(path: "b.swift", line: 7)),
        ].map { $0.postingReviewComment() }
        let posting = try await Self.post(findings, to: github)
        guard case .failed = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        #expect(posting.paths == [Self.list, Self.read, Self.review, Self.read, Self.delete(603)])
        #expect(posting.pauses.isEmpty)
        #expect(posting.comments.isEmpty)
        #expect(posting.log.contains("""
            GitHub refused b.swift's 2 review comments: pulls/create-review failed (rejected): HTTP 422: \
            Unprocessable Entity: Line could not be resolved.
            Review comments: deleted 1.
            ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (rejected): \
            HTTP 422: Unprocessable Entity: Line could not be resolved. \(Self.unresolvedHint)
            """))
        #expect(!posting.log.contains("a review of their own"))
    }

    @Test("a review refused for every file a file at a time posts none, and the warning gives the first refusal")
    func perFileAllRefused() async throws {
        // a.swift's line 2 isn't in the diff, nor is b.swift.
        let host = FakePullRequestHost(reviewableLineNumbers: ChangedLineNumbers(files: ["a.swift": [1]]))
        let pauses = StickyCommentTests.Pauses()
        let (outcome, log) = try await Self.post([
            Finding.warning("One", at: Location(path: "a.swift", line: 2)),
            .warning("Two", at: Location(path: "b.swift", line: 7)),
        ], through: host) { await pauses.take($0) }
        guard case .failed(_, posted: 0) = outcome else { Issue.record("\(outcome)"); return }
        #expect(await pauses.taken == [.seconds(1), .seconds(1)])
        #expect(await host.reviewComments.isEmpty)
        #expect(log.contains("""
            Each file's review comments go in a review of their own.
            GitHub refused a.swift's review comment: pulls/create-review failed (rejected): Unprocessable Entity: \
            Line could not be resolved.
            GitHub refused b.swift's review comment: pulls/create-review failed (rejected): Unprocessable Entity: \
            Path could not be resolved.
            ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (rejected): \
            Unprocessable Entity: Line could not be resolved. \(Self.unresolvedHint)
            """))
    }

    @Test("findings on a file GitHub refuses keep their places among the 25, so the one past them gets none")
    func refusedKeepPlaces() async throws {
        let host = FakePullRequestHost(reviewableLineNumbers: ChangedLineNumbers(files: ["b.swift": [7]]))
        let onA = (1...25).map { (line: Int) in Finding.warning("A\(line)", at: Location(path: "a.swift", line: line)) }
        let (outcome, log) = try await Self.post(
            onA + [.warning("B", at: Location(path: "b.swift", line: 7))],
            through: host,
        )
        guard case .failed = outcome else { Issue.record("\(outcome)"); return }
        #expect(await host.requests.filter { if case .createReview = $0 { true } else { false } }.count == 1)
        #expect(await host.reviewComments.isEmpty)
        #expect(log.contains("No review comment for 1 finding that asks for one: 1 past the 25 a run posts."))
        #expect(log.contains("""
            GitHub refused a.swift's 25 review comments: pulls/create-review failed (rejected): Unprocessable \
            Entity: Path could not be resolved.
            ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (rejected): \
            Unprocessable Entity: Path could not be resolved. \(Self.unresolvedHint)
            """))
    }

    @Test(
        "a failure part way through the reviews a file at a time still logs what was written before it",
        arguments: ["Line could not be resolved", "Path could not be resolved"],
    )
    func perFileFails(reason: String) async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [Self.posted(602, "a.swift", 2, ":warning: Before")])
        // As GitHub sends it: the reason in `errors`.
        await github.fail("pulls/create-review", with: .status(422, message: "Unprocessable Entity", errors: [reason]))
        let findings = [
            Finding.warning("After", at: Location(path: "a.swift", line: 2)),
            .warning("One", at: Location(path: "a.swift", line: 1)),
            .warning("Two", at: Location(path: "b.swift", line: 7)),
        ].map { $0.postingReviewComment() }
        let posting = try await Self.post(findings, to: github) {
            // Once a.swift's review is in, b.swift's is forbidden.
            if await github.requests.filter({ $0.description == Self.review }).count == 2 {
                await github.fail("pulls/create-review", with: .status(403, message: "Forbidden"))
            }
        }
        guard case .failed = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        #expect(posting.paths == [
            Self.list,
            Self.read,
            Self.edit(602),
            Self.review,
            Self.read,
            Self.read,
            Self.review,
            Self.read,
            Self.review,
        ])
        #expect(posting.pauses == [.seconds(1), .seconds(1)])
        #expect(posting.comments.map(\.body) == [Self.marker + ":warning: After", Self.marker + ":warning: One"])
        #expect(posting.log.contains("Review comments: posted 1 in "))
        #expect(posting.log.contains("""
            , edited 1.
            ::warning title=Steward::Couldn't finish posting the review comments: pulls/create-review failed \
            (forbidden)
            """))
    }

    @Test(
        "a review GitHub says another account posted warns once to set --summary-author, whatever the case",
        arguments: ["GitHub-Actions[bot]", "steward-app[bot]"],
    )
    func otherAuthor(login: String) async throws {
        let github = FakeGitHub(head: Self.head, login: login)
        await github.fail("pulls/create-review", with: .status(
            422,
            message: "Unprocessable Entity",
            errors: ["Line could not be resolved"],
        ))
        let findings = [
            Finding.warning("One", at: Location(path: "a.swift", line: 1)),
            .warning("Two", at: Location(path: "b.swift", line: 7)),
        ].map { $0.postingReviewComment() }
        let posting = try await Self.post(findings, to: github)
        #expect(posting.changes?.created == 2)
        let warning = """
            ::warning title=Steward::GitHub says \(login) posted the review comments, but --summary-author is \
            github-actions[bot], so Steward can't recognize them as its own: later runs won't edit or delete \
            them, and post them again. Set --summary-author (with steward-action, the `summary-author` input) \
            to \(login).
            """
        #expect(posting.log.components(separatedBy: warning).count - 1 == (login == "steward-app[bot]" ? 1 : 0))
    }

    @Test("a review GitHub names no author for doesn't warn about --summary-author")
    func noAuthor() async throws {
        let github = FakeGitHub(head: Self.head, login: "steward-app[bot]", namesReviewAuthor: false)
        let finding = Finding.warning("One", at: Location(path: "a.swift", line: 1)).postingReviewComment()
        let posting = try await Self.post([finding], to: github)
        #expect(posting.changes?.created == 1)
        #expect(!posting.log.contains("--summary-author"))
    }

    /// Posts the review comments `findings` ask for, each asking, through
    /// `host` as github-actions[bot], running `pausing` in each pause.
    private static func post(
        _ findings: [Finding],
        through host: FakePullRequestHost,
        pausing: @escaping @Sendable (Duration) async -> Void = { _ in },
    ) async throws -> (outcome: ReviewComments.Outcome, log: String) {
        let pullRequest = await host.pullRequest
        let recording = RecordingConsole()
        let outcome = try await ReviewComments(
            host: host,
            pullRequest: pullRequest.number,
            headCommit: pullRequest.head.commit,
            summaryAuthor: bot,
            log: Log(mode: .actions, console: recording.console, makeToken: { "T0K3N" }),
            sleep: pausing,
        ).post(findings.map { $0.postingReviewComment() }, on: changed)
        let (_, log) = await recording.finishStreams()
        return (outcome, log)
    }
}

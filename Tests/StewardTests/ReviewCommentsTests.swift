import Foundation
import GitDiffKit
@testable import GitHubAPI
import PullRequestHosting
@testable import Steward
import StewardTesting
import Testing

/// Posting a run's review comments through `GitHubHost`, against
/// `FakeGitHub`.
@Suite("A run's review comments")
struct ReviewCommentsTests {
    static let head = StickyCommentTests.head
    static let bot = StickyCommentTests.bot
    static let marker = StickyCommentTests.marker
    static let pullRequestURL = "https://github.com/marosoaie/swift-steward/pull/21"

    static let list = "GET /repos/marosoaie/swift-steward/pulls/21/comments?per_page=100&page=1"
    static let read = StickyCommentTests.read
    static let review = "POST /repos/marosoaie/swift-steward/pulls/21/reviews"

    @Test("findings that ask get a review comment each, in one review of the head, after their table's icon")
    func create() async throws {
        let findings: [Finding] = [
            .failure("Broken", at: Location(path: "a.swift", line: 1)).postingReviewComment(),
            .warning("Hm", at: Location(path: "a.swift", line: 2)).postingReviewComment(),
            .message("FYI\non two lines", at: Location(path: "b.swift", line: 7)).postingReviewComment(),
            .markdown("- a list", at: Location(path: "a.swift", line: 4)).postingReviewComment(),
            .warning("Not asking", at: Location(path: "a.swift", line: 5)),
        ]
        let posting = try await Self.post(findings, to: FakeGitHub(head: Self.head))
        #expect(posting.paths == [Self.list, Self.read, Self.review])
        let review = try #require(posting.requests.last?.review)
        #expect(review == FakeGitHub.Review(commit: Self.head, event: "COMMENT", comments: [
            .init(path: "a.swift", line: 1, side: "RIGHT", body: Self.marker + ":no_entry_sign: Broken"),
            .init(path: "a.swift", line: 2, side: "RIGHT", body: Self.marker + ":warning: Hm"),
            .init(path: "b.swift", line: 7, side: "RIGHT", body: Self.marker + ":book: FYI\non two lines"),
            .init(path: "a.swift", line: 4, side: "RIGHT", body: Self.marker + "- a list"),
        ]))
        #expect(posting.comments.map(\.id) == [1_001, 1_002, 1_003, 1_004])
        #expect(posting.changes == ReviewComments.Changes(
            created: 4, reviews: ["\(Self.pullRequestURL)#pullrequestreview-1005"]
        ))
        #expect(posting.log == """
            Review comments: posted 4 in \(Self.pullRequestURL)#pullrequestreview-1005.

            """)
    }

    @Test("""
        a finding off the lines the pull request adds or rewrites, or without a line, gets none, and so does one \
        too long
        """)
    func leftOut() async throws {
        let findings: [Finding] = [
            .warning("Off the diff", at: Location(path: "a.swift", line: 41)).postingReviewComment(),
            .warning("Another file", at: Location(path: "c.swift", line: 1)).postingReviewComment(),
            .warning("A file", at: Location(path: "a.swift")).postingReviewComment(),
            .warning("Nowhere").postingReviewComment(),
            .warning(String(repeating: "x", count: 70_000), at: Location(path: "a.swift", line: 3))
                .postingReviewComment(),
            .warning("Posted", at: Location(path: "a.swift", line: 40)).postingReviewComment(),
        ]
        let posting = try await Self.post(findings, to: FakeGitHub(head: Self.head))
        #expect(posting.requests.last?.review?.comments.map(\.line) == [40])
        #expect(posting.log.hasPrefix("""
            No review comment for 5 findings that ask for one: 4 not at a line the pull request adds or rewrites, \
            1 too long for a review comment.

            """))
    }

    @Test("a comment exactly as long as the host takes is posted, and one a byte longer isn't", arguments: [0, 1])
    func sizeLimit(extraBytes: Int) async throws {
        let github = FakeGitHub(head: Self.head)
        let room = Self.host(for: github).maximumSummarySize - ":warning: ".utf8.count
        let text = String(repeating: "x", count: room + extraBytes)
        let finding = Finding.warning(text, at: Location(path: "a.swift", line: 1)).postingReviewComment()
        let posting = try await Self.post([finding], to: github)
        let posted = posting.requests.last?.review?.comments.map { $0.body.utf8.count - Self.marker.utf8.count }
        #expect(posted == (extraBytes == 0 ? [Self.host(for: github).maximumSummarySize] : nil))
        #expect(posting.log.contains("1 too long for a review comment") == (extraBytes > 0))
    }

    @Test("findings that ask for no review comment leave the changed lines unread")
    func linesUnread() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [Self.posted(601, "a.swift", 1, ":warning: Fixed")])
        let posting = try await Self.post(
            [.warning("Not asking", at: Location(path: "a.swift", line: 1))],
            to: github,
            changedLineNumbers: {
                Issue.record("the changed lines were read")
                return Self.changed
            }
        )
        #expect(posting.paths == [Self.list, Self.read, Self.delete(601)])
        #expect(posting.log == "Review comments: deleted 1.\n")
    }

    @Test("a later run keeps what's the same, edits a line's that changed, posts what's new, and deletes the rest")
    func later() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [
            Self.posted(601, "a.swift", 1, ":warning: Same"),
            Self.posted(602, "a.swift", 2, ":warning: Before"),
            Self.posted(603, "a.swift", 3, ":warning: Fixed"),
            Self.posted(604, "a.swift", nil, ":warning: Outdated"),
            Self.octocat,
            Self.posted(606, "a.swift", 1, ":warning: Same"),
        ])
        let findings = [
            Finding.warning("Same", at: Location(path: "a.swift", line: 1)),
            .failure("After", at: Location(path: "a.swift", line: 2)),
            .message("New", at: Location(path: "b.swift", line: 7)),
        ].map { $0.postingReviewComment() }
        let posting = try await Self.post(findings, to: github)
        #expect(posting.paths == [
            Self.list, Self.read, Self.edit(602), Self.review, Self.delete(603), Self.delete(604), Self.delete(606),
        ])
        #expect(posting.requests[2].text == Self.marker + ":no_entry_sign: After")
        #expect(posting.comments == [
            Self.posted(601, "a.swift", 1, ":warning: Same"),
            Self.posted(602, "a.swift", 2, ":no_entry_sign: After"),
            Self.octocat,
            Self.posted(1_001, "b.swift", 7, ":book: New"),
        ])
        #expect(posting.log == """
            Review comments: posted 1 in \(Self.pullRequestURL)#pullrequestreview-1002, edited 1, deleted 3, \
            left 1 unchanged.

            """)
    }

    @Test("with nothing to change, posting only lists the review comments", arguments: [false, true])
    func nothingToChange(hasComment: Bool) async throws {
        let github = FakeGitHub(
            head: Self.head,
            reviewComments: hasComment ? [Self.posted(601, "a.swift", 1, ":warning: Same")] : []
        )
        let finding = Finding.warning("Same", at: Location(path: "a.swift", line: hasComment ? 1 : 41))
        let posting = try await Self.post([finding.postingReviewComment()], to: github)
        #expect(posting.paths == [Self.list])
        #expect(posting.changes == ReviewComments.Changes(kept: hasComment ? 1 : 0))
        #expect(posting.log == (hasComment ? "Review comments: left 1 unchanged.\n" : """
            No review comment for 1 finding that asks for one: 1 not at a line the pull request adds or rewrites.
            No review comments to post, and none to delete.

            """))
    }

    @Test("a comment deleted since it was listed is posted again, in the review")
    func editedGone() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [Self.posted(601, "a.swift", 1, ":warning: Before")])
        await github.fail("pulls/update-review-comment", with: .status(404, message: "Not Found"))
        let finding = Finding.warning("After", at: Location(path: "a.swift", line: 1)).postingReviewComment()
        let posting = try await Self.post([finding], to: github)
        #expect(posting.paths == [Self.list, Self.read, Self.edit(601), Self.review])
        #expect(posting.changes?.updated == 0)
        #expect(posting.changes?.created == 1)
    }

    @Test("a head that moved on stops posting before the first write")
    func staleHead() async throws {
        let newer = String(repeating: "f", count: 40)
        let github = FakeGitHub(head: newer, reviewComments: [Self.posted(601, "a.swift", 1, ":warning: Fixed")])
        let posting = try await Self.post([], to: github)
        #expect(posting.paths == [Self.list, Self.read])
        guard case .stale(let head) = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        #expect(head == newer)
        #expect(posting.comments.map(\.id) == [601])
        #expect(posting.log.contains("so this run stops posting: the run for the newer commit posts its review"))
    }

    @Test("a review that fails with a server error is posted after a pause, unless the head moved on in it",
          arguments: [false, true])
    func retry(pushedInPause: Bool) async throws {
        let github = FakeGitHub(head: Self.head)
        await github.fail("pulls/create-review", with: .status(502, message: "Bad Gateway"))
        let finding = Finding.warning("W", at: Location(path: "a.swift", line: 1)).postingReviewComment()
        let posting = try await Self.post([finding], to: github) {
            if pushedInPause { await github.push(String(repeating: "f", count: 40)) }
        }
        #expect(posting.pauses == [.seconds(2)])
        #expect(posting.paths == [Self.list, Self.read, Self.review, Self.read] + (pushedInPause ? [] : [Self.review]))
        #expect(posting.comments.count == (pushedInPause ? 0 : 1))
        if pushedInPause {
            guard case .stale = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        } else {
            #expect(posting.changes?.created == 1)
        }
    }

    @Test("a review the token can't post is a failure that deletes nothing, warned with the fix")
    func refused() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [Self.posted(603, "a.swift", 3, ":warning: Fixed")])
        await github.fail("pulls/create-review", with: .status(403, message: "Resource not accessible by integration"))
        let finding = Finding.warning("W", at: Location(path: "a.swift", line: 1)).postingReviewComment()
        let posting = try await Self.post([finding], to: github)
        guard case .failed = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        #expect(posting.paths == [Self.list, Self.read, Self.review])
        #expect(posting.comments.map(\.id) == [603])
        #expect(posting.log.contains("""
            ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (forbidden): \
            HTTP 403
            """))
        #expect(posting.log.contains("""
            The token needs permission to comment: give the job `pull-requests: write` under `permissions:`.
            """))
        #expect(posting.log.contains("Every finding is in the summary comment and this run's log.\n"))
    }

    @Test("""
        a review GitHub refuses, but not for a line, goes once, still lets the comments of fixed findings go, \
        and is a failure
        """)
    func refusedStillDeletes() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [Self.posted(603, "a.swift", 3, ":warning: Fixed")])
        await github.fail("pulls/create-review", with: .status(422, message: "Unprocessable Entity"))
        let findings = [
            Finding.warning("New", at: Location(path: "b.swift", line: 7)),
            .warning("Other", at: Location(path: "a.swift", line: 1)),
        ].map { $0.postingReviewComment() }
        let posting = try await Self.post(findings, to: github)
        guard case .failed = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        #expect(posting.paths == [Self.list, Self.read, Self.review, Self.read, Self.delete(603)])
        #expect(posting.pauses.isEmpty)
        #expect(posting.comments.isEmpty)
        #expect(posting.log.contains("""
            Review comments: deleted 1.
            ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (rejected)
            """))
    }

    @Test("an edit that fails, but for a deleted comment, stops posting before the review and the deletions")
    func editFails() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [
            Self.posted(602, "a.swift", 2, ":warning: Before"),
            Self.posted(603, "a.swift", 3, ":warning: Fixed"),
        ])
        await github.fail("pulls/update-review-comment", with: .status(403, message: "Forbidden"))
        let findings = [
            Finding.warning("After", at: Location(path: "a.swift", line: 2)),
            .warning("New", at: Location(path: "b.swift", line: 7)),
        ].map { $0.postingReviewComment() }
        let posting = try await Self.post(findings, to: github)
        guard case .failed = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        #expect(posting.paths == [Self.list, Self.read, Self.edit(602)])
        #expect(posting.comments.map(\.id) == [602, 603])
    }

    @Test("a deletion that fails with a server error stops when the head moved on in its pause")
    func deletionStale() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [
            Self.posted(603, "a.swift", 3, ":warning: Fixed"),
            Self.posted(604, "a.swift", 4, ":warning: Also fixed"),
        ])
        await github.fail("pulls/delete-review-comment", with: .status(502, message: "Bad Gateway"))
        let posting = try await Self.post([], to: github) { await github.push(String(repeating: "f", count: 40)) }
        guard case .stale = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        #expect(posting.paths == [Self.list, Self.read, Self.delete(603), Self.read])
        #expect(posting.comments.map(\.id) == [603, 604])
    }
}

/// Which findings get a comment, and which comment each keeps.
extension ReviewCommentsTests {
    @Test("only the first 25 findings that ask get one; the others are in the summary only")
    func limit() async throws {
        let findings = (1...30).map { (line: Int) in
            Finding.warning("W\(line)", at: Location(path: "a.swift", line: line)).postingReviewComment()
        }
        let posting = try await Self.post(findings, to: FakeGitHub(head: Self.head))
        #expect(posting.requests.last?.review?.comments.map(\.line) == Array(1...25))
        #expect(posting.log.hasPrefix("""
            No review comment for 5 findings that ask for one: 5 past the 25 a run posts.

            """))
    }

    @Test("a finding past the 25 doesn't take the comment of one that's still there, even on its line",
          arguments: [false, true])
    func limitKeepsComments(onItsLine: Bool) async throws {
        let lines = onItsLine ? 1...25 : 2...26
        let github = FakeGitHub(head: Self.head, reviewComments: lines.map { (line: Int) in
            Self.posted(Int64(600 + line), "a.swift", line, ":warning: W\(line)")
        })
        // First in the report; when `onItsLine`, line 1's comment is W1's, not its.
        let extra = Finding.warning("Extra", at: Location(path: "a.swift", line: 1))
        let findings = ([extra] + lines.map { (line: Int) in
            Finding.warning("W\(line)", at: Location(path: "a.swift", line: line))
        }).map { $0.postingReviewComment() }
        let posting = try await Self.post(findings, to: github)
        #expect(posting.paths == [Self.list])
        #expect(posting.log == """
            No review comment for 1 finding that asks for one: 1 past the 25 a run posts.
            Review comments: left 25 unchanged.

            """)
    }

    @Test("pairing keeps exact matches before it edits, so two findings on one line keep both their comments")
    func plan() {
        let comments = [
            ReviewComment(id: .init(rawValue: 1), path: "a", line: 1, body: "B", author: nil, webURL: ""),
            ReviewComment(id: .init(rawValue: 2), path: "a", line: 1, body: "A", author: nil, webURL: ""),
        ]
        let drafts = [
            ReviewComment.Draft(path: "a", line: 1, body: "A"),
            ReviewComment.Draft(path: "a", line: 1, body: "B"),
        ]
        let plan = ReviewComments.Plan(drafts: drafts, comments: comments)
        #expect(plan.kept.map(\.comment.id.rawValue) == [2, 1])
        #expect(plan.updates.isEmpty && plan.creations.isEmpty && plan.deletions.isEmpty)
    }
}

/// Reviews GitHub refuses for a line its diff doesn't show, against
/// `FakePullRequestHost`, which knows the diff's lines.
extension ReviewCommentsTests {
    @Test("a refused review goes again a file at a time, so only the file with the line goes without")
    func perFile() async throws {
        let fixed = ReviewComment(
            id: .init(rawValue: 9), path: "a.swift", line: 3, body: ":warning: Fixed", author: Self.bot, webURL: ""
        )
        // b.swift's line 7 is among the changed lines, but not the diff's.
        let host = FakePullRequestHost(
            reviewComments: [fixed],
            reviewableLineNumbers: ChangedLineNumbers(files: ["a.swift": LineRangeSet([1...40])])
        )
        let pullRequest = await host.pullRequest
        let recording = RecordingConsole()
        let pauses = StickyCommentTests.Pauses()
        let outcome = try await ReviewComments(
            host: host,
            pullRequest: pullRequest.number,
            headCommit: pullRequest.head.commit,
            log: Log(mode: .actions, console: recording.console, makeToken: { "T0K3N" }),
            sleep: { await pauses.take($0) }
        ).post([
            Finding.warning("One", at: Location(path: "a.swift", line: 1)),
            .warning("Two", at: Location(path: "b.swift", line: 7)),
            .warning("Three", at: Location(path: "a.swift", line: 2)),
        ].map { $0.postingReviewComment() }, on: Self.changed)
        let (_, log) = await recording.finishStreams()
        guard case .failed = outcome else { Issue.record("\(outcome)"); return }

        let (one, two, three) = (
            ReviewComment.Draft(path: "a.swift", line: 1, body: ":warning: One"),
            ReviewComment.Draft(path: "b.swift", line: 7, body: ":warning: Two"),
            ReviewComment.Draft(path: "a.swift", line: 2, body: ":warning: Three")
        )
        let number = pullRequest.number
        let review = { (comments: [ReviewComment.Draft]) in
            FakePullRequestHost.Request.createReview(
                pullRequest: number, commit: pullRequest.head.commit, comments: comments
            )
        }
        let requests: [FakePullRequestHost.Request] = [
            .reviewComments(pullRequest: number), .pullRequest(number: number),
            review([one, two, three]), .pullRequest(number: number),
            review([one, three]), review([two]), .pullRequest(number: number),
            .deleteReviewComment(fixed.id),
        ]
        #expect(await host.requests == requests)
        #expect(await pauses.taken == [.seconds(1), .seconds(1)])
        #expect(await host.reviewComments.map(\.body) == [one.body, three.body])
        #expect(log.contains("""
            Each file's review comments go in a review of their own.
            Review comments: posted 2 in \(pullRequest.webURL)#pullrequestreview-1, deleted 1.
            ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (rejected)
            """))
    }

    @Test("a failure part way through the reviews a file at a time still logs what was written before it")
    func perFileFails() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [Self.posted(602, "a.swift", 2, ":warning: Before")])
        await github.fail("pulls/create-review", with: .status(422, message: "Line could not be resolved"))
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
            Self.list, Self.read, Self.edit(602), Self.review, Self.read, Self.review, Self.review,
        ])
        #expect(posting.pauses == [.seconds(1), .seconds(1)])
        #expect(posting.comments.map(\.body) == [Self.marker + ":warning: After", Self.marker + ":warning: One"])
        #expect(posting.log.contains("Review comments: posted 1 in "))
        #expect(posting.log.contains("""
            , edited 1.
            ::warning title=Steward::Couldn't post the review comments: pulls/create-review failed (forbidden)
            """))
    }
}

import Foundation
import HTTPTypes
import PullRequestHosting
import Testing
@testable import GitHubAPI

@Suite("GitHubHost finds, posts, updates, and deletes review comments")
struct GitHubHostReviewCommentTests {
    /// The marker the live write test put on the comment it recorded, on
    /// swift-steward#24's head.
    let live = SummaryMarker(line: "<!-- steward-live-test 0A2561E2-607F-4E67-9559-E2CA3791278A -->")
    let head = "d40497b3d1cfd1c2a8fe03ec41dc8c37ed05879f"

    // The live write test posted, listed, updated, and deleted one review
    // comment; replaying its recordings in order checks every request
    // against what it sent.
    @Test("the live test's recorded round trip replays: post a review, find its comment, update it, delete it")
    func recordedRoundTrip() async throws {
        let listed = try RecordedResponse(fixture: "pulls-list-review-comments.macos-listed")
        let transport = ScriptedTransport([
            try RecordedResponse(fixture: "pulls-create-review.macos-created"),
            listed,
            try RecordedResponse(fixture: "pulls-update-review-comment.macos-updated"),
            try RecordedResponse(fixture: "pulls-delete-review-comment.macos-deleted"),
        ])
        let host = GitHubHost.stubbed(transport, marker: live)
        let raw = try #require(try JSONSerialization.jsonObject(with: listed.body) as? [[String: Any]]).only
        let expected = try Self.reviewComment(try #require(raw), marker: live)

        let review = try await host.createReview(
            onPullRequest: 24,
            commit: head,
            comments: [.init(path: expected.path, line: try #require(expected.line), body: expected.body)],
        )
        #expect(review == PullRequestReview(
            webURL: "https://github.com/marosoaie/swift-steward/pull/24#pullrequestreview-6213912909",
            author: "marosoaie",
        ))
        #expect(try await host.reviewComments(onPullRequest: 24) == [expected])
        let text = "Steward's live test: an updated review comment. It deletes this comment within seconds."
        var updated = expected
        updated.body = text
        #expect(try await host.updateReviewComment(expected.id, body: text) == updated)
        #expect(try await host.deleteReviewComment(expected.id))

        let sent = await transport.sent
        #expect(sent.map(\.operationID) == [
            "pulls/create-review",
            "pulls/list-review-comments",
            "pulls/update-review-comment",
            "pulls/delete-review-comment",
        ])
        #expect(sent.map(\.method) == [.post, .get, .patch, .delete])
        #expect(sent.map(\.path) == [
            "/repos/marosoaie/swift-steward/pulls/24/reviews",
            "/repos/marosoaie/swift-steward/pulls/24/comments",
            "/repos/marosoaie/swift-steward/pulls/comments/4819463896",
            "/repos/marosoaie/swift-steward/pulls/comments/4819463896",
        ])
        // A review of the commit with no text of its own, each comment on
        // the head's side of its line, marked.
        let posted = try #require(try JSONSerialization.jsonObject(with: sent[0].body) as? [String: Any])
        #expect(posted.keys.sorted() == ["comments", "commit_id", "event"])
        #expect(posted["commit_id"] as? String == head)
        #expect(posted["event"] as? String == "COMMENT")
        let comment = try #require((posted["comments"] as? [[String: Any]])?.only)
        #expect(comment.keys.sorted() == ["body", "line", "path", "side"])
        #expect(comment["path"] as? String == ".swiftlint.yml")
        #expect(comment["line"] as? Int == 56)
        #expect(comment["side"] as? String == "RIGHT")
        #expect(comment["body"] as? String == raw?["body"] as? String)
        #expect(sent[2].commentText == live.marking(text))
        #expect(sent.allSatisfy { $0.headers[.authorization] == "Bearer \(GitHubHost.probeToken)" })
    }

    @Test("Steward's own marker leaves the live test's review comment alone")
    func otherMarker() async throws {
        let transport = ScriptedTransport([try RecordedResponse(fixture: "pulls-list-review-comments.macos-listed")])
        #expect(try await GitHubHost.stubbed(transport).reviewComments(onPullRequest: 24).isEmpty)
    }

    @Test("with an author set, only that login's marked review comments count, in any case", arguments: [
        ("marosoaie", 1),
        ("Marosoaie", 1),
        ("github-actions[bot]", 0),
    ])
    func author(login: String, count: Int) async throws {
        let transport = ScriptedTransport([try RecordedResponse(fixture: "pulls-list-review-comments.macos-listed")])
        let found = try await GitHubHost.stubbed(transport, marker: live, summaryAuthor: login)
            .reviewComments(onPullRequest: 24)
        #expect(found.count == count)
    }

    @Test("""
        pages are followed while the link header names a next one, and Steward's review comments come back \
        oldest first, outdated ones without a line
        """)
    func pagination() async throws {
        let marked = "<!-- steward-summary -->"
        let transport = ScriptedTransport([
            try RecordedResponse.commentPage([
                try Self.reviewComment(id: 1, body: "Nit: rename this."),
                try Self.reviewComment(id: 2, body: "\(marked)\nfirst"),
            ], next: 2),
            try RecordedResponse.commentPage([
                try Self.reviewComment(id: 3, body: "> \(marked)\n> quoted in a reply"),
                try Self.reviewComment(id: 4, body: "\(marked)\r\nsecond", line: nil),
            ], next: 3),
            try RecordedResponse.commentPage([
                try Self.reviewComment(id: 5, body: "\(marked)\nthird", login: "octocat"),
            ]),
        ])
        let found = try await GitHubHost.stubbed(transport, summaryAuthor: "marosoaie")
            .reviewComments(onPullRequest: 24)
        #expect(found.map(\.id.rawValue) == [2, 4])
        #expect(found.map(\.body) == ["first", "second"])
        #expect(found.map(\.line) == [56, nil])
        let sent = await transport.sent
        #expect(sent.map { $0.query["page"] } == ["1", "2", "3"])
        #expect(sent.allSatisfy { $0.query["per_page"] == "100" })
        #expect(sent.allSatisfy { $0.path == "/repos/marosoaie/swift-steward/pulls/24/comments" })
    }

    @Test("a server that always links a next page is given up on after the page limit")
    func endlessPages() async throws {
        let page = try RecordedResponse.commentPage([try Self.reviewComment(id: 1, body: "again")], next: 2)
        let transport = ScriptedTransport(Array(repeating: page, count: GitHubHost.maximumCommentPages + 1))
        let error = await #expect(throws: PullRequestHostError.self) {
            _ = try await GitHubHost.stubbed(transport).reviewComments(onPullRequest: 24)
        }
        #expect(error?.kind == .malformedResponse)
        #expect(error?.operation == "pulls/list-review-comments")
        #expect(await transport.sent.count == GitHubHost.maximumCommentPages)
    }

    @Test("a review posts its comments in order, each marked")
    func severalComments() async throws {
        let transport = ScriptedTransport([try RecordedResponse(fixture: "pulls-create-review.macos-created")])
        try await GitHubHost.stubbed(transport).createReview(onPullRequest: 24, commit: head, comments: [
            .init(path: "a.swift", line: 1, body: "first"),
            .init(path: "b.swift", line: 7, body: "second"),
        ])
        let request = try #require(await transport.sent.only)
        let posted = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        let comments = try #require(posted["comments"] as? [[String: Any]])
        #expect(comments.map { $0["path"] as? String } == ["a.swift", "b.swift"])
        #expect(comments.map { $0["line"] as? Int } == [1, 7])
        #expect(comments.map { $0["body"] as? String } == [
            "<!-- steward-summary -->\nfirst",
            "<!-- steward-summary -->\nsecond",
        ])
    }

    @Test(
        "a marked review comment by a deleted account counts only when no author is set",
        arguments: [nil, "github-actions[bot]"] as [String?],
    )
    func deletedAccount(author: String?) async throws {
        let transport = ScriptedTransport([
            try RecordedResponse.commentPage([
                try Self.reviewComment(id: 1, body: "<!-- steward-summary -->\nfirst", login: nil),
            ]),
        ])
        let found = try await GitHubHost.stubbed(transport, summaryAuthor: author).reviewComments(onPullRequest: 24)
        #expect(found.map(\.author) == (author == nil ? [nil] : []))
    }

    @Test("a review with no comments is refused before any request")
    func emptyReview() async throws {
        let transport = ScriptedTransport([])
        let error = await #expect(throws: PullRequestHostError.self) {
            try await GitHubHost.stubbed(transport).createReview(onPullRequest: 24, commit: head, comments: [])
        }
        #expect(error?.kind == .rejected)
        #expect(error?.operation == "pulls/create-review")
        #expect(await transport.sent.isEmpty)
    }

    @Test(
        "a refused review fails as its status says, with GitHub's reasons when they're strings",
        arguments: Refusal.allCases,
    )
    func refusedReview(refusal: Refusal) async throws {
        let transport = ScriptedTransport([try refusal.response()])
        let error = await #expect(throws: PullRequestHostError.self) {
            try await GitHubHost.stubbed(transport)
                .createReview(onPullRequest: 24, commit: head, comments: [.init(path: "a.swift", line: 1, body: "x")])
        }
        #expect(error?.kind == refusal.kind)
        #expect(error?.status == refusal.status)
        #expect(error?.message == refusal.message)
    }

    @Test("an update fails as not found once the comment is gone, and as rejected for too long a text", arguments: [
        ("pulls-update-review-comment.macos-update-deleted", PullRequestHostError.Kind.notFound, 404, "Not Found"),
        ("pulls-update-review-comment.macos-too-long", .rejected, 422, "Validation Failed"),
    ])
    func refusedUpdate(fixture: String, kind: PullRequestHostError.Kind, status: Int, message: String) async throws {
        let transport = ScriptedTransport([try RecordedResponse(fixture: fixture)])
        let error = await #expect(throws: PullRequestHostError.self) {
            _ = try await GitHubHost.stubbed(transport).updateReviewComment(.init(rawValue: 4_819_463_896), body: "x")
        }
        #expect(error == PullRequestHostError(
            kind: kind,
            operation: "pulls/update-review-comment",
            status: status,
            message: message,
        ))
    }

    @Test("deleting a review comment that's already gone succeeds, and says this call didn't delete it")
    func deleteDeleted() async throws {
        let transport = ScriptedTransport([
            try RecordedResponse(fixture: "pulls-delete-review-comment.macos-delete-deleted"),
        ])
        #expect(try await !GitHubHost.stubbed(transport).deleteReviewComment(.init(rawValue: 4_819_463_896)))
        #expect(try #require(await transport.sent.only).method == .delete)
    }

    @Test("listing a missing pull request's review comments fails as not found, though it's undeclared")
    func listMissing() async throws {
        let transport = ScriptedTransport([try RecordedResponse(status: 404, json: ["message": "Not Found"])])
        let error = await #expect(throws: PullRequestHostError.self) {
            _ = try await GitHubHost.stubbed(transport).reviewComments(onPullRequest: 999_999)
        }
        #expect(error?.kind == .notFound)
        #expect(error?.operation == "pulls/list-review-comments")
    }

    @Test("text of the summary's size limit posts as a 65,536-byte review comment, marker included")
    func maximumSize() async throws {
        let transport = ScriptedTransport([try RecordedResponse(fixture: "pulls-create-review.macos-created")])
        let host = GitHubHost.stubbed(transport)
        let text = String(repeating: "a", count: host.maximumSummarySize)
        try await host.createReview(
            onPullRequest: 24,
            commit: head,
            comments: [.init(path: "a.swift", line: 1, body: text)],
        )
        let request = try #require(await transport.sent.only)
        let posted = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        let comment = try #require((posted["comments"] as? [[String: Any]])?.only?["body"] as? String)
        #expect(comment.utf8.count == 65_536)
    }

}

extension GitHubHostReviewCommentTests {
    /// How GitHub refuses a review.
    enum Refusal: String, CaseIterable, Sendable {
        /// Recorded: a line outside the diff, with `errors` as strings.
        case lineOutsideTheDiff
        /// Made up from the recorded refusal of a long update: `errors` as
        /// objects, which the declared response doesn't decode.
        case validationFailed
        /// Made up: a read-only token.
        case forbidden
        /// Made up: a pull request that doesn't exist, which the
        /// description doesn't declare.
        case missingPullRequest

        var status: Int {
            switch self {
            case .lineOutsideTheDiff, .validationFailed: 422
            case .forbidden: 403
            case .missingPullRequest: 404
            }
        }

        var kind: PullRequestHostError.Kind {
            switch self {
            case .lineOutsideTheDiff, .validationFailed: .rejected
            case .forbidden: .forbidden
            case .missingPullRequest: .notFound
            }
        }

        var message: String? {
            switch self {
            case .lineOutsideTheDiff: "Unprocessable Entity: Line could not be resolved"
            case .validationFailed: nil
            case .forbidden: "Resource not accessible by integration"
            case .missingPullRequest: "Not Found"
            }
        }

        func response() throws -> RecordedResponse {
            switch self {
            case .lineOutsideTheDiff:
                return try RecordedResponse(fixture: "pulls-create-review.macos-refused")
            case .validationFailed:
                let refusal = try RecordedResponse(fixture: "pulls-update-review-comment.macos-too-long").jsonObject()
                return try RecordedResponse(status: 422, json: refusal)
            case .forbidden:
                return try RecordedResponse(status: 403, json: [
                    "message": "Resource not accessible by integration",
                    "documentation_url": "https://docs.github.com/rest/pulls/reviews#create-a-review-for-a-pull-request",
                ])
            case .missingPullRequest:
                return try RecordedResponse(status: 404, json: ["message": "Not Found"])
            }
        }
    }

    /// The review comment the live test recorded, with its id, text,
    /// author (nil for a deleted account), and line replaced.
    static func reviewComment(
        id: Int64,
        body: String,
        login: String? = "marosoaie",
        line: Int? = 56,
    ) throws -> [String: Any] {
        let listed = try RecordedResponse(fixture: "pulls-list-review-comments.macos-listed")
        var comment = try #require((try JSONSerialization.jsonObject(with: listed.body) as? [[String: Any]])?.only)
        var user = try #require(comment["user"] as? [String: Any])
        user["login"] = login
        comment["id"] = id
        comment["body"] = body
        comment["user"] = login == nil ? NSNull() : user
        comment["line"] = line ?? NSNull()
        return comment
    }

    /// `comment` as the host should map it, read from the JSON without the
    /// generated types: the oracle.
    static func reviewComment(_ comment: [String: Any], marker: SummaryMarker) throws -> ReviewComment {
        try ReviewComment(
            id: .init(rawValue: #require(comment["id"] as? Int64)),
            path: #require(comment["path"] as? String),
            line: comment["line"] as? Int,
            body: #require((comment["body"] as? String).flatMap(marker.body(ofMarked:))),
            author: (comment["user"] as? [String: Any])?["login"] as? String,
            webURL: #require(comment["html_url"] as? String),
        )
    }
}

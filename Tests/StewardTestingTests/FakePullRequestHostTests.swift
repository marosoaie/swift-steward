import StewardTesting
import Testing

@Suite("FakePullRequestHost")
struct FakePullRequestHostTests {
    @Test("it takes what GitHubHost takes by default: 65,536 bytes less the marker line")
    func defaultSize() {
        #expect(FakePullRequestHost().maximumSummarySize == 65_536 - "<!-- steward-summary -->\n".utf8.count)
        #expect(FakePullRequestHost(maximumSummarySize: 10).maximumSummarySize == 10)
    }

    @Test("comments already posted are numbered from 1, and new ones after them")
    func numbersComments() async throws {
        let host = FakePullRequestHost(comments: ["first", "second"])
        let created = try await host.createSummaryComment(onPullRequest: 1, body: "third")
        let comments = await host.comments
        #expect(comments.map(\.id.rawValue) == [1, 2, 3])
        #expect(comments.map(\.body) == ["first", "second", "third"])
        #expect(comments.last == created)
        #expect(created.author == "github-actions[bot]")
        #expect(created.webURL == "https://github.com/octocat/hello-world/pull/1#issuecomment-3")
        #expect(try await host.summaryComments(onPullRequest: 1) == comments)
    }

    @Test("every request is recorded in order, with what it asked for")
    func recordsRequests() async throws {
        let host = FakePullRequestHost(comments: ["old"])
        let id = SummaryComment.ID(rawValue: 1)
        _ = try await host.summaryComments(onPullRequest: 1)
        _ = try await host.pullRequest(number: 1)
        _ = try await host.updateSummaryComment(id, body: "new")
        _ = try await host.createSummaryComment(onPullRequest: 1, body: "again")
        try await host.deleteSummaryComment(SummaryComment.ID(rawValue: 2))
        #expect(await host.requests == [
            .summaryComments(pullRequest: 1),
            .pullRequest(number: 1),
            .updateSummaryComment(id, body: "new"),
            .createSummaryComment(pullRequest: 1, body: "again"),
            .deleteSummaryComment(SummaryComment.ID(rawValue: 2)),
        ])
        #expect(await host.comments.map(\.body) == ["new"])
    }

    @Test("an update changes the text in place")
    func updates() async throws {
        let host = FakePullRequestHost(comments: ["old", "other"])
        let updated = try await host.updateSummaryComment(SummaryComment.ID(rawValue: 2), body: "new")
        #expect(updated.id.rawValue == 2)
        #expect(updated.body == "new")
        #expect(await host.comments.map(\.body) == ["old", "new"])
    }

    @Test("updating a comment that's gone fails as not found")
    func updateOfAMissingComment() async {
        let host = FakePullRequestHost()
        let error = await #expect(throws: PullRequestHostError.self) {
            try await host.updateSummaryComment(SummaryComment.ID(rawValue: 1), body: "new")
        }
        #expect(error?.kind == .notFound)
        #expect(error?.operation == "issues/update-comment")
    }

    @Test("a deletion says whether it deleted the comment")
    func deletes() async throws {
        let host = FakePullRequestHost(comments: ["only"])
        #expect(try await host.deleteSummaryComment(SummaryComment.ID(rawValue: 1)))
        #expect(try await !host.deleteSummaryComment(SummaryComment.ID(rawValue: 1)))
        #expect(await host.comments.isEmpty)
    }

    @Test("a comment of exactly the maximum size posts, and one byte more is rejected", arguments: [false, true])
    func enforcesTheSize(updating: Bool) async throws {
        let host = FakePullRequestHost(comments: ["old"], maximumSummarySize: 4)
        // "é" is two bytes: five bytes in four characters.
        let (fitting, tooLong) = ("abcd", "abcé")
        let post = { (body: String) async throws -> SummaryComment in
            updating
                ? try await host.updateSummaryComment(SummaryComment.ID(rawValue: 1), body: body)
                : try await host.createSummaryComment(onPullRequest: 1, body: body)
        }
        #expect(try await post(fitting).body == fitting)
        let error = await #expect(throws: PullRequestHostError.self) { try await post(tooLong) }
        #expect(error?.kind == .rejected)
        #expect(await !host.comments.map(\.body).contains(tooLong))
    }

    @Test("another pull request's number is not found, as on GitHub", arguments: [
        "pulls/get",
        "issues/list-comments",
        "issues/create-comment",
        "pulls/list-review-comments",
        "pulls/create-review",
    ])
    func rejectsOtherPullRequests(operation: String) async {
        let host = FakePullRequestHost(pullRequest: .fixture(number: 5))
        let error = await #expect(throws: PullRequestHostError.self) {
            switch operation {
            case "pulls/get": _ = try await host.pullRequest(number: 6)
            case "issues/list-comments": _ = try await host.summaryComments(onPullRequest: 6)
            case "issues/create-comment": _ = try await host.createSummaryComment(onPullRequest: 6, body: "text")
            case "pulls/list-review-comments": _ = try await host.reviewComments(onPullRequest: 6)
            default: try await host.createReview(onPullRequest: 6, commit: "abc", comments: [Self.draft])
            }
        }
        #expect(error?.kind == .notFound)
        #expect(error?.operation == operation)
        #expect(await host.comments.isEmpty)
        #expect(await host.reviewComments.isEmpty)
    }

    @Test("review comments already posted are kept, outdated ones too, and a review's are numbered after them")
    func numbersReviewComments() async throws {
        let outdated = ReviewComment(
            id: .init(rawValue: 7),
            path: "a.swift",
            line: nil,
            body: "old",
            author: "github-actions[bot]",
            webURL: "https://github.com/octocat/hello-world/pull/1#discussion_r7",
        )
        let host = FakePullRequestHost(comments: ["summary"], reviewComments: [outdated])
        let first = try await host.createReview(onPullRequest: 1, commit: "abc", comments: [
            Self.draft,
            .init(path: "b.swift", line: 3, body: "second"),
        ])
        let second = try await host.createReview(onPullRequest: 1, commit: "abc", comments: [Self.draft])
        #expect(first == PullRequestReview(
            webURL: "https://github.com/octocat/hello-world/pull/1#pullrequestreview-1",
            author: "github-actions[bot]",
        ))
        #expect(second.webURL == "https://github.com/octocat/hello-world/pull/1#pullrequestreview-2")
        let found = try await host.reviewComments(onPullRequest: 1)
        #expect(found == (await host.reviewComments))
        #expect(found.first == outdated)
        #expect(found.map(\.id.rawValue) == [7, 8, 9, 10])
        #expect(found.map(\.path) == ["a.swift", "a.swift", "b.swift", "a.swift"])
        #expect(found.map(\.line) == [nil, 1, 3, 1])
        #expect(found.map(\.body) == ["old", "first", "second", "first"])
        #expect(found.allSatisfy { $0.author == "github-actions[bot]" })
        #expect(found[1].webURL == "https://github.com/octocat/hello-world/pull/1#discussion_r8")
        #expect(await host.comments.map(\.id.rawValue) == [1])
    }

    @Test("review requests are recorded in order, with what they asked for")
    func recordsReviewRequests() async throws {
        let host = FakePullRequestHost()
        let id = ReviewComment.ID(rawValue: 1)
        try await host.createReview(onPullRequest: 1, commit: "abc", comments: [Self.draft])
        _ = try await host.reviewComments(onPullRequest: 1)
        _ = try await host.updateReviewComment(id, body: "new")
        try await host.deleteReviewComment(id)
        #expect(await host.requests == [
            .createReview(pullRequest: 1, commit: "abc", comments: [Self.draft]),
            .reviewComments(pullRequest: 1),
            .updateReviewComment(id, body: "new"),
            .deleteReviewComment(id),
        ])
    }

    @Test("a review comment's update changes the text in place, and fails as not found once it's gone")
    func updatesReviewComments() async throws {
        let host = FakePullRequestHost()
        try await host.createReview(onPullRequest: 1, commit: "abc", comments: [Self.draft, Self.draft])
        let id = ReviewComment.ID(rawValue: 2)
        let updated = try await host.updateReviewComment(id, body: "new")
        #expect(updated.id == id)
        #expect(updated.body == "new")
        #expect(await host.reviewComments.map(\.body) == ["first", "new"])

        #expect(try await host.deleteReviewComment(id))
        #expect(try await !host.deleteReviewComment(id))
        let error = await #expect(throws: PullRequestHostError.self) {
            try await host.updateReviewComment(id, body: "again")
        }
        #expect(error?.kind == .notFound)
        #expect(error?.operation == "pulls/update-review-comment")
        #expect(await host.reviewComments.map(\.body) == ["first"])
    }

    @Test("a review with no comments, or with one comment too long, is rejected whole", arguments: [0, 1])
    func rejectsReviews(fittingComments: Int) async throws {
        // "first" fits in five bytes; "abcdé" is six.
        let host = FakePullRequestHost(maximumSummarySize: 5)
        let comments = Array(repeating: Self.draft, count: fittingComments)
            + (fittingComments == 0 ? [] : [.init(path: "a.swift", line: 1, body: "abcdé")])
        let error = await #expect(throws: PullRequestHostError.self) {
            try await host.createReview(onPullRequest: 1, commit: "abc", comments: comments)
        }
        #expect(error?.kind == .rejected)
        #expect(error?.operation == "pulls/create-review")
        #expect(await host.reviewComments.isEmpty)
    }

    @Test("a review comment of exactly the maximum size posts and updates, and one byte more is rejected")
    func enforcesTheReviewCommentSize() async throws {
        let host = FakePullRequestHost(maximumSummarySize: 5)
        try await host.createReview(onPullRequest: 1, commit: "abc", comments: [Self.draft])
        let id = ReviewComment.ID(rawValue: 1)
        #expect(try await host.updateReviewComment(id, body: "abcé").body == "abcé")
        let error = await #expect(throws: PullRequestHostError.self) {
            try await host.updateReviewComment(id, body: "abcdé")
        }
        #expect(error?.kind == .rejected)
        #expect(error?.operation == "pulls/update-review-comment")
        #expect(await host.reviewComments.map(\.body) == ["abcé"])
    }

    @Test("a push moves the pull request's head and nothing else")
    func push() async throws {
        let host = FakePullRequestHost()
        await host.push(String(repeating: "f", count: 40))
        var expected = PullRequest.fixture()
        expected.head.commit = String(repeating: "f", count: 40)
        #expect(try await host.pullRequest(number: 1) == expected)
    }

    @Test("""
        given the diff's lines, a review with one comment off them, or on a file the diff doesn't show, \
        is refused whole, as on GitHub
        """, arguments: ["a.swift", "b.swift"])
    func refusesLinesOutsideTheDiff(path: String) async throws {
        let host = FakePullRequestHost(reviewableLineNumbers: ChangedLineNumbers(files: ["a.swift": [1, 2]]))
        let error = await #expect(throws: PullRequestHostError.self) {
            try await host.createReview(onPullRequest: 1, commit: "abc", comments: [
                Self.draft,
                .init(path: path, line: 3, body: "off the diff"),
            ])
        }
        #expect(error?.kind == .rejected)
        #expect(error?.message == "Unprocessable Entity: \(path == "a.swift" ? "Line" : "Path") could not be resolved")
        #expect(await host.reviewComments.isEmpty)
        try await host.createReview(onPullRequest: 1, commit: "abc", comments: [
            Self.draft,
            .init(path: "a.swift", line: 2, body: "second"),
        ])
        #expect(await host.reviewComments.map(\.line) == [1, 2])
    }

    @Test("a push with the new diff's lines outdates the review comments off them, and keeps the others' lines")
    func pushOutdates() async throws {
        let host = FakePullRequestHost()
        try await host.createReview(onPullRequest: 1, commit: "abc", comments: [
            Self.draft,
            .init(path: "a.swift", line: 2, body: "second"),
            .init(path: "b.swift", line: 1, body: "b"),
        ])
        let lines = ChangedLineNumbers(files: ["a.swift": [2]])
        await host.push(String(repeating: "f", count: 40), reviewableLineNumbers: lines)
        #expect(await host.reviewComments.map(\.line) == [nil, 2, nil])
        #expect(await host.reviewableLineNumbers == lines)
        #expect(try await host.pullRequest(number: 1).head.commit == String(repeating: "f", count: 40))
    }

    static let draft = ReviewComment.Draft(path: "a.swift", line: 1, body: "first")
}

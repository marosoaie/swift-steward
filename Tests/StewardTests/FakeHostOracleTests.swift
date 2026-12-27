import Foundation
import StewardTesting
import Testing
@testable import Steward

/// StewardTesting's `FakePullRequestHost` against `GitHubHost` over the
/// simulated REST API: the same rules on the same pull request, once as
/// a CI run and once as a fixture run, must send the same requests and
/// leave the same comments, summary, status, and log.
@Suite("The fake host against the simulated GitHub")
struct FakeHostOracleTests {
    /// What the pull request looks like when the run starts, and what the
    /// rules find.
    enum Scenario: String, CaseIterable, Sendable {
        case firstRun = "findings, no summary comment yet"
        case laterRun = "findings, a summary comment and someone else's"
        case allClear = "no findings, a summary comment"
        case cleanWithoutComment = "no findings, no summary comment"
        case duplicates = "findings, three summary comments from runs that raced"
        case staleHead = "findings, a summary comment, and a head that moved on"
        case cutSummary = "more findings than a comment holds"
        case justOverTheLimit = "a summary 10 bytes longer than a comment holds"
        case reviewComments = "findings that ask for review comments, and an earlier run's review comments"

        /// The rules; `padding` lengthens the one long finding of
        /// `justOverTheLimit`.
        func rules(padding: Int = 0) -> [Rule] {
            switch self {
            case .firstRun, .laterRun, .duplicates, .staleHead: RunnerPostingTests.failing
            case .allClear, .cleanWithoutComment: []
            case .cutSummary: RunnerPostingTests.warnings(600)
            case .justOverTheLimit:
                [Rule("Long") { _ in [.warning(String(repeating: "x", count: 60_000 + padding))] }]
            case .reviewComments:
                [
                    Rule("Inline") { _ in [
                        .warning("Kept", at: Location(path: "a.swift", line: 10)).postingReviewComment(),
                        .failure("Edited", at: Location(path: "a.swift", line: 15)).postingReviewComment(),
                        .warning("Off the diff", at: Location(path: "a.swift", line: 3)).postingReviewComment(),
                        .message("Not asking", at: Location(path: "a.swift", line: 10)),
                    ] },
                    Rule("New") { _ in [.message("New", at: Location(path: PullRequestFixture.quotedPath, line: 1))] }
                        .postingReviewComments(),
                ]
            }
        }

        /// The review comments already posted: Steward's, to keep, edit,
        /// delete for a finding that's gone, and delete for being outdated,
        /// and someone else's, with Steward's marker.
        var reviewComments: [FakeGitHub.ReviewComment] {
            guard self == .reviewComments else { return [] }
            let steward = "github-actions[bot]"
            return [
                FakeGitHub.ReviewComment(id: 601, path: "a.swift", line: 10, body: ":warning: Kept", login: steward),
                FakeGitHub.ReviewComment(id: 602, path: "a.swift", line: 15, body: ":warning: Before", login: steward),
                FakeGitHub.ReviewComment(id: 603, path: "a.swift", line: 10, body: ":warning: Fixed", login: steward),
                FakeGitHub.ReviewComment(id: 604, path: "a.swift", line: nil, body: ":book: Outdated", login: steward),
                FakeGitHub.ReviewComment(id: 605, path: "a.swift", line: 15, body: "Why?", login: "octocat"),
            ].map { comment in
                var marked = comment
                marked.body = RunnerPostingTests.marker + comment.body
                return marked
            }
        }

        /// Steward's review comments already posted, as the fake host
        /// holds them: without the marker, and without octocat's.
        func hostReviewComments(on pullRequest: PullRequest) -> [ReviewComment] {
            reviewComments.filter { $0.login == "github-actions[bot]" }.map { comment in
                ReviewComment(
                    id: ReviewComment.ID(rawValue: comment.id),
                    path: comment.path,
                    line: comment.line,
                    body: String(comment.body.dropFirst(RunnerPostingTests.marker.count)),
                    author: comment.login,
                    webURL: "\(pullRequest.webURL)#discussion_r\(comment.id)",
                )
            }
        }

        /// The summary comments already posted, oldest first.
        var summaries: [String] {
            switch self {
            case .firstRun, .cleanWithoutComment, .cutSummary, .justOverTheLimit, .reviewComments: []
            case .laterRun, .allClear, .staleHead: ["**1 failure** on 0000000"]
            case .duplicates: ["**1 failure** on 0000000", "**1 failure** on 1111111", "**2 failures** on 1111111"]
            }
        }
    }

    static let pushed = String(repeating: "f", count: 40)
    /// What a comment on GitHub holds once the marker line is in: the
    /// number GitHub's error states, not the one `GitHubHost` computes.
    static let commentLimit = 65_536 - RunnerPostingTests.marker.utf8.count

    @Test("a fixture run sends the fake host what a CI run sends GitHub", arguments: Scenario.allCases)
    func sameRun(scenario: Scenario) async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        var environment = try RunnerTests.environment(for: fixture)
        // A fixture run has no workflow run for its summary to link to.
        environment["GITHUB_RUN_ID"] = nil
        let summaries = scenario.summaries
        let context = try await Context.actions(environment: environment)
        let rules = scenario == .justOverTheLimit
            ? scenario.rules(padding: try await Self.padding(toReach: Self.commentLimit + 10, in: context))
            : scenario.rules()
        let github = FakeGitHub(
            head: scenario == .staleHead ? Self.pushed : fixture.head,
            comments: summaries.enumerated().map { offset, body in
                FakeGitHub.Comment(
                    id: Int64(offset) + 1,
                    body: RunnerPostingTests.marker + body,
                    login: "github-actions[bot]",
                )
            } + [FakeGitHub.Comment(id: 500, body: "Looks good to me.", login: "octocat")],
            reviewComments: scenario.reviewComments,
        )
        let real = try await RunnerTests.run(rules, on: fixture, environment: environment, github: github)

        let host = FakePullRequestHost(
            pullRequest: context.pullRequest,
            comments: summaries,
            reviewComments: scenario.hostReviewComments(on: context.pullRequest),
            reviewableLineNumbers: context.git.changedLineNumbers,
        )
        if scenario == .staleHead {
            await host.push(Self.pushed)
        }
        let fake = await FixtureRun(running: rules, in: context, postingTo: host)

        let gitHubRequests = await github.requests
        Self.expectExercised(scenario, gitHubRequests.map(\.method), real.jobSummary ?? "", await github.comments)
        if scenario == .reviewComments {
            #expect(gitHubRequests.compactMap(\.review).map { [$0.event] + $0.comments.map(\.side) }
                == [["COMMENT", "RIGHT"]])
        }
        #expect(await host.requests == Self.hostRequests(for: gitHubRequests, on: github.number))
        #expect(fake.exitStatus == real.status.rawValue)
        #expect(fake.summary == real.jobSummary)
        #expect(Self.withoutNewIDs(fake.log, above: summaries.count)
            == Self.withoutNewIDs(real.log, above: summaries.count))
        let realComments = real.comments.compactMap { comment in
            comment.body.hasPrefix(RunnerPostingTests.marker)
                ? Self.Comment(
                    comment.id,
                    String(comment.body.dropFirst(RunnerPostingTests.marker.count)),
                    above: summaries.count,
                )
                : nil
        }
        let fakeComments = await host.comments.map { Self.Comment($0.id.rawValue, $0.body, above: summaries.count) }
        #expect(fakeComments == realComments)
        await Self.expectSameReviewComments(on: github, host, startingWith: scenario.reviewComments)
    }

    /// Expects both hosts to end with the same review comments of
    /// Steward's, but for the ids of new ones: the fake host numbers them
    /// after those it started with, Steward's alone.
    static func expectSameReviewComments(
        on github: FakeGitHub,
        _ host: FakePullRequestHost,
        startingWith seeded: [FakeGitHub.ReviewComment],
    ) async {
        let posted = seeded.filter { $0.login == "github-actions[bot]" }.map(\.id).max() ?? 0
        let realReviewComments = await github.reviewComments.compactMap { comment in
            comment.body.hasPrefix(RunnerPostingTests.marker) && comment.login == "github-actions[bot]"
                ? PostedReviewComment(
                    comment.id,
                    comment.path,
                    comment.line,
                    String(comment.body.dropFirst(RunnerPostingTests.marker.count)),
                    above: posted,
                )
                : nil
        }
        let fakeReviewComments = await host.reviewComments.map {
            PostedReviewComment($0.id.rawValue, $0.path, $0.line, $0.body, above: posted)
        }
        #expect(fakeReviewComments == realReviewComments)
    }

    /// Expects the CI run to have done what `scenario` is there to check,
    /// so a scenario that stops exercising its case fails instead of
    /// passing on both sides.
    static func expectExercised(
        _ scenario: Scenario,
        _ methods: [String],
        _ jobSummary: String,
        _ comments: [FakeGitHub.Comment],
    ) {
        let writes = methods.filter { $0 != "GET" }
        switch scenario {
        case .firstRun: #expect(writes == ["POST"])
        case .laterRun: #expect(writes == ["PATCH"])
        case .allClear:
            #expect(writes == ["PATCH"])
            #expect(comments.first?.body.hasPrefix(RunnerPostingTests.marker + "**No findings**") == true)
        case .cleanWithoutComment: #expect(methods == ["GET"])
        case .duplicates: #expect(writes == ["PATCH", "DELETE", "DELETE"])
        case .staleHead: #expect(writes.isEmpty && methods.count == 2)
        case .reviewComments: #expect(writes == ["POST", "PATCH", "POST", "DELETE", "DELETE"])
        case .cutSummary, .justOverTheLimit:
            #expect(writes == ["POST"])
            let comment = comments.first { $0.login == "github-actions[bot]" }
                .map { $0.body.dropFirst(RunnerPostingTests.marker.count) }
            #expect((comment?.utf8.count ?? .max) < jobSummary.utf8.count)
            if scenario == .justOverTheLimit {
                #expect(jobSummary.utf8.count == commentLimit + 10)
            }
        }
    }

    /// How many more bytes `justOverTheLimit`'s finding needs for its
    /// summary to be `size` bytes long, measured on a host that takes any
    /// size.
    static func padding(toReach size: Int, in context: Context) async throws -> Int {
        let host = FakePullRequestHost(pullRequest: context.pullRequest, maximumSummarySize: .max)
        let unpadded = await FixtureRun(running: Scenario.justOverTheLimit.rules(), in: context, postingTo: host)
        let padding = size - unpadded.summary.utf8.count
        try #require(padding >= 0, "the unpadded summary has \(unpadded.summary.utf8.count) bytes")
        return padding
    }

    /// A summary comment, with the id only of one posted before the run:
    /// the two hosts number new comments differently.
    struct Comment: Equatable {
        var id: Int64?
        var body: String

        init(_ id: Int64, _ body: String, above posted: Int) {
            self.id = id <= posted ? id : nil
            self.body = body
        }
    }

    /// A review comment, with the id only of one posted before the run.
    struct PostedReviewComment: Equatable {
        var id: Int64?
        var path: String
        var line: Int?
        var body: String

        init(_ id: Int64, _ path: String, _ line: Int?, _ body: String, above posted: Int64) {
            self.id = id <= posted ? id : nil
            self.path = path
            self.line = line
            self.body = body
        }
    }

    /// The requests `GitHubHost` sent, as the `PullRequestHost` calls they
    /// carry out, with the marker line taken off the comments' text.
    static func hostRequests(for requests: [FakeGitHub.Request], on number: Int) -> [FakePullRequestHost.Request] {
        let repository = "/repos/\(FakeGitHub.owner)/\(FakeGitHub.repository)/"
        let comment = "issues/comments/"
        let reviewComment = "pulls/comments/"
        let marker = RunnerPostingTests.marker
        return requests.compactMap { request in
            let path = request.path.prefix { $0 != "?" }
            guard path.hasPrefix(repository) else {
                Issue.record("\(request) isn't in the repository")
                return nil
            }
            let route = String(path.dropFirst(repository.count))
            let body = String((request.text ?? "").dropFirst(marker.count))
            let summaryID = route.hasPrefix(comment)
                ? Int64(route.dropFirst(comment.count)).map { SummaryComment.ID(rawValue: $0) } : nil
            let reviewCommentID = route.hasPrefix(reviewComment)
                ? Int64(route.dropFirst(reviewComment.count)).map { ReviewComment.ID(rawValue: $0) } : nil
            switch (request.method, route) {
            case ("GET", "pulls/\(number)"): return .pullRequest(number: number)
            case ("GET", "issues/\(number)/comments"): return .summaryComments(pullRequest: number)
            case ("POST", "issues/\(number)/comments"): return .createSummaryComment(pullRequest: number, body: body)
            case ("GET", "pulls/\(number)/comments"): return .reviewComments(pullRequest: number)
            case ("POST", "pulls/\(number)/reviews"):
                return request.review.map { review in
                    .createReview(pullRequest: number, commit: review.commit, comments: review.comments.map {
                        ReviewComment.Draft(path: $0.path, line: $0.line, body: String($0.body.dropFirst(marker.count)))
                    })
                }
            case ("PATCH", _) where summaryID != nil || reviewCommentID != nil:
                return reviewCommentID.map { .updateReviewComment($0, body: body) }
                    ?? summaryID.map { .updateSummaryComment($0, body: body) }
            case ("DELETE", _) where summaryID != nil || reviewCommentID != nil:
                return reviewCommentID.map { .deleteReviewComment($0) } ?? summaryID.map { .deleteSummaryComment($0) }
            default:
                Issue.record("\(request) isn't a request a PullRequestHost call sends")
                return nil
            }
        }
    }

    /// `log` with the ids of comments and reviews posted during the run
    /// left out of their links.
    static func withoutNewIDs(_ log: String, above posted: Int) -> String {
        log.replacing(/#issuecomment-(\d+)/) { match in
            (Int(match.output.1) ?? 0) <= posted ? match.output.0 : "#issuecomment-new"
        }
        .replacing(/#pullrequestreview-\d+/, with: "#pullrequestreview-new")
    }
}

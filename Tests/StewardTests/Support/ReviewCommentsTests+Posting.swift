import Foundation
import GitDiffKit
import Testing
@testable import GitHubAPI
@testable import Steward

extension ReviewCommentsTests {
    /// The lines the pull request adds or rewrites, by path.
    static let changed = ChangedLineNumbers(files: [
        "a.swift": LineRangeSet([1...40]),
        "b.swift": LineRangeSet([7...7]),
    ])

    /// A review comment someone else wrote, marker and all.
    static let octocat = FakeGitHub.ReviewComment(
        id: 605,
        path: "a.swift",
        line: 3,
        body: marker + "Not Steward's",
        login: "octocat",
    )

    static func edit(_ id: Int64) -> String {
        "PATCH /repos/marosoaie/swift-steward/pulls/comments/\(id)"
    }

    static func delete(_ id: Int64) -> String {
        "DELETE /repos/marosoaie/swift-steward/pulls/comments/\(id)"
    }

    /// What a posting did, and what it left.
    struct Posting {
        var outcome: ReviewComments.Outcome
        var requests: [FakeGitHub.Request]
        var comments: [FakeGitHub.ReviewComment]
        var log: String
        var pauses: [Duration]

        var paths: [String] {
            requests.map(\.description)
        }

        /// What posting changed, without the comments it left in place,
        /// which `outcome.hasComment(for:)` is checked for on its own.
        var changes: ReviewComments.Changes? {
            guard case .posted(var changes) = outcome else { return nil }
            changes.inPlace = []
            return changes
        }
    }

    /// Posts the review comments `findings` ask for to `github`'s pull
    /// request as github-actions[bot], running `whilePausing` in each pause.
    static func post(
        _ findings: [Finding],
        to github: FakeGitHub,
        whilePausing: @escaping @Sendable () async -> Void = {},
        changedLineNumbers: @escaping @Sendable () -> ChangedLineNumbers = { changed },
    ) async throws -> Posting {
        let recording = RecordingConsole()
        let pauses = StickyCommentTests.Pauses()
        let reviewComments = ReviewComments(
            host: host(for: github),
            pullRequest: 21,
            headCommit: head,
            summaryAuthor: bot,
            log: Log(mode: .actions, console: recording.console, makeToken: { "T0K3N" }),
            sleep: {
                await pauses.take($0)
                await whilePausing()
            },
        )
        let outcome = try await reviewComments.post(findings, on: changedLineNumbers())
        let (_, log) = await recording.finishStreams()
        return Posting(
            outcome: outcome,
            requests: await github.requests,
            comments: await github.reviewComments,
            log: log,
            pauses: await pauses.taken,
        )
    }

    /// A host for `github`'s repository, as github-actions[bot].
    static func host(for github: FakeGitHub) -> GitHubHost {
        GitHubHost(
            owner: FakeGitHub.owner,
            repository: FakeGitHub.repository,
            token: FakeGitHub.token,
            apiURL: URL(string: "https://api.github.com")!,
            summaryAuthor: bot,
            transport: github,
        )
    }

    /// Steward's review comment `id`, marked, at `line` of `path`.
    static func posted(_ id: Int64, _ path: String, _ line: Int?, _ body: String) -> FakeGitHub.ReviewComment {
        FakeGitHub.ReviewComment(id: id, path: path, line: line, body: marker + body, login: bot)
    }
}

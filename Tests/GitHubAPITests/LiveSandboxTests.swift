import Foundation
import GitDiffKit
@testable import GitHubAPI
import OpenAPIRuntime
import OpenAPIURLSession
import PullRequestHosting
import Testing

/// GitHubHost's write path against a real pull request: Phase 3's "the
/// client creates, updates, and deletes a comment on a sandbox PR", and the
/// same for a review comment. Opt-in through
/// `STEWARD_LIVE_GITHUB_WRITE_TESTS=1` (see `LiveSandbox`), and fenced:
/// `SandboxOnlyMiddleware` refuses any request outside the sandbox pull
/// request before it leaves the process, and each comment carries a marker
/// unique to the run, so no other comment can match it.
@Suite(
    "GitHubHost creates, updates, and deletes comments on the sandbox pull request (opt-in, writes)",
    .enabled(if: LiveSandbox.isRequested)
)
struct LiveSandboxTests {
    let apiURL = URL(string: "https://api.github.com")!

    @Test("a summary comment's life on a real pull request, each step checked against the raw comment list")
    func roundTrip() async throws {
        let sandbox = try #require(
            LiveSandbox.current,
            "set STEWARD_SANDBOX_REPOSITORY=owner/name, STEWARD_SANDBOX_PULL_REQUEST, and GITHUB_TOKEN"
        )
        let marker = SummaryMarker(line: "<!-- steward-live-test \(UUID().uuidString) -->")
        // Two a page, so finding the comment pages through any others.
        let host = GitHubHost(
            owner: sandbox.owner,
            repository: sandbox.repository,
            token: sandbox.token,
            apiURL: apiURL,
            marker: marker,
            commentsPerPage: 2,
            transport: GitHubHost.uncachedTransport(),
            middlewares: [SandboxOnlyMiddleware(
                owner: sandbox.owner,
                repository: sandbox.repository,
                pullRequest: sandbox.pullRequest
            )]
        )

        let pull = try await host.pullRequest(number: sandbox.pullRequest)
        #expect(pull.number == sandbox.pullRequest)
        #expect(pull.base.repository == "\(sandbox.owner)/\(sandbox.repository)")
        #expect(try await host.summaryComments(onPullRequest: sandbox.pullRequest).isEmpty)

        let first = "Steward's live test (step 3.5): created. It deletes this comment within seconds."
        let created = try await host.createSummaryComment(onPullRequest: sandbox.pullRequest, body: first)
        do {
            #expect(created.body == first)
            #expect(try await rawText(of: created.id, in: sandbox) == marker.marking(first))
            #expect(try await host.summaryComments(onPullRequest: sandbox.pullRequest) == [created])

            let second = "Steward's live test (step 3.5): updated. It deletes this comment within seconds."
            let updated = try await host.updateSummaryComment(created.id, body: second)
            #expect(updated.id == created.id)
            #expect(updated.body == second)
            #expect(try await rawText(of: created.id, in: sandbox) == marker.marking(second))
            #expect(try await host.summaryComments(onPullRequest: sandbox.pullRequest) == [updated])
        } catch {
            _ = try? await host.deleteSummaryComment(created.id)
            throw error
        }

        #expect(try await host.deleteSummaryComment(created.id))
        #expect(try await rawText(of: created.id, in: sandbox) == nil)
        #expect(try await host.summaryComments(onPullRequest: sandbox.pullRequest).isEmpty)
        // GitHub's 404s for a comment that's gone, live.
        #expect(try await !host.deleteSummaryComment(created.id))
        let error = await #expect(throws: PullRequestHostError.self) {
            _ = try await host.updateSummaryComment(created.id, body: "gone")
        }
        #expect(error?.kind == .notFound)
    }

    @Test("a review comment's life on a real pull request, each step checked against the raw list")
    func reviewCommentRoundTrip() async throws {
        let sandbox = try #require(
            LiveSandbox.current,
            "set STEWARD_SANDBOX_REPOSITORY=owner/name, STEWARD_SANDBOX_PULL_REQUEST, and GITHUB_TOKEN"
        )
        let marker = SummaryMarker(line: "<!-- steward-live-test \(UUID().uuidString) -->")
        // One host per step, so a recording names its step. Two a page, so
        // finding the comment pages through any others.
        let host = { (scenario: String) in
            GitHubHost(
                owner: sandbox.owner,
                repository: sandbox.repository,
                token: sandbox.token,
                apiURL: apiURL,
                marker: marker,
                commentsPerPage: 2,
                transport: GitHubHost.uncachedTransport(),
                middlewares: [
                    SandboxOnlyMiddleware(
                        owner: sandbox.owner,
                        repository: sandbox.repository,
                        pullRequest: sandbox.pullRequest
                    ),
                ] + (sandbox.recordDirectory.map { directory in
                    [RecordingMiddleware(directory: directory, scenario: "live-\(scenario)")]
                } ?? [])
            )
        }
        do {
            try await reviewCommentSteps(sandbox, marker: marker, host: host)
        } catch {
            // Whatever the failed step left, found by the run's marker.
            let left = try? await rawReviewComments(in: sandbox).filter { marker.body(ofMarked: $0.body) != nil }
            // A loop, since `forEach` can't await.
            for comment in left ?? [] {
                _ = try? await host("cleanup").deleteReviewComment(.init(rawValue: comment.id))
            }
            throw error
        }
        #expect(try await rawReviewComments(in: sandbox).allSatisfy { marker.body(ofMarked: $0.body) == nil })
    }

    func reviewCommentSteps(
        _ sandbox: LiveSandbox,
        marker: SummaryMarker,
        host: (String) -> GitHubHost
    ) async throws {
        let pull = try await host("pull").pullRequest(number: sandbox.pullRequest)
        let (path, line) = try await firstChangedLine(in: sandbox)
        #expect(try await host("none").reviewComments(onPullRequest: sandbox.pullRequest).isEmpty)

        // A line outside the diff gets the whole review refused.
        let first = "Steward's live test: a review comment. It deletes this comment within seconds."
        let refused = await #expect(throws: PullRequestHostError.self) {
            try await host("refused").createReview(
                onPullRequest: sandbox.pullRequest,
                commit: pull.head.commit,
                comments: [.init(path: path, line: line, body: first), .init(path: path, line: 1_000_000, body: first)]
            )
        }
        #expect(refused?.kind == .rejected)
        #expect(refused?.message?.contains("Line could not be resolved") == true, "\(String(describing: refused))")
        #expect(try await rawReviewComments(in: sandbox).allSatisfy { marker.body(ofMarked: $0.body) == nil })

        let review = try await host("created").createReview(
            onPullRequest: sandbox.pullRequest,
            commit: pull.head.commit,
            comments: [.init(path: path, line: line, body: first)]
        )
        #expect(review.hasPrefix("\(pull.webURL)#pullrequestreview-"), "\(review)")
        let created = try #require(try await host("listed").reviewComments(onPullRequest: sandbox.pullRequest).only)
        #expect(created.path == path)
        #expect(created.line == line)
        #expect(created.body == first)
        #expect(created.webURL == "\(pull.webURL)#discussion_r\(created.id)")
        #expect(try await rawReviewText(of: created.id, in: sandbox) == marker.marking(first))

        let second = "Steward's live test: an updated review comment. It deletes this comment within seconds."
        let updated = try await host("updated").updateReviewComment(created.id, body: second)
        var expected = created
        expected.body = second
        #expect(updated == expected)
        #expect(try await rawReviewText(of: created.id, in: sandbox) == marker.marking(second))
        #expect(try await host("listed-updated").reviewComments(onPullRequest: sandbox.pullRequest) == [updated])

        // Text that fits a summary comment fits a review comment. GitHub
        // takes more here, 262,144 bytes of ASCII on 2026-12-07 though its
        // error says 65,536 characters, but not that and the marker. Edits
        // send no notification, so the long text goes there.
        let longest = String(repeating: "a", count: host("x").maximumSummarySize)
        #expect(try await host("longest").updateReviewComment(created.id, body: longest).body == longest)
        let tooLong = await #expect(throws: PullRequestHostError.self) {
            let text = String(repeating: "a", count: 4 * GitHubHost.maximumCommentSize)
            _ = try await host("too-long").updateReviewComment(created.id, body: text)
        }
        #expect(tooLong?.kind == .rejected)

        #expect(try await host("deleted").deleteReviewComment(created.id))
        #expect(try await rawReviewText(of: created.id, in: sandbox) == nil)
        #expect(try await host("none-left").reviewComments(onPullRequest: sandbox.pullRequest).isEmpty)
        // GitHub's 404s for a review comment that's gone.
        #expect(try await !host("delete-deleted").deleteReviewComment(created.id))
        let gone = await #expect(throws: PullRequestHostError.self) {
            _ = try await host("update-deleted").updateReviewComment(created.id, body: "gone")
        }
        #expect(gone?.kind == .notFound)
    }

    /// The first line the sandbox pull request changes, which its diff
    /// shows, read from the diff media type the client can't decode.
    func firstChangedLine(in sandbox: LiveSandbox) async throws -> (path: String, line: Int) {
        let client = Client(
            serverURL: apiURL,
            transport: GitHubHost.uncachedTransport(),
            middlewares: [
                ReadOnlyMiddleware(),
                GitHubHeadersMiddleware(token: sandbox.token, accept: "application/vnd.github.diff"),
            ]
        )
        let error = await #expect(throws: ClientError.self) {
            _ = try await client.pullsGet(
                path: .init(owner: sandbox.owner, repo: sandbox.repository, pullNumber: sandbox.pullRequest)
            )
        }
        let body = try #require(error?.responseBody, "the diff's body")
        let changed = ChangedLineNumbers(diff: try await String(collecting: body, upTo: 64 << 20))
        let path = try #require(changed.sortedPaths.first { !changed.ranges(in: $0).isEmpty }, "a changed line")
        return (path, try #require(changed.ranges(in: path).first).lowerBound)
    }

    /// The pull request's review comments, read with the generated client
    /// and without the host: the oracle.
    func rawReviewComments(in sandbox: LiveSandbox) async throws -> [Components.Schemas.PullRequestReviewComment] {
        let comments = try await Client(
            serverURL: apiURL,
            transport: GitHubHost.uncachedTransport(),
            middlewares: [ReadOnlyMiddleware(), GitHubHeadersMiddleware(token: sandbox.token)]
        )
        .pullsListReviewComments(
            path: .init(owner: sandbox.owner, repo: sandbox.repository, pullNumber: sandbox.pullRequest),
            query: .init(perPage: 100)
        )
        .ok.body.json
        try #require(comments.count < 100, "the oracle reads one page of 100")
        return comments
    }

    func rawReviewText(of id: ReviewComment.ID, in sandbox: LiveSandbox) async throws -> String? {
        try await rawReviewComments(in: sandbox).first { $0.id == id.rawValue }?.body
    }

    /// The comment's raw text in the pull request's comment list, read with
    /// the generated client and without the host: the oracle.
    func rawText(of id: SummaryComment.ID, in sandbox: LiveSandbox) async throws -> String? {
        let comments = try await Client(
            serverURL: apiURL,
            transport: GitHubHost.uncachedTransport(),
            middlewares: [ReadOnlyMiddleware(), GitHubHeadersMiddleware(token: sandbox.token)]
        )
        .issuesListComments(
            path: .init(owner: sandbox.owner, repo: sandbox.repository, issueNumber: sandbox.pullRequest),
            query: .init(perPage: 100)
        )
        .ok.body.json
        try #require(comments.count < 100, "the oracle reads one page of 100")
        return comments.first { $0.id == id.rawValue }?.body
    }
}

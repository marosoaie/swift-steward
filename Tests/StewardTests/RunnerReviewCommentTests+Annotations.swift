import Foundation
import Testing
@testable import Steward

extension RunnerReviewCommentTests {
    static let here = Finding.warning("Here", at: Location(path: "a.swift", line: 10))
    static let notHere = Finding.warning("Not here", at: Location(path: "a.swift", line: 11))

    /// How many times `finding`'s annotation is in `log`.
    static func annotations(of finding: Finding, in log: String) -> Int {
        guard let annotation = Log.annotation(of: finding) else { return 0 }
        return log.components(separatedBy: annotation).count - 1
    }

    @Test("a finding whose review comment is on the pull request gets no annotation: posted, left or edited")
    func commentedFindingsUnannotated() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        // The same warning from a rule that doesn't ask keeps its annotation.
        let rules = Self.inline + [Rule("Plain") { _ in [Self.here] }]

        let posted = try await RunnerTests.run(rules, on: fixture, github: github)
        #expect(posted.log.contains("Review comments: posted 1 in "))
        #expect(Self.annotations(of: Self.here, in: posted.log) == 1)
        #expect(Self.annotations(of: Self.notHere, in: posted.log) == 1)

        let left = try await RunnerTests.run(rules, on: fixture, github: github)
        #expect(left.log.contains("Review comments: left 1 unchanged."))
        #expect(Self.annotations(of: Self.here, in: left.log) == 1)
        #expect(Self.annotations(of: Self.notHere, in: left.log) == 1)

        let changed = Finding.warning("Changed", at: Location(path: "a.swift", line: 10))
        let edited = try await RunnerTests.run(
            [Rule("Inline") { _ in [changed] }.postingReviewComments()],
            on: fixture,
            github: github,
        )
        #expect(edited.log.contains("Review comments: edited 1."))
        #expect(Self.annotations(of: changed, in: edited.log) == 0)
    }

    @Test("past the 25 review comments a run posts, a finding keeps its annotation")
    func pastTheCapAnnotated() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        let findings = (1...26).map { Finding.warning("Finding \($0)", at: Location(path: "a.swift", line: 10)) }
        let outcome = try await RunnerTests.run(
            [Rule("Many") { _ in findings }.postingReviewComments()],
            on: fixture,
            github: github,
        )
        #expect(await github.reviewComments.count == 25)
        #expect(findings.map { Self.annotations(of: $0, in: outcome.log) } == Array(repeating: 0, count: 25) + [1])
    }

    @Test(
        "a finding whose review GitHub refuses, for its line or its token, keeps its annotation",
        arguments: [422, 403],
    )
    func refusedAnnotated(status: Int) async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        await github.fail(
            "pulls/create-review",
            with: status == 403
                ? .status(403, message: "Resource not accessible by integration")
                : .status(422, message: "Unprocessable Entity", errors: ["Line could not be resolved"]),
        )
        let outcome = try await RunnerTests.run(Self.inline, on: fixture, github: github)
        #expect(await github.reviewComments.isEmpty)
        #expect(Self.annotations(of: Self.here, in: outcome.log) == 1)
        #expect(Self.annotations(of: Self.notHere, in: outcome.log) == 1)
    }

    @Test("a pull request from a fork, which gets no review comments, keeps every finding's annotation")
    func forkAnnotated() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let environment = try RunnerTests.environment(for: fixture)
        try EventPayload.recorded("pull-request-event.opened")
            .setting(base: fixture.base, head: fixture.head)
            .repository("contributor/swift-steward", of: "head")
            .write(to: fixture.repository.eventURL)
        let outcome = try await RunnerTests.run(Self.inline, on: fixture, environment: environment)
        #expect(outcome.requests.isEmpty)
        #expect(Self.annotations(of: Self.here, in: outcome.log) == 1)
        #expect(Self.annotations(of: Self.notHere, in: outcome.log) == 1)
    }
}

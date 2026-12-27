import Foundation
import Testing
@testable import GitHubAPI
@testable import Steward

/// Whole CI runs with `--id`, in-process, over `PullRequestFixture` and
/// `FakeGitHub`: several jobs on one pull request, each with a summary
/// comment and review comments of its own.
@Suite("CI runs with an id")
struct RunnerIDTests {
    static let bot = "github-actions[bot]"

    static func marker(_ id: String?) -> String {
        "<!-- steward-summary\(id.map { ":\($0)" } ?? "") -->\n"
    }

    /// A warning that asks for a review comment, on a line the fixture's
    /// pull request rewrites.
    static func inline(_ text: String) -> [Rule] {
        [Rule("Inline") { _ in [.warning(text, at: Location(path: "a.swift", line: 10))] }.postingReviewComments()]
    }

    @Test("two runs with different ids keep a summary comment and review comments each, run after run")
    func twoIDs() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        var comments: [[FakeGitHub.Comment]] = []
        var reviewComments: [[FakeGitHub.ReviewComment]] = []
        // Imperative: the runs go one after another, each over what the
        // runs before it left on the fake, as one job's run after another
        // job's would, and each round's comments are kept to compare.
        for _ in 1...2 {
            for (id, text) in [("ios", "iOS"), ("android_tv", "Android")] {
                let outcome = try await RunnerTests.run(Self.inline(text), ["--id", id], on: fixture, github: github)
                #expect(outcome.status == .clean)
                #expect(outcome.jobSummary?.hasPrefix("`\(id)`: **1 warning** on ") == true)
            }
            comments.append(await github.comments)
            reviewComments.append(await github.reviewComments)
        }
        // The second round found the first round's comments, and kept them.
        #expect(comments[1] == comments[0])
        #expect(reviewComments[1] == reviewComments[0])
        #expect(comments[1].map { $0.body.hasPrefix(Self.marker("ios") + "`ios`: **1 warning**") } == [true, false])
        #expect(comments[1].map { $0.body.hasPrefix(Self.marker("android_tv") + "`android_tv`: ") } == [false, true])
        #expect(reviewComments[1].map(\.body) == [
            Self.marker("ios") + ":warning: iOS",
            Self.marker("android_tv") + ":warning: Android",
        ])
    }

    @Test("a run without an id keeps updating the plain summary, and leaves a keyed run's comments, as it leaves its")
    func plainAndKeyed() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        _ = try await RunnerTests.run(Self.inline("Plain"), on: fixture, github: github)
        let plain = (comments: await github.comments, reviewComments: await github.reviewComments)
        #expect(plain.comments.first?.body.hasPrefix(Self.marker(nil) + "**1 warning** on ") == true)

        _ = try await RunnerTests.run(Self.inline("Keyed"), ["--id", "ios"], on: fixture, github: github)
        let keyed = (comments: await github.comments, reviewComments: await github.reviewComments)
        #expect(Array(keyed.comments.prefix(1)) == plain.comments)
        #expect(Array(keyed.reviewComments.prefix(1)) == plain.reviewComments)
        #expect(keyed.comments.count == 2)
        #expect(keyed.reviewComments.map(\.body).last == Self.marker("ios") + ":warning: Keyed")

        let again = try await RunnerTests.run(Self.inline("Plain again"), on: fixture, github: github)
        #expect(again.comments.map(\.id) == keyed.comments.map(\.id))
        #expect(again.comments.first?.body.hasPrefix(Self.marker(nil) + "**1 warning** on ") == true)
        #expect(again.comments.first?.body.contains("Plain again") == true)
        #expect(again.comments.last == keyed.comments.last)
        #expect(await github.reviewComments.map(\.id) == keyed.reviewComments.map(\.id))
        #expect(await github.reviewComments.map(\.body) == [
            Self.marker(nil) + ":warning: Plain again",
            Self.marker("ios") + ":warning: Keyed",
        ])

        // A keyed run without findings clears its own summary and review
        // comment only.
        let cleared = try await RunnerTests.run([], ["--id=ios"], on: fixture, github: github)
        #expect(cleared.comments.first == again.comments.first)
        #expect(cleared.comments.last?.body.hasPrefix(Self.marker("ios") + "`ios`: **No findings** on ") == true)
        #expect(await github.reviewComments.map(\.body) == [Self.marker(nil) + ":warning: Plain again"])
    }

    @Test("a run's id matches exactly: one that it's a prefix of, a prefix of it, or none, isn't its own")
    func exactID() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let others = ["ios-2", "io", nil].enumerated().map { index, id in
            (
                comment: FakeGitHub.Comment(
                    id: Int64(index + 1),
                    body: Self.marker(id) + "Another job's",
                    login: Self.bot,
                ),
                reviewComment: FakeGitHub.ReviewComment(
                    id: Int64(index + 11),
                    path: "a.swift",
                    line: 10,
                    body: Self.marker(id) + ":warning: iOS",
                    login: Self.bot,
                ),
            )
        }
        let github = FakeGitHub(
            head: fixture.head,
            comments: others.map(\.comment),
            reviewComments: others.map(\.reviewComment),
        )
        let outcome = try await RunnerTests.run(Self.inline("iOS"), ["--id", "ios"], on: fixture, github: github)
        #expect(outcome.status == .clean)
        #expect(Array(outcome.comments.prefix(3)) == others.map(\.comment))
        #expect(outcome.comments.count == 4)
        #expect(outcome.comments.last?.body.hasPrefix(Self.marker("ios")) == true)
        let reviewComments = await github.reviewComments
        #expect(Array(reviewComments.prefix(3)) == others.map(\.reviewComment))
        #expect(reviewComments.map(\.body).last == Self.marker("ios") + ":warning: iOS")
        #expect(reviewComments.count == 4)
        #expect(!outcome.requests.contains { $0.hasPrefix("PATCH") || $0.hasPrefix("DELETE") })
    }

    @Test("a keyed run finds its summary and review comment after they were edited on the web, with CRLFs")
    func crlf() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let line = "<!-- steward-summary:ios -->\r\n"
        let github = FakeGitHub(
            head: fixture.head,
            comments: [FakeGitHub.Comment(id: 1, body: line + "Old\r\nsummary", login: Self.bot)],
            reviewComments: [FakeGitHub.ReviewComment(
                id: 2,
                path: "a.swift",
                line: 10,
                body: line + ":warning: Old",
                login: Self.bot,
            )],
        )
        let outcome = try await RunnerTests.run(Self.inline("iOS"), ["--id", "ios"], on: fixture, github: github)
        #expect(outcome.status == .clean)
        #expect(outcome.comments.map(\.id) == [1])
        #expect(outcome.comments.first?.body.hasPrefix(Self.marker("ios") + "`ios`: **1 warning** on ") == true)
        #expect(await github.reviewComments == [FakeGitHub.ReviewComment(
            id: 2,
            path: "a.swift",
            line: 10,
            body: Self.marker("ios") + ":warning: iOS",
            login: Self.bot,
        )])
    }

    @Test("a run with an id it can't put in a marker stops before anything else, as broken")
    func invalidID() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let github = FakeGitHub(head: fixture.head)
        let outcome = try await RunnerTests.run(Self.inline("iOS"), ["--id", "ios 17"], on: fixture, github: github)
        #expect(outcome.status == .broken)
        #expect(outcome.requests.isEmpty)
        #expect(outcome.log.contains(
            "--id takes 1 to 64 ASCII letters, digits, '.', '_' and '-', not ios 17. Run PullRequestChecks --help",
        ))
    }

    @Test("a dry run with an id names it in the headline it prints; one that starts with '-' takes the = form")
    func dryRun() async throws {
        let fixture = try DryRunTests.checkedOutFixture()
        defer { fixture.remove() }
        let recording = RecordingConsole()
        let status = await Runner.testing(
            ["--base", "main", "--id=-ios_2"],
            environment: [:],
            directory: fixture.repository.path,
            recording: recording,
        ).run(Self.inline("iOS"))
        let (output, _) = await recording.finishStreams()
        #expect(status == .clean)
        #expect(output.hasPrefix("`-ios_2`: **1 warning** on \(fixture.head.prefix(7))\n"))
    }

    @Test("the process's runner makes GitHub hosts that mark comments with the run's id, or the plain line without one")
    func standardHosts() throws {
        let makeHost = Runner.standard().makeHost
        let url = try #require(URL(string: "https://api.github.com"))
        let keyed = try #require(makeHost(url, "o", "r", nil, nil, "ios") as? GitHubHost)
        let plain = try #require(makeHost(url, "o", "r", nil, nil, nil) as? GitHubHost)
        #expect(keyed.marker.line == "<!-- steward-summary:ios -->")
        #expect(plain.marker.line == "<!-- steward-summary -->")
    }
}

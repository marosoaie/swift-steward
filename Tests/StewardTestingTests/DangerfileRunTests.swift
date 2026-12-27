import StewardTesting
import Testing
@testable import DangerfileFixture

@Suite("Dangerfile.run(on:postingTo:)")
struct DangerfileRunTests {
    @Test("a first run posts the summary its job summary shows, and exits with 0")
    func firstRun() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(pullRequest: context.pullRequest)
        let outcome = await FixtureChecks.run(on: context, postingTo: host)
        #expect(outcome.exitStatus == 0)
        #expect(outcome.report?.findings.map(\.rule) == [
            "Size",
            "New files",
            "Deleted files",
            "First edits",
            "First edits",
            "Commits",
        ])
        #expect(outcome.summary.hasPrefix("**1 warning, 4 messages, 1 note** on 4ead4ea"))
        #expect(await host.comments.map(\.body) == [outcome.summary])
        #expect(await host.requests == [
            .summaryComments(pullRequest: 1),
            .pullRequest(number: 1),
            .createSummaryComment(pullRequest: 1, body: outcome.summary),
            .reviewComments(pullRequest: 1),
        ])
        #expect(outcome.log.contains("""
            Posted the summary comment: https://github.com/octocat/hello-world/pull/1#issuecomment-1
            """))
        #expect(outcome.log.contains("Renames: skipped, no changed file matches old.swift\n"))
    }

    @Test("the report names the pull request, its repository, and its head")
    func report() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let report = try #require(await FixtureChecks.run(on: context).report)
        #expect(report.repository == "octocat/hello-world")
        #expect(report.pullRequestNumber == 1)
        #expect(report.headCommit == context.git.head)
        #expect(report.generator.hasPrefix("Steward "))
    }

    @Test("a later run updates the summary comment in place")
    func laterRun() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(pullRequest: context.pullRequest, comments: ["An older summary"])
        let outcome = await FixtureChecks.run(on: context, postingTo: host)
        #expect(await host.comments.map(\.body) == [outcome.summary])
        let id = SummaryComment.ID(rawValue: 1)
        #expect(await host.requests.suffix(2) == [
            .updateSummaryComment(id, body: outcome.summary),
            .reviewComments(pullRequest: 1),
        ])
    }

    @Test("after a race, the oldest summary comment is updated and the others deleted")
    func duplicates() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(pullRequest: context.pullRequest, comments: ["First", "Second", "Third"])
        let outcome = await FixtureChecks.run(on: context, postingTo: host)
        #expect(await host.comments.map(\.id.rawValue) == [1])
        #expect(await host.comments.map(\.body) == [outcome.summary])
        #expect(outcome.log.contains("and deleted 2 duplicates"))
    }

    @Test("findings that ask for review comments get one each on the lines the diff adds, after the summary")
    func reviewComments() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(
            pullRequest: context.pullRequest,
            reviewableLineNumbers: context.git.changedLineNumbers,
        )
        let outcome = await Inline.run(on: context, postingTo: host)
        #expect(outcome.exitStatus == 0)
        let drafts = [
            ReviewComment.Draft(path: "Sources/App.swift", line: 2, body: ":warning: Sort the imports."),
            ReviewComment.Draft(path: "Sources/New.swift", line: 1, body: ":book: A new struct."),
        ]
        #expect(await host.requests == [
            .summaryComments(pullRequest: 1),
            .pullRequest(number: 1),
            .createSummaryComment(pullRequest: 1, body: outcome.summary),
            .reviewComments(pullRequest: 1),
            .pullRequest(number: 1),
            .createReview(pullRequest: 1, commit: context.git.head, comments: drafts),
        ])
        #expect(await host.reviewComments.map { ReviewComment.Draft(path: $0.path, line: $0.line ?? 0, body: $0.body) }
            == drafts)
        #expect(outcome.log.contains("""
            No review comment for 1 finding that asks for one: 1 not at a line the pull request adds or rewrites.
            Review comments: posted 2 in https://github.com/octocat/hello-world/pull/1#pullrequestreview-1.
            """))
    }

    @Test("a review refused for one file's line goes again a file at a time, and the run warns")
    func refusedReviewPerFile() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(
            pullRequest: context.pullRequest,
            reviewableLineNumbers: ChangedLineNumbers(
                files: context.git.changedLineNumbers.files.filter { $0.key != "Sources/New.swift" },
            ),
        )
        let outcome = await Inline.run(on: context, postingTo: host)
        #expect(outcome.exitStatus == 0)
        let app = ReviewComment.Draft(path: "Sources/App.swift", line: 2, body: ":warning: Sort the imports.")
        let new = ReviewComment.Draft(path: "Sources/New.swift", line: 1, body: ":book: A new struct.")
        #expect(await host.requests.suffix(7) == [
            .createReview(pullRequest: 1, commit: context.git.head, comments: [app, new]),
            .pullRequest(number: 1),
            .pullRequest(number: 1),
            .createReview(pullRequest: 1, commit: context.git.head, comments: [app]),
            .pullRequest(number: 1),
            .createReview(pullRequest: 1, commit: context.git.head, comments: [new]),
            .pullRequest(number: 1),
        ])
        #expect(await host.reviewComments.map(\.body) == [app.body])
        #expect(outcome.log.contains("""
            Review comments: posted 1 in https://github.com/octocat/hello-world/pull/1#pullrequestreview-1.
            ::warning title=Steward::Couldn't finish posting the review comments: pulls/create-review failed \
            (rejected): Unprocessable Entity: Path could not be resolved. GitHub's diff doesn't show the line
            """))
    }

    @Test("after a push that outdates a review comment, the next run deletes it and keeps the others")
    func outdatedReviewComment() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(
            pullRequest: context.pullRequest,
            reviewableLineNumbers: context.git.changedLineNumbers,
        )
        _ = await Inline.run(on: context, postingTo: host)
        var pushed = context.pullRequest
        pushed.head.commit = String(repeating: "5", count: 40)
        // The import moved to the first line, so the comment on the second
        // is outdated, and the rule's finding there no longer asks for one
        // that can be posted.
        let next = try Context.fixture(diff: """
            diff --git a/Sources/App.swift b/Sources/App.swift
            index 1111111..2222222 100644
            --- a/Sources/App.swift
            +++ b/Sources/App.swift
            @@ -1,3 +1,4 @@
            +import Logging
             import Foundation
            \u{20}
             struct App {}
            diff --git a/Sources/New.swift b/Sources/New.swift
            new file mode 100644
            index 0000000..4444444
            --- /dev/null
            +++ b/Sources/New.swift
            @@ -0,0 +1 @@
            +struct New {}

            """, pullRequest: pushed)
        await host.push(pushed.head.commit, reviewableLineNumbers: next.git.changedLineNumbers)
        #expect(await host.reviewComments.map(\.line) == [nil, 1])
        let outcome = await Inline.run(on: next, postingTo: host)
        #expect(await host.reviewComments.map(\.path) == ["Sources/New.swift"])
        #expect(await host.requests.last == .deleteReviewComment(ReviewComment.ID(rawValue: 1)))
        #expect(outcome.log.contains("Review comments: deleted 1, left 1 unchanged."))
    }

    @Test("a failure exits with 1, and a rule that throws is a failure while the others run")
    func failures() async throws {
        let context = try Context.fixture(
            diff: SampleDiff.mixed,
            pullRequest: .fixture(title: "Try \(FixtureChecks.throwMarker)", additions: 1001),
        )
        let outcome = await FixtureChecks.run(on: context)
        #expect(outcome.exitStatus == 1)
        let failures = outcome.report?.findings.filter { $0.kind == .failure }
        #expect(failures?.map(\.rule) == ["Large pull request", "Fixture marker"])
        #expect(failures?.last?.text.contains("the title asks this rule to throw") == true)
    }

    @Test("a clean pull request without a summary comment gets none")
    func cleanWithoutComment() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(pullRequest: context.pullRequest)
        let outcome = await Quiet.run(on: context, postingTo: host)
        #expect(outcome.exitStatus == 0)
        #expect(outcome.summary.hasPrefix("**No findings**"))
        #expect(await host.comments.isEmpty)
        #expect(await host.requests == [.summaryComments(pullRequest: 1)])
    }

    @Test("a clean pull request's summary comment is updated to say so")
    func allClear() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(pullRequest: context.pullRequest, comments: ["**1 failure** on 0000000"])
        let outcome = await Quiet.run(on: context, postingTo: host)
        #expect(await host.comments.map(\.body) == [outcome.summary])
        #expect(outcome.summary.hasPrefix("**No findings**"))
    }

    @Test("a run whose head has moved on writes nothing")
    func staleHead() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(pullRequest: context.pullRequest, comments: ["A newer run's summary"])
        await host.push(String(repeating: "f", count: 40))
        let outcome = await FixtureChecks.run(on: context, postingTo: host)
        #expect(outcome.exitStatus == 0)
        #expect(await host.comments.map(\.body) == ["A newer run's summary"])
        #expect(await host.requests == [.summaryComments(pullRequest: 1), .pullRequest(number: 1)])
        #expect(outcome.log.contains("so this run stops posting"))
    }

    @Test("a summary longer than the host takes is cut, and sends readers to the job summary")
    func cutSummary() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let host = FakePullRequestHost(pullRequest: context.pullRequest, maximumSummarySize: 2_000)
        let outcome = await Verbose.run(on: context, postingTo: host)
        let comment = try #require(await host.comments.first)
        #expect(outcome.summary.utf8.count > 2_000)
        #expect(comment.body.utf8.count <= 2_000)
        #expect(comment.body.contains("more findings. Everything is in"))
        #expect(comment.body.contains("job summary"))
        #expect(outcome.exitStatus == 0)
    }

    @Test("a fork's pull request is checked but gets no comment")
    func fork() async throws {
        var pullRequest = PullRequest.fixture()
        pullRequest.head.repository = "someone/hello-world"
        let context = try Context.fixture(diff: SampleDiff.mixed, pullRequest: pullRequest)
        let host = FakePullRequestHost(pullRequest: pullRequest)
        let outcome = await FixtureChecks.run(on: context, postingTo: host)
        #expect(outcome.exitStatus == 0)
        #expect(!outcome.summary.isEmpty)
        #expect(await host.requests.isEmpty)
        #expect(outcome.log.contains("a fork"))
    }

    @Test("a dry run prints the summary and sends the host nothing")
    func dryRun() async throws {
        var context = try Context.fixture(diff: SampleDiff.mixed)
        context.run.mode = .dryRun
        let host = FakePullRequestHost(pullRequest: context.pullRequest)
        let outcome = await FixtureChecks.run(on: context, postingTo: host)
        #expect(outcome.exitStatus == 0)
        #expect(outcome.summary.hasPrefix("**1 warning, 4 messages, 1 note**"))
        #expect(!outcome.log.contains("::group::"))
        #expect(await host.requests.isEmpty)
    }

    /// The fixture's rules twice over, so every name is shared.
    struct TwiceChecked: Dangerfile {
        static var rules: [Rule] {
            FixtureChecks.rules
            FixtureChecks.rules
        }
    }

    @Test("rules that share a name get one warning, before the rules run, and the run goes on as before")
    func sharedNames() async throws {
        var context = try Context.fixture(diff: SampleDiff.mixed)
        context.run.mode = .dryRun
        let once = await FixtureChecks.run(on: context)
        let twice = await TwiceChecked.run(on: context)
        let names = FixtureChecks.rules.map { "“\($0.name)” (2 rules)" }.joined(separator: ", ")
        #expect(twice.log.contains("""
            warning: Some rules share a name, so the log and the report can't tell their findings apart: \
            \(names). List each rule once, under its own name.
            Size: 1 finding
            """))
        #expect(twice.log.ranges(of: "warning: ").count == 1)
        #expect(!once.log.contains("share a name"))
        #expect(twice.exitStatus == once.exitStatus)
        #expect(twice.report?.findings.count == (once.report?.findings.count ?? 0) * 2)
    }

    @Test("run(on:) posts to a fake host of its own, as run(on:postingTo:) does to a fresh one")
    func ownHost() async throws {
        let context = try Context.fixture(diff: SampleDiff.mixed)
        let fresh = FakePullRequestHost(pullRequest: context.pullRequest)
        let withHost = await FixtureChecks.run(on: context, postingTo: fresh)
        #expect(await FixtureChecks.run(on: context) == withHost)
    }
}

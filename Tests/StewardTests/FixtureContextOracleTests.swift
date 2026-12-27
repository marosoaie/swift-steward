import Foundation
import GitDiffKit
import StewardTesting
import Testing
@testable import Steward

/// StewardTesting's `Context.fixture(diff:files:)` against the context a
/// real run builds for the same changes: on this project's merged pull
/// requests, and on two large ranges of public repositories, with the
/// diff git writes for Steward and the one GitHub's compare page serves,
/// and the files the diff leaves at the head, which the fixture finds in
/// agreement with it and reads as the run does.
///
/// Clones and downloads into the fixture cache once; set
/// `GIT_DIFF_PARSER_SKIP_NETWORK_TESTS` to skip. Serialized, as the
/// mirrors are shared.
@Suite(
    "Fixture contexts against real runs",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["GIT_DIFF_PARSER_SKIP_NETWORK_TESTS"] == nil),
)
struct FixtureContextOracleTests {
    /// A range of a public repository, between two tags.
    enum Range: String, CaseIterable, Sendable {
        case swiftArgumentParser = "apple/swift-argument-parser 1.0.0...1.5.0"
        case redis = "redis/redis 7.0.0...7.2.0"

        /// `owner/name`.
        var repository: String {
            String(rawValue.prefix { $0 != " " })
        }

        var tags: (base: String, head: String) {
            let range = rawValue.drop { $0 != " " }.dropFirst()
                .split(separator: "...", omittingEmptySubsequences: false)
            return (String(range.first ?? ""), String(range.last ?? ""))
        }
    }

    @Test("a fixture from the diff a run reads has that run's git data, and GitHub's sizes", arguments: [
        "swift-steward-17",
        "swift-steward-20",
        "swift-steward-22",
        "swift-steward-24",
        "swift-steward-26",
        "git-diff-parser-1",
        "git-diff-parser-2",
        "git-diff-parser-5",
        "git-diff-parser-8",
    ])
    func mergedPullRequest(name: String) async throws {
        let payload = try EventPayload.pullRequest(name)
        let base = try payload.sha(of: "base")
        let head = try payload.sha(of: "head")
        let merge = try #require(payload.pullRequestField("merge_commit_sha") as? String)
        let mirror = try RepositoryMirror.local(RealPullRequestTests.repository(of: name), having: [base, head, merge])
        let real = try await Self.context(of: payload, in: mirror, built: merge)
        let text = try await Self.diffText(of: real, in: mirror)

        // On the real branches, the fixture's git data is the run's.
        let fixture = try Context.fixture(
            diff: text,
            pullRequest: .fixture(base: real.pullRequest.base, head: real.pullRequest.head),
            commits: real.git.commits,
            workspace: mirror.path,
        )
        Self.expectSameGit(fixture.git, real.git)

        // Without a pull request, the fixture sizes the default one from
        // the diff and the commits; the real run's sizes are GitHub's,
        // from the payload.
        let sized = try Context.fixture(diff: text, commits: real.git.commits).pullRequest
        #expect(sized.additions == real.pullRequest.additions)
        #expect(sized.deletions == real.pullRequest.deletions)
        #expect(sized.changedFiles == real.pullRequest.changedFiles)
        #expect(sized.commits == real.pullRequest.commits)

        // Given the real pull request and the head's files, the fixture is
        // the real context, but for the merge base and the built commit: a
        // fixture's are the pull request's base and head. `==` leaves the
        // readers out, so the reads are compared one by one.
        let files = try await Self.headFiles(of: real)
        #expect(!files.isEmpty)
        var given = try Context.fixture(
            diff: text,
            files: files,
            pullRequest: real.pullRequest,
            commits: real.git.commits,
            workspace: mirror.path,
        )
        given.git.mergeBase = real.git.mergeBase
        given.run.builtCommit = real.run.builtCommit
        given.run.lineMap = real.run.lineMap
        let isReal = given == real
        #expect(isReal, "the fixture differs from the real context beyond the merge base and the built commit")
        _ = try Context.fixture(diff: try await Self.diffText(of: real, in: mirror, contextLines: 0), files: files)
        try await files.asyncForEach { path, text in
            let read = try await given.contents(ofFileAt: path)
            #expect(read == .bytes(Array(text.utf8)), "\(path)")
            #expect(try await real.contents(ofFileAt: path) == read, "\(path)")
        }
    }

    @Test(
        "a fixture from git's diff, or GitHub's, has the files and lines of a real run's context",
        arguments: Range.allCases,
    )
    func publicRange(range: Range) async throws {
        let (baseTag, headTag) = range.tags
        let mirror = try RepositoryMirror.upstream(range.repository, tags: [baseTag, headTag])
        let git = Git(directory: mirror.path)
        let base = try #require(try await git.commit(named: "refs/tags/\(baseTag)^{commit}"))
        let head = try #require(try await git.commit(named: "refs/tags/\(headTag)^{commit}"))
        let payload = try EventPayload.pullRequest("swift-steward-26").setting(base: base, head: head)
        let real = try await Self.context(of: payload, in: mirror, built: head)
        #expect(real.git.diff.files.count > 50, "\(real.git.diff.files.count) files")

        let files = try await Self.headFiles(of: real)
        #expect(files.count > 50, "\(files.count) files")
        let fromGit = try Context.fixture(
            diff: try await Self.diffText(of: real, in: mirror),
            files: files,
            pullRequest: .fixture(base: real.pullRequest.base, head: real.pullRequest.head),
            commits: real.git.commits,
        )
        Self.expectSameGit(fromGit.git, real.git)

        // GitHub abbreviates blob ids to 9 digits and fills in hunk
        // headings from the repository's attributes; the rest is git's.
        let compare = try await RepositoryMirror.compareDiff(of: range.repository, from: baseTag, to: headTag)
        let fromGitHub = try Context.fixture(diff: compare, files: files)
        Self.expectSameFilesAndLines(fromGitHub.git, real.git)

        // Without context, a hunk that only deletes keeps the line before
        // what it deletes; the check accepts the real files with git's
        // own such hunks.
        let withoutContext = try Context.fixture(
            diff: try await Self.diffText(of: real, in: mirror, contextLines: 0),
            files: files,
        )
        #expect(withoutContext.git.diff.files.contains { file in
            file.header.change == .modified && file.hunks.contains { $0.header.newCount == 0 }
        })

        // The check bites on real files too: a line put before the first
        // of the file the diff says most about moves every line it checks.
        let busiest = try #require(real.git.diff.files
            .filter { $0.header.newPath.map { files[$0.string] != nil } ?? false }
            .max { $0.lines.count < $1.lines.count }?.header.newPath?.string)
        let error = #expect(throws: Context.FixtureError.self) {
            try Context.fixture(diff: compare, files: files.merging([busiest: "\n" + (files[busiest] ?? "")]) { $1 })
        }
        #expect(error?.mismatches.map(\.path) == [busiest])
    }

    /// The context a run in Actions builds for `payload`'s pull request,
    /// in `mirror`, with `built` as the commit Actions checked out.
    static func context(of payload: EventPayload, in mirror: URL, built: String) async throws -> Context {
        let event = try payload.writeTemporary()
        defer { try? FileManager.default.removeItem(at: event) }
        return try await Context.actions(environment: [
            "GITHUB_EVENT_NAME": "pull_request",
            "GITHUB_EVENT_PATH": event.path,
            "GITHUB_WORKSPACE": mirror.path,
            "GITHUB_SHA": built,
        ])
    }

    /// The files `context`'s diff leaves at the head that a test can give
    /// `fixture(diff:files:)`, read as the run reads them: the regular
    /// ones, with UTF-8 contents.
    private static func headFiles(of context: Context) async throws -> [String: String] {
        let reader = try #require(context.localRepository as? GitRepository)
        let paths = context.git.diff.files
            .filter { $0.header.change != .deleted }
            .compactMap { $0.header.newPath?.string }
        let read = try await reader.contents(ofFilesAt: paths, in: context.git.head, limit: .max)
        return Dictionary(zip(paths, read).compactMap { path, contents -> (String, String)? in
            guard case .bytes(let bytes) = contents, let text = String(validating: bytes, as: UTF8.self) else {
                return nil
            }
            return (path, text)
        }) { first, _ in first }
    }

    /// The text of the diff a run reads for `context`: git's, with the
    /// options Steward pins, and `contextLines` lines of context.
    static func diffText(of context: Context, in mirror: URL, contextLines: Int = 3) async throws -> String {
        let output = try await Git(directory: mirror.path).output(
            Git.diffConfiguration + ["diff"] + Git.diffOptions
                + ["--unified=\(contextLines)", context.git.mergeBase, context.git.head, "--"],
        )
        return String(decoding: output, as: UTF8.self)
    }

    /// Expects the same diff, commits, and head, comparing without
    /// printing either side: a diff can be megabytes long, and a line
    /// that long stalls GitHub's log viewer.
    private static func expectSameGit(
        _ fixture: GitChanges,
        _ real: GitChanges,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) {
        let isSameDiff = fixture.diff == real.diff
        #expect(isSameDiff, "the diffs differ", sourceLocation: sourceLocation)
        expectSameFilesAndLines(fixture, real, sourceLocation: sourceLocation)
        let isSameCommits = fixture.commits == real.commits
        #expect(isSameCommits, "the commits differ", sourceLocation: sourceLocation)
        #expect(fixture.head == real.head, sourceLocation: sourceLocation)
    }

    /// Expects the same files, in order, with the same changes, paths,
    /// modes, and lines, and the same file lists, naming the first file
    /// that differs.
    private static func expectSameFilesAndLines(
        _ fixture: GitChanges,
        _ real: GitChanges,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) {
        #expect(fixture.diff.damage.isEmpty, sourceLocation: sourceLocation)
        #expect(fixture.diff.files.count == real.diff.files.count, sourceLocation: sourceLocation)
        let firstDifference = zip(fixture.diff.files, real.diff.files).first { pair in
            let (fixture, real) = (pair.0.header, pair.1.header)
            return fixture.change != real.change || fixture.oldPath != real.oldPath || fixture.newPath != real.newPath
                || fixture.oldMode != real.oldMode || fixture.newMode != real.newMode
                || fixture.isBinary != real.isBinary || pair.0.lines != pair.1.lines
        }
        let path = firstDifference.flatMap { $0.1.header.newPath ?? $0.1.header.oldPath }?.string
        #expect(path == nil, "the first file that differs", sourceLocation: sourceLocation)
        let lists = [
            fixture.createdFiles == real.createdFiles,
            fixture.modifiedFiles == real.modifiedFiles,
            fixture.deletedFiles == real.deletedFiles,
            fixture.renamedFiles == real.renamedFiles,
        ]
        #expect(
            lists == [true, true, true, true],
            "created, modified, deleted, renamed",
            sourceLocation: sourceLocation,
        )
    }
}

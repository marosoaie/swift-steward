import Testing
@testable import Steward

@Suite("A pull request with more than one merge base")
struct MultipleMergeBasesTests {
    @Test("branches that merged each other are refused, in Actions and in a dry run, with what to do about it")
    func refused() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let history = try CrissCross(in: repository)
        // Either one would do for git, and each blames the pull request for
        // a file the other doesn't.
        #expect(try repository.changedFiles(from: history.first, to: history.head) == ["c.swift", "d.swift"])
        #expect(try repository.changedFiles(from: history.main, to: history.head) == ["b.swift", "d.swift"])

        let environment = try repository.actionsEnvironment(base: history.base, head: history.head)
        let inActions = await #expect(throws: ContextError.self) {
            try await Context.actions(environment: environment)
        }
        let inDryRun = await #expect(throws: ContextError.self) {
            try await DryRunTests.context(["--base", "main"], in: repository.url)
        }
        #expect(inActions == inDryRun)
        guard case .multipleMergeBases(let mergeBases, history.base, history.head) = inActions else {
            Issue.record("expected multipleMergeBases, got \(String(describing: inActions))")
            return
        }
        #expect(mergeBases.count == 2 && Set(mergeBases) == [history.first, history.main])
        #expect(inActions?.description.contains("Merge the latest base branch into the pull request's branch") == true)
    }

    @Test("merging the base into the branch leaves one merge base, and only the pull request's own changes")
    func remedy() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let history = try CrissCross(in: repository)
        let head = try repository.merge("main", at: PullRequestFixture.time + 60)

        let environment = try repository.actionsEnvironment(base: history.base, head: head)
        let inActions = try await Context.actions(environment: environment)
        let inDryRun = try await DryRunTests.context(["--base", "main"], in: repository.url)
        #expect(inActions.git.mergeBase == history.base)
        #expect(inActions.git.diff.files.map(\.header.newPath?.string) == ["d.swift"])
        #expect(inDryRun.git == inActions.git)
    }

    @Test("a shallow cut that hides one merge base behind another is still history too shallow")
    func shallowCut() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let time = PullRequestFixture.time
        try repository.write("start\n", to: "a.swift")
        let start = try repository.commit("Start", at: time)
        try repository.git(["switch", "--quiet", "--create", "fix"])
        try repository.write("fix\n", to: "c.swift")
        try repository.commit("Fix", at: time + 10)
        try repository.git(["switch", "--quiet", "main"])
        try repository.write("main\n", to: "a.swift")
        let main = try repository.commit("Main", at: time + 20)
        let base = try repository.merge("fix", at: time + 30)
        try repository.git(["switch", "--quiet", "--create", "feature", start])
        try repository.write("one\n", to: "b.swift")
        try repository.commit("First", at: time + 40)
        let head = try repository.merge(main, at: time + 50)
        let full = try await Context.actions(environment: repository.actionsEnvironment(base: base, head: head))
        #expect(full.git.mergeBase == main)

        // With Main's parent cut off, Start no longer counts as Main's
        // ancestor, and both sides reach it another way.
        let clone = try TestRepository(cloning: repository)
        defer { clone.remove() }
        try clone.write("\(main)\n", to: ".git/shallow")
        #expect(try clone.git(["merge-base", "--all", base, head]).split(separator: "\n").count == 2)
        let environment = try clone.actionsEnvironment(base: base, head: head)
        let error = await #expect(throws: ContextError.self) {
            try await Context.actions(environment: environment)
        }
        guard case .truncatedHistory(base, head, _) = error else {
            Issue.record("expected truncatedHistory, got \(String(describing: error))")
            return
        }
    }
}

// Private helpers must remain with their consumers.
/// A main branch and a feature branch that each merged the other's first
/// commit, with the feature checked out.
private struct CrissCross { // swiftlint:disable:this one_declaration_per_file
    /// The feature's first commit, which adds `b.swift`, and main's, which
    /// adds `c.swift`: the two merge bases.
    let first, main: String
    /// Main's merge of `first`.
    let base: String
    /// The feature's commit on top of its merge of `main`, which adds
    /// `d.swift`.
    let head: String

    init(in repository: TestRepository) throws {
        let time = PullRequestFixture.time
        try repository.write("start\n", to: "a.swift")
        try repository.commit("Start", at: time)
        try repository.git(["switch", "--quiet", "--create", "feature"])
        try repository.write("one\n", to: "b.swift")
        first = try repository.commit("First", at: time + 10)
        try repository.git(["switch", "--quiet", "main"])
        try repository.write("main\n", to: "c.swift")
        main = try repository.commit("Main", at: time + 20)
        base = try repository.merge(first, at: time + 30)
        try repository.git(["switch", "--quiet", "feature"])
        try repository.merge(main, at: time + 40)
        try repository.write("two\n", to: "d.swift")
        head = try repository.commit("Second", at: time + 50)
    }
}

private extension TestRepository {
    func changedFiles(from old: String, to new: String) throws -> [String] {
        try git(["diff", "--name-only", old, new]).split(separator: "\n").map(String.init)
    }
}

import Foundation
import GitDiffKit
import Testing
@testable import Steward

@Suite("A user's git configuration can't change the context")
struct HostileConfigurationTests {
    /// Settings that change the shape of `git diff` or `git log` output when
    /// Steward doesn't pin them, each with a value that would break parsing
    /// or change what it reads.
    static let settings = [
        ("diff.noprefix", "true"),
        ("diff.mnemonicPrefix", "true"),
        ("diff.relative", "true"),
        ("diff.renames", "copies"),
        ("diff.submodule", "log"),
        ("diff.context", "10"),
        ("diff.interHunkContext", "20"),
        ("diff.external", "echo external diff"),
        ("diff.suppressBlankEmpty", "true"),
        ("color.ui", "always"),
        ("color.diff", "always"),
        ("core.quotePath", "false"),
        ("core.pager", "cat -n"),
        ("log.showSignature", "true"),
        ("log.decorate", "full"),
        ("format.pretty", "oneline"),
        ("i18n.logOutputEncoding", "ISO-8859-1"),
        ("diff.wsErrorHighlight", "all"),
        ("diff.algorithm", "patience"),
        ("diff.indentHeuristic", "false"),
        ("diff.orderFile", "order.txt"),
        ("diff.ignoreSubmodules", "all"),
        ("diff.renameLimit", "1"),
        ("core.bigFileThreshold", "1"),
    ]

    /// Variables git reads before any option: one reshapes the diff even
    /// against an explicit `--unified`, the others point it elsewhere.
    static let variables = [
        "GIT_DIFF_OPTS": "--unified=5",
        "GIT_DIR": "/nonexistent",
        "GIT_WORK_TREE": "/",
        "GIT_COMMON_DIR": "/nonexistent",
        "GIT_INDEX_FILE": "/nonexistent/index",
        "GIT_OBJECT_DIRECTORY": "/nonexistent",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES": "/nonexistent",
        "GIT_NAMESPACE": "elsewhere",
        "GIT_GLOB_PATHSPECS": "1",
        "GIT_ICASE_PATHSPECS": "1",
    ]

    @Test("the context with every hostile setting is the context without them")
    func hostileSettings() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let repository = fixture.repository
        // A submodule entry, and a blank line next to a change: what
        // `diff.submodule` and `diff.suppressBlankEmpty` act on.
        try repository.git(["switch", "--quiet", "feature"])
        try repository.write("one\n\nthree\n", to: "blank.txt")
        try repository.commit("Add blank lines", at: PullRequestFixture.time + 240)
        try repository.write("one\n\nfour\n", to: "blank.txt")
        try repository.write("*.swift\n", to: "order.txt")
        // An edited rename, among enough other files for diff.renameLimit.
        try repository.git(["mv", "a.swift", "renamed.swift"])
        try repository.write(try repository.git(["show", "HEAD:a.swift"]) + "\nadded\n", to: "renamed.swift")
        try repository.git(["add", "blank.txt", "order.txt", "renamed.swift"])
        // Only in the index: adding the working tree would remove it.
        try repository.git(["update-index", "--add", "--cacheinfo", "160000,\(fixture.forkPoint),vendor/library"])
        let head = try repository.commitIndex("Add a submodule and blank lines", at: PullRequestFixture.time + 250)
        let environment = try repository.actionsEnvironment(base: fixture.base, head: head, built: fixture.built)

        let plain = try await Context.actions(environment: environment)
        // Before the settings, which the oracle's own git would read.
        try GitOracle(directory: repository.path).verify(plain.git, base: fixture.base)
        try Self.settings.forEach { key, value in try repository.git(["config", key, value]) }
        let hostile = try await Context.actions(environment: environment)

        #expect(hostile.git == plain.git)
        #expect(hostile.run.lineMap == plain.run.lineMap)
        #expect(hostile.git.diff.damage.isEmpty)
        #expect(hostile.git.createdFiles.contains("vendor/library"))
        #expect(hostile.git.renamedFiles.contains(GitChanges.Rename(from: "a.swift", to: "renamed.swift")))
        #expect(hostile.git.commits.last?.subject == "Add a submodule and blank lines")
        try await ["a.swift", "renamed.swift", "blank.txt", "vendor/library", "image.png", "A.SWIFT", "*.swift"]
            .asyncForEach { path in
                try await [Context.Side.head, .mergeBase].asyncForEach { side in
                    let read = try await hostile.contents(ofFileAt: path, at: side)
                    #expect(read == (try await plain.contents(ofFileAt: path, at: side)), "\(path) at \(side)")
                }
            }
        #expect(try await hostile.contents(ofFileAt: "vendor/library") == .notRegularFile)
    }

    @Test("git's environment can't reshape the diffs or point git at another repository")
    func hostileEnvironment() async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let plain = Git(directory: fixture.repository.path)
        let hostile = Git(
            directory: fixture.repository.path,
            environment: ProcessInfo.processInfo.environment.merging(Self.variables) { $1 },
        )

        let changes = try await GitChanges(base: fixture.base, head: fixture.head, git: hostile)
        let map = try await LineMap(fixture, git: hostile)
        #expect(changes == (try await GitChanges(base: fixture.base, head: fixture.head, git: plain)))
        #expect(map == (try await LineMap(fixture, git: plain)))
        let paths = ["a.swift", "A.SWIFT", "*.swift", "gone.swift", "image.png"]
        let read = try await GitRepository(git: hostile).contents(ofFilesAt: paths, in: fixture.head, limit: .max)
        #expect(read == (try await GitRepository(git: plain).contents(
            ofFilesAt: paths,
            in: fixture.head,
            limit: .max,
        )))
        #expect(read[1...3] == [.noSuchFile, .noSuchFile, .noSuchFile])
    }

    @Test("an attributes file outside the repository can't make its files binary", arguments: [
        "core.attributesFile",
        "XDG_CONFIG_HOME",
    ])
    func userAttributes(source: String) async throws {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let attributes = fixture.repository.root.appendingPathComponent("git/attributes")
        try FileManager.default.createDirectory(
            at: attributes.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try "* -diff\n".write(to: attributes, atomically: true, encoding: .utf8)
        let configuration = fixture.repository.root.appendingPathComponent("gitconfig")
        try "[core]\n\tattributesFile = \(attributes.path)\n"
            .write(to: configuration, atomically: true, encoding: .utf8)
        // Git reads `$XDG_CONFIG_HOME/git/attributes` when no configuration
        // names a file.
        let variables = source == "XDG_CONFIG_HOME"
            ? ["GIT_CONFIG_GLOBAL": "/dev/null", "XDG_CONFIG_HOME": fixture.repository.root.path]
            : ["GIT_CONFIG_GLOBAL": configuration.path]
        let plain = Git(directory: fixture.repository.path)
        let hostile = Git(
            directory: fixture.repository.path,
            environment: ProcessInfo.processInfo.environment.merging(variables) { $1 },
        )

        let changes = try await GitChanges(base: fixture.base, head: fixture.head, git: hostile)
        let map = try await LineMap(fixture, git: hostile)
        #expect(changes == (try await GitChanges(base: fixture.base, head: fixture.head, git: plain)))
        #expect(map == (try await LineMap(fixture, git: plain)))
        #expect(changes.diff.files.count { $0.header.isBinary } == 1)
    }

    @Test("a pull request's own attributes can't make its files binary", arguments: ["*.swift -diff", "* -diff"])
    func pullRequestAttributes(attributes: String) async throws {
        let hostile = try await Self.context(addingAttributes: attributes)
        let plain = try await Self.context(addingAttributes: "# none")
        #expect(hostile.changes.changedLineNumbers == plain.changes.changedLineNumbers)
        #expect(hostile.map == plain.map)
        #expect(hostile.changes.diff.files.count { $0.header.isBinary } == 1)
    }

    /// The pull request's changes and line map once its head also adds a
    /// `.gitattributes` of one line, `attributes`, and the base merges it.
    private static func context(addingAttributes attributes: String) async throws -> (
        changes: GitChanges,
        map: LineMap,
    ) {
        let fixture = try PullRequestFixture()
        defer { fixture.remove() }
        let repository = fixture.repository
        try repository.git(["switch", "--quiet", "feature"])
        try repository.write(attributes + "\n", to: ".gitattributes")
        let head = try repository.commit("Add attributes", at: PullRequestFixture.time + 400)
        // Checked out, as Actions checks out the merge: git reads the
        // working tree's attributes.
        try repository.git(["switch", "--quiet", "--create", "merged", fixture.base])
        let built = try repository.merge("feature", at: PullRequestFixture.time + 500)
        let git = Git(directory: repository.path)
        return (
            try await GitChanges(base: fixture.base, head: head, git: git),
            try await LineMap(built: built, head: head, attributesFrom: fixture.forkPoint, git: git),
        )
    }

    @Test("git never reads the system's attributes file, which no test can write")
    func systemAttributes() {
        let git = Git(directory: "/", environment: ["GIT_ATTR_NOSYSTEM": "0"])
        #expect(git.environment["GIT_ATTR_NOSYSTEM"] == "1")
    }

    @Test("diff.interHunkContext can't merge the line map's hunks, so lines between them still map")
    func interHunkContext() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let lines = (1...10).map { "line \($0)\n" }
        try repository.write(lines.joined(), to: "a.swift")
        let head = try repository.commit("Start", at: PullRequestFixture.time)
        var changed = lines
        changed[1] = "changed 2\n"
        changed[5] = "changed 6\n"
        try repository.write(changed.joined(), to: "a.swift")
        let built = try repository.commit("Change two lines", at: PullRequestFixture.time + 1)
        try repository.git(["config", "diff.interHunkContext", "10"])

        let git = Git(directory: repository.path)
        let map = try await LineMap(built: built, head: head, attributesFrom: head, git: git)
        #expect((1...7).map { map.headLocation(ofLine: $0, inFile: "a.swift")?.line } == [1, nil, 3, 4, 5, nil, 7])
    }
}

private extension LineMap {
    /// The map from the fixture's merge commit to its head.
    init(_ fixture: PullRequestFixture, git: Git) async throws {
        try await self.init(built: fixture.built, head: fixture.head, attributesFrom: fixture.forkPoint, git: git)
    }
}

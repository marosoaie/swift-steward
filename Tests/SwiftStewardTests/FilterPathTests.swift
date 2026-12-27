import Foundation
import Testing

/// How `steward filter` reads log paths: under `--repo-root` exactly, and
/// otherwise against every changed path they end with; and with a changed
/// file a log can't name said out loud.
@Suite("Filter's log paths")
struct FilterPathTests {
    /// A fresh directory, with files written into it.
    struct Directory {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("steward-filter-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        func write(_ contents: String, to name: String) throws {
            try Data(contents.utf8).write(to: url.appendingPathComponent(name))
        }

        func remove() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// A new file of five lines at `path`, as `git diff` writes it.
    static func newFile(_ path: String, lines: Int = 5) -> String {
        """
        diff --git a/\(path) b/\(path)
        new file mode 100644
        index 0000000..1111111
        --- /dev/null
        +++ b/\(path)
        @@ -0,0 +1,\(lines) @@

        """ + (1...lines).map { "+line \($0)\n" }.joined()
    }

    /// `newFile(_:)` for a name git quotes, as it writes one with a control
    /// character: `name` holds the escapes git writes, such as `\t`.
    static func quotedNewFile(_ name: String) -> String {
        newFile(name)
            .replacingOccurrences(of: "a/\(name)", with: "\"a/\(name)\"")
            .replacingOccurrences(of: "b/\(name)", with: "\"b/\(name)\"")
    }

    @Test("a changed file whose path a log can't name is named on standard error, and fails under --fail-on")
    func unreadablePath() throws {
        let directory = try Directory()
        defer { directory.remove() }
        try directory.write(Self.newFile("Sources/App/x:1:note:y/Greeter.swift"), to: "pr.diff")
        try directory.write("""
            /ci/Sources/App/x:1:note:y/Greeter.swift:3:13: warning: initialization of immutable value was never used

            """, to: "build.log")

        let failing = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "github", "--fail-on", "warning"],
            in: directory.url,
            exitCode: 1,
        )
        #expect(failing.output.isEmpty)
        #expect(failing.error == """
            steward: a log can't name 'Sources/App/x:1:note:y/Greeter.swift' so that its diagnostics are found; \
            none of them can be matched to its changed lines

            """)
        let warning = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "github"],
            in: directory.url,
        )
        #expect(warning.error == failing.error)
    }

    @Test("an escape character in a changed file's path is named escaped")
    func escapedPath() throws {
        let directory = try Directory()
        defer { directory.remove() }
        try directory.write(Self.quotedNewFile("Sources/App/a\\033]b/Greeter.swift"), to: "pr.diff")
        try directory.write("", to: "build.log")

        let result = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--fail-on", "error"],
            in: directory.url,
            exitCode: 1,
        )
        #expect(result.error.contains("'Sources/App/a\\u{1B}]b/Greeter.swift'"))
        #expect(!result.error.contains("\u{1B}"))
    }

    @Test("a tab in a changed file's path is read from the log, so a note there is matched and fails nothing")
    func tabPath() throws {
        let directory = try Directory()
        defer { directory.remove() }
        try directory.write(Self.quotedNewFile("Sources/App/a\\tb/Greeter.swift"), to: "pr.diff")
        try directory.write("/ci/Sources/App/a\tb/Greeter.swift:3:1: note: a note\n", to: "build.log")

        let result = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "text", "--fail-on", "error"],
            in: directory.url,
        )
        // Text output keeps a tab, which moves nothing off its line.
        #expect(result.output == "Sources/App/a\tb/Greeter.swift:3:1: note: a note\n")
        #expect(result.error.isEmpty)
    }

    @Test("a Sonar report, which is JSON, can name any changed file, so none is named on standard error")
    func sonarPath() throws {
        let directory = try Directory()
        defer { directory.remove() }
        try directory.write(Self.quotedNewFile("Sources/App/a\\033]b/Greeter.swift"), to: "pr.diff")
        try directory.write(#"""
            {"issues": [{"component": "app:Sources/App/a\u001b]b/Greeter.swift", "line": 3, "severity": "INFO",
                         "message": "m"}]}
            """#, to: "sonar.json")

        let result = try CommandLineTool.outputs(
            arguments: ["filter", "sonar.json", "--diff", "pr.diff", "--tool", "sonar", "--fail-on", "error"],
            in: directory.url,
        )
        #expect(result.output.contains(#""line" : 3"#))
        #expect(result.error.isEmpty)
    }

    @Test(
        "a Sonar issue on a changed file with a colon in its path is matched, with the issue's project key or without",
        arguments: [true, false],
    )
    func sonarColonInPath(withProjectKey: Bool) throws {
        let directory = try Directory()
        defer { directory.remove() }
        try directory.write(
            Self.newFile("Sources/App/a:b.swift") + Self.newFile("a:b.swift") + Self.newFile("b.swift"),
            to: "pr.diff",
        )
        let project = withProjectKey ? #""project": "my-org:app", "# : ""
        try directory.write("""
            {"issues": [
              {\(project)"component": "my-org:app:Sources/App/a:b.swift", "line": 3, "severity": "BLOCKER", \
            "message": "m", "rule": "swift:S1"},
              {\(project)"component": "my-org:app:a:b.swift", "line": 2, "severity": "BLOCKER", \
            "message": "m", "rule": "swift:S1"}
            ]}
            """, to: "sonar.json")

        let result = try CommandLineTool.outputs(
            arguments: [
                "filter",
                "sonar.json",
                "--diff",
                "pr.diff",
                "--tool",
                "sonar",
                "--format",
                "text",
                "--fail-on",
                "error",
            ],
            in: directory.url,
            exitCode: 1,
        )
        // Without the key, the top-level file's issue is also read at its
        // name's `:`, and lands on `b.swift`.
        #expect(result.output == """
            Sources/App/a:b.swift:3: error: m (swift:S1)
            a:b.swift:2: error: m (swift:S1)
            \(withProjectKey ? "" : "b.swift:2: error: m (swift:S1)\n")
            """)
        #expect(result.error.isEmpty)
    }

    @Test("without --repo-root, run from a subdirectory, a log path is checked against every changed path it ends with")
    func subdirectory() throws {
        let directory = try Directory()
        defer { directory.remove() }
        let sources = directory.url.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        // `App/Foo.swift` is what `Sources/` as a root would leave: a
        // changed file of its own, whose line 3 isn't changed.
        try directory.write(
            Self.newFile("Sources/App/Foo.swift") + Self.newFile("App/Foo.swift", lines: 1),
            to: "pr.diff",
        )
        try directory.write("\(directory.url.path)/Sources/App/Foo.swift:3:1: warning: w\n", to: "build.log")

        let result = try CommandLineTool.outputs(
            arguments: ["filter", "../build.log", "--diff", "../pr.diff", "--format", "text", "--fail-on", "warning"],
            in: sources,
            exitCode: 1,
        )
        #expect(result.output == "Sources/App/Foo.swift:3:1: warning: w\n")
    }

    @Test("an empty --repo-root, as a failed $(git rev-parse --show-toplevel) gives, is no root")
    func emptyRepositoryRoot() throws {
        let directory = try Directory()
        defer { directory.remove() }
        let sources = directory.url.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try directory.write(Self.newFile("Sources/App/Foo.swift"), to: "pr.diff")
        try directory.write("\(directory.url.path)/Sources/App/Foo.swift:3:1: warning: w\n", to: "build.log")

        let result = try CommandLineTool.outputs(
            arguments: [
                "filter",
                "../build.log",
                "--diff",
                "../pr.diff",
                "--repo-root",
                "",
                "--format",
                "text",
                "--fail-on",
                "warning",
            ],
            in: sources,
            exitCode: 1,
        )
        #expect(result.output == "Sources/App/Foo.swift:3:1: warning: w\n")
    }

    @Test("under a root below the repository's top level, what follows the root names nothing, and nothing matches")
    func rootBelowRepository() throws {
        let directory = try Directory()
        defer { directory.remove() }
        try directory.write(Self.newFile("Sources/App/Foo.swift"), to: "pr.diff")
        try directory.write("\(directory.url.path)/Sources/App/Foo.swift:3:1: warning: w\n", to: "build.log")

        // `Sources/` as the root leaves `App/Foo.swift`, which names no
        // changed file and ends with none: the root is wrong, and says so
        // by matching nothing.
        let result = try CommandLineTool.outputs(
            arguments: [
                "filter",
                "build.log",
                "--diff",
                "pr.diff",
                "--format",
                "text",
                "--repo-root",
                directory.url.appendingPathComponent("Sources").path,
            ],
            in: directory.url,
        )
        #expect(result.output.isEmpty)
    }

    @Test("under the right root, a top-level file doesn't take a changed namesake's diagnostics one directory down")
    func namesakeOneDirectoryDown() throws {
        let directory = try Directory()
        defer { directory.remove() }
        // The Xcode layout: a repository `MyApp` with a directory `MyApp`.
        let root = directory.url.appendingPathComponent("MyApp")
        try directory.write(Self.newFile("MyApp/Config.swift"), to: "pr.diff")
        try directory.write("\(root.path)/Config.swift:3:1: warning: w\n", to: "build.log")

        let result = try CommandLineTool.outputs(
            arguments: [
                "filter",
                "build.log",
                "--diff",
                "pr.diff",
                "--format",
                "text",
                "--repo-root",
                root.path,
                "--fail-on",
                "warning",
            ],
            in: directory.url,
        )
        #expect(result.output.isEmpty)
        // Without the root, it is checked against every changed path it
        // ends with.
        let unrooted = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "text"],
            in: directory.url,
        )
        #expect(unrooted.output == "MyApp/Config.swift:3:1: warning: w\n")
    }

    @Test("--repo-root is stripped from log paths, so a file named like another can't add to its reports")
    func repositoryRoot() throws {
        let directory = try Directory()
        defer { directory.remove() }
        // The look-alike adds line 3 too, so a suffix match would report there as well.
        try directory.write(
            Self.newFile("Sources/App/Greeter.swift")
                + Self.newFile("\(directory.url.lastPathComponent)/Sources/App/Greeter.swift"),
            to: "pr.diff",
        )
        try directory.write("""
            \(directory.url.path)/Sources/App/Greeter.swift:3:13: warning: initialization of immutable value \
            was never used

            """, to: "build.log")

        let arguments = ["filter", "build.log", "--diff", "pr.diff", "--format", "text"]
        let rooted = try CommandLineTool.outputs(
            arguments: arguments + ["--repo-root", directory.url.path],
            in: directory.url,
        )
        #expect(rooted.output == """
            Sources/App/Greeter.swift:3:13: warning: initialization of immutable value was never used

            """)
        // Without it, the log path ends with both, and each is checked.
        let unrooted = try CommandLineTool.outputs(arguments: arguments, in: directory.url)
        #expect(unrooted.output.split(separator: "\n").count == 2)
    }

    @Test("a path argument that can't be read is named escaped, so it stays on its line")
    func unreadableArgument() throws {
        let directory = try Directory()
        defer { directory.remove() }
        // ArgumentParser exits with 64, EX_USAGE, on a validation error.
        let result = try CommandLineTool.outputs(
            arguments: ["changes", "no such file\n::notice::from an argument"],
            in: directory.url,
            exitCode: 64,
        )
        // The line break is written out, so nothing after it starts a line.
        #expect(result.error.contains("'no such file\\u{A}::notice::from an argument'"))
        #expect(!result.error.contains("\n::"))
    }
}

import Foundation
import Testing

/// How `steward filter` reads log paths: against the current directory by
/// default, and with a changed file a log can't name said out loud.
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
            exitCode: 1
        )
        #expect(failing.output.isEmpty)
        #expect(failing.error == """
            steward: a log can't name 'Sources/App/x:1:note:y/Greeter.swift' so that its diagnostics are found; \
            none of them can be matched to its changed lines

            """)
        let warning = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "github"],
            in: directory.url
        )
        #expect(warning.error == failing.error)
    }

    @Test("a control character in a changed file's path is named escaped")
    func escapedPath() throws {
        let directory = try Directory()
        defer { directory.remove() }
        // Git quotes a name with a control character, and writes it escaped.
        let name = "Sources/App/a\\033]b/Greeter.swift"
        let quoted = Self.newFile(name)
            .replacingOccurrences(of: "a/\(name)", with: "\"a/\(name)\"")
            .replacingOccurrences(of: "b/\(name)", with: "\"b/\(name)\"")
        try directory.write(quoted, to: "pr.diff")
        try directory.write("", to: "build.log")

        let result = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--fail-on", "error"],
            in: directory.url,
            exitCode: 1
        )
        #expect(result.error.contains("'Sources/App/a\\u{1B}]b/Greeter.swift'"))
        #expect(!result.error.contains("\u{1B}"))
    }

    @Test("the current directory is stripped from log paths, so a file named like another can't add to its reports")
    func currentDirectoryRoot() throws {
        let directory = try Directory()
        defer { directory.remove() }
        // The look-alike adds line 3 too, so a suffix match would report there as well.
        try directory.write(
            Self.newFile("Sources/App/Greeter.swift")
                + Self.newFile("\(directory.url.lastPathComponent)/Sources/App/Greeter.swift"),
            to: "pr.diff"
        )
        try directory.write("""
            \(directory.url.path)/Sources/App/Greeter.swift:3:13: warning: initialization of immutable value \
            was never used

            """, to: "build.log")

        let arguments = ["filter", "build.log", "--diff", "pr.diff", "--format", "text"]
        let byDefault = try CommandLineTool.outputs(arguments: arguments, in: directory.url)
        #expect(byDefault.output == """
            Sources/App/Greeter.swift:3:13: warning: initialization of immutable value was never used

            """)
        // Under another root, the log path ends with both, and each is checked.
        let elsewhere = try CommandLineTool.outputs(
            arguments: arguments + ["--repo-root", "/elsewhere"],
            in: directory.url
        )
        #expect(elsewhere.output.split(separator: "\n").count == 2)
    }

    @Test("a path argument that can't be read is named escaped, so it stays on its line")
    func unreadableArgument() throws {
        let directory = try Directory()
        defer { directory.remove() }
        // ArgumentParser exits with 64, EX_USAGE, on a validation error.
        let result = try CommandLineTool.outputs(
            arguments: ["changes", "no such file\n::notice::from an argument"],
            in: directory.url,
            exitCode: 64
        )
        // The line break is written out, so nothing after it starts a line.
        #expect(result.error.contains("'no such file\\u{A}::notice::from an argument'"))
        #expect(!result.error.contains("\n::"))
    }
}

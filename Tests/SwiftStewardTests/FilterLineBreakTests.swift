import Foundation
import Testing

/// How `steward filter` keeps the diagnostics of a file whose lines the
/// log's tool breaks where git doesn't.
@Suite("Filter's lines a tool breaks")
struct FilterLineBreakTests {
    /// The diff of a change to line 2 of `Sources/A.swift`, its lines ending
    /// in `ending`, and `tail` after the last.
    private static func diff(_ new: String, ending: String = "\n", tail: String = "") -> String {
        """
        diff --git a/Sources/A.swift b/Sources/A.swift
        index 1111111..2222222 100644
        --- a/Sources/A.swift
        +++ b/Sources/A.swift
        @@ -1,3 +1,3 @@
         let a = 1\(ending)-let b = 2\(ending)+\(new)\(ending) let c = 3\(ending)\(tail)
        """
    }

    /// A log of a warning on line 2 and one on line 3.
    private static let log = """
        /ci/Sources/A.swift:2:1: warning: on line 2
        /ci/Sources/A.swift:3:14: warning: on line 3

        """

    /// What the command prints for `diff` and `log`, from `tool`, failing
    /// on warnings.
    private func filter(
        _ diff: String,
        log: String = log,
        tool: String = "generic",
        exitCode: Int32,
    ) throws -> (output: String, error: String) {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write(diff, to: "pr.diff")
        try directory.write(log, to: "build.log")
        let result = try CommandLineTool.outputs(
            arguments: [
                "filter",
                "build.log",
                "--diff",
                "pr.diff",
                "--format",
                "text",
                "--repo-root",
                "/ci",
                "--fail-on",
                "warning",
                "--tool",
                tool,
            ],
            in: directory.url,
            exitCode: exitCode,
        )
        return (result.output, result.error)
    }

    @Test("a carriage return in a changed line keeps every diagnostic of the file, and names it on standard error")
    func carriageReturnInChangedLine() throws {
        let result = try filter(Self.diff("let b = 2 // x\rlet z: Int = \"x\""), exitCode: 1)
        #expect(result.output == """
            Sources/A.swift:2:1: warning: on line 2
            Sources/A.swift:3:14: warning: on line 3

            """)
        #expect(result.error == """
            steward: 'Sources/A.swift' holds a line break that git doesn't count and the log's tool does, so the \
            line a diagnostic names isn't the diff's; its diagnostics are kept whatever their line

            """)
    }

    @Test(
        "line endings of CR LF, and a carriage return at the very end, leave a build log's results as they were",
        arguments: [("\r\n", ""), ("\n", "\\ No newline at end of file\n")],
    )
    func endings(ending: String, tail: String) throws {
        let diff = tail.isEmpty
            ? Self.diff("let b = 3", ending: ending)
            : Self.diff("let b = 3").replacingOccurrences(of: " let c = 3\n", with: " let c = 3\r\n" + tail)
        let result = try filter(diff, exitCode: 1)
        #expect(result.output == "Sources/A.swift:2:1: warning: on line 2\n")
        #expect(result.error.isEmpty)
    }

    @Test("SwiftLint, which counts a CR LF as two line breaks, keeps every diagnostic of a CR LF file")
    func endingsForSwiftLint() throws {
        let log = """
            /ci/Sources/A.swift:2:1: warning: V: on line 2 (some_rule)
            /ci/Sources/A.swift:3:9: warning: V: on line 3 (some_rule)

            """
        let result = try filter(Self.diff("let b = 3", ending: "\r\n"), log: log, tool: "swiftlint", exitCode: 1)
        #expect(result.output == """
            Sources/A.swift:2:1: warning: V: on line 2 (some_rule)
            Sources/A.swift:3:9: warning: V: on line 3 (some_rule)

            """)
        #expect(result.error.contains("'Sources/A.swift' holds a line break that git doesn't count"))
    }

    @Test("a file with no added line keeps nothing, whatever the line breaks of the lines the diff shows")
    func lineBreaksWithoutAddedLines() throws {
        let diff = """
            diff --git a/Sources/A.swift b/Sources/A.swift
            index 1111111..2222222 100644
            --- a/Sources/A.swift
            +++ b/Sources/A.swift
            @@ -1,3 +1,2 @@
             let a = 1\r
            -let b = 2\r
             let c = 3\r

            """
        let log = """
            /ci/Sources/A.swift:2:1: warning: V: on line 2 (some_rule)
            /ci/Sources/A.swift:3:9: warning: V: on line 3 (some_rule)

            """
        let result = try filter(diff, log: log, tool: "swiftlint", exitCode: 0)
        #expect(result.output.isEmpty, "\(result.output)")
        #expect(!result.error.contains("holds a line break"))
    }

    @Test("SwiftFormat, which counts a form feed between tokens as a line break, keeps every diagnostic there")
    func formFeedForSwiftFormat() throws {
        let log = """
            /ci/Sources/A.swift:3:1: warning: (semicolons) Remove semicolons.

            """
        let diff = Self.diff("let b = 2 \u{0C}let q = [1, 2];")
        let kept = try filter(diff, log: log, tool: "swiftformat", exitCode: 1)
        #expect(kept.output.hasPrefix("Sources/A.swift:3:1"))
        let build = try filter(diff, exitCode: 1)
        #expect(build.output == "Sources/A.swift:2:1: warning: on line 2\n")
    }

    @Test("a SonarQube report, whose analyzers can count U+2028, U+2029 and U+0085, keeps every issue there")
    func unicodeLineBreaksForSonar() throws {
        let log = """
            {"issues": [{"rule": "js:S1", "severity": "MAJOR", "status": "OPEN", \
            "component": "o:r:Sources/A.swift", "line": 3, "message": "After the break."}]}
            """
        let diff = Self.diff("let b = 2 // x\u{2028}let z = 0")
        let kept = try filter(diff, log: log, tool: "sonar", exitCode: 1)
        #expect(kept.output.hasPrefix("Sources/A.swift:3"))
        let build = try filter(diff, exitCode: 1)
        #expect(build.output == "Sources/A.swift:2:1: warning: on line 2\n")
    }

    @Test("a carriage return past the reader's limit on a line's length still keeps the file's diagnostics")
    func carriageReturnInLongLine() throws {
        let line = "let b = 2 // " + String(repeating: "p", count: 1_100_000) + "\rlet z: Int = \"x\""
        let result = try filter(Self.diff(line), exitCode: 1)
        #expect(result.output == """
            Sources/A.swift:2:1: warning: on line 2
            Sources/A.swift:3:14: warning: on line 3

            """)
    }
}

import Foundation
import Testing

/// How `steward filter` keeps the diagnostics of a file whose lines a
/// carriage return breaks where git doesn't.
@Suite("Filter's lines a carriage return breaks")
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

    /// What the command prints for `diff` and a log of a warning on line 2
    /// and one on line 3, failing on warnings.
    private func filter(_ diff: String, exitCode: Int32) throws -> (output: String, error: String) {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write(diff, to: "pr.diff")
        try directory.write("""
            /ci/Sources/A.swift:2:1: warning: on line 2
            /ci/Sources/A.swift:3:14: warning: on line 3

            """, to: "build.log")
        let result = try CommandLineTool.outputs(
            arguments: [
                "filter", "build.log", "--diff", "pr.diff", "--format", "text", "--repo-root", "/ci",
                "--fail-on", "warning",
            ],
            in: directory.url,
            exitCode: exitCode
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
            steward: 'Sources/A.swift' holds a carriage return that git doesn't count as a line break, so the \
            line a diagnostic names isn't the diff's; its diagnostics are kept whatever their line

            """)
    }

    @Test(
        "line endings of CR LF, and a carriage return at the very end, leave the results as they were",
        arguments: [("\r\n", ""), ("\n", "\\ No newline at end of file\n")]
    )
    func endings(ending: String, tail: String) throws {
        let diff = tail.isEmpty
            ? Self.diff("let b = 3", ending: ending)
            : Self.diff("let b = 3").replacingOccurrences(of: " let c = 3\n", with: " let c = 3\r\n" + tail)
        let result = try filter(diff, exitCode: 1)
        #expect(result.output == "Sources/A.swift:2:1: warning: on line 2\n")
        #expect(result.error.isEmpty)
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

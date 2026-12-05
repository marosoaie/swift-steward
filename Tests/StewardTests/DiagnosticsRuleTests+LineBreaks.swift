import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
@testable import Steward
import StewardTesting
import Testing

/// The rule on files whose lines a carriage return breaks where git doesn't.
extension DiagnosticsRuleTests {
    /// The diff of a change to line 2 of `Sources/A.swift`, three lines
    /// long, from `old` to `new`, each line ending in `ending`.
    private static func changeToLineTwo(_ new: String, ending: String = "\n") -> String {
        """
        diff --git a/Sources/A.swift b/Sources/A.swift
        index 1111111..2222222 100644
        --- a/Sources/A.swift
        +++ b/Sources/A.swift
        @@ -1,3 +1,3 @@
         let a = 1\(ending)\
        -let b = 2\(ending)\
        +\(new)\(ending)\
         let c = 3\(ending)

        """
    }

    @Test("a file whose changed line holds a carriage return keeps a diagnostic on the line a tool counts after it")
    func carriageReturnInChangedLine() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let line = "let b = 2 // x\rlet z: Int = \"x\""
        let context = try Context.fixture(
            diff: Self.changeToLineTwo(line),
            files: ["Sources/A.swift": "let a = 1\n\(line)\nlet c = 3\n"]
        )
        // As swiftc and SwiftLint count it: the carriage return breaks line 2.
        let path = try reports.write("/workspace/Sources/A.swift:3:14: warning: after the break\n", to: "build.log")

        let (findings, log) = try await run([.xcodebuild(path)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0) \($0.kind)" } == [
            "Sources/A.swift:3 failure",
        ])
        #expect(log.contains("""
            Sources/A.swift holds a carriage return that git doesn't count as a line break, so its diagnostics \
            are kept whatever their line
            """))
    }

    @Test("a carriage return in an unchanged line the diff doesn't show keeps the file whole too")
    func carriageReturnOutsideTheDiff() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let lines = ["let a = 1 // x\rlet y = 0"] + (2...9).map { "let v\($0) = \($0)" } + ["let last = 10"]
        let diff = """
            diff --git a/Sources/A.swift b/Sources/A.swift
            index 1111111..2222222 100644
            --- a/Sources/A.swift
            +++ b/Sources/A.swift
            @@ -9,2 +9,2 @@
            -let v9 = 0
            +let v9 = 9
             let last = 10

            """
        let context = try Context.fixture(diff: diff, files: ["Sources/A.swift": lines.joined(separator: "\n") + "\n"])
        let path = try reports.write("/workspace/Sources/A.swift:10:1: warning: on the changed line\n", to: "build.log")

        let (findings, _) = try await run([.xcodebuild(path)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0)" } == ["Sources/A.swift:10"])
    }

    @Test(
        "line endings of CR LF, and a carriage return at the very end, leave the results as they were",
        arguments: [("\r\n", "let a = 1\r\nlet b = 3\r\nlet c = 3\r\n"), ("\n", "let a = 1\nlet b = 3\nlet c = 3\r")]
    )
    func endings(ending: String, contents: String) async throws {
        let reports = try Reports()
        defer { reports.remove() }
        // The second's last line ends in a carriage return and no line feed.
        let diff = ending == "\r\n"
            ? Self.changeToLineTwo("let b = 3", ending: "\r\n")
            : Self.changeToLineTwo("let b = 3")
                .replacingOccurrences(of: " let c = 3\n", with: " let c = 3\r\n\\ No newline at end of file\n")
        let context = try Context.fixture(diff: diff, files: ["Sources/A.swift": contents])
        let path = try reports.write("""
            /workspace/Sources/A.swift:2:1: warning: on the changed line
            /workspace/Sources/A.swift:3:1: warning: on the line after

            """, to: "build.log")

        let (findings, log) = try await run([.xcodebuild(path)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0)" } == ["Sources/A.swift:2"])
        #expect(!log.contains { $0.contains("carriage return") })
    }

    @Test("a lone carriage return is one a byte other than a line feed follows", arguments: [
        ("a\rb", true), ("a\r\r\n", true), ("\rb", true),
        ("a\r\nb", false), ("a\r", false), ("a\nb", false), ("", false),
    ])
    func loneCarriageReturn(text: String, isLone: Bool) {
        #expect(ChangedLineDiagnostics.holdsLoneCarriageReturn(Array(text.utf8)) == isLone)
    }

    @Test("a file a carriage return breaks keeps a diagnostic at its built line, where the line map would drop it")
    func carriageReturnPastTheLineMap() {
        // The head against the built merge commit, whose line 8 the base
        // added.
        let lineMap = LineMap(diff: """
            diff --git a/Sources/A.swift b/Sources/A.swift
            index 1111111..2222222 100644
            --- a/Sources/A.swift
            +++ b/Sources/A.swift
            @@ -7,2 +7,3 @@
             let seven = 7
            +let added = 8
             let nine = 9

            """)
        let diagnostic = Diagnostic(
            path: "/workspace/Sources/A.swift", line: 8, column: 1, severity: .warning, message: "m"
        )
        let kept = { (broken: Set<String>) in
            ChangedLineDiagnostics.matched(
                [diagnostic],
                lineMap: lineMap,
                changes: ChangedLineNumbers(files: ["Sources/A.swift": LineRangeSet([2...2])]),
                workspace: "/workspace",
                wholeFiles: ["Sources/A.swift"],
                lineBroken: broken
            )
            .onChangedLines.map { "\($0.path):\($0.line)" }
        }
        #expect(kept(["Sources/A.swift"]) == ["Sources/A.swift:8"])
        #expect(kept([]).isEmpty)
    }

    @Test("a changed file over the read limit is judged by the lines its diff shows")
    func carriageReturnInLargeFile() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let line = "let b = 2 // x\rlet z: Int = \"x\""
        let padding = String(repeating: "// \(String(repeating: "p", count: 1_000))\n", count: 1_100)
        let context = try Context.fixture(
            diff: Self.changeToLineTwo(line),
            files: ["Sources/A.swift": "let a = 1\n\(line)\nlet c = 3\n" + padding]
        )
        let path = try reports.write("/workspace/Sources/A.swift:3:14: warning: after the break\n", to: "build.log")

        let (findings, _) = try await run([.xcodebuild(path)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0)" } == ["Sources/A.swift:3"])
    }

    @Test("a diff's new side shows a carriage return in an added or context line, however long, not a removed one")
    func carriageReturnInDiffLines() {
        let file = { (lines: String) in
            Diff(diff: "diff --git a/A b/A\n--- a/A\n+++ b/A\n@@ -1,2 +1,2 @@\n" + lines).files[0]
        }
        #expect(ChangedLineDiagnostics.showsCarriageReturn(file("-a\n+b\rc\n d\n")))
        #expect(ChangedLineDiagnostics.showsCarriageReturn(file("-a\n+b\n d\re\n")))
        #expect(!ChangedLineDiagnostics.showsCarriageReturn(file("-a\rx\n+b\n d\n")))
        #expect(!ChangedLineDiagnostics.showsCarriageReturn(file("-a\n+b\r\n d\r\n")))
        let long = String(repeating: "p", count: 1_100_000)
        #expect(ChangedLineDiagnostics.showsCarriageReturn(file("-a\n+" + long + "\rz\n d\n")))
    }
}

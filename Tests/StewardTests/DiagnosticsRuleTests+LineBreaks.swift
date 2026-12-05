import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
@testable import Steward
import StewardTesting
import Testing

/// The rule on files whose lines a tool breaks where git doesn't.
extension DiagnosticsRuleTests {
    /// The diff of a change to line 2 of `Sources/A.swift`, three lines
    /// long, from `old` to `new`, each line ending in `ending`.
    static func changeToLineTwo(_ new: String, ending: String = "\n") -> String {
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
            Sources/A.swift holds a line break that git doesn't count and a tool here does, so that tool's \
            diagnostics there are kept whatever their line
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
        "line endings of CR LF, and a carriage return at the very end, leave a build log's results as they were",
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
        #expect(!log.contains { $0.contains("line break") })
    }

    @Test("SwiftLint keeps a diagnostic on the line it counts after a CR LF that ends the file, and only there")
    func finalLineEndingForSwiftLint() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        // A line added with a CR LF to a file whose other lines end in LF.
        let diff = """
            diff --git a/Sources/A.swift b/Sources/A.swift
            index 1111111..2222222 100644
            --- a/Sources/A.swift
            +++ b/Sources/A.swift
            @@ -1,2 +1,3 @@
             let a = 1
             let b = 2
            +let c = 3\r

            """
        let context = try Context.fixture(diff: diff, files: ["Sources/A.swift": "let a = 1\nlet b = 2\nlet c = 3\r\n"])
        let lint = try reports.write("""
            /workspace/Sources/A.swift:4:1: warning: Trailing Newline Violation: one trailing newline (trailing_newline)

            """, to: "swiftlint.log")
        let build = try reports.write("/workspace/Sources/A.swift:4:1: warning: past the last line\n", to: "build.log")

        let (findings, log) = try await run([.swiftLint(lint), .xcodebuild(build)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0)" } == ["Sources/A.swift:4"])
        #expect(findings.allSatisfy { $0.text.hasPrefix("Trailing Newline Violation") })
        #expect(log.contains { $0.hasPrefix("Sources/A.swift holds a line break that git doesn't count") })
    }

    @Test("a file with a line break a tool counts and no added line keeps none of its diagnostics")
    func lineBreaksWithoutAddedLines() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        // A line removed from a CR LF file, and a CR LF file renamed.
        let diff = """
            diff --git a/Sources/A.swift b/Sources/A.swift
            index 1111111..2222222 100644
            --- a/Sources/A.swift
            +++ b/Sources/A.swift
            @@ -1,3 +1,2 @@
             let a = 1\r
            -let b = 2\r
             let c = 3\r
            diff --git a/Sources/B.swift b/Sources/C.swift
            similarity index 100%
            rename from Sources/B.swift
            rename to Sources/C.swift

            """
        let context = try Context.fixture(diff: diff, files: [
            "Sources/A.swift": "let a = 1\r\nlet c = 3\r\n",
            "Sources/C.swift": "let d = 4\r\n",
        ])
        let lint = try reports.write("""
            /workspace/Sources/A.swift:3:1: warning: Some Violation: in an unchanged line (some_rule)
            /workspace/Sources/C.swift:1:1: warning: Some Violation: in a renamed file (some_rule)

            """, to: "swiftlint.log")

        let (findings, log) = try await run([.swiftLint(lint)], failingOn: .warning, in: context)
        #expect(findings.isEmpty, "\(findings)")
        #expect(!log.contains { $0.contains("holds a line break that git doesn't count") })
    }

    @Test("SwiftLint, which counts a CR LF as two line breaks, keeps its diagnostics in a CR LF file; a build doesn't")
    func endingsForSwiftLint() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let context = try Context.fixture(
            diff: Self.changeToLineTwo("let b = 3", ending: "\r\n"),
            files: ["Sources/A.swift": "let a = 1\r\nlet b = 3\r\nlet c = 3\r\n"]
        )
        // Git's line 2 is SwiftLint's line 3, and git's line 3 a build's.
        let build = try reports.write("/workspace/Sources/A.swift:3:1: warning: on the line after\n", to: "build.log")
        let lint = try reports.write("""
            /workspace/Sources/A.swift:3:9: warning: Some Violation: on the changed line (some_rule)

            """, to: "swiftlint.log")

        let (findings, log) = try await run([.xcodebuild(build), .swiftLint(lint)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0) \($0.text)" } == [
            "Sources/A.swift:3 Some Violation: on the changed line (`some_rule`)",
        ])
        #expect(log.contains { $0.hasPrefix("Sources/A.swift holds a line break that git doesn't count") })
    }

    @Test("a SonarQube report, whose analyzers can count U+2028, U+2029 and U+0085, has its diagnostics there kept")
    func unicodeLineBreaksForSonar() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let line = "let b = 2 // x\u{2028}let z = 0"
        let context = try Context.fixture(
            diff: Self.changeToLineTwo(line),
            files: ["Sources/A.swift": "let a = 1\n\(line)\nlet c = 3\n"]
        )
        let build = try reports.write("/workspace/Sources/A.swift:3:1: warning: on the line after\n", to: "build.log")
        let sonar = try reports.write("""
            {"issues": [{"rule": "js:S1", "severity": "MAJOR", "status": "OPEN", \
            "component": "o:r:Sources/A.swift", "line": 3, "message": "After the break."}]}
            """, to: "sonar.json")

        let (findings, _) = try await run([.xcodebuild(build), .sonar(sonar)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0) \($0.text)" } == [
            "Sources/A.swift:3 After the break. (`js:S1`)",
        ])
    }

    @Test("SwiftFormat, which counts a form feed between tokens as a line break, keeps its diagnostics there")
    func formFeedForSwiftFormat() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let line = "let b = 2 \u{0C}let q = [1, 2];"
        let context = try Context.fixture(
            diff: Self.changeToLineTwo(line),
            files: ["Sources/A.swift": "let a = 1\n\(line)\nlet c = 3\n"]
        )
        let build = try reports.write("/workspace/Sources/A.swift:3:1: warning: on the line after\n", to: "build.log")
        let format = try reports.write(
            "/workspace/Sources/A.swift:3:1: warning: (semicolons) Remove semicolons.\n",
            to: "swiftformat.log"
        )

        let (findings, _) = try await run([.xcodebuild(build), .swiftFormat(format)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0)" } == ["Sources/A.swift:3"])
        #expect(findings.first?.text.contains("semicolons") == true)
    }

    @Test("a checkout whose line endings are CR LF, as `eol` makes them, keeps SwiftLint's diagnostics, not a build's")
    func checkoutEndingsForSwiftLint() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = reports.directory.appendingPathComponent("checkout")
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources"),
            withIntermediateDirectories: true
        )
        try Data("let a = 1\r\nlet b = 3\r\nlet c = 3\r\n".utf8)
            .write(to: workspace.appendingPathComponent("Sources/A.swift"))
        // The commit's lines end in line feeds alone.
        let context = try Context.fixture(
            diff: Self.changeToLineTwo("let b = 3"),
            files: ["Sources/A.swift": "let a = 1\nlet b = 3\nlet c = 3\n"],
            workspace: workspace.path
        )
        let build = try reports.write(
            "\(workspace.path)/Sources/A.swift:3:1: warning: on the line after\n",
            to: "build.log"
        )
        let lint = try reports.write("""
            \(workspace.path)/Sources/A.swift:3:9: warning: Some Violation: on the changed line (some_rule)

            """, to: "swiftlint.log")

        let (findings, _) = try await run([.xcodebuild(build), .swiftLint(lint)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0)" } == ["Sources/A.swift:3"])
        #expect(findings.first?.text.contains("some_rule") == true)
    }

    @Test("when the changed files can't be read, each is judged by the lines its diff shows")
    func unreadableFiles() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let line = "let b = 2 // x\rlet z: Int = \"x\""
        var context = try Context.fixture(
            diff: Self.changeToLineTwo(line),
            files: ["Sources/A.swift": "let a = 1\n\(line)\nlet c = 3\n"]
        )
        context.localRepository = FailingLocalRepository()
        let path = try reports.write("/workspace/Sources/A.swift:3:14: warning: after the break\n", to: "build.log")

        let (findings, log) = try await run([.xcodebuild(path)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.path ?? ""):\($0.location?.line ?? 0)" } == ["Sources/A.swift:3"])
        #expect(log.contains { $0.hasPrefix("Couldn't read the changed files for line breaks git doesn't count") })
    }

    /// Contents, and the line breaks git doesn't count in them.
    private static let contentsAndLineBreaks: [(String, LineBreaks)] = [
        ("a\rb", .loneCarriageReturn), ("a\r\r\n", [.loneCarriageReturn, .carriageReturnBeforeLineFeed]),
        ("\rb", .loneCarriageReturn), ("a\r\n", .carriageReturnBeforeLineFeed),
        ("a\r\nb", .carriageReturnBeforeLineFeed), ("a\r\nb\rc", [.loneCarriageReturn, .carriageReturnBeforeLineFeed]),
        ("a\u{2028}b", .unicodeLineBreaks), ("a\u{2029}\n", .unicodeLineBreaks), ("a\u{85}b", .unicodeLineBreaks),
        ("a\u{0C}b", .verticalTabsAndFormFeeds), ("a\u{0B}b", .verticalTabsAndFormFeeds), ("a\u{0C}", []),
        ("a\r", []), ("a\u{2028}", []), ("a\nb", []), ("", []),
    ]

    @Test(
        "the line breaks git doesn't count in a file are those with a byte after them, and every CR LF",
        arguments: contentsAndLineBreaks
    )
    func lineBreaksInContents(text: String, found: LineBreaks) {
        #expect(LineBreaks(inContents: Array(text.utf8)) == found)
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

    @Test("a diff's new side shows the line breaks in an added or context line, however long, not a removed one")
    func lineBreaksInDiffLines() {
        let found = { (lines: String) in
            LineBreaks(shownBy: Diff(diff: "diff --git a/A b/A\n--- a/A\n+++ b/A\n@@ -1,2 +1,2 @@\n" + lines).files[0])
        }
        #expect(found("-a\n+b\rc\n d\n") == .loneCarriageReturn)
        #expect(found("-a\n+b\n d\re\n") == .loneCarriageReturn)
        #expect(found("-a\rx\n+b\n d\u{2028}\n") == .unicodeLineBreaks)
        #expect(found("-a\n+b\r\n d\r\n") == .carriageReturnBeforeLineFeed)
        #expect(found("-a\r\n+b\n d\n").isEmpty)
        let long = String(repeating: "p", count: 1_100_000)
        #expect(found("-a\n+" + long + "\rz\n d\n") == .loneCarriageReturn)
    }

    @Test("a line cut short could hide any line break; a removed line shows none")
    func lineBreaksInCutLines() {
        let cut = LineInfo(kind: .addition, oldNumber: nil, newNumber: 1, isTruncated: true)
        let removed = LineInfo(kind: .deletion, oldNumber: 1, newNumber: nil, isTruncated: true)
        let content = Array("a\rb".utf8)
        #expect(LineBreaks(shownBy: cut, content: content.span) == [
            .loneCarriageReturn, .carriageReturnBeforeLineFeed, .unicodeLineBreaks, .verticalTabsAndFormFeeds,
        ])
        #expect(LineBreaks(shownBy: removed, content: content.span).isEmpty)
    }
}

/// A reader of a repository that fails every read.
private struct FailingLocalRepository: LocalRepository {
    struct Failure: Error {}

    func contents(ofFileAt path: String, in commit: String, limit: Int) async throws -> FileContents {
        throw Failure()
    }
}

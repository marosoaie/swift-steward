import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
import Testing
@testable import Steward

/// The mapping from the built commit to the head, on its own.
@Suite("Matching diagnostics through a line map")
struct DiagnosticsLineMapTests {
    /// The base inserted two lines at the top of `a.swift` and renamed
    /// `old.swift` to `new.swift`, inserting a line at its top.
    private static let lineMap: LineMap = {
        var parser = DiffEventParser(consumer: LineMap.Collector())
        parser.consume("""
            diff --git a/a.swift b/a.swift
            index 1111111..2222222 100644
            --- a/a.swift
            +++ b/a.swift
            @@ -0,0 +1,2 @@
            +base
            +base
            diff --git a/old.swift b/new.swift
            similarity index 90%
            rename from old.swift
            rename to new.swift
            index 3333333..4444444 100644
            --- a/old.swift
            +++ b/new.swift
            @@ -0,0 +1 @@
            +base

            """)
        return parser.finalize().map
    }()

    private static let changes = ChangedLineNumbers(files: [
        "a.swift": LineRangeSet([3...3]),
        "old.swift": LineRangeSet([5...5]),
    ])

    private func diagnostic(_ path: String, _ line: Int, _ message: String = "m") -> Diagnostic {
        Diagnostic(path: path, line: line, column: nil, severity: .warning, message: message)
    }

    @Test("built lines map to head lines, through the base's rename too, and lines the base wrote are dropped")
    func mapped() {
        let matches = ChangedLineDiagnostics.matched(
            [
                diagnostic("/w/a.swift", 1),
                diagnostic("/w/a.swift", 5),
                diagnostic("/w/a.swift", 4),
                diagnostic("/w/new.swift", 6),
                diagnostic("/w/new.swift", 1),
                diagnostic("/w/other.swift", 3),
            ],
            lineMap: Self.lineMap,
            changes: Self.changes,
            workspace: "/w",
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["a.swift:3", "old.swift:5"])
        #expect(matches.dropped == 2)
    }

    @Test("a path the line map doesn't know keeps its lines")
    func unknownPath() {
        // `old.swift` is the head's name for the built commit's `new.swift`.
        let matches = ChangedLineDiagnostics.matched(
            [diagnostic("old.swift", 5)],
            lineMap: Self.lineMap,
            changes: Self.changes,
            workspace: "/w",
        )
        #expect(matches.onChangedLines.map(\.line) == [5])
        #expect(matches.dropped == 0)
    }

    @Test("a log path that ends with a renamed file's built and head paths is matched once")
    func renamedSuffixes() {
        // The base moved `Foo.swift` into `Dir/` and changed none of its lines.
        var parser = DiffEventParser(consumer: LineMap.Collector())
        parser.consume("""
            diff --git a/Foo.swift b/Dir/Foo.swift
            similarity index 100%
            rename from Foo.swift
            rename to Dir/Foo.swift

            """)
        let matches = ChangedLineDiagnostics.matched(
            [diagnostic("/elsewhere/Dir/Foo.swift", 3)],
            lineMap: parser.finalize().map,
            changes: ChangedLineNumbers(files: ["Foo.swift": LineRangeSet([3...3])]),
            workspace: "/w",
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["Foo.swift:3"])
    }

    @Test("a log path that ends with a file's built path isn't also read as its head path, which the base renamed")
    func renamedAwayHeadPath() {
        // The base moved `Foo.swift` into `Dir/` and wrote a line at its
        // top; the pull request changed the head's line 1.
        var parser = DiffEventParser(consumer: LineMap.Collector())
        parser.consume("""
            diff --git a/Foo.swift b/Dir/Foo.swift
            similarity index 90%
            rename from Foo.swift
            rename to Dir/Foo.swift
            index 1111111..2222222 100644
            --- a/Foo.swift
            +++ b/Dir/Foo.swift
            @@ -0,0 +1 @@
            +base

            """)
        let matches = ChangedLineDiagnostics.matched(
            [diagnostic("/elsewhere/Dir/Foo.swift", 1), diagnostic("/elsewhere/Dir/Foo.swift", 2)],
            lineMap: parser.finalize().map,
            changes: ChangedLineNumbers(files: ["Foo.swift": LineRangeSet([1...1])]),
            workspace: "/w",
        )
        // Built line 1 is the base's; built line 2 is head line 1.
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["Foo.swift:1"])
        #expect(matches.dropped == 1)
    }

    @Test("a changed file the line map can't map keeps its diagnostics at their built lines; an unchanged one doesn't")
    func unmappedFile() {
        // The base changed both files, which git diffs as binary, so no
        // line of either maps.
        var parser = DiffEventParser(consumer: LineMap.Collector())
        parser.consume("""
            diff --git a/n.swift b/n.swift
            index 1111111..2222222 100644
            Binary files a/n.swift and b/n.swift differ
            diff --git a/u.swift b/u.swift
            index 3333333..4444444 100644
            Binary files a/u.swift and b/u.swift differ

            """)
        let matches = ChangedLineDiagnostics.matched(
            [diagnostic("/w/n.swift", 7), diagnostic("/w/u.swift", 7)],
            lineMap: parser.finalize().map,
            changes: ChangedLineNumbers(files: ["n.swift": LineRangeSet([3...3])]),
            workspace: "/w",
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["n.swift:7"])
        #expect(matches.dropped == 1)
    }

    @Test("a file kept whole, such as one the pull request adds, keeps a diagnostic past its changed lines")
    func wholeFile() {
        let changes = ChangedLineNumbers(files: [
            "added.swift": LineRangeSet([1...3]),
            "edited.swift": LineRangeSet([2...2]),
        ])
        let diagnostics = [diagnostic("added.swift", 9), diagnostic("edited.swift", 9), diagnostic("binary.swift", 4)]
        let plain = ChangedLineDiagnostics.matched(diagnostics, lineMap: .identity, changes: changes, workspace: "/w")
        let kept = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: changes,
            workspace: "/w",
            wholeFiles: ["added.swift", "binary.swift"],
        )
        #expect(plain.onChangedLines.isEmpty)
        #expect(plain.offChangedLines == 2)
        #expect(kept.onChangedLines.map { "\($0.path):\($0.line)" } == ["added.swift:9", "binary.swift:4"])
        #expect(kept.offChangedLines == 1)
    }

    @Test("a diagnostic through a link the pull request adds or changes is kept at the path the log gives")
    func throughChangedLink() throws {
        // The checkout has what leads to the links, as a head checkout does.
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("App"),
            withIntermediateDirectories: true,
        )
        let matches = ChangedLineDiagnostics.matched(
            [
                diagnostic("\(workspace.path)/App/e.swift", 2),
                diagnostic("\(workspace.path)/App/Extra/x.swift", 5),
                diagnostic("\(workspace.path)/App/Extras/y.swift", 5),
            ],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["App/e.swift": LineRangeSet([1...1])]),
            workspace: workspace.path,
            links: ["App/e.swift", "App/Extra"],
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["App/Extra/x.swift:5", "App/e.swift:2"])
    }

    @Test("line numbers at the extremes neither trap nor match", arguments: [Int.min, -1, 0, Int.max])
    func extremeLines(line: Int) {
        let matches = ChangedLineDiagnostics.matched(
            [diagnostic("a.swift", line), diagnostic("new.swift", line), diagnostic("b.swift", line)],
            lineMap: Self.lineMap,
            changes: Self.changes,
            workspace: "/w",
        )
        #expect(matches.onChangedLines.isEmpty)
    }

    @Test("a finding's text is the escaped message and the rule as a code span, either alone if the other is empty")
    func findingText() {
        let finding = { (message: String, rule: String?) in
            ChangedLineDiagnostics.finding(
                for: MatchedDiagnostic(
                    path: "a.swift",
                    line: 1,
                    column: 2,
                    severity: .note,
                    message: message,
                    rule: rule,
                ),
                failingOn: .error,
            ).text
        }
        #expect(finding("a *b*", "r`s") == "a \\*b\\* (``r`s``)")
        #expect(finding("", "r") == "`r`")
        #expect(finding("m", nil) == "m")
        #expect(finding("", nil).isEmpty)
    }
}

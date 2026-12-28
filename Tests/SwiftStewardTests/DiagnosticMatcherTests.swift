import GitDiffKit
import Testing
@testable import BuildLogKit
@testable import DiffDiagnostics

@Suite("DiagnosticMatcher")
struct DiagnosticMatcherTests {
    let changes = ChangedLineNumbers(files: [
        "Sources/App/Foo.swift": [10, 11, 12],
        "Foo.swift": [1],
        "Sources/App/Bar.swift": [5],
    ])

    @Test("an input matching two paths is never collected as unmatched", arguments: [false, true])
    func unmatchedInputs(collect: Bool) {
        let changes = ChangedLineNumbers(files: ["App/A.swift": [2], "A.swift": [2]])
        let matched = Diagnostic(path: "/ci/App/A.swift", line: 2, severity: .warning, message: "both")
        let unlocated = Diagnostic(path: nil, line: nil, severity: .error, message: "linker")
        let missing = Diagnostic(path: "Lib/B.swift", line: 2, severity: .warning, message: "missing")
        let result = DiagnosticMatcher.match(
            [matched, unlocated, missing],
            against: changes,
            repoRoots: [],
            tolerance: 0,
            collectingUnmatched: collect,
        )
        #expect(result.matched.map(\.path) == ["A.swift", "App/A.swift"])
        #expect(result.unmatched == (collect ? [unlocated, missing] : []))
    }

    @Test("a shorter file suffix does not hide a submodule warning")
    func shorterSuffix() {
        let diagnostic = Diagnostic(path: "/ci/Lib/A.swift", line: 1, severity: .warning, message: "in Lib")
        let grouped = DiagnosticPathResolver.diagnostics(
            [diagnostic],
            under: ["Lib"],
            knownFiles: ["A.swift"],
            repoRoots: [],
        )
        #expect(grouped["Lib"] == [diagnostic])
    }

    @Test("absolute log paths match repo-relative diff paths by suffix")
    func suffixMatching() {
        let diagnostics = [
            Diagnostic(
                path: "/ci/checkout/Sources/App/Foo.swift",
                line: 11,
                severity: .warning,
                message: "on changed line",
            ),
            Diagnostic(
                path: "/ci/checkout/Sources/App/Foo.swift",
                line: 99,
                severity: .warning,
                message: "elsewhere",
            ),
            Diagnostic(
                path: "/ci/checkout/Sources/App/Other.swift",
                line: 11,
                severity: .warning,
                message: "untouched file",
            ),
        ]
        let matched = DiagnosticMatcher.match(diagnostics, against: changes)
        #expect(matched.map(\.message) == ["on changed line"])
        #expect(matched[0].path == "Sources/App/Foo.swift")
    }

    @Test("the longest suffix wins over shorter ambiguous ones")
    func longestSuffixWins() {
        let diagnostics = [
            Diagnostic(path: "/ci/Sources/App/Foo.swift", line: 10, severity: .warning, message: "m"),
        ]
        let matched = DiagnosticMatcher.match(diagnostics, against: changes)
        // Must resolve to Sources/App/Foo.swift (line 10 changed), not the
        // top-level Foo.swift (where only line 1 changed).
        #expect(matched.count == 1)
        #expect(matched[0].path == "Sources/App/Foo.swift")
    }

    @Test("suffix matching is component-aligned, not substring based")
    func componentAligned() {
        let changes = ChangedLineNumbers(files: ["Bar.swift": [5]])
        let diagnostics = [
            Diagnostic(path: "/ci/FooBar.swift", line: 5, severity: .warning, message: "m"),
        ]
        #expect(DiagnosticMatcher.match(diagnostics, against: changes).isEmpty)
    }

    @Test("explicit repo root strips the prefix before matching")
    func repoRoot() {
        let diagnostics = [
            Diagnostic(path: "/ci/checkout/Sources/App/Bar.swift", line: 5, severity: .error, message: "m"),
        ]
        let matched = DiagnosticMatcher.match(
            diagnostics,
            against: changes,
            repoRoot: "/ci/checkout",
        )
        #expect(matched.count == 1)
        #expect(matched[0].path == "Sources/App/Bar.swift")
    }

    @Test("tolerance widens line matching")
    func tolerance() {
        let diagnostics = [
            Diagnostic(path: "Sources/App/Bar.swift", line: 7, severity: .warning, message: "near"),
        ]
        #expect(DiagnosticMatcher.match(diagnostics, against: changes).isEmpty)
        let matched = DiagnosticMatcher.match(
            diagnostics,
            against: changes,
            tolerance: 2,
        )
        #expect(matched.map(\.message) == ["near"])
    }

    @Test("a diagnostic without a location lands on no changed line")
    func unlocatedDiagnostic() {
        let diagnostics = [Diagnostic(path: nil, line: nil, severity: .error, message: "linker command failed")]
        #expect(DiagnosticMatcher.match(diagnostics, against: changes).isEmpty)
    }

    @Test("output is sorted by file, line, column")
    func sortedOutput() {
        let diagnostics = [
            Diagnostic(path: "Sources/App/Foo.swift", line: 12, severity: .warning, message: "b"),
            Diagnostic(path: "Sources/App/Bar.swift", line: 5, severity: .warning, message: "a"),
            Diagnostic(path: "Sources/App/Foo.swift", line: 10, severity: .warning, message: "c"),
        ]
        let matched = DiagnosticMatcher.match(diagnostics, against: changes)
        #expect(matched.map(\.message) == ["a", "c", "b"])
    }
}

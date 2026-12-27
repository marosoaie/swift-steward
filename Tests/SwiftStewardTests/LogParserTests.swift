import GitDiffKit
import Testing
@testable import BuildLogKit
@testable import DiffDiagnostics

@Suite("LogParser")
struct LogParserTests {
    @Test("parses clang/swiftc/SwiftLint style diagnostics out of noisy logs")
    func parsesDiagnostics() {
        let log = """
            Compiling Swift Module 'App' (3 sources)
            /repo/Sources/App/Foo.swift:42:13: warning: variable 'x' was never used; consider replacing with '_'
            /repo/Sources/App/Foo.swift:50: error: missing return in function
            note: this line has no path so it is ignored
            Linting 'Bar.swift' (1/3)
            /repo/Sources/App/Bar.swift:7:1: warning: Line should be 120 characters or less (line_length)
            /repo/Sources/App/Baz.swift:9:5: remark: something informational
            """
        let diagnostics = ClangStyleLogParser.diagnostics(in: log)
        #expect(diagnostics == [
            Diagnostic(
                path: "/repo/Sources/App/Foo.swift",
                line: 42,
                column: 13,
                severity: .warning,
                message: "variable 'x' was never used; consider replacing with '_'",
            ),
            Diagnostic(
                path: "/repo/Sources/App/Foo.swift",
                line: 50,
                column: nil,
                severity: .error,
                message: "missing return in function",
            ),
            Diagnostic(
                path: "/repo/Sources/App/Bar.swift",
                line: 7,
                column: 1,
                severity: .warning,
                message: "Line should be 120 characters or less (line_length)",
            ),
            Diagnostic(
                path: "/repo/Sources/App/Baz.swift",
                line: 9,
                column: 5,
                severity: .note,
                message: "something informational",
            ),
        ])
    }

    @Test("an error without a location is kept, without its tool's name; prose and other severities aren't")
    func unlocatedErrors() {
        let log = """
            error: Multiple commands produce '/Build/App.app/Info.plist'
            clang: error: linker command failed with exit code 1 (use -v to see invocation)
            ld: fatal error: too many errors
            warning: an unlocated warning
            Failed with error: prose
            error: Multiple commands produce '/Build/App.app/Info.plist'
            """
        #expect(ClangStyleLogParser.diagnostics(in: log) == [
            Diagnostic(
                path: nil,
                line: nil,
                severity: .error,
                message: "Multiple commands produce '/Build/App.app/Info.plist'",
            ),
            Diagnostic(
                path: nil,
                line: nil,
                severity: .error,
                message: "linker command failed with exit code 1 (use -v to see invocation)",
            ),
            Diagnostic(path: nil, line: nil, severity: .error, message: "too many errors"),
        ])
    }

    @Test("collapses duplicate diagnostics (multi-target builds)")
    func deduplicates() {
        let log = """
            /repo/A.swift:1:1: warning: dup
            /repo/A.swift:1:1: warning: dup
            /repo/A.swift:1:1: warning: not a dup, different message
            """
        #expect(ClangStyleLogParser.diagnostics(in: log).count == 2)
    }

    @Test("identical messages with different rules stay distinct")
    func ruleAwareDeduplication() {
        let log = """
            /repo/A.swift:1:1: warning: Same message (rule_one)
            /repo/A.swift:1:1: warning: Same message (rule_two)
            """
        var parser = SwiftLintLogParser()
        parser.consume(log)
        let diagnostics = parser.finalize()
        #expect(diagnostics.count == 2)
        #expect(diagnostics.map(\.rule) == ["rule_one", "rule_two"])
        #expect(diagnostics.allSatisfy { $0.message == "Same message" })
    }

    @Test("a missing column and column zero are different diagnostics")
    func nilColumnVersusZero() {
        let log = """
            /repo/A.swift:1: warning: m
            /repo/A.swift:1:0: warning: m
            """
        #expect(ClangStyleLogParser.diagnostics(in: log).count == 2)
    }

    @Test("paths containing spaces are kept intact")
    func pathsWithSpaces() {
        let log = "/repo/My App/View Models/Foo.swift:3:1: error: boom"
        let diagnostics = ClangStyleLogParser.diagnostics(in: log)
        #expect(diagnostics.count == 1)
        #expect(diagnostics[0].path == "/repo/My App/View Models/Foo.swift")
        #expect(diagnostics[0].severity == .error)
    }
}

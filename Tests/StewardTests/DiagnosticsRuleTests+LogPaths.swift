import Testing
@testable import Steward

/// Changed files whose paths a build log can't carry, and log paths in
/// other spellings.
extension DiagnosticsRuleTests {
    /// Adds lines 1–5 of a file in a directory named `x:1:note:y`, line 1 of
    /// one whose directory holds an escape, and line 1 of `Sources/A.swift`.
    static let unreadableDiff = """
        diff --git a/Sources/App/x:1:note:y/Greeter.swift b/Sources/App/x:1:note:y/Greeter.swift
        new file mode 100644
        index 0000000..1111111
        --- /dev/null
        +++ b/Sources/App/x:1:note:y/Greeter.swift
        @@ -0,0 +1,5 @@
        +struct Greeter {
        +    func greet() {
        +        let unused = 1
        +    }
        +}
        diff --git "a/Sources/App/a\\033]b/Other.swift" "b/Sources/App/a\\033]b/Other.swift"
        new file mode 100644
        index 0000000..2222222
        --- /dev/null
        +++ "b/Sources/App/a\\033]b/Other.swift"
        @@ -0,0 +1 @@
        +struct Other {}
        diff --git a/Sources/A.swift b/Sources/A.swift
        new file mode 100644
        index 0000000..3333333
        --- /dev/null
        +++ b/Sources/A.swift
        @@ -0,0 +1 @@
        +struct A {}

        """

    @Test("a changed file whose path a log can't name so as to be read back fails the rule, named readably")
    func unreadablePaths() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        // As swiftc writes it: the parser reads the path as `…/x`, line 1,
        // a note, which lands nowhere.
        let path = try reports.write("""
            /workspace/Sources/App/x:1:note:y/Greeter.swift:3:13: warning: initialization of immutable value \
            'unused' was never used

            """, to: "build.log")

        let (findings, log) = try await run([.xcodebuild(path)], in: .stub(diff: Self.unreadableDiff))
        #expect(findings == [
            Finding(
                kind: .failure,
                text: """
                    A build log can't name these files so that their diagnostics are found, so Steward can't tell \
                    whether any is on the lines the pull request adds: each path holds a line feed, an escape \
                    character, or a part that reads as a diagnostic's line number, or starts with a colon. Rename them.
                    `Sources/App/a\\u{1B}]b/Other.swift`
                    `Sources/App/x:1:note:y/Greeter.swift`
                    """,
                rule: "Diagnostics on changed lines",
            ),
        ])
        #expect(log.last == "Diagnostics on changed lines: 1 finding, 1 failing")
    }

    @Test("with only Sonar reports, whose JSON carries any path, such a file is matched and fails nothing")
    func sonarOnly() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let path = try reports.write(#"""
            {"issues": [{"component": "app:Sources/App/a\u001b]b/Other.swift", "line": 1, "severity": "MINOR",
                         "message": "m", "rule": "swift:S1"}]}
            """#, to: "sonar.json")

        let (findings, _) = try await run([.sonar(path)], in: .stub(diff: Self.unreadableDiff))
        #expect(findings.map(\.kind) == [.warning])
        #expect(findings.map(\.location) == [Location(path: "Sources/App/a\u{1B}]b/Other.swift", line: 1)])
    }

    @Test("a header a compiler names through `..` is matched to its changed lines")
    func dotDotPath() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let path = try reports.write("""
            /workspace/Sources/Lib/../A.swift:1:9: warning: unused variable 'unused'

            """, to: "build.log")

        let (findings, _) = try await run([.xcodebuild(path)], in: .stub(diff: Self.unreadableDiff))
        #expect(findings.map(\.location) == [nil, Location(path: "Sources/A.swift", line: 1)])
    }
}

import Foundation
import GitDiffKit
import Testing
@testable import Steward

/// How the rule treats a diff the parser found damaged: one that may be
/// missing changed lines fails it, since a diagnostic on a lost line would
/// match nothing, and one that keeps them is read as it is.
extension DiagnosticsRuleTests {
    @Test("a diff that may be missing changed lines fails the rule, which names where it's damaged")
    func incompleteDiff() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let path = try reports.write("/workspace/Sources/<b>.swift:2:1: warning: past the cut (rule)\n", to: "lint.log")
        let diff = """
            diff --git a/Sources/<b>.swift b/Sources/<b>.swift
            --- a/Sources/<b>.swift
            +++ b/Sources/<b>.swift
            @@ -1 +1,2 @@

            """

        let (findings, _) = try await run([.swiftLint(path)], in: .stub(diff: diff))
        #expect(findings == [
            Finding(
                kind: .failure,
                text: """
                    The diff is damaged at line 5 (Sources/\\<b\\>.swift): a hunk ends before its line counts are \
                    used up. Changed lines may be missing there, so Steward can't tell whether a diagnostic is on one.
                    """,
                rule: "Diagnostics on changed lines",
            ),
        ])
    }

    @Test("a diff damaged in a way that keeps its changed lines is read as it is")
    func recoveredDiff() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let path = try reports.write("/workspace/Sources/A.swift:2:1: warning: on a changed line\n", to: "lint.log")
        // The first context line has lost its space.
        let diff = """
            diff --git a/Sources/A.swift b/Sources/A.swift
            --- a/Sources/A.swift
            +++ b/Sources/A.swift
            @@ -1,2 +1,3 @@
            one
            +two
             three

            """
        #expect(Diff(diff: diff).damage.map(\.reason) == [.missingLineMarker])

        let (findings, _) = try await run([.swiftLint(path)], in: .stub(diff: diff))
        #expect(findings == [
            Finding(
                kind: .warning,
                text: "on a changed line",
                location: Location(path: "Sources/A.swift", line: 2),
                rule: "Diagnostics on changed lines",
            ),
        ])
    }

    @Test("a file the parser leaves out of the diff for its header fails the rule")
    func fileLeftOut() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let path = try reports.write("/workspace/Sources/A.swift:2:1: warning: unseen (rule)\n", to: "lint.log")
        // Its 65th header line is one past the parser's bound.
        let diff = """
            diff --git a/Sources/A.swift b/Sources/A.swift
            \(Array(repeating: "index 1111111..2222222 100644", count: 64).joined(separator: "\n"))
            --- a/Sources/A.swift
            +++ b/Sources/A.swift
            @@ -1 +1,2 @@
             one
            +two

            """
        let context = Context.stub(diff: diff)
        #expect(context.git.diff.damage.map(\.reason) == [.headerTooLarge])
        #expect(context.git.diff.files.isEmpty)

        let (findings, _) = try await run([.swiftLint(path)], in: context)
        #expect(findings == [
            Finding(
                kind: .failure,
                text: """
                    The diff is damaged at line 65 (Sources/A.swift): the file's header is too large. Changed \
                    lines may be missing there, so Steward can't tell whether a diagnostic is on one.
                    """,
                rule: "Diagnostics on changed lines",
            ),
        ])
    }

    @Test("a diff that may be missing changed lines and a report that doesn't parse are a failure each")
    func incompleteDiffAndMalformedReport() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let sonar = try reports.write(#"{"issues":["#, to: "sonar.json")
        let build = try reports.write("/workspace/Sources/A.swift:2:1: warning: before the cut\n", to: "build.log")
        let diff = """
            diff --git a/Sources/A.swift b/Sources/A.swift
            --- a/Sources/A.swift
            +++ b/Sources/A.swift
            @@ -1 +1,3 @@
             one
            +two

            """

        let (findings, _) = try await run([.sonar(sonar), .xcodebuild(build)], in: .stub(diff: diff))
        #expect(findings.map(\.kind) == [.failure, .failure, .warning])
        #expect(findings.first?.text.hasPrefix("The diff is damaged at line 7 (Sources/A.swift):") == true)
        #expect(findings.dropFirst().first?.text.contains("Invalid SonarQube report") == true)
        #expect(findings.last?.text == "before the cut")
    }
}

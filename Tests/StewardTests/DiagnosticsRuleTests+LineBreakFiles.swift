import Foundation
@testable import Steward
import StewardTesting
import Testing

/// Which changed files the rule reads line breaks for, and under which key.
extension DiagnosticsRuleTests {
    @Test("head copies are read a batch at a time up to a limit in all, and a file past it by its diff's lines")
    func headReadLimitInAll() async throws {
        // One file more than a batch holds, each with a carriage return in
        // a line its diff doesn't show.
        let paths = (0...Rule.changedFilesBatchBytes / FileContents.defaultLimit).map { "Sources/F\($0).swift" }
        let diff = paths.map { Self.changeToLineTwo("let b = 3").replacingOccurrences(of: "Sources/A.swift", with: $0) }
        let contents = "let a = 1\nlet b = 3\nlet c = 3\n" + String(repeating: "//\n", count: 6) + "// x\r// y\n"
        let context = try Context.fixture(
            diff: diff.joined(),
            files: Dictionary(uniqueKeysWithValues: paths.map { ($0, contents) })
        )
        let found = try await ChangedLineDiagnostics.readLineBreaks(in: context, limit: 1)
        #expect(Set(found.keys) == Set(paths.dropLast()))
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

    @Test("two changed paths that share a key, as an NFC and an NFD spelling do, keep the line breaks of each")
    func lineBreaksOfPathsSharingAKey() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let composed = "Sources/\u{E9}.swift"
        let decomposed = "Sources/e\u{301}.swift"
        // The first's lines end in CR LF; the second has a form feed between
        // tokens before its added line. Neither is in the fixture's commit,
        // so each is judged by the lines its diff shows.
        let diff = """
            diff --git a/\(composed) b/\(composed)
            index 1111111..2222222 100644
            --- a/\(composed)
            +++ b/\(composed)
            @@ -1,2 +1,2 @@
            -let a = 1\r
            +let a = 2\r
             let b = 1\r
            diff --git a/\(decomposed) b/\(decomposed)
            index 3333333..4444444 100644
            --- a/\(decomposed)
            +++ b/\(decomposed)
            @@ -1,2 +1,3 @@
             let c = 1 \u{0C}let d = 1
            +let e = 1
             let f = 1

            """
        let context = try Context.fixture(diff: diff)
        // SwiftFormat's line 3 is git's line 2, the one added.
        let format = try reports.write(
            "/workspace/\(decomposed):3:1: warning: (semicolons) Remove semicolons.\n",
            to: "swiftformat.log"
        )

        let (findings, _) = try await run([.swiftFormat(format)], failingOn: .warning, in: context)
        #expect(findings.map(\.kind) == [.failure], "\(findings)")
    }

    @Test("a changed file whose name isn't UTF-8 holds every line break, since its checkout copy can't be read")
    func lineBreaksOfNameNotUTF8() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        // Git quotes the name's byte 0xE9, which isn't UTF-8 on its own.
        let diff = """
            diff --git "a/Sources/\\351.swift" "b/Sources/\\351.swift"
            index 1111111..2222222 100644
            --- "a/Sources/\\351.swift"
            +++ "b/Sources/\\351.swift"
            @@ -1,3 +1,3 @@
             let a = 1
            -let b = 2
            +let b = 3
             let c = 3

            """
        let context = try Context.fixture(diff: diff)
        let build = try reports.write("", to: "build.log")

        let (_, log) = try await run([.xcodebuild(build)], failingOn: .warning, in: context)
        #expect(log.contains { $0.contains("holds a line break that git doesn't count") }, "\(log)")
    }
}

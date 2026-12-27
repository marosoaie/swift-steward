import Foundation
import StewardTesting
import Testing
@testable import Steward

/// Which changed files the rule reads line breaks for, and under which key.
extension DiagnosticsRuleTests {
    /// A head copy with a carriage return in line 10, which its diff
    /// doesn't show.
    private static let headCopy = "let a = 1\nlet b = 3\nlet c = 3\n"
        + String(repeating: "//\n", count: 6) + "// x\r// y\n"

    /// The files in a batch of head copies.
    private static let headBatch = Rule.changedFilesBatchBytes / FileContents.defaultLimit

    @Test(
        "head copies are read in batches until a limit in all, and a file past it by its diff's lines",
        arguments: [1, headBatch * headCopy.utf8.count, headBatch * headCopy.utf8.count + 1],
    )
    func headReadLimitInAll(limit: Int) async throws {
        // Two files more than a batch holds: the first past it with
        // `headCopy`, the last with a carriage return its diff shows.
        let paths = (0...Self.headBatch + 1).map { "Sources/F\($0).swift" }
        let shown = "let b = 3 // x\rlet z = 4"
        let diff = paths.map { path in
            Self.changeToLineTwo(path == paths.last ? shown : "let b = 3")
                .replacingOccurrences(of: "Sources/A.swift", with: path)
        }
        var files = Dictionary(uniqueKeysWithValues: paths.map { ($0, Self.headCopy) })
        files[paths.last!] = "let a = 1\n\(shown)\nlet c = 3\n"
        let context = try Context.fixture(diff: diff.joined(), files: files)
        let found = try await ChangedLineDiagnostics.readLineBreaks(in: context, limit: limit)
        // The second batch is read only when the first leaves some of the limit.
        let unread = limit > Self.headBatch * Self.headCopy.utf8.count ? [] : [paths[Self.headBatch]]
        #expect(Set(found.keys) == Set(paths).subtracting(unread))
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
            to: "swiftformat.log",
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

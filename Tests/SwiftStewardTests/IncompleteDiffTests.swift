import DiffDiagnostics
import Foundation
import GitDiffKit
import Testing

/// What `steward changes` and `steward filter` do with a diff that may be
/// missing changed lines, as one cut short is, and with diffs that have no
/// changed lines or are damaged in a way that keeps every one.
@Suite("Commands on a diff that may be missing changed lines")
struct IncompleteDiffTests {
    /// A diff, and the reasons the parser gives for its damage.
    struct Case: Sendable, Equatable, CustomTestStringConvertible {
        var name: String
        var diff: String
        var reasons: [DamageReport.Reason]
        /// For a diff that may be missing changed lines, the first line
        /// the commands write on standard error.
        var error: String?
        /// For one that isn't, what `changes --format text` prints.
        var changes = ""
        /// Whether the diff shows a binary file, which `filter` names on
        /// standard error.
        var isBinary = false

        var testDescription: String { name }
    }

    private static let header = "diff --git a/F.swift b/F.swift\n--- a/F.swift\n+++ b/F.swift\n"
    private static let index = "index 1111111..2222222 100644\n"

    static let incomplete = [
        Case(
            name: "cut after a hunk header",
            diff: "diff --git a/F.swift b/F.swift\n" + index + "--- a/F.swift\n+++ b/F.swift\n@@ -1 +1,2 @@\n",
            reasons: [.hunkCutShort],
            error: "The diff is damaged at line 6 (F.swift): a hunk ends before its line counts are used up."
        ),
        Case(
            name: "cut in a hunk",
            diff: header + "@@ -1,3 +1,4 @@\n one\n+two\n",
            reasons: [.hunkCutShort],
            error: "The diff is damaged at line 7 (F.swift): a hunk ends before its line counts are used up."
        ),
        Case(
            name: "cut before the next file",
            diff: header + "@@ -1,2 +1,3 @@\n one\n+two\n"
                + "diff --git a/G.swift b/G.swift\n--- a/G.swift\n+++ b/G.swift\n@@ -1 +1,2 @@\n one\n+two\n",
            reasons: [.hunkCutShort],
            error: "The diff is damaged at line 7 (F.swift): a hunk ends before its line counts are used up."
        ),
        Case(
            name: "a hunk header that doesn't parse",
            diff: header + "@@ -1 +1,two @@\n one\n+two\n",
            reasons: [.malformedHunkHeader],
            error: "The diff is damaged at line 4 (F.swift): an @@ line isn't a valid hunk header."
        ),
        Case(
            name: "a hunk before any file",
            diff: "@@ -1 +1,2 @@\n one\n+two\n",
            reasons: [.hunkWithoutFile],
            error: "The diff is damaged at line 1: a hunk comes before any file header."
        ),
        Case(
            // Its 65th header line is one past the parser's bound.
            name: "a file left out for its header",
            diff: "diff --git a/F.swift b/F.swift\n" + String(repeating: index, count: 64)
                + "--- a/F.swift\n+++ b/F.swift\n@@ -1 +1,2 @@\n one\n+two\n",
            reasons: [.headerTooLarge],
            error: "The diff is damaged at line 65 (F.swift): the file's header is too large."
        ),
        Case(
            name: "cut, at a path with an escape character",
            diff: #"""
                diff --git "a/F\033.swift" "b/F\033.swift"
                --- "a/F\033.swift"
                +++ "b/F\033.swift"
                @@ -1 +1,2 @@

                """#,
            reasons: [.hunkCutShort],
            error: #"The diff is damaged at line 5 (F\u{1B}.swift): a hunk ends before its line counts are used up."#
        ),
    ]

    /// Diffs whose added line has nowhere to go, as its file has no new
    /// path, which the parser doesn't report as a loss.
    static let pathless = [
        Case(
            name: "an added line under an empty +++ line",
            diff: """
                --- a/F.swift
                +++\u{20}
                @@ -1 +1,2 @@
                 one
                +two

                """,
            reasons: [.ignoredHeaderValue],
            error: "The diff adds a line to a file without a new path (a/F.swift)."
        ),
        Case(
            name: "an added line in a deleted file",
            diff: """
                diff --git a/F.swift b/F.swift
                deleted file mode 100644
                index 1111111..0000000
                --- a/F.swift
                +++ /dev/null
                @@ -1 +1,2 @@
                 one
                +two

                """,
            reasons: [],
            error: "The diff adds a line to a file without a new path (F.swift)."
        ),
    ]

    static let complete = [
        Case(name: "empty", diff: "", reasons: []),
        Case(
            name: "a mode change",
            diff: "diff --git a/run.sh b/run.sh\nold mode 100644\nnew mode 100755\n",
            reasons: []
        ),
        Case(
            name: "a pure rename",
            diff: "diff --git a/E.swift b/F.swift\nsimilarity index 100%\nrename from E.swift\nrename to F.swift\n",
            reasons: []
        ),
        Case(
            name: "an empty new file",
            diff: "diff --git a/F.swift b/F.swift\nnew file mode 100644\nindex 0000000..e69de29\n",
            reasons: []
        ),
        Case(
            name: "a binary file",
            diff: "diff --git a/x.png b/x.png\n" + index + "Binary files a/x.png and b/x.png differ\n",
            reasons: [],
            isBinary: true
        ),
        Case(
            name: "a context line without its space",
            diff: header + "@@ -1,2 +1,3 @@\none\n+two\n three\n",
            reasons: [.missingLineMarker],
            changes: "F.swift:2\n"
        ),
        Case(
            name: "a repeated no-newline marker",
            diff: header + "@@ -1 +1,2 @@\n one\n+two\n\\ No newline at end of file\n\\ No newline at end of file\n",
            reasons: [.misplacedNoNewlineMarker],
            changes: "F.swift:2\n"
        ),
        Case(
            name: "a header value that doesn't parse",
            diff: "diff --git a/F.swift b/F.swift\nindex 1111111..2222222 10064x\n--- a/F.swift\n+++ b/F.swift\n"
                + "@@ -1 +1,2 @@\n one\n+two\n",
            reasons: [.ignoredHeaderValue],
            changes: "F.swift:2\n"
        ),
        Case(
            name: "a binary patch that ends early",
            diff: "diff --git a/x.png b/x.png\n" + index + "GIT binary patch\nliteral 5\n"
                + header + "@@ -1 +1,2 @@\n one\n+two\n",
            reasons: [.malformedBinaryPatch],
            changes: "F.swift:2\n",
            isBinary: true
        ),
        Case(
            // The message's `@@` lines are text: they come before any file.
            name: "a format-patch mail whose message quotes a Coccinelle rule",
            diff: """
                From 1111111111111111111111111111111111111111 Mon Sep 17 00:00:00 2001
                From: A <a@example.com>
                Date: Thu, 1 Jan 2026 00:00:00 +0000
                Subject: [PATCH] Use the new call

                Made with this rule:

                @@
                expression e;
                @@
                - old(e)
                + new(e)
                ---
                 F.swift | 1 +
                 1 file changed, 1 insertion(+)

                diff --git a/F.swift b/F.swift
                index 5626abf..814f4a4 100644
                --- a/F.swift
                +++ b/F.swift
                @@ -1 +1,2 @@
                 one
                +two
                --\u{20}
                2.54.0

                """,
            reasons: [.malformedHunkHeader, .malformedHunkHeader],
            changes: "F.swift:2\n"
        ),
    ]

    /// A warning on line 2 of F.swift, which most of the cases add.
    private static let log = "F.swift:2:1: warning: on a changed line\n"

    @Test("changes and filter fail on a diff that may be missing changed lines, as on one they can't read",
          arguments: incomplete + pathless)
    func refused(_ diff: Case) throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write(diff.diff, to: "pr.diff")
        try directory.write(Self.log, to: "build.log")
        let commands = [
            ["changes", "pr.diff"],
            ["changes", "pr.diff", "--format", "text"],
            ["filter", "build.log", "--diff", "pr.diff"],
            ["filter", "build.log", "--diff", "pr.diff", "--fail-on", "warning", "--format", "text"],
        ]
        try commands.forEach { arguments in
            let result = try CommandLineTool.outputs(arguments: arguments, in: directory.url, exitCode: 64)
            #expect(result.output.isEmpty, "\(arguments)")
            let message = try #require(diff.error)
            #expect(result.error.split(separator: "\n").first.map(String.init) == """
                Error: \(message) Changed lines may be missing from it, so it can't be used.
                """, "\(arguments)")
        }
        let unreadable = try CommandLineTool.outputs(
            arguments: ["changes", "absent.diff"],
            in: directory.url,
            exitCode: 64
        )
        #expect(unreadable.error.hasPrefix("Error: Cannot read 'absent.diff'.\n"))
    }

    @Test("a diff with no changed lines, or damaged in a way that keeps them, is read as it was",
          arguments: complete)
    func read(_ diff: Case) throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write(diff.diff, to: "pr.diff")
        try directory.write(Self.log, to: "build.log")

        let changes = try CommandLineTool.outputs(
            arguments: ["changes", "pr.diff", "--format", "text"],
            in: directory.url
        )
        #expect(changes == (diff.changes, ""))

        let notes = diff.isBinary ? """
            steward: the diff shows 'x.png' as binary, so its changed lines aren't known; its diagnostics are \
            kept whatever their line

            """ : ""
        let matched = diff.changes.isEmpty ? "" : Self.log
        let filter = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "text"],
            in: directory.url
        )
        #expect(filter == (matched, notes))
        let failing = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "text", "--fail-on", "warning"],
            in: directory.url,
            exitCode: matched.isEmpty ? 0 : 1
        )
        #expect(failing == (matched, notes))
    }

    @Test("whether a diff may be missing changed lines doesn't depend on how it's cut into chunks",
          arguments: incomplete + pathless + complete, [1, 3, 17, 4096])
    func chunking(_ diff: Case, chunkSize: Int) {
        let bytes = Array(diff.diff.utf8)
        var parser = DiffEventParser(consumer: DiffSummary.Collector())
        stride(from: 0, to: bytes.count, by: chunkSize).forEach { start in
            parser.consume(bytes[start..<min(start + chunkSize, bytes.count)])
        }
        let damage = parser.finalize().summary.damage
        #expect(damage == DiffSummary(diff: diff.diff).damage)
        #expect(damage.map(\.reason) == diff.reasons)
        #expect(damage.contains(where: \.losesChangedLines) == (diff.error != nil && !Self.pathless.contains(diff)))
    }
}

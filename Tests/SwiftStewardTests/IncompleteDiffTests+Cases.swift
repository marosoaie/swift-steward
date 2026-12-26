import GitDiffKit

/// The diffs the commands are run on: ones that may be missing changed
/// lines, and ones that aren't.
extension IncompleteDiffTests {
    private static let header = """
        diff --git a/F.swift b/F.swift
        --- a/F.swift
        +++ b/F.swift
        """
    private static let index = "index 1111111..2222222 100644"

    static let incomplete = [
        Case(
            name: "cut after a hunk header",
            diff: """
                diff --git a/F.swift b/F.swift
                \(index)
                --- a/F.swift
                +++ b/F.swift
                @@ -1 +1,2 @@

                """,
            reasons: [.hunkCutShort],
            error: "The diff is damaged at line 6 (F.swift): a hunk ends before its line counts are used up."
        ),
        Case(
            name: "cut in a hunk",
            diff: """
                \(header)
                @@ -1,3 +1,4 @@
                 one
                +two

                """,
            reasons: [.hunkCutShort],
            error: "The diff is damaged at line 7 (F.swift): a hunk ends before its line counts are used up."
        ),
        Case(
            name: "cut before the next file",
            diff: """
                \(header)
                @@ -1,2 +1,3 @@
                 one
                +two
                diff --git a/G.swift b/G.swift
                --- a/G.swift
                +++ b/G.swift
                @@ -1 +1,2 @@
                 one
                +two

                """,
            reasons: [.hunkCutShort],
            error: "The diff is damaged at line 7 (F.swift): a hunk ends before its line counts are used up."
        ),
        Case(
            name: "a hunk header that doesn't parse",
            diff: """
                \(header)
                @@ -1 +1,two @@
                 one
                +two

                """,
            reasons: [.malformedHunkHeader],
            error: "The diff is damaged at line 4 (F.swift): an @@ line isn't a valid hunk header."
        ),
        Case(
            name: "a hunk before any file",
            diff: """
                @@ -1 +1,2 @@
                 one
                +two

                """,
            reasons: [.hunkWithoutFile],
            error: "The diff is damaged at line 1: a hunk comes before any file header."
        ),
        Case(
            // Its 65th header line is one past the parser's bound.
            name: "a file left out for its header",
            diff: """
                diff --git a/F.swift b/F.swift
                \(Array(repeating: index, count: 64).joined(separator: "\n"))
                --- a/F.swift
                +++ b/F.swift
                @@ -1 +1,2 @@
                 one
                +two

                """,
            reasons: [.headerTooLarge],
            error: "The diff is damaged at line 65 (F.swift): the file's header is too large."
        ),
        Case(
            // A combined diff's hunk header has one more `@` on each side
            // than the diff has parents.
            name: "a file left out for its parents",
            diff: """
                diff --cc F.swift
                index \(Array(repeating: "1111111", count: 65).joined(separator: ","))..2222222
                --- a/F.swift
                +++ b/F.swift
                \(String(repeating: "@", count: 66)) \(String(repeating: "-1 ", count: 65))+1,2 \
                \(String(repeating: "@", count: 66))
                \(String(repeating: " ", count: 65))one
                \(String(repeating: "+", count: 65))two

                """,
            reasons: [.tooManyParents],
            error: "The diff is damaged at line 5 (F.swift): a combined diff has more than 64 parents."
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
            diff: """
                diff --git a/run.sh b/run.sh
                old mode 100644
                new mode 100755

                """,
            reasons: []
        ),
        Case(
            name: "a pure rename",
            diff: """
                diff --git a/E.swift b/F.swift
                similarity index 100%
                rename from E.swift
                rename to F.swift

                """,
            reasons: []
        ),
        Case(
            name: "an empty new file",
            diff: """
                diff --git a/F.swift b/F.swift
                new file mode 100644
                index 0000000..e69de29

                """,
            reasons: []
        ),
        Case(
            name: "a binary file",
            diff: """
                diff --git a/x.png b/x.png
                \(index)
                Binary files a/x.png and b/x.png differ

                """,
            reasons: [],
            isBinary: true
        ),
        Case(
            name: "a context line without its space",
            diff: """
                \(header)
                @@ -1,2 +1,3 @@
                one
                +two
                 three

                """,
            reasons: [.missingLineMarker],
            changes: "F.swift:2\n"
        ),
        Case(
            name: "a repeated no-newline marker",
            diff: """
                \(header)
                @@ -1 +1,2 @@
                 one
                +two
                \\ No newline at end of file
                \\ No newline at end of file

                """,
            reasons: [.misplacedNoNewlineMarker],
            changes: "F.swift:2\n"
        ),
        Case(
            name: "a header value that doesn't parse",
            diff: """
                diff --git a/F.swift b/F.swift
                index 1111111..2222222 10064x
                --- a/F.swift
                +++ b/F.swift
                @@ -1 +1,2 @@
                 one
                +two

                """,
            reasons: [.ignoredHeaderValue],
            changes: "F.swift:2\n"
        ),
        Case(
            name: "a binary patch that ends early",
            diff: """
                diff --git a/x.png b/x.png
                \(index)
                GIT binary patch
                literal 5
                \(header)
                @@ -1 +1,2 @@
                 one
                +two

                """,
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
}

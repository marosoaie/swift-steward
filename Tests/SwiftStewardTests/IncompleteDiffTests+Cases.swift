import GitDiffKit

/// The diffs the commands are run on: ones that may be missing changed
/// lines, and ones that aren't.
extension IncompleteDiffTests {
    static let header = """
        diff --git a/F.swift b/F.swift
        --- a/F.swift
        +++ b/F.swift
        """
    static let index = "index 1111111..2222222 100644"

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
            error: "The diff is damaged at line 6 (F.swift): a hunk ends before its line counts are used up.",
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
            error: "The diff is damaged at line 7 (F.swift): a hunk ends before its line counts are used up.",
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
            error: "The diff is damaged at line 7 (F.swift): a hunk ends before its line counts are used up.",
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
            error: "The diff is damaged at line 4 (F.swift): an @@ line isn't a valid hunk header.",
        ),
        Case(
            name: "a hunk before any file",
            diff: """
                @@ -1 +1,2 @@
                 one
                +two

                """,
            reasons: [.hunkWithoutFile],
            error: "The diff is damaged at line 1: a hunk comes before any file header.",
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
            error: "The diff is damaged at line 65 (F.swift): the file's header is too large.",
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
            error: "The diff is damaged at line 5 (F.swift): a combined diff has more than 64 parents.",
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
            error: #"The diff is damaged at line 5 (F\u{1B}.swift): a hunk ends before its line counts are used up."#,
        ),
        Case(
            // The first place changed lines may be missing is the one named.
            name: "a hunk cut short, then a file cut after its +++ line",
            diff: """
                \(header)
                @@ -1,2 +1,3 @@
                 one
                +two
                diff --git a/G.swift b/G.swift
                --- a/G.swift
                +++ b/G.swift

                """,
            reasons: [.hunkCutShort],
            error: "The diff is damaged at line 7 (F.swift): a hunk ends before its line counts are used up.",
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
            error: "The diff adds a line to a file without a new path (a/F.swift).",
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
            error: "The diff adds a line to a file without a new path (F.swift).",
        ),
    ]

    /// Diffs cut after a file's `---` or `+++` line, which the parser
    /// doesn't report as damage: git writes those lines only before a hunk.
    static let hunkless = [
        Case(
            name: "cut after the --- line",
            diff: """
                diff --git a/F.swift b/F.swift
                \(index)
                --- a/F.swift

                """,
            reasons: [],
            error: "The diff has a --- or +++ line for a file but no hunk after it (F.swift).",
        ),
        Case(
            name: "cut after the +++ line",
            diff: """
                diff --git a/F.swift b/F.swift
                \(index)
                --- a/F.swift
                +++ b/F.swift

                """,
            reasons: [],
            error: "The diff has a --- or +++ line for a file but no hunk after it (F.swift).",
        ),
        Case(
            name: "cut after the --- line, before the next file",
            diff: """
                diff --git a/F.swift b/F.swift
                \(index)
                --- a/F.swift
                diff --git a/G.swift b/G.swift
                --- a/G.swift
                +++ b/G.swift
                @@ -1 +1,2 @@
                 one
                +two

                """,
            reasons: [],
            error: "The diff has a --- or +++ line for a file but no hunk after it (F.swift).",
        ),
        Case(
            name: "cut after the +++ line, before the next file",
            diff: """
                diff --git a/F.swift b/F.swift
                \(index)
                --- a/F.swift
                +++ b/F.swift
                diff --git a/G.swift b/G.swift
                --- a/G.swift
                +++ b/G.swift
                @@ -1 +1,2 @@
                 one
                +two

                """,
            reasons: [],
            error: "The diff has a --- or +++ line for a file but no hunk after it (F.swift).",
        ),
    ]
}

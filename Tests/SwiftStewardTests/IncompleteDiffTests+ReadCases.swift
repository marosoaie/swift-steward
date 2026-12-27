import GitDiffKit

/// The diffs the commands read as before: ones with no changed lines, as
/// git writes them, and ones damaged in a way that keeps every one.
extension IncompleteDiffTests {
    static let complete = [
        Case(name: "empty", diff: "", reasons: []),
        Case(
            name: "a mode change",
            diff: """
                diff --git a/run.sh b/run.sh
                old mode 100644
                new mode 100755

                """,
            reasons: [],
        ),
        Case(
            name: "a pure rename",
            diff: """
                diff --git a/E.swift b/F.swift
                similarity index 100%
                rename from E.swift
                rename to F.swift

                """,
            reasons: [],
        ),
        Case(
            name: "an empty new file",
            diff: """
                diff --git a/F.swift b/F.swift
                new file mode 100644
                index 0000000..e69de29

                """,
            reasons: [],
        ),
        Case(
            name: "a binary file",
            diff: """
                diff --git a/x.png b/x.png
                \(index)
                Binary files a/x.png and b/x.png differ

                """,
            reasons: [],
            isBinary: true,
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
            changes: "F.swift:2\n",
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
            changes: "F.swift:2\n",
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
            changes: "F.swift:2\n",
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
            isBinary: true,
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
            changes: "F.swift:2\n",
        ),
        Case(
            name: "a deleted empty file",
            diff: """
                diff --git a/F.swift b/F.swift
                deleted file mode 100644
                index e69de29..0000000

                """,
            reasons: [],
        ),
        Case(
            name: "a copy",
            diff: """
                diff --git a/E.swift b/F.swift
                similarity index 100%
                copy from E.swift
                copy to F.swift

                """,
            reasons: [],
        ),
        Case(
            name: "a binary patch",
            diff: """
                diff --git a/x.png b/x.png
                index f584f40..6bf43ff 100644
                GIT binary patch
                literal 6
                NcmeAS@N;Ki0sscv0dW8T

                literal 6
                NcmeAS@N;Ki1ONuw0dN2S


                """,
            reasons: [],
            isBinary: true,
        ),
        Case(
            name: "a submodule's log",
            diff: """
                Submodule sub ff35e5a..e53ec36:
                  > Update

                """,
            reasons: [],
        ),
        Case(
            // Its hunks give no lines, so it matches nothing.
            name: "a combined diff during a conflict",
            diff: """
                diff --cc F.swift
                index 2ea2881,5344734..0000000
                --- a/F.swift
                +++ b/F.swift
                @@@ -1,2 -1,2 +1,6 @@@
                  one
                ++<<<<<<< HEAD
                 +main
                ++=======
                + side
                ++>>>>>>> side

                """,
            reasons: [],
        ),
    ]
}

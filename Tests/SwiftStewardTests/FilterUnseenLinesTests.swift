import Foundation
import Testing

/// How `steward filter` keeps the diagnostics of a file whose changed lines
/// the diff doesn't show: a binary file, and a symbolic link it adds.
@Suite("Filter's files with unseen lines")
struct FilterUnseenLinesTests {
    @Test("a file the diff shows as binary keeps its diagnostics whatever their line, and is named on standard error")
    func binaryFile() throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write("""
            diff --git a/Sources/App/b.swift b/Sources/App/b.swift
            new file mode 100644
            index 0000000..1111111
            Binary files /dev/null and b/Sources/App/b.swift differ

            """ + FilterPathTests.newFile("Sources/App/c.swift"), to: "pr.diff")
        try directory.write("""
            /ci/Sources/App/b.swift:12:3: warning: in a binary file
            /ci/Sources/App/c.swift:9:1: warning: off the changed lines

            """, to: "build.log")

        let result = try CommandLineTool.outputs(
            arguments: [
                "filter",
                "build.log",
                "--diff",
                "pr.diff",
                "--format",
                "text",
                "--repo-root",
                "/ci",
                "--fail-on",
                "warning",
            ],
            in: directory.url,
            exitCode: 1,
        )
        #expect(result.output == "Sources/App/b.swift:12:3: warning: in a binary file\n")
        #expect(result.error == """
            steward: the diff shows 'Sources/App/b.swift' as binary, so its changed lines aren't known; its \
            diagnostics are kept whatever their line

            """)
    }

    @Test("a symbolic link the diff adds keeps its diagnostics whatever their line, and is named on standard error")
    func symbolicLink() throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write("""
            diff --git a/Sources/App/e.swift b/Sources/App/e.swift
            new file mode 120000
            index 0000000..1111111
            --- /dev/null
            +++ b/Sources/App/e.swift
            @@ -0,0 +1 @@
            +../../Other/payload.txt
            \\ No newline at end of file

            """, to: "pr.diff")
        try directory.write("/ci/Sources/App/e.swift:2:9: warning: through the link\n", to: "build.log")

        let result = try CommandLineTool.outputs(
            arguments: [
                "filter",
                "build.log",
                "--diff",
                "pr.diff",
                "--format",
                "text",
                "--repo-root",
                "/ci",
                "--fail-on",
                "warning",
            ],
            in: directory.url,
            exitCode: 1,
        )
        #expect(result.output == "Sources/App/e.swift:2:9: warning: through the link\n")
        #expect(result.error == """
            steward: the diff adds or changes 'Sources/App/e.swift' as a symbolic link; its diagnostics, and \
            those of paths under it, are kept whatever their line

            """)
    }

    @Test("a path under a directory link the diff adds, from the root or the top level, keeps its diagnostics")
    func underDirectoryLink() throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write("""
            diff --git a/Sources/App/linked b/Sources/App/linked
            new file mode 120000
            index 0000000..1111111
            --- /dev/null
            +++ b/Sources/App/linked
            @@ -0,0 +1 @@
            +../../Other/sub
            \\ No newline at end of file

            """, to: "pr.diff")
        try directory.write("""
            /ci/Sources/App/linked/payload.swift:2:7: warning: under the link
            Sources/App/linked/other.swift:3:1: warning: under the link, from the top level
            /ci/Sources/App/linkedness.swift:4:1: warning: beside the link
            /elsewhere/Sources/App/linked/far.swift:5:1: warning: from another checkout

            """, to: "build.log")

        let result = try CommandLineTool.outputs(
            arguments: [
                "filter",
                "build.log",
                "--diff",
                "pr.diff",
                "--format",
                "text",
                "--repo-root",
                "/ci",
                "--fail-on",
                "warning",
            ],
            in: directory.url,
            exitCode: 1,
        )
        #expect(result.output == """
            Sources/App/linked/other.swift:3:1: warning: under the link, from the top level
            Sources/App/linked/payload.swift:2:7: warning: under the link

            """)
    }
}

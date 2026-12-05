import Foundation
import Testing

/// How `steward filter` names a submodule the diff adds or changes, whose
/// files' lines it doesn't show.
@Suite("Filter's submodules")
struct FilterSubmoduleTests {
    /// What the command prints for the diff of a submodule at
    /// `Sources/vendor` that the pull request adds, or moves to another
    /// commit, and a log of a warning under it, failing on warnings.
    private func filter(
        isAdded: Bool,
        repoRoot: Bool = true,
        exitCode: Int32
    ) throws -> (output: String, error: String) {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        let commit = "2222222222222222222222222222222222222222"
        let diff = isAdded
            ? """
                diff --git a/Sources/vendor b/Sources/vendor
                new file mode 160000
                index 0000000..2222222
                --- /dev/null
                +++ b/Sources/vendor
                @@ -0,0 +1 @@
                +Subproject commit \(commit)

                """
            : """
                diff --git a/Sources/vendor b/Sources/vendor
                index 1111111..2222222 160000
                --- a/Sources/vendor
                +++ b/Sources/vendor
                @@ -1 +1 @@
                -Subproject commit 1111111111111111111111111111111111111111
                +Subproject commit \(commit)

                """
        try directory.write(diff, to: "pr.diff")
        try directory.write("/ci/Sources/vendor/s.swift:2:6: warning: in the submodule\n", to: "build.log")
        let result = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "text", "--fail-on", "warning"]
                + (repoRoot ? ["--repo-root", "/ci"] : []),
            in: directory.url,
            exitCode: exitCode
        )
        return (result.output, result.error)
    }

    @Test("a submodule the diff adds or changes is named on standard error, and its diagnostics fail", arguments: [
        true, false,
    ])
    func submodule(isAdded: Bool) throws {
        let result = try filter(isAdded: isAdded, exitCode: 1)
        #expect(result.output.isEmpty)
        #expect(result.error == """
            steward: the diff adds or changes 'Sources/vendor' as a submodule, so its changed lines aren't known; \
            1 diagnostic under it can't be matched

            """)
    }

    @Test("without --repo-root, an absolute path that holds the submodule's counts under it")
    func submoduleWithoutRoot() throws {
        let result = try filter(isAdded: true, repoRoot: false, exitCode: 1)
        #expect(result.error.contains("1 diagnostic under it can't be matched"))
    }
}

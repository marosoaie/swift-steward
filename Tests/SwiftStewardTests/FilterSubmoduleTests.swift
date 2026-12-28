import Foundation
import Testing

/// How `steward filter` names a submodule the diff adds or changes, whose
/// files' lines it doesn't show.
@Suite("Filter's submodules")
struct FilterSubmoduleTests {
    /// What the command prints for the diff of a submodule at
    /// `Sources/vendor` that the pull request adds, or moves to another
    /// commit, and `log`, by default a warning under it, failing on
    /// warnings.
    private func filter(
        isAdded: Bool,
        repoRoot: String? = "/ci",
        otherFiles: String = "",
        log: String = "/ci/Sources/vendor/s.swift:2:6: warning: in the submodule\n",
        exitCode: Int32,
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
        try directory.write(diff + otherFiles, to: "pr.diff")
        try directory.write(log, to: "build.log")
        let result = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "text", "--fail-on", "warning"]
                + (repoRoot.map { ["--repo-root", $0] } ?? []),
            in: directory.url,
            exitCode: exitCode,
        )
        return (result.output, result.error)
    }

    @Test("a submodule the diff adds or changes is named on standard error, and its diagnostics fail", arguments: [
        true,
        false,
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
        let result = try filter(isAdded: true, repoRoot: nil, exitCode: 1)
        #expect(result.error.contains("1 diagnostic under it can't be matched"))
    }

    @Test("a path under --repo-root is read from the root, so a submodule's path in the root's own doesn't count")
    func submoduleInRoot() throws {
        let result = try filter(
            isAdded: false,
            repoRoot: "/ci/Sources/vendor/app",
            log: "/ci/Sources/vendor/app/Other.swift:2:6: warning: elsewhere\n",
            exitCode: 0,
        )
        #expect(result.error == """
            steward: the diff adds or changes 'Sources/vendor' as a submodule, so its changed lines aren't known; \
            0 diagnostics under it can't be matched

            """)
    }

    @Test("a path under --repo-root counts when it starts with the submodule's from the root, a relative one wherever")
    func submoduleFromRoot() throws {
        let result = try filter(
            isAdded: false,
            log: "/ci/Packages/K/Sources/vendor/y.swift:2:6: warning: elsewhere\n"
                + "/ci/../ci/Packages/K/Sources/vendor/y.swift:3:1: warning: elsewhere\n"
                + "/ci/../ci/Sources/vendor/s.swift:2:6: warning: in the submodule\n"
                + "/ci/Sources/vendor/../App/x.h:2:6: warning: out of it\n"
                + "ci/Sources/vendor/t.swift:2:6: warning: in the submodule, from above the checkout\n"
                + "ci/Sources/vendor/u.swift:2:6: warning: in the submodule, from above the checkout\n",
            exitCode: 1,
        )
        #expect(result.error.hasSuffix("3 diagnostics under it can't be matched\n"), "\(result.error)")
    }

    @Test("an unchanged line in a more specific file does not fail the submodule check")
    func unchangedOutsideSubmodule() throws {
        let path = "App/Sources/vendor/A.swift"
        let diff = """
            diff --git a/\(path) b/\(path)
            --- a/\(path)
            +++ b/\(path)
            @@ -1 +1,2 @@
             first
            +second

            """
        let log = "/other/checkout/\(path):1:5: warning: unchanged\n"
        let result = try filter(isAdded: false, otherFiles: diff, log: log, exitCode: 0)
        #expect(result.output.isEmpty)
        #expect(result.error.contains("0 diagnostics under it"), "\(result.error)")
    }

    @Test("a matched warning is not counted under a namesake submodule", arguments: [false, true])
    func matchedOutsideSubmodule(binary: Bool) throws {
        let path = "App/Sources/vendor/A.swift"
        let body = binary ? "Binary files a/\(path) and b/\(path) differ" : """
            --- a/\(path)
            +++ b/\(path)
            @@ -1 +1,2 @@
             first
            +second
            """
        let result = try filter(
            isAdded: false,
            otherFiles: "diff --git a/\(path) b/\(path)\n\(body)\n",
            log: """
                /other/checkout/\(path):2:5: warning: changed
                /other/checkout/Sources/vendor/A.swift:2:5: warning: changed

                """,
            exitCode: 1,
        )
        #expect(result.output == "\(path):2:5: warning: changed\n")
        #expect(result.error.contains("1 diagnostic under it can't be matched"), "\(result.error)")
    }
}

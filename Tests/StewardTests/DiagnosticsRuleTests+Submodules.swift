import Foundation
@testable import Steward
import StewardTesting
import Testing

/// The rule on submodules the pull request adds or changes, whose files'
/// lines no diff shows.
extension DiagnosticsRuleTests {
    /// The diff of a submodule at `Sources/vendor` that the pull request
    /// adds, or moves to another commit.
    static func submoduleDiff(isAdded: Bool) -> String {
        let old = "1111111111111111111111111111111111111111"
        let new = "2222222222222222222222222222222222222222"
        return isAdded
            ? """
                diff --git a/Sources/vendor b/Sources/vendor
                new file mode 160000
                index 0000000..2222222
                --- /dev/null
                +++ b/Sources/vendor
                @@ -0,0 +1 @@
                +Subproject commit \(new)

                """
            : """
                diff --git a/Sources/vendor b/Sources/vendor
                index 1111111..2222222 160000
                --- a/Sources/vendor
                +++ b/Sources/vendor
                @@ -1 +1 @@
                -Subproject commit \(old)
                +Subproject commit \(new)

                """
    }

    @Test(
        "a submodule the pull request adds or changes is a finding, of its most severe diagnostic's kind",
        arguments: [true, false]
    )
    func submoduleWithDiagnostics(isAdded: Bool) async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let context = try Context.fixture(diff: Self.submoduleDiff(isAdded: isAdded))
        let path = try reports.write("""
            /workspace/Sources/vendor/s.swift:2:6: warning: in the submodule
            Sources/vendor/t.swift:4:1: note: also in it

            """, to: "build.log")

        let (failing, _) = try await run([.xcodebuild(path)], failingOn: .warning, in: context)
        #expect(failing.map(\.kind) == [.failure])
        #expect(failing.map(\.location) == [Location(path: "Sources/vendor")])
        #expect(failing.map(\.text) == ["""
            `Sources/vendor` is a submodule the pull request adds or changes, so which of its lines changed \
            can't be known, and 2 diagnostics under it, the most severe a warning, aren't matched.
            """])
        let (warning, _) = try await run([.xcodebuild(path)], failingOn: .error, in: context)
        #expect(warning.map(\.kind) == [.warning])
    }

    @Test("a submodule the pull request changes with no diagnostic under it is a message")
    func submoduleWithoutDiagnostics() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let context = try Context.fixture(diff: Self.submoduleDiff(isAdded: false))
        let path = try reports.write("/workspace/Other.swift:2:6: warning: elsewhere\n", to: "build.log")

        let (findings, _) = try await run([.xcodebuild(path)], failingOn: .warning, in: context)
        #expect(findings.map(\.kind) == [.message])
        #expect(findings.map(\.text) == ["""
            `Sources/vendor` is a submodule the pull request adds or changes, so which of its lines changed \
            can't be known. No report has a diagnostic under it.
            """])
    }

    /// Whether the temporary directory's volume reads names in any case.
    static let isCaseInsensitive: Bool = {
        let name = FileManager.default.temporaryDirectory.appendingPathComponent("Case-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: name) }
        guard (try? Data().write(to: name)) != nil else { return false }
        return FileManager.default.fileExists(atPath: name.path.uppercased())
    }()

    @Test("a diagnostic under a changed submodule counts however its path is spelled", arguments: [
        "climb", "other checkout", "absolute link", "relative link", "case",
    ])
    func submoduleSpellings(spelling: String) async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = reports.directory.appendingPathComponent("checkout")
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources/vendor"),
            withIntermediateDirectories: true
        )
        try Data("let s = 1\nlet t = 2\n".utf8).write(to: workspace.appendingPathComponent("Sources/vendor/s.swift"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("Alias").path,
            withDestinationPath: "Sources/vendor"
        )
        let paths = [
            "climb": "\(workspace.path)/../\(workspace.lastPathComponent)/Sources/vendor/s.swift",
            "other checkout": "/elsewhere/ci/Sources/vendor/s.swift",
            "absolute link": "\(workspace.path)/Alias/s.swift",
            "relative link": "Alias/s.swift",
            "case": "\(workspace.path)/sources/Vendor/s.swift",
        ]
        guard spelling != "case" || Self.isCaseInsensitive, let logPath = paths[spelling] else { return }
        let context = try Context.fixture(diff: Self.submoduleDiff(isAdded: true), workspace: workspace.path)
        let log = try reports.write("\(logPath):2:6: warning: in the submodule\n", to: "build.log")

        let (findings, _) = try await run([.xcodebuild(log)], failingOn: .warning, in: context)
        #expect(findings.map(\.kind) == [.failure])
        #expect(findings.first?.text.contains("1 diagnostic under it") == true, "\(findings)")
    }
}

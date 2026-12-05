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

    @Test(
        "a diagnostic outside a changed submodule doesn't count under it, though its path holds the submodule's",
        arguments: ["in the checkout", "relative, in the checkout", "under a root that holds it"]
    )
    func submoduleNamedOutside(place: String) async throws {
        let reports = try Reports()
        defer { reports.remove() }
        // A checkout whose own path holds the submodule's.
        let workspace = reports.directory.appendingPathComponent("Sources/vendor/checkout")
        let other = workspace.appendingPathComponent("Packages/K/Sources/vendor")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources/vendor"),
            withIntermediateDirectories: true
        )
        try Data("let y = 1\n".utf8).write(to: other.appendingPathComponent("y.swift"))
        let paths = [
            "in the checkout": "\(workspace.path)/Packages/K/Sources/vendor/y.swift",
            "relative, in the checkout": "Packages/K/Sources/vendor/y.swift",
            "under a root that holds it": "\(workspace.path)/Gone.swift",
        ]
        let logPath = try #require(paths[place])
        let context = try Context.fixture(diff: Self.submoduleDiff(isAdded: false), workspace: workspace.path)
        let log = try reports.write("\(logPath):1:5: warning: elsewhere\n", to: "build.log")

        let (findings, _) = try await run([.xcodebuild(log)], failingOn: .warning, in: context)
        #expect(findings.map(\.kind) == [.message])
        #expect(findings.first?.text.hasSuffix("No report has a diagnostic under it.") == true, "\(findings)")
    }

    @Test("a log that names a file deep in the checkout many times takes about as long with a submodule changed")
    func submoduleWithDeepFile() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = reports.directory.appendingPathComponent("checkout")
        let deep = Array(repeating: "d", count: 300).joined(separator: "/")
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent(deep),
            withIntermediateDirectories: true
        )
        try Data().write(to: workspace.appendingPathComponent("\(deep)/f.swift"))
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources/vendor"),
            withIntermediateDirectories: true
        )
        let log = try reports.write(
            (1...1_000).map { "\(workspace.path)/\(deep)/f.swift:1:\($0): warning: w\n" }.joined(),
            to: "build.log"
        )
        let clock = ContinuousClock()
        let time = { (diff: String) in
            let context = try Context.fixture(diff: diff, workspace: workspace.path)
            let start = clock.now
            let (findings, _) = try await self.run([.xcodebuild(log)], failingOn: .warning, in: context)
            return (findings, clock.now - start)
        }

        let (unchanged, plain) = try await time("")
        let (findings, withSubmodule) = try await time(Self.submoduleDiff(isAdded: false))
        // It took about a hundred times as long, some 30 seconds, when each
        // diagnostic's file was placed again, its directories each asked.
        #expect(withSubmodule < plain * 5 + .seconds(1), "\(withSubmodule) against \(plain)")
        #expect(unchanged.isEmpty)
        #expect(findings.map(\.kind) == [.message])
    }
}

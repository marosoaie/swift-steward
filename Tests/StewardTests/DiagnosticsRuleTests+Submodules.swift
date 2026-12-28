import Foundation
import StewardTesting
import Testing
@testable import Steward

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
        arguments: [true, false],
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

    @Test("an unchanged line in a more specific file does not fail the submodule check")
    func unchangedOutsideSubmodule() async throws {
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
        let reports = try Reports()
        defer { reports.remove() }
        let context = try Context.fixture(diff: Self.submoduleDiff(isAdded: false) + diff)
        let report = try reports.write(log, to: "build.log")
        let (findings, _) = try await run([.xcodebuild(report)], failingOn: .warning, in: context)
        #expect(findings.map(\.kind) == [.message])
    }

    @Test("a matched warning cannot raise the severity of a namesake submodule", arguments: [false, true])
    func matchedOutsideSubmodule(binary: Bool) async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let path = "App/Sources/vendor/A.swift"
        let body = binary ? "Binary files a/\(path) and b/\(path) differ" : """
            --- a/\(path)
            +++ b/\(path)
            @@ -1 +1,2 @@
             first
            +second
            """
        let diff = """
            \(Self.submoduleDiff(isAdded: false))\
            diff --git a/\(path) b/\(path)
            \(body)

            """
        let context = try Context.fixture(diff: diff)
        let log = try reports.write("/other/checkout/\(path):2:5: warning: changed\n", to: "build.log")
        let (findings, _) = try await run([.xcodebuild(log)], failingOn: .warning, in: context)
        #expect(findings.map(\.kind) == [.failure, .message])
        #expect(findings.first?.location?.path == path)
        #expect(findings.last?.text.contains("No report has a diagnostic under it.") == true)
    }

    /// Whether the temporary directory's volume reads names in any case.
    static let isCaseInsensitive: Bool = {
        let name = FileManager.default.temporaryDirectory.appendingPathComponent("Case-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: name) }
        guard (try? Data().write(to: name)) != nil else { return false }
        return FileManager.default.fileExists(atPath: name.path.uppercased())
    }()

    @Test("a diagnostic under a changed submodule counts however its path is spelled", arguments: [
        "link out of it",
        "from above the checkout",
        "relative link and `..`",
        "missing directory, `..` and a link",
        "climb",
        "other checkout",
        "absolute link",
        "relative link",
        "case",
    ])
    func submoduleSpellings(spelling: String) async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = reports.directory.appendingPathComponent("checkout")
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources/vendor"),
            withIntermediateDirectories: true,
        )
        try Data("let s = 1\nlet t = 2\n".utf8).write(to: workspace.appendingPathComponent("Sources/vendor/s.swift"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("Alias").path,
            withDestinationPath: "Sources/vendor",
        )
        // A link into the submodule, read from its target by a `..`.
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources/vendor/deep"),
            withIntermediateDirectories: true,
        )
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("DL").path,
            withDestinationPath: "Sources/vendor/deep",
        )
        // A link in the submodule to a file outside it.
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Other"),
            withIntermediateDirectories: true,
        )
        try Data("let o = 1\nlet p = 2\n".utf8).write(to: workspace.appendingPathComponent("Other/o.swift"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("Sources/vendor/l.swift").path,
            withDestinationPath: "../../Other/o.swift",
        )
        let paths = [
            "link out of it": "\(workspace.path)/Sources/vendor/l.swift",
            "from above the checkout": "\(workspace.lastPathComponent)/Sources/vendor/s.swift",
            "relative link and `..`": "DL/../s.swift",
            "missing directory, `..` and a link": "gone/../Alias/s.swift",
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
        arguments: [
            "in the checkout",
            "relative, in the checkout",
            "under a root that holds it",
            "with the submodule's directory missing",
            "through a link and `..`",
            "relative, through a link and `..`",
            "climbing out of it",
            "relative, climbing out of it",
        ],
    )
    func submoduleNamedOutside(place: String) async throws {
        let reports = try Reports()
        defer { reports.remove() }
        // A checkout whose own path holds the submodule's.
        let workspace = reports.directory.appendingPathComponent("Sources/vendor/checkout")
        let other = workspace.appendingPathComponent("Packages/K/Sources/vendor")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        if place != "with the submodule's directory missing" {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent("Sources/vendor"),
                withIntermediateDirectories: true,
            )
        }
        try Data("let y = 1\n".utf8).write(to: other.appendingPathComponent("y.swift"))
        // `LK/..` is `Packages`, which the system reads, not `.`.
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("LK").path,
            withDestinationPath: "Packages/K",
        )
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Packages/Sources/vendor"),
            withIntermediateDirectories: true,
        )
        try Data().write(to: workspace.appendingPathComponent("Packages/Sources/vendor/z.swift"))
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources/App"),
            withIntermediateDirectories: true,
        )
        try Data().write(to: workspace.appendingPathComponent("Sources/App/x.h"))
        let paths = [
            "in the checkout": "\(workspace.path)/Packages/K/Sources/vendor/y.swift",
            "relative, in the checkout": "Packages/K/Sources/vendor/y.swift",
            "under a root that holds it": "\(workspace.path)/Gone.swift",
            "with the submodule's directory missing": "\(workspace.path)/Packages/K/Sources/vendor/y.swift",
            "through a link and `..`": "\(workspace.path)/LK/../Sources/vendor/z.swift",
            "relative, through a link and `..`": "LK/../Sources/vendor/z.swift",
            "climbing out of it": "\(workspace.path)/Sources/vendor/../App/x.h",
            "relative, climbing out of it": "Sources/vendor/../App/x.h",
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
            withIntermediateDirectories: true,
        )
        try Data().write(to: workspace.appendingPathComponent("\(deep)/f.swift"))
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources/vendor"),
            withIntermediateDirectories: true,
        )
        let log = try reports.write(
            (1...1_000).map { "\(workspace.path)/\(deep)/f.swift:1:\($0): warning: w\n" }.joined(),
            to: "build.log",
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

    @Test("a log that names many directories deep in the checkout takes about as long with submodules at many depths")
    func submodulesAtManyDepths() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = reports.directory.appendingPathComponent("checkout")
        let chain = (1...100).map { Array(repeating: "a", count: $0).joined(separator: "/") }
        let submodules = chain.map { $0 + "/s" }
        let files = (0..<1_000).map { "\(chain[99])/x\($0)/f.swift" }
        try (submodules + files.map { ($0 as NSString).deletingLastPathComponent }).forEach { path in
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(path),
                withIntermediateDirectories: true,
            )
        }
        try files.forEach { try Data().write(to: workspace.appendingPathComponent($0)) }
        let diff = submodules.map { path in
            """
            diff --git a/\(path) b/\(path)
            index 1111111..2222222 160000
            --- a/\(path)
            +++ b/\(path)
            @@ -1 +1 @@
            -Subproject commit 1111111111111111111111111111111111111111
            +Subproject commit 2222222222222222222222222222222222222222

            """
        }
        .joined()
        let log = try reports.write(files.map { "\(workspace.path)/\($0):1:1: warning: w\n" }.joined(), to: "build.log")
        let clock = ContinuousClock()
        let time = { (diff: String) in
            let context = try Context.fixture(diff: diff, workspace: workspace.path)
            let start = clock.now
            let (findings, _) = try await self.run([.xcodebuild(log)], failingOn: .warning, in: context)
            return (findings, clock.now - start)
        }

        let (_, plain) = try await time("")
        let (findings, withSubmodules) = try await time(diff)
        // It took over ten times as long when each directory was asked at
        // every submodule's depth.
        #expect(withSubmodules < plain * 5 + .seconds(1), "\(withSubmodules) against \(plain)")
        #expect(findings.map(\.kind) == Array(repeating: .message, count: 100))
    }
}

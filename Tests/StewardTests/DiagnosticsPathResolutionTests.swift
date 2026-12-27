import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
import Testing
@testable import Steward

/// How the rule resolves a diagnostic's path with the checkout at hand: to
/// the file the checkout has at that path, when it has one, and otherwise to
/// every known path it ends with, as `steward filter` resolves every path.
@Suite("Resolving a diagnostic's path in the checkout")
struct DiagnosticsPathResolutionTests {
    /// The pull request adds lines 1–3 of the root-level `Foo.swift`.
    private static let changes = ChangedLineNumbers(files: ["Foo.swift": LineRangeSet([1...3])])

    /// A checkout with a root-level `Foo.swift` and an untouched namesake,
    /// `Other/Foo.swift`.
    private struct Checkout {
        let path: String

        init() throws {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("steward-checkout-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent("Other", isDirectory: true),
                withIntermediateDirectories: true,
            )
            try Data("let foo = 1\n".utf8).write(to: url.appendingPathComponent("Foo.swift"))
            try Data("let other = 1\n".utf8).write(to: url.appendingPathComponent("Other/Foo.swift"))
            path = url.path
        }

        func remove() {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private func diagnostic(_ path: String, _ line: Int) -> Diagnostic {
        Diagnostic(path: path, line: line, column: nil, severity: .warning, message: "m")
    }

    private func locations(_ diagnostics: [MatchedDiagnostic]) -> [String] {
        diagnostics.map { "\($0.path):\($0.line)" }
    }

    @Test("a diagnostic in an untouched Other/Foo.swift doesn't land on the changed root-level Foo.swift")
    func untouchedNamesake() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let diagnostics = [
            diagnostic("\(checkout.path)/Other/Foo.swift", 2),
            diagnostic("\(checkout.path)/Foo.swift", 3),
        ]

        let matches = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: Self.changes,
            workspace: checkout.path,
        )
        #expect(locations(matches.onChangedLines) == ["Foo.swift:3"])
        #expect(matches.dropped == 0)
        // `steward filter`'s matching is unchanged: it can't see the
        // checkout, so the namesake still lands by suffix.
        #expect(locations(DiagnosticMatcher.match(diagnostics, against: Self.changes, repoRoot: checkout.path))
            == ["Foo.swift:2", "Foo.swift:3"])
    }

    @Test(
        "a path the checkout has no file at, or one not in plain form, still resolves by suffix, as filter resolves it",
        arguments: ["{root}/Gone/Foo.swift", "Gone/Foo.swift", "/elsewhere/Other/Foo.swift", "./Foo.swift"],
    )
    func suffixFallback(path: String) throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let diagnostics = [diagnostic(path.replacingOccurrences(of: "{root}", with: checkout.path), 2)]

        let matches = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: Self.changes,
            workspace: checkout.path,
        )
        #expect(locations(matches.onChangedLines) == ["Foo.swift:2"])
        let filtered = DiagnosticMatcher.match(diagnostics, against: Self.changes, repoRoot: checkout.path)
        #expect(matches.onChangedLines == filtered)
    }

    @Test("a file named like another under a directory named like the checkout doesn't take its diagnostics")
    func lookAlike() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let changes = ChangedLineNumbers(files: [
            "Sources/App/Greeter.swift": LineRangeSet([1...5]),
            "myrepo/Sources/App/Greeter.swift": LineRangeSet([1...1]),
        ])
        // The log spells the workspace in a way the rule doesn't know.
        let diagnostics = [diagnostic("/home/runner/work/myrepo/myrepo/Sources/App/Greeter.swift", 3)]

        let matches = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: changes,
            workspace: checkout.path,
        )
        #expect(locations(matches.onChangedLines) == ["Sources/App/Greeter.swift:3"])
        #expect(locations(DiagnosticMatcher.match(diagnostics, against: changes)) == ["Sources/App/Greeter.swift:3"])
    }

    @Test("a log that spells the workspace with its symbolic links resolved names the checkout's files exactly")
    func resolvedWorkspace() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let link = checkout.path + "-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: checkout.path)
        defer { try? FileManager.default.removeItem(atPath: link) }
        let resolved = URL(fileURLWithPath: checkout.path).resolvingSymlinksInPath().path
        // The untouched namesake, named as a build that resolved the link
        // would name it: it mustn't land on the changed `Foo.swift`.
        let diagnostics = [diagnostic("\(resolved)/Other/Foo.swift", 2)]

        let matches = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: Self.changes,
            workspace: link,
        )
        #expect(matches.onChangedLines.isEmpty)
    }

    @Test("a path whose `..` follows a symbolic link lands on the file the system opens, not the namesake")
    func dotDotAfterLink() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        // `Other/link/..` is `Sources/..`, the checkout's root, where the
        // lexical reading gives `Other`.
        try FileManager.default.createDirectory(atPath: "\(checkout.path)/Sources", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: "\(checkout.path)/Other/link",
            withDestinationPath: "../Sources",
        )
        let logPath = "\(checkout.path)/Other/link/../Foo.swift"
        #expect(try String(contentsOfFile: logPath, encoding: .utf8) == "let foo = 1\n")

        let matches = ChangedLineDiagnostics.matched(
            [diagnostic(logPath, 2)],
            lineMap: .identity,
            changes: Self.changes,
            workspace: checkout.path,
        )
        #expect(locations(matches.onChangedLines) == ["Foo.swift:2"])
    }

    @Test("a path through `..` that names an untouched file doesn't land on a changed namesake")
    func dotDotToUntouchedFile() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        // `Other/Sub/../Foo.swift` is the untouched `Other/Foo.swift`.
        try FileManager.default.createDirectory(atPath: "\(checkout.path)/Other/Sub", withIntermediateDirectories: true)

        let matches = ChangedLineDiagnostics.matched(
            [diagnostic("\(checkout.path)/Other/Sub/../Foo.swift", 2)],
            lineMap: .identity,
            changes: Self.changes,
            workspace: checkout.path,
        )
        #expect(matches.onChangedLines.isEmpty)
    }

    @Test("a path whose `..` follows a link to a deeper directory lands on the file the system opens")
    func dotDotAfterDeepLink() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        // `Other/deep/..` is `a/b`, where the lexical reading gives `Other`.
        try FileManager.default.createDirectory(atPath: "\(checkout.path)/a/b/c", withIntermediateDirectories: true)
        try Data("let deep = 1\n".utf8).write(to: URL(fileURLWithPath: "\(checkout.path)/a/b/Foo.swift"))
        try FileManager.default.createSymbolicLink(
            atPath: "\(checkout.path)/Other/deep",
            withDestinationPath: "../a/b/c",
        )
        let logPath = "\(checkout.path)/Other/deep/../Foo.swift"
        #expect(try String(contentsOfFile: logPath, encoding: .utf8) == "let deep = 1\n")

        let matches = ChangedLineDiagnostics.matched(
            [diagnostic(logPath, 2)],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [
                "Foo.swift": LineRangeSet([1...3]),
                "a/b/Foo.swift": LineRangeSet([1...3]),
            ]),
            workspace: checkout.path,
        )
        #expect(locations(matches.onChangedLines) == ["a/b/Foo.swift:2"])
    }
}

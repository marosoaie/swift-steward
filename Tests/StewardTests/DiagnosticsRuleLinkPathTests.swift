import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
@testable import Steward
import Testing

/// The diagnostics rule's paths through links and `..`, and a file kept
/// whole whose name a log can't carry.
@Suite("The diagnostics rule's paths through links")
struct DiagnosticsRuleLinkPathTests {
    static let time = 1_700_000_000

    @Test("a path is through a changed link as the system walks it: before a `..`, and through an untouched link")
    func linksAsWalked() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["App", "Other/Subdir", "dirB"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true
            )
        }
        try Data("one\ntwo\n".utf8).write(to: workspace.appendingPathComponent("Other/payload.txt"))
        try Data("let x = 1\n".utf8).write(to: workspace.appendingPathComponent("dirB/x.swift"))
        // `App/Extra` and `T` are links the pull request adds; `L` an
        // untouched one into `T`.
        let links = [("App/Extra", "../Other/Subdir"), ("T", "dirB"), ("L", "T")]
        try links.forEach { path, target in
            try FileManager.default.createSymbolicLink(
                atPath: workspace.appendingPathComponent(path).path,
                withDestinationPath: target
            )
        }
        let diagnostics = ["App/Extra/../payload.txt", "L/x.swift", "dirB/x.swift", "/ci/App/Extra/y.swift"].map {
            Diagnostic(path: $0, line: 2, column: nil, severity: .warning, message: "m")
        }
        let matches = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: ChangedLineNumbers(),
            workspace: workspace.path,
            links: ["App/Extra", "T"]
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == [
            "App/Extra/y.swift:2", "App/payload.txt:2", "L/x.swift:2",
        ])
    }

    @Test("a file kept whole whose name a log can't carry fails the rule, as a changed text file's does")
    func unreadableWholeFile() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.write("let a = 1\n", to: "a.swift")
        let base = try repository.commit("Start", at: DiagnosticsRuleLinkPathTests.time)
        try repository.git(["switch", "--quiet", "--create", "feature"])
        let contents = Data("int a; /* \0 */\nint caf".utf8) + Data([0xE9]) + Data(";\n".utf8)
        try repository.write(contents, to: "a:1: note: b.c")
        let head = try repository.commit("Add a file", at: DiagnosticsRuleLinkPathTests.time + 100)
        try repository.git(["switch", "--quiet", "--create", "merged", base])
        let built = try repository.merge("feature", at: DiagnosticsRuleLinkPathTests.time + 200)
        try repository.write("", to: "reports/swiftlint.log")
        let context = try await Context.actions(environment: repository.actionsEnvironment(
            base: base,
            head: head,
            built: built
        ))
        #expect(context.git.filesBinaryByContent == ["a:1: note: b.c"])
        let rule = Rule.diagnosticsOnChangedLines(in: [.swiftLint("reports/swiftlint.log")])
        let log = Log(mode: .dryRun, console: RecordingConsole().console)
        let findings = try await [rule].findings(in: context, log: log)
        #expect(findings.count == 1)
        #expect(findings.first?.text.contains("`a:1: note: b.c`") == true, "\(findings)")
    }

    @Test("a path through `..` that names an untouched file in the checkout doesn't land on a changed namesake")
    func dotDotToUntouchedFile() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("lib/src"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("lib/include"),
            withIntermediateDirectories: true
        )
        try Data("int a;\n".utf8).write(to: workspace.appendingPathComponent("lib/include/a.h"))
        try Data("int a;\n".utf8).write(to: workspace.appendingPathComponent("a.h"))
        let matches = ChangedLineDiagnostics.matched(
            [Diagnostic(
                path: "\(workspace.path)/lib/src/../include/a.h",
                line: 3,
                column: nil,
                severity: .warning,
                message: "m"
            )],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["a.h": LineRangeSet([3...3])]),
            workspace: workspace.path
        )
        #expect(matches.onChangedLines.isEmpty)
    }

    @Test("long log paths take linear time against a changed link")
    func longPaths() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("a"),
            withIntermediateDirectories: true
        )
        let paths = [
            String(repeating: "a/../", count: 800) + "x.swift",
            "/q/" + String(repeating: "a/", count: 2_000) + "x.swift",
            String(repeating: "a/", count: 40_000) + "x.swift",
        ]
        let clock = ContinuousClock()
        let start = clock.now
        let matches = ChangedLineDiagnostics.matched(
            paths.map { Diagnostic(path: $0, line: 2, column: nil, severity: .warning, message: "m") },
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["App/Extra": LineRangeSet([1...1])]),
            workspace: workspace.path,
            links: ["App/Extra"]
        )
        // Each took minutes when the checks grew with the path's square or
        // cube.
        #expect(clock.now - start < .seconds(5))
        #expect(matches.onChangedLines.isEmpty)
    }
}

import BuildLogKit
import DiffDiagnostics
import Foundation
@testable import Steward
import Testing

/// Log paths that name a changed link from outside the checkout.
extension DiagnosticsRuleLinkPathTests {
    @Test("a path from the workspace that climbs above the checkout is through a changed link it names after")
    func pathAboveCheckout() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["Sources/App", "Other"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true
            )
        }
        try Data("one\ntwo\nthree\nfour\n".utf8).write(to: workspace.appendingPathComponent("Other/payload.txt"))
        let links = [("Sources/gen", "../Other"), ("Sources/App/e.swift", "../../Other/payload.txt")]
        try links.forEach { path, target in
            try FileManager.default.createSymbolicLink(
                atPath: workspace.appendingPathComponent(path).path,
                withDestinationPath: target
            )
        }
        // As a build run in a directory beside or below the checkout names
        // its files.
        let paths = [
            "../Sources/gen/payload.txt:2",
            "../\(workspace.lastPathComponent)/Sources/gen/payload.txt:3",
            "../Sources/App/e.swift:4",
        ]
        let diagnostics = paths.map { location in
            let parts = location.split(separator: ":")
            return Diagnostic(
                path: String(parts[0]), line: Int(parts[1]), column: nil, severity: .warning, message: "m"
            )
        }
        let matches = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: Set(links.map(\.0))
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" }.sorted() == [
            "Sources/App/e.swift:4", "Sources/gen/payload.txt:2", "Sources/gen/payload.txt:3",
        ])
    }

    @Test("a changed link whose path ends another changed link's doesn't hide behind it in another checkout's path")
    func nestedLinkNames() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["repo", "Other"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true
            )
        }
        try Data("one\ntwo\n".utf8).write(to: workspace.appendingPathComponent("Other/payload.txt"))
        let links = [("c", "Other"), ("repo/c", "nowhere")]
        try links.forEach { path, target in
            try FileManager.default.createSymbolicLink(
                atPath: workspace.appendingPathComponent(path).path,
                withDestinationPath: target
            )
        }
        let matches = ChangedLineDiagnostics.matched(
            [
                Diagnostic(
                    path: "/ci/work/repo/repo/c/payload.txt", line: 2, column: 1, severity: .warning, message: "m"
                ),
            ],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: Set(links.map(\.0))
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["c/payload.txt:2"])
    }
}

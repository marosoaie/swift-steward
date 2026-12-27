import BuildLogKit
import DiffDiagnostics
import Foundation
import Testing
@testable import Steward

/// Log paths that name a changed link from outside the checkout.
extension DiagnosticsRuleLinkPathTests {
    @Test("a path from the workspace that climbs above the checkout is through a changed link it names after")
    func pathAboveCheckout() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["Sources/App", "Other"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true,
            )
        }
        try Data("one\ntwo\nthree\nfour\n".utf8).write(to: workspace.appendingPathComponent("Other/payload.txt"))
        let links = [("Sources/gen", "../Other"), ("Sources/App/e.swift", "../../Other/payload.txt")]
        try links.forEach { path, target in
            try FileManager.default.createSymbolicLink(
                atPath: workspace.appendingPathComponent(path).path,
                withDestinationPath: target,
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
                path: String(parts[0]),
                line: Int(parts[1]),
                column: nil,
                severity: .warning,
                message: "m",
            )
        }
        let matches = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: Set(links.map(\.0)),
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" }.sorted() == [
            "Sources/App/e.swift:4",
            "Sources/gen/payload.txt:2",
            "Sources/gen/payload.txt:3",
        ])
    }

    @Test("a changed link whose path ends another changed link's doesn't hide behind it in another checkout's path")
    func nestedLinkNames() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["repo", "Other"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true,
            )
        }
        try Data("one\ntwo\n".utf8).write(to: workspace.appendingPathComponent("Other/payload.txt"))
        let links = [("c", "Other"), ("repo/c", "nowhere")]
        try links.forEach { path, target in
            try FileManager.default.createSymbolicLink(
                atPath: workspace.appendingPathComponent(path).path,
                withDestinationPath: target,
            )
        }
        let matches = ChangedLineDiagnostics.matched(
            [
                Diagnostic(
                    path: "/ci/work/repo/repo/c/payload.txt",
                    line: 2,
                    column: 1,
                    severity: .warning,
                    message: "m",
                ),
            ],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: Set(links.map(\.0)),
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["c/payload.txt:2"])
    }

    @Test("a changed link before a `..` counts in a path that climbs above the checkout or comes from another")
    func linkBeforeDotDotOutside() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["Sources", "Other/sub"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true,
            )
        }
        try Data("one\ntwo\nthree\nfour\n".utf8).write(to: workspace.appendingPathComponent("Other/payload.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("Sources/gen2").path,
            withDestinationPath: "../Other/sub",
        )
        let paths = [
            "../Sources/gen2/../payload.txt:2",
            "/elsewhere/checkout/Sources/gen2/../payload.txt:3",
            "\(workspace.path)/../\(workspace.lastPathComponent)/Sources/gen2/../payload.txt:4",
        ]
        let matches = ChangedLineDiagnostics.matched(
            paths.map { location in
                let parts = location.split(separator: ":")
                return Diagnostic(
                    path: String(parts[0]),
                    line: Int(parts[1]),
                    column: nil,
                    severity: .warning,
                    message: "m",
                )
            },
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: ["Sources/gen2"],
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" }.sorted() == [
            "Sources/gen2/../payload.txt:2",
            "Sources/gen2/../payload.txt:3",
            "Sources/gen2/../payload.txt:4",
        ])
    }

    @Test("a path that climbs out of the checkout and straight back in is the checkout's, not another's")
    func climbBackIntoCheckout() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let name = workspace.lastPathComponent
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Other"),
            withIntermediateDirectories: true,
        )
        for file in ["payload.txt", "Other/payload.txt"] {
            try Data("one\ntwo\nthree\nfour\n".utf8).write(to: workspace.appendingPathComponent(file))
        }
        // A changed link named like the checkout's own directory.
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent(name).path,
            withDestinationPath: "Other",
        )
        let paths = [
            "../\(name)/payload.txt:2",
            "\(workspace.path)/../\(name)/payload.txt:3",
            "../\(name)/\(name)/payload.txt:4",
        ]
        let matches = ChangedLineDiagnostics.matched(
            paths.map { location in
                let parts = location.split(separator: ":")
                return Diagnostic(
                    path: String(parts[0]),
                    line: Int(parts[1]),
                    column: nil,
                    severity: .warning,
                    message: "m",
                )
            },
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: [name],
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["\(name)/payload.txt:4"])
    }

    @Test("a path with a `..` after a changed link is placed as written, not on the file its lexical reading names")
    func dotDotAfterLinkPlacedAsWritten() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["Sources/App", "Other/sub"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true,
            )
        }
        for file in ["Sources/App/Old.swift", "Other/Old.swift"] {
            try Data(String(repeating: "let x = 1\n", count: 9).utf8).write(to: workspace.appendingPathComponent(file))
        }
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("Sources/App/gen3").path,
            withDestinationPath: "../../Other/sub",
        )
        let matches = ChangedLineDiagnostics.matched(
            ["Sources/App/gen3/../Old.swift:3", "Sources/App/Old.swift:9"].map { location in
                let parts = location.split(separator: ":")
                return Diagnostic(
                    path: String(parts[0]),
                    line: Int(parts[1]),
                    column: nil,
                    severity: .warning,
                    message: "m",
                )
            },
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["Sources/App/Old.swift": LineRangeSet([5...5])]),
            workspace: workspace.path,
            links: ["Sources/App/gen3"],
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["Sources/App/gen3/../Old.swift:3"])
    }

    @Test("an untouched link whose absolute target is in the checkout is walked on from the top level")
    func absoluteTargetInCheckout() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["Sources", "Other"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true,
            )
        }
        try Data("one\ntwo\n".utf8).write(to: workspace.appendingPathComponent("Other/payload.txt"))
        let links = [("absl", workspace.appendingPathComponent("Sources").path), ("Sources/gen", "../Other")]
        try links.forEach { path, target in
            try FileManager.default.createSymbolicLink(
                atPath: workspace.appendingPathComponent(path).path,
                withDestinationPath: target,
            )
        }
        let matches = ChangedLineDiagnostics.matched(
            [Diagnostic(path: "absl/gen/payload.txt", line: 2, column: 1, severity: .warning, message: "m")],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: ["Sources/gen"],
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["absl/gen/payload.txt:2"])
    }

    @Test("another checkout's path with a `..` after a changed link's name is kept as written; another name's isn't")
    func dotDotAfterLinkNameKept() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["Sources/App", "Other/sub"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true,
            )
        }
        try Data("one\ntwo\n".utf8).write(to: workspace.appendingPathComponent("Other/payload.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("Sources/gen2").path,
            withDestinationPath: "../Other/sub",
        )
        let matches = ChangedLineDiagnostics.matched(
            ["/else/Sources/App/../gen2/../payload.txt", "/else/Sources/App/../other/../payload.txt"].map {
                Diagnostic(path: $0, line: 2, column: 1, severity: .warning, message: "m")
            },
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: ["Sources/gen2"],
        )
        #expect(
            matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["/else/Sources/App/../gen2/../payload.txt:2"],
        )
    }

    @Test("a path with a `..` after a changed link is kept once, as written, not also on another file's changed line")
    func dotDotAfterLinkOnChangedLine() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources/App"),
            withIntermediateDirectories: true,
        )
        for file in ["Top.swift", "Sources/Top.swift"] {
            try Data("one\ntwo\n".utf8).write(to: workspace.appendingPathComponent(file))
        }
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("c").path,
            withDestinationPath: "Sources/App",
        )
        let matches = ChangedLineDiagnostics.matched(
            [
                Diagnostic(
                    path: "\(workspace.path)/c/../Top.swift",
                    line: 2,
                    column: 1,
                    severity: .warning,
                    message: "m",
                ),
            ],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["Top.swift": LineRangeSet([2...2])]),
            workspace: workspace.path,
            links: ["c"],
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["c/../Top.swift:2"])
    }

    @Test("many paths with a `..` after a changed link take linear time")
    func manyDotDotPaths() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Other"),
            withIntermediateDirectories: true,
        )
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("c").path,
            withDestinationPath: "Other",
        )
        let diagnostics = (0..<16_000).map { index in
            Diagnostic(path: "c/../z\(index)", line: 2, column: 9, severity: .warning, message: "w")
        }
        let clock = ContinuousClock()
        let start = clock.now
        let matches = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: ["c"],
        )
        // It took about nine seconds when each place was resolved again
        // against every other.
        #expect(clock.now - start < .seconds(4))
        #expect(matches.onChangedLines.count == 16_000)
    }
}

import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
import Testing
@testable import Steward

/// The diagnostics rule's paths as macOS spells them: through its data
/// volume, and decomposed past a kilobyte.
extension DiagnosticsRuleLinkPathTests {
    /// Makes the directories of `path`, an absolute one, each in turn, and
    /// an empty file at its end, with the system's own calls: Foundation
    /// spells a path decomposed, in a buffer a kilobyte long.
    static func makeFile(at path: String) {
        let directories = path.split(separator: "/").dropLast()
        // Imperative: each directory made inside the one before.
        _ = directories.reduce(into: "") { directory, name in
            directory += "/" + name
            _ = unsafe mkdir(directory, 0o755)
        }
        let descriptor = unsafe creat(path, 0o644)
        _ = close(descriptor)
    }
}

extension DiagnosticsRuleLinkPathTests {
    /// The checkout's physical path on macOS's data volume, which a log
    /// can name, or nil where there's none.
    static func dataVolumeSpelling(of workspace: URL) -> String? {
        let physical = "/System/Volumes/Data/private" + workspace.resolvingSymlinksInPath().path
        return FileManager.default.fileExists(atPath: physical) ? physical : nil
    }

    @Test("a path through macOS's data volume and a link names the checkout's file")
    func dataVolumePath() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("App/deep"),
            withIntermediateDirectories: true,
        )
        try Data("let a = 1\nlet b = 2\n".utf8).write(to: workspace.appendingPathComponent("App/deep/x.swift"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("AD").path,
            withDestinationPath: "App/deep",
        )
        guard let physical = Self.dataVolumeSpelling(of: workspace) else { return }
        let matches = ChangedLineDiagnostics.matched(
            [Diagnostic(path: "\(physical)/AD/x.swift", line: 2, column: nil, severity: .warning, message: "m")],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["App/deep/x.swift": LineRangeSet([2...2])]),
            workspace: workspace.path,
        )
        #expect(matches.onChangedLines.map(\.path) == ["App/deep/x.swift"])
    }
}

extension DiagnosticsRuleLinkPathTests {
    @Test("a path through a link to a file whose path is a kilobyte once decomposed names that file")
    func decomposedLongPath() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        // Hangul syllables, which decompose to two or three letters each:
        // names of 225 bytes decomposed, under the limit for one, and of
        // more than a kilobyte together.
        let name = String(repeating: "\u{D55C}", count: 25)
        let names = Array(repeating: name, count: 5).joined(separator: "/")
        let directory = "App/deep/\(names)"
        Self.makeFile(at: "\(workspace.path)/\(directory)/x.swift")
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("AD").path,
            withDestinationPath: "App/deep",
        )
        let matches = ChangedLineDiagnostics.matched(
            [Diagnostic(
                path: "\(workspace.path)/AD/\(names)/x.swift",
                line: 2,
                column: nil,
                severity: .warning,
                message: "m",
            )],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["\(directory)/x.swift": LineRangeSet([2...2])]),
            workspace: workspace.path,
        )
        #expect(matches.onChangedLines.map(\.path) == ["\(directory)/x.swift"])
    }
}

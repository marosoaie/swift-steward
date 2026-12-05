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
        // What a log from another checkout names through `App/Extra`.
        try Data("let y = 1\n".utf8).write(to: workspace.appendingPathComponent("Other/Subdir/y.swift"))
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
            "App/Extra/../payload.txt:2", "App/Extra/y.swift:2", "L/x.swift:2",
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
            // Outside the checkout, with a link named like each component.
            "/x/" + String(repeating: "App/", count: 20_000) + "f.swift",
        ]
        let clock = ContinuousClock()
        let start = clock.now
        let matches = ChangedLineDiagnostics.matched(
            paths.map { Diagnostic(path: $0, line: 2, column: nil, severity: .warning, message: "m") },
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["App/Extra": LineRangeSet([1...1])]),
            workspace: workspace.path,
            links: ["App/Extra", "App"]
        )
        // Each took minutes when the checks grew with the path's square or
        // cube.
        #expect(clock.now - start < .seconds(5))
        #expect(matches.onChangedLines.isEmpty)
    }

    @Test(
        "a changed link named in another case is the link, where the volume reads it so",
        .enabled(if: Self.isCaseInsensitive)
    )
    func linkInAnotherCase() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["Sources/App", "Other"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true
            )
        }
        try Data("one\ntwo\n".utf8).write(to: workspace.appendingPathComponent("Other/payload.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("Sources/App/e.swift").path,
            withDestinationPath: "../../Other/payload.txt"
        )
        let matches = ChangedLineDiagnostics.matched(
            [
                Diagnostic(
                    path: "\(workspace.path)/Sources/App/E.swift", line: 2, column: 7, severity: .warning, message: "m"
                ),
            ],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: ["Sources/App/e.swift"]
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["Sources/App/E.swift:2"])
    }

    @Test("a path from outside the checkout that only holds a link's name isn't through it; one to a file there is")
    func outsidePathWithLinkName() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources"),
            withIntermediateDirectories: true
        )
        try Data("int a;\n".utf8).write(to: workspace.appendingPathComponent("Sources/bar.h"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("include").path,
            withDestinationPath: "Sources"
        )
        let diagnostics = ["/Applications/Xcode.app/usr/include/foo.h", "/elsewhere/checkout/include/bar.h"].map {
            Diagnostic(path: $0, line: 1, column: 1, severity: .warning, message: "m")
        }
        let matches = ChangedLineDiagnostics.matched(
            diagnostics,
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: ["include"]
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["include/bar.h:1"])
    }

    @Test("a link named like a part of another checkout's root doesn't stand in for the link after it")
    func decoyLinkAtRootPart() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        for directory in ["Sources/App", "Other"] {
            try FileManager.default.createDirectory(
                at: workspace.appendingPathComponent(directory),
                withIntermediateDirectories: true
            )
        }
        try Data("one\ntwo\nthree\n".utf8).write(to: workspace.appendingPathComponent("Other/Old.swift"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("Sources/App/gen").path,
            withDestinationPath: "../../Other"
        )
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("src").path,
            withDestinationPath: "nowhere"
        )
        let matches = ChangedLineDiagnostics.matched(
            [Diagnostic(path: "/src/Sources/App/gen/Old.swift", line: 3, column: 1, severity: .warning, message: "m")],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [String: LineRangeSet]()),
            workspace: workspace.path,
            links: ["src", "Sources/App/gen"]
        )
        #expect(matches.onChangedLines.map { "\($0.path):\($0.line)" } == ["Sources/App/gen/Old.swift:3"])
    }

    /// Whether the temporary directory's volume reads names in any case.
    static let isCaseInsensitive: Bool = {
        let name = FileManager.default.temporaryDirectory.appendingPathComponent("Case-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: name) }
        guard (try? Data().write(to: name)) != nil else { return false }
        return FileManager.default.fileExists(atPath: name.path.uppercased())
    }()
}

extension DiagnosticsRuleLinkPathTests {
    @Test("a relative path with `..` after a link is read as the system reads it, from the link's target")
    func relativeDotDotAfterLink() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("App/deep"),
            withIntermediateDirectories: true
        )
        try Data("let s = 1\n".utf8).write(to: workspace.appendingPathComponent("App/s.swift"))
        // The file a lexical reading of the path names, untouched.
        try Data("let s = 1\n".utf8).write(to: workspace.appendingPathComponent("s.swift"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("DL").path,
            withDestinationPath: "App/deep"
        )
        try Data("let d = 1\n".utf8).write(to: workspace.appendingPathComponent("App/deep/d.swift"))
        // The system can't follow `gone/..`: read lexically, then through
        // the link.
        let matches = ChangedLineDiagnostics.matched(
            ["DL/../s.swift", "gone/../DL/d.swift"].map {
                Diagnostic(path: $0, line: 1, column: nil, severity: .warning, message: "m")
            },
            lineMap: .identity,
            changes: ChangedLineNumbers(files: [
                "App/s.swift": LineRangeSet([1...1]),
                "App/deep/d.swift": LineRangeSet([1...1]),
            ]),
            workspace: workspace.path
        )
        #expect(matches.onChangedLines.map(\.path) == ["App/deep/d.swift", "App/s.swift"])
    }
}

extension DiagnosticsRuleLinkPathTests {
    /// Whether this is Linux, whose paths can be four times as long as
    /// macOS's.
    static let isLinux: Bool = {
        #if os(Linux)
        true
        #else
        false
        #endif
    }()

    @Test(
        "a file in a directory whose path is a kilobyte long, which the system reads, is that file",
        .enabled(if: isLinux),
        arguments: [1_024, 1_025]
    )
    func longPath(directoryLength: Int) throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        // Names of 200 bytes, `/` between them, to the length from the
        // workspace's path, where a copy cut short there names the
        // directory.
        let length = directoryLength - workspace.path.utf8.count - 1
        let directory = String((0..<length).map { $0 % 201 == 200 && $0 < length - 1 ? "/" : "d" })
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent(directory),
            withIntermediateDirectories: true
        )
        try Data("let a = 1\nlet b = 2\n".utf8).write(to: workspace.appendingPathComponent("\(directory)/x.swift"))
        let matches = ChangedLineDiagnostics.matched(
            [Diagnostic(
                path: "\(workspace.path)/\(directory)/x.swift",
                line: 2,
                column: nil,
                severity: .warning,
                message: "m"
            )],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["\(directory)/x.swift": LineRangeSet([2...2])]),
            workspace: workspace.path
        )
        #expect(matches.onChangedLines.map(\.path) == ["\(directory)/x.swift"])
    }

    @Test("a path through a chain of 25 links, which the system follows, names its file")
    func linkChain() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("App"),
            withIntermediateDirectories: true
        )
        try Data("let a = 1\nlet b = 2\n".utf8).write(to: workspace.appendingPathComponent("App/x.swift"))
        try (0..<25).forEach { link in
            try FileManager.default.createSymbolicLink(
                atPath: workspace.appendingPathComponent("C\(link)").path,
                withDestinationPath: link == 0 ? "App" : "C\(link - 1)"
            )
        }
        let matches = ChangedLineDiagnostics.matched(
            [Diagnostic(path: "C24/x.swift", line: 2, column: nil, severity: .warning, message: "m")],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["App/x.swift": LineRangeSet([2...2])]),
            workspace: workspace.path
        )
        #expect(matches.onChangedLines.map(\.path) == ["App/x.swift"])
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
            withIntermediateDirectories: true
        )
        try Data("let a = 1\nlet b = 2\n".utf8).write(to: workspace.appendingPathComponent("App/deep/x.swift"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("AD").path,
            withDestinationPath: "App/deep"
        )
        guard let physical = Self.dataVolumeSpelling(of: workspace) else { return }
        let matches = ChangedLineDiagnostics.matched(
            [Diagnostic(path: "\(physical)/AD/x.swift", line: 2, column: nil, severity: .warning, message: "m")],
            lineMap: .identity,
            changes: ChangedLineNumbers(files: ["App/deep/x.swift": LineRangeSet([2...2])]),
            workspace: workspace.path
        )
        #expect(matches.onChangedLines.map(\.path) == ["App/deep/x.swift"])
    }
}

import DiffDiagnostics
import Foundation
import StewardTesting
import Testing
@testable import Steward

/// The rule on line breaks a file's copy in the checkout holds, which its
/// tools read, and the commit doesn't.
extension DiagnosticsRuleTests {
    /// A checkout in `reports` whose `Sources/A.swift` holds `contents`,
    /// or, with `link`, is a link to a file there that does.
    private static func checkout(_ contents: Data, link: Bool = false, in reports: Reports) throws -> URL {
        let workspace = reports.directory.appendingPathComponent("checkout")
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("Sources"),
            withIntermediateDirectories: true,
        )
        let file = workspace.appendingPathComponent(link ? "Elsewhere.swift" : "Sources/A.swift")
        try contents.write(to: file)
        if link {
            try FileManager.default.createSymbolicLink(
                atPath: workspace.appendingPathComponent("Sources/A.swift").path,
                withDestinationPath: "../Elsewhere.swift",
            )
        }
        return workspace
    }

    /// The findings of a build log and a SwiftLint report, each with a
    /// warning on line 3 of `Sources/A.swift`, against a change to its line 2
    /// in a checkout at `workspace`.
    private func findingsOnLineThree(
        in workspace: URL,
        reports: Reports,
    ) async throws -> (findings: [String], log: [String]) {
        let context = try Context.fixture(
            diff: Self.changeToLineTwo("let b = 3"),
            files: ["Sources/A.swift": "let a = 1\nlet b = 3\nlet c = 3\n"],
            workspace: workspace.path,
        )
        let build = try reports.write("\(workspace.path)/Sources/A.swift:3:1: warning: build\n", to: "build.log")
        let lint = try reports.write(
            "\(workspace.path)/Sources/A.swift:3:9: warning: V: lint (some_rule)\n",
            to: "swiftlint.log",
        )
        let (findings, log) = try await run([.xcodebuild(build), .swiftLint(lint)], failingOn: .warning, in: context)
        return (findings.map { "\($0.location?.line ?? 0) \($0.text)" }, log)
    }

    /// The diff's files for a change to line 2 of each of `paths`.
    private static func files(_ paths: [String]) throws -> [DiffFile] {
        let diff = paths.map { changeToLineTwo("let b = 3").replacingOccurrences(of: "Sources/A.swift", with: $0) }
        return try Context.fixture(diff: diff.joined()).git.diff.files
    }

    @Test("checkout copies are read up to a limit in all, past which a copy holds every kind")
    func checkoutReadLimitInAll() throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = try Self.checkout(Data("let a = 1\nlet b = 3\nlet c = 3\n".utf8), in: reports)
        try Data("let d = 1\nlet e = 3\nlet f = 3\n".utf8)
            .write(to: workspace.appendingPathComponent("Sources/B.swift"))
        // 30 bytes each: the second goes past 40.
        let found = ChangedLineDiagnostics.checkoutLineBreaks(
            of: try Self.files(["Sources/A.swift", "Sources/B.swift"]),
            in: workspace.path,
            lineMap: .identity,
            limit: 40,
        )
        #expect(found == ["Sources/B.swift": .every])
    }

    @Test("a checkout copy whose path can't be checked holds every kind, and one that isn't there none")
    func uncheckedCheckoutPaths() throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = try Self.checkout(Data("let a = 1\nlet b = 3\nlet c = 3\n".utf8), in: reports)
        // `lstat` fails on this path with neither ENOENT nor ENOTDIR, even
        // as root.
        let unchecked = "Sources/" + String(repeating: "a", count: 300) + ".swift"
        let found = ChangedLineDiagnostics.checkoutLineBreaks(
            of: try Self.files([unchecked, "Sources/Missing.swift"]),
            in: workspace.path,
            lineMap: .identity,
        )
        #expect(found == [unchecked: .every])
        // A workspace that's a file has no copies.
        let inFile = ChangedLineDiagnostics.checkoutLineBreaks(
            of: try Self.files(["Sources/A.swift"]),
            in: workspace.appendingPathComponent("Sources/A.swift").path,
            lineMap: .identity,
        )
        #expect(inFile.isEmpty)
    }

    @Test("a checkout copy over the head's read limit is read whole: one with no break keeps nothing")
    func largeCheckoutCopy() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let padding = String(repeating: "// \(String(repeating: "p", count: 1_000))\n", count: 1_100)
        let workspace = try Self.checkout(Data(("let a = 1\nlet b = 3\nlet c = 3\n" + padding).utf8), in: reports)
        #expect(try await findingsOnLineThree(in: workspace, reports: reports).findings.isEmpty)
    }

    @Test("a checkout copy over the head's read limit with a break on an unchanged line keeps a build's diagnostics")
    func largeCheckoutCopyWithBreak() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let padding = String(repeating: "// \(String(repeating: "p", count: 1_000))\n", count: 1_100)
        let contents = "let a = 1 // x\rlet y = 0\nlet b = 3\nlet c = 3\n" + padding
        let workspace = try Self.checkout(Data(contents.utf8), in: reports)
        #expect(try await findingsOnLineThree(in: workspace, reports: reports).findings.sorted() == [
            "3 V: lint (`some_rule`)",
            "3 build",
        ])
    }

    @Test("a CR LF across two of the reads' chunks is found")
    func carriageReturnAcrossChunks() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        // The carriage return ends the first chunk, and its line feed
        // starts the second.
        let head = "let a = 1\nlet b = 3\nlet c = 3\n"
        let filler = String(repeating: "/", count: ChangedLineDiagnostics.checkoutChunk - head.utf8.count - 4) + "\n"
        let contents = Data((head + filler + "//\r\n// end\n").utf8)
        #expect(contents.firstIndex(of: UInt8(ascii: "\r")) == ChangedLineDiagnostics.checkoutChunk - 1)
        let workspace = try Self.checkout(contents, in: reports)
        #expect(try await findingsOnLineThree(in: workspace, reports: reports).findings == ["3 V: lint (`some_rule`)"])
    }

    @Test("a checkout copy that's a link isn't read through it for line breaks")
    func linkedCheckoutCopy() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = try Self.checkout(Data("let a = 1\nlet b = 3\nlet c = 3\n".utf8), link: true, in: reports)
        // The link's target holds a carriage return, which reading through
        // the link would find; a diagnostic through it names the target.
        try Data("let a = 1\r\nlet b = 3\r\n".utf8).write(to: workspace.appendingPathComponent("Elsewhere.swift"))
        let log = try await findingsOnLineThree(in: workspace, reports: reports).log
        #expect(!log.contains { $0.contains("holds a line break") })
    }

    @Test("a checkout copy in a directory that's a link isn't read through it for line breaks")
    func checkoutCopyInLinkedDirectory() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = try Self.checkout(Data("let a = 1\nlet b = 3\nlet c = 3\n".utf8), in: reports)
        // `Sources` is a link to a directory whose copy holds a carriage
        // return, which reading through the link would find.
        let sources = workspace.appendingPathComponent("Sources")
        try FileManager.default.moveItem(at: sources, to: workspace.appendingPathComponent("Elsewhere"))
        try FileManager.default.createSymbolicLink(atPath: sources.path, withDestinationPath: "Elsewhere")
        try Data("let a = 1\r\nlet b = 3\r\n".utf8).write(to: sources.appendingPathComponent("A.swift"))
        let log = try await findingsOnLineThree(in: workspace, reports: reports).log
        #expect(!log.contains { $0.contains("holds a line break") })
    }

    @Test("a line break only the checkout holds, as the built commit's base side can add, keeps a build log's")
    func breakOnlyInCheckout() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let workspace = try Self.checkout(Data("let a = 1 // x\rlet y = 0\nlet b = 3\nlet c = 3\n".utf8), in: reports)
        let context = try Context.fixture(
            diff: Self.changeToLineTwo("let b = 3"),
            files: ["Sources/A.swift": "let a = 1\nlet b = 3\nlet c = 3\n"],
            workspace: workspace.path,
        )
        let build = try reports.write("\(workspace.path)/Sources/A.swift:3:1: warning: build\n", to: "build.log")
        let (findings, _) = try await run([.xcodebuild(build)], failingOn: .warning, in: context)
        #expect(findings.map { "\($0.location?.line ?? 0) \($0.text)" } == ["3 build"])
    }
}

import DiffDiagnostics
import Foundation
import GitDiffKit
import Testing
@testable import StewardCLI

/// What `steward changes` and `steward filter` do with a diff that may be
/// missing changed lines, as one cut short is, and with diffs that have no
/// changed lines or are damaged in a way that keeps every one.
@Suite("Commands on a diff that may be missing changed lines")
struct IncompleteDiffTests {
    /// A diff, and the reasons the parser gives for its damage.
    struct Case: Sendable, Equatable, CustomTestStringConvertible {
        var name: String
        var diff: String
        var reasons: [DamageReport.Reason]
        /// For a diff that may be missing changed lines, the first line
        /// the commands write on standard error.
        var error: String?
        /// For one that isn't, what `changes --format text` prints.
        var changes = ""
        /// Whether the diff shows a binary file, which `filter` names on
        /// standard error.
        var isBinary = false

        var testDescription: String { name }
    }

    /// A warning on line 2 of F.swift, which most of the cases add.
    private static let log = "F.swift:2:1: warning: on a changed line\n"

    @Test(
        "changes and filter fail on a diff that may be missing changed lines, as on one they can't read",
        arguments: incomplete + pathless + hunkless,
    )
    func refused(_ diff: Case) throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write(diff.diff, to: "pr.diff")
        try directory.write(Self.log, to: "build.log")
        let commands = [
            ["changes", "pr.diff"],
            ["changes", "pr.diff", "--format", "text"],
            ["filter", "build.log", "--diff", "pr.diff"],
            ["filter", "build.log", "--diff", "pr.diff", "--fail-on", "warning", "--format", "text"],
        ]
        try commands.forEach { arguments in
            let result = try CommandLineTool.outputs(arguments: arguments, in: directory.url, exitCode: 64)
            #expect(result.output.isEmpty, "\(arguments)")
            let message = try #require(diff.error)
            #expect(result.error.split(separator: "\n").first.map(String.init) == """
                Error: \(message) Changed lines may be missing from it, so it can't be used.
                """, "\(arguments)")
        }
        let unreadable = try CommandLineTool.outputs(
            arguments: ["changes", "absent.diff"],
            in: directory.url,
            exitCode: 64,
        )
        #expect(unreadable.error.hasPrefix("Error: Cannot read 'absent.diff'.\n"))
    }

    @Test(
        "a diff with no changed lines, or damaged in a way that keeps them, is read as it was",
        arguments: complete,
    )
    func read(_ diff: Case) throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write(diff.diff, to: "pr.diff")
        try directory.write(Self.log, to: "build.log")

        let changes = try CommandLineTool.outputs(
            arguments: ["changes", "pr.diff", "--format", "text"],
            in: directory.url,
        )
        #expect(changes == (diff.changes, ""))

        let notes = diff.isBinary ? """
            steward: the diff shows 'x.png' as binary, so its changed lines aren't known; its diagnostics are \
            kept whatever their line

            """ : ""
        let matched = diff.changes.isEmpty ? "" : Self.log
        let filter = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "text"],
            in: directory.url,
        )
        #expect(filter == (matched, notes))
        let failing = try CommandLineTool.outputs(
            arguments: ["filter", "build.log", "--diff", "pr.diff", "--format", "text", "--fail-on", "warning"],
            in: directory.url,
            exitCode: matched.isEmpty ? 0 : 1,
        )
        #expect(failing == (matched, notes))
    }

    /// The library's collector, not the commands' reader, which takes its
    /// input in chunks of a size of its own.
    @Test(
        "the parser reports the same damage on each diff however it's cut into chunks, classified as the case says",
        arguments: incomplete + pathless + hunkless + complete,
        [1, 3, 17, 4096],
    )
    func parserChunking(_ diff: Case, chunkSize: Int) {
        let bytes = Array(diff.diff.utf8)
        var parser = DiffEventParser(consumer: DiffSummary.Collector())
        // Each chunk advances the same parser.
        for start in stride(from: 0, to: bytes.count, by: chunkSize) {
            parser.consume(bytes[start..<min(start + chunkSize, bytes.count)])
        }
        let damage = parser.finalize().summary.damage
        #expect(damage == DiffSummary(diff: diff.diff).damage)
        #expect(damage.map(\.reason) == diff.reasons)
        let foundByReader = (Self.pathless + Self.hunkless).contains(diff)
        #expect(damage.contains(where: \.losesChangedLines) == (diff.error != nil && !foundByReader))
    }

    /// The commands' own reader, which takes its input in chunks of a size
    /// of its own, fed here in small ones: where a chunk ends doesn't move
    /// the first place it finds lines missing, or what it reads.
    @Test(
        "the commands' reader finds the same changes, and the same first loss, however the diff is cut into chunks",
        arguments: incomplete + pathless + hunkless + complete,
        [1, 3, 17],
    )
    func readerChunking(_ diff: Case, chunkSize: Int) {
        let bytes = Array(diff.diff.utf8)
        let read = { (size: Int) in
            var parser = DiffEventParser(consumer: StreamedChanges.Collector(readsLineBreaks: true))
            for start in stride(from: 0, to: bytes.count, by: size) {
                parser.consume(bytes[start..<min(start + size, bytes.count)])
            }
            return parser.finalize()
        }
        let whole = read(max(bytes.count, 1))
        let chunked = read(chunkSize)
        // The commands print the sentence through `readable`, as the
        // cases give it.
        #expect(whole.lostLines.map(readable) == diff.error)
        #expect(chunked.lostLines == whole.lostLines)
        #expect(chunked.lineNumbers.changedLineNumbers == whole.lineNumbers.changedLineNumbers)
        #expect(chunked.binaryPaths == whole.binaryPaths)
        #expect(chunked.lineBreaks == whole.lineBreaks)
    }
}

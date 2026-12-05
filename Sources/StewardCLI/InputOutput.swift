import ArgumentParser
import DiffDiagnostics
import Foundation
import GitDiffKit
import OutputEscaping

/// Reads a file (or stdin, for "-") in fixed-size chunks so inputs never
/// have to fit in memory.
func forEachChunk(ofInput pathArgument: String, _ body: (Data) -> Void) throws {
    let chunkSize = 4 << 20
    let handle: FileHandle
    if pathArgument == "-" {
        handle = .standardInput
    } else {
        guard let opened = FileHandle(forReadingAtPath: pathArgument) else {
            throw ValidationError("Cannot read '\(readable(pathArgument))'.")
        }
        handle = opened
    }
    defer {
        if pathArgument != "-" { try? handle.close() }
    }
    do {
        while true {
            // Without a pool per iteration, the autoreleased Data chunks
            // returned by FileHandle.read all stay alive until the process
            // exits, and "streaming" quietly degrades to whole-file memory.
            let reachedEnd = try withAutoreleasePool {
                guard let data = try handle.read(upToCount: chunkSize), !data.isEmpty else {
                    return true
                }
                body(data)
                return false
            }
            if reachedEnd { break }
        }
    } catch {
        throw ValidationError("Failed reading '\(readable(pathArgument))': \(error.localizedDescription)")
    }
}

/// Runs `body` inside an autorelease pool on Darwin, and directly elsewhere.
///
/// swift-corelibs-foundation has no autorelease pools: its `Data` is freed
/// as soon as the last reference goes, so there is nothing to drain.
func withAutoreleasePool<Result>(_ body: () throws -> Result) rethrows -> Result {
    #if canImport(Darwin)
    try autoreleasepool(invoking: body)
    #else
    try body()
    #endif
}

extension ChangedLineNumbers {
    /// Parses the diff at `pathArgument` ("-" for stdin) without loading it
    /// into memory at once.
    init(streamingFrom pathArgument: String) throws {
        var parser = DiffEventParser(consumer: ChangedLineNumbers.Collector())
        // GitDiffKit doesn't import Foundation, so it takes bytes, not Data.
        try forEachChunk(ofInput: pathArgument) { parser.consume([UInt8]($0)) }
        self = parser.finalize().changedLineNumbers
    }
}

/// A diff's changed lines, and the new paths of the files it shows as
/// binary, which have none, of the symbolic links it adds or changes,
/// whose one line is their target, and of the submodules it adds or
/// changes, whose files' lines it doesn't show, read as
/// `ChangedLineNumbers(streamingFrom:)` reads the lines.
struct StreamedChanges {
    var lineNumbers: ChangedLineNumbers
    var binaryPaths: [String]
    var linkPaths: [String]
    var submodulePaths: [String]
    /// The line breaks git doesn't count in the lines the diff shows on
    /// the new side, by the new path of each file whose lines hold one.
    var lineBreaks: [String: LineBreaks]

    init(streamingFrom pathArgument: String) throws {
        var parser = DiffEventParser(consumer: Collector())
        try forEachChunk(ofInput: pathArgument) { parser.consume([UInt8]($0)) }
        let collector = parser.finalize()
        lineNumbers = collector.lineNumbers.changedLineNumbers
        binaryPaths = collector.binaryPaths.sorted()
        linkPaths = collector.linkPaths.sorted()
        submodulePaths = collector.submodulePaths.sorted()
        lineBreaks = collector.lineBreaks
    }

    /// `ChangedLineNumbers.Collector`, given every event, and the new path
    /// of each binary file, each symbolic link and each submodule.
    private struct Collector: DiffEventConsumer {
        var lineNumbers = ChangedLineNumbers.Collector()
        var binaryPaths: Set<String> = []
        var linkPaths: Set<String> = []
        var submodulePaths: Set<String> = []
        var lineBreaks: [String: LineBreaks] = [:]
        private var newPath: String?

        mutating func beginFile(_ header: FileHeader, rawHeader: Span<UInt8>) {
            newPath = header.newPath?.string
            if header.isBinary, let path = header.newPath?.string { binaryPaths.insert(path) }
            if header.newMode == .symlink, let path = header.newPath?.string { linkPaths.insert(path) }
            if header.newMode == .gitlink, header.change != .deleted, let path = header.newPath?.string {
                submodulePaths.insert(path)
            }
            lineNumbers.beginFile(header, rawHeader: rawHeader)
        }

        mutating func beginHunk(_ header: HunkHeader, heading: Span<UInt8>) {
            lineNumbers.beginHunk(header, heading: heading)
        }

        mutating func line(_ line: LineInfo, content: Span<UInt8>) {
            if let newPath {
                let found = LineBreaks(shownBy: line, content: content)
                if !found.isEmpty { lineBreaks[newPath, default: []].formUnion(found) }
            }
            lineNumbers.line(line, content: content)
        }

        mutating func noNewlineAtEndOfFile(endsWithCarriageReturn: Bool) {
            lineNumbers.noNewlineAtEndOfFile(endsWithCarriageReturn: endsWithCarriageReturn)
        }

        mutating func binaryPatchLine(_ content: Span<UInt8>, endsWithCarriageReturn: Bool) {
            lineNumbers.binaryPatchLine(content, endsWithCarriageReturn: endsWithCarriageReturn)
        }

        mutating func endFile() {
            lineNumbers.endFile()
        }

        mutating func unrecognizedLine(_ content: Span<UInt8>, endsWithCarriageReturn: Bool) {
            lineNumbers.unrecognizedLine(content, endsWithCarriageReturn: endsWithCarriageReturn)
        }

        mutating func damage(_ report: DamageReport) {
            lineNumbers.damage(report)
        }

        mutating func noNewlineAtEndOfInput() {
            lineNumbers.noNewlineAtEndOfInput()
        }
    }
}

/// `text` as the start of an output line people read: tabs as they are,
/// any other control character, line breaks included, escaped, and a
/// workflow command's syntax broken, so a path or a message from the input
/// stays on its line, can't rewrite the terminal, and can't pass for a
/// command in a workflow's log.
func readable(_ text: String) -> String {
    text.escapedForReading(keeping: ["\t"])
}

/// Writes `line`, which the caller has made `readable`, and a line break
/// to standard error.
func writeError(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

enum JSON {
    /// `value` as pretty-printed JSON. The GitHub Actions runner takes a
    /// `##[` anywhere in a line for a workflow command, so a string's `##[`
    /// is written `\u0023#[`, the same JSON value. Pretty-printing never
    /// starts a line with `::`, the other form, and escapes line breaks.
    static func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
            .replacingOccurrences(of: "##[", with: "\\u0023#[")
    }
}

/// Buffered stdout so per-line output stays fast for huge results.
struct BufferedStandardOutput {
    private var buffer = ""

    mutating func writeLine(_ line: String) {
        buffer += line
        buffer += "\n"
        if buffer.utf8.count >= 1 << 16 {
            flush()
        }
    }

    mutating func flush() {
        if !buffer.isEmpty {
            // print (not fputs) keeps the build clean under strict memory
            // safety; it writes through the same buffered C stdout.
            print(buffer, terminator: "")
            buffer = ""
        }
    }
}

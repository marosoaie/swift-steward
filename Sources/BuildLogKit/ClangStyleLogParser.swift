import Foundation
import StreamParsing

/// Streaming parser for the de-facto standard clang diagnostic format, the
/// common denominator emitted by swiftc, xcodebuild, SwiftLint, SwiftFormat,
/// and clang-tidy:
///
///     /path/to/File.swift:42:13: warning: variable 'x' was never used
///     Sources/App/File.swift:10: error: something bad
///
/// An error without a location, written as `error: message` or
/// `tool: error: message` at the start of a line, is kept too, with a nil
/// path and line: a linker's (`clang: error: linker command failed …`), or
/// Xcode's `error: Multiple commands produce …`. Warnings and notes without
/// one are skipped.
///
/// This is the right parser when the log's origin is mixed or unknown. When
/// you know which tool produced the log, prefer `XcodeLogParser`,
/// `SwiftLintLogParser`, or `SwiftFormatLogParser` — same recognition, plus
/// extraction of the violated rule into `Diagnostic.rule`.
///
/// A cheap byte-level scan for a severity marker gates the per-line regex,
/// so multi-gigabyte logs that are mostly non-diagnostic noise parse
/// quickly.
///
/// Coloured logs parse like plain ones: terminal escape sequences (ANSI
/// colours, OSC 8 hyperlinks) are removed from a line before it's matched,
/// so `swift build`'s coloured output needs no `--no-color-diagnostics`.
/// Lines without an `ESC` byte are matched as they are.
public struct ClangStyleLogParser: LogParsing, ByteLineConsumer {
    package var partialLine: [UInt8] = []

    private var diagnostics: [Diagnostic] = []
    private var seen = Set<Diagnostic>()

    /// Tool-specific post-processing (rule extraction, message cleanup)
    /// applied to each raw diagnostic before deduplication.
    private let refine: (@Sendable (Diagnostic) -> Diagnostic)?

    // path : line [: column] : severity : message
    // The path is everything up to the first ":<digits>:" group, so paths
    // containing spaces work. `remark:` is emitted by some clang passes and
    // mapped to `note`; `fatal error:` is clang's missing-include severity.
    // The message is the rest of the line, whatever it holds: `.` doesn't
    // match a carriage return, a vertical tab, a form feed, U+0085, U+2028
    // or U+2029, so a line whose message held one wouldn't match. Lines are
    // split at line feeds, and a CR LF line's CR is dropped before this.
    private let diagnosticRegex =
        // Regex literals cannot wrap across lines.
        // swiftlint:disable:next line_length
        /^(?<path>[^:\n][^\n]*?):(?<line>\d+)(?::(?<column>\d+))?:\s*(?<severity>fatal error|error|warning|note|remark):\s*(?<message>[^\n]*)$/

    // [tool:] error : message, where the tool is one word, so prose such
    // as "Failed with error: …" isn't taken for one.
    private let unlocatedErrorRegex = /^(?:[^\s:]+:\s+)?(?:fatal error|error):\s*(?<message>[^\n]*)$/

    // containsSeverityMarker switches on their first bytes: keep it in step.
    private static let severityMarkers: [[UInt8]] = [
        Array("error:".utf8),
        Array("warning:".utf8),
        Array("note:".utf8),
        Array("remark:".utf8),
    ]

    /// Creates a parser that hasn't read anything yet.
    public init() {
        refine = nil
    }

    package init(refine: @escaping @Sendable (Diagnostic) -> Diagnostic) {
        self.refine = refine
    }

    /// Feeds the next chunk of the log; it may end mid-line.
    public mutating func consume(_ chunk: ArraySlice<UInt8>) {
        consumeChunk(chunk)
    }

    /// Flushes an unterminated final line and returns the diagnostics in
    /// log order.
    public mutating func finalize() -> [Diagnostic] {
        flushPartialLine()
        return diagnostics
    }

    package mutating func processLine(_ line: ArraySlice<UInt8>) {
        guard !line.isEmpty, containsSeverityMarker(line, orEscape: true) else { return }
        guard line.contains(TerminalEscapes.escape) else {
            return parseDiagnostic(line)
        }
        // Match what a terminal would show: the gate may have passed on the
        // ESC alone, and colours can even split a severity word.
        let plain = TerminalEscapes.removing(from: line)
        guard containsSeverityMarker(plain[...], orEscape: false) else { return }
        parseDiagnostic(plain[...])
    }

    private mutating func parseDiagnostic(_ line: ArraySlice<UInt8>) {
        let text = String(decoding: line, as: UTF8.self)
        if let match = text.firstMatch(of: diagnosticRegex), let lineNumber = Int(match.line) {
            let severity: Diagnostic.Severity =
                switch match.severity {
                case "error", "fatal error": .error
                case "warning": .warning
                default: .note
                }
            record(Diagnostic(
                path: String(match.path),
                line: lineNumber,
                column: match.column.flatMap { Int($0) },
                severity: severity,
                message: String(match.message)
            ))
        } else if let match = text.firstMatch(of: unlocatedErrorRegex) {
            record(Diagnostic(path: nil, line: nil, severity: .error, message: String(match.message)))
        }
    }

    private mutating func record(_ diagnostic: Diagnostic) {
        let diagnostic = refine?(diagnostic) ?? diagnostic
        // Dedup on the complete value: rule and nil-vs-zero column must
        // distinguish diagnostics.
        if seen.insert(diagnostic).inserted {
            diagnostics.append(diagnostic)
        }
    }

    /// Fast pre-filter: a matching line necessarily contains one of the
    /// severity words followed by a colon, or, in a coloured line, an `ESC`
    /// that may hide one.
    private func containsSeverityMarker(_ line: ArraySlice<UInt8>, orEscape: Bool) -> Bool {
        // Hot path (runs per byte of the log): switching on the byte rejects
        // almost every position before any starts(with:), and the ESC test
        // rides along, so a plain line that holds no marker is scanned once.
        line.indices.contains { index in
            switch line[index] {
            case TerminalEscapes.escape:
                orEscape
            // The markers' first bytes.
            case UInt8(ascii: "e"), UInt8(ascii: "w"), UInt8(ascii: "n"), UInt8(ascii: "r"):
                Self.severityMarkers.contains { line[index...].starts(with: $0) }
            default:
                false
            }
        }
    }
}

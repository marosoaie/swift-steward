import Foundation

/// A streaming diagnostic extractor: feed it a log in arbitrary byte chunks
/// and call `finalize()` once at the end.
///
/// All parsers in this module ignore lines that don't look like diagnostics,
/// so raw tool output can be piped in unfiltered, and they collapse exact
/// duplicate diagnostics (xcodebuild frequently prints the same one per
/// architecture or target).
public protocol LogParsing {
    /// Creates a parser that hasn't read anything yet.
    init()

    /// Feeds the next chunk of log bytes. Chunks may split lines — or
    /// multi-byte UTF-8 characters — anywhere.
    mutating func consume(_ chunk: ArraySlice<UInt8>)

    /// Flushes any unterminated final line and returns the diagnostics in
    /// log order.
    mutating func finalize() -> [Diagnostic]
}

extension LogParsing {
    /// Feeds the next chunk of log bytes; it may end anywhere.
    public mutating func consume(_ chunk: [UInt8]) {
        consume(chunk[...])
    }

    /// Feeds the next chunk of log bytes; it may end anywhere.
    public mutating func consume(_ chunk: Data) {
        consume([UInt8](chunk)[...])
    }

    /// Feeds the next chunk of the log as UTF-8 text.
    public mutating func consume(_ text: String) {
        consume(Array(text.utf8)[...])
    }

    /// Parses a complete log held in memory. For large inputs, prefer
    /// feeding chunks to a parser instance instead.
    public static func diagnostics(in log: String) -> [Diagnostic] {
        var parser = Self()
        parser.consume(log)
        return parser.finalize()
    }
}

/// Checks need to distinguish a broken document from a valid empty report.
package protocol ReportParsing: LogParsing {
    mutating func finalizeReport() -> Result<[Diagnostic], ReportError>
}

package enum ReportError: Error, CustomStringConvertible {
    case malformedSonar

    package var description: String {
        switch self {
        case .malformedSonar:
            """
            Invalid SonarQube report. Expected a JSON array of issues or an object with an \
            issues array. Each issue must have a string component and valid field types.
            """
        }
    }
}

package protocol LineLogParsing: ReportParsing {}

extension LineLogParsing {
    // Line-oriented logs can contain arbitrary non-diagnostic text.
    package mutating func finalizeReport() -> Result<[Diagnostic], ReportError> {
        .success(finalize())
    }
}

extension ClangStyleLogParser: LineLogParsing {}
extension XcodeLogParser: LineLogParsing {}
extension SwiftLintLogParser: LineLogParsing {}
extension SwiftFormatLogParser: LineLogParsing {}
extension SonarReportParser: ReportParsing {}

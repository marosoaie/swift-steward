import Foundation

/// Parses `swiftformat --lint` output:
///
///     /path/File.swift:12:1: warning: (indent) Indent code in accordance …
///
/// The leading parenthesized rule name is extracted into `Diagnostic.rule`
/// and stripped from the message.
public struct SwiftFormatLogParser: LogParsing {
    private var base: ClangStyleLogParser

    /// Creates a parser that hasn't read anything yet.
    public init() {
        base = ClangStyleLogParser { diagnostic in
            var diagnostic = diagnostic
            if let match = diagnostic.message.firstMatch(of: /^\((?<rule>[A-Za-z][A-Za-z0-9_]*)\)\s*/) {
                diagnostic.rule = String(match.rule)
                diagnostic.message.removeSubrange(match.range)
            }
            return diagnostic
        }
    }

    /// Feeds the next chunk of the log; it may end mid-line.
    public mutating func consume(_ chunk: ArraySlice<UInt8>) {
        base.consume(chunk)
    }

    /// Flushes an unterminated final line and returns the diagnostics in
    /// log order.
    public mutating func finalize() -> [Diagnostic] {
        base.finalize()
    }
}

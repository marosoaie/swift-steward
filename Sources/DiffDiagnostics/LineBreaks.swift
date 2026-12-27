import GitDiffKit

/// Line breaks that a tool can count where git counts none, or one fewer,
/// so that in a file that holds one, the line a diagnostic names isn't
/// git's line.
package struct LineBreaks: OptionSet, Hashable, Sendable {
    package let rawValue: UInt8

    /// Line breaks of the kinds `rawValue`'s bits name.
    package init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// A carriage return that a line feed doesn't follow, which compilers
    /// and linters count, every tool Steward reads among them.
    package static let loneCarriageReturn = LineBreaks(rawValue: 1 << 0)
    /// A carriage return before a line feed, which SwiftLint counts as a
    /// line break of its own.
    package static let carriageReturnBeforeLineFeed = LineBreaks(rawValue: 1 << 1)
    /// U+2028, U+2029 and U+0085, which some of SonarQube's analyzers
    /// count, such as those for JavaScript and C#.
    package static let unicodeLineBreaks = LineBreaks(rawValue: 1 << 2)
    /// A vertical tab or a form feed, which SwiftFormat counts between
    /// tokens.
    package static let verticalTabsAndFormFeeds = LineBreaks(rawValue: 1 << 3)

    /// Every kind.
    package static let every: LineBreaks = [
        .loneCarriageReturn,
        .carriageReturnBeforeLineFeed,
        .unicodeLineBreaks,
        .verticalTabsAndFormFeeds,
    ]

    /// The line breaks in `bytes`, a file's contents, that have a byte
    /// after them, since one at the very end moves no line, and every CR
    /// LF, whose carriage return ends a line of its own for SwiftLint even
    /// at the very end.
    package init(inContents bytes: [UInt8]) {
        self = Self.scan(bytes.span, isWholeFile: true)
    }

    /// The line breaks that `line`'s content and ending show, a line on
    /// the new side of a diff: any, when it was cut short.
    package init(shownBy line: LineInfo, content: Span<UInt8>) {
        guard line.kind != .deletion else {
            self = []
            return
        }
        guard !line.isTruncated else {
            self = Self.every
            return
        }
        self = Self.scan(content, isWholeFile: false)
            .union(line.endsWithCarriageReturn ? .carriageReturnBeforeLineFeed : [])
    }

    /// The line breaks the new side of `file` shows, among the lines its
    /// diff has.
    package init(shownBy file: DiffFile) {
        self = file.lines.reduce(into: []) { found, line in
            found.formUnion(LineBreaks(shownBy: line.info, content: line.content.span))
        }
    }

    /// The line breaks in `bytes`, each a byte at a time. In a whole file,
    /// one counts only with a byte after it, but for a CR LF; in a diff
    /// line's content, a line feed or the file's end follows, so each
    /// counts. A line's content leaves out the carriage return before its
    /// line feed.
    private static func scan(_ bytes: Span<UInt8>, isWholeFile: Bool) -> LineBreaks {
        var found: LineBreaks = []
        var index = 0
        // Imperative: a byte at a time, the fastest a debug build reads,
        // stopping once every kind is found.
        while index < bytes.count, found != every {
            let length: Int
            let kind: LineBreaks
            switch bytes[index] {
            case UInt8(ascii: "\r"):
                let isBeforeLineFeed = index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "\n")
                (length, kind) = isBeforeLineFeed ? (2, .carriageReturnBeforeLineFeed) : (1, .loneCarriageReturn)
            case 0xE2 where index + 2 < bytes.count && bytes[index + 1] == 0x80
                && (bytes[index + 2] == 0xA8 || bytes[index + 2] == 0xA9):
                (length, kind) = (3, .unicodeLineBreaks)
            case 0xC2 where index + 1 < bytes.count && bytes[index + 1] == 0x85:
                (length, kind) = (2, .unicodeLineBreaks)
            case 0x0B, 0x0C:
                (length, kind) = (1, .verticalTabsAndFormFeeds)
            default:
                (length, kind) = (1, [])
            }
            if !isWholeFile || index + length < bytes.count || kind == .carriageReturnBeforeLineFeed {
                found.formUnion(kind)
            }
            index += length
        }
        return found
    }
}

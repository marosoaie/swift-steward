/// The hidden first line that tells Steward's summary comment, and its
/// review comments, from the other comments on a pull request.
///
/// An HTML comment, so GitHub renders nothing for it. Only the first line
/// counts: a reply that quotes the summary (`> <!-- … -->`) or mentions the
/// marker further down isn't a summary comment. The summary is an issue
/// comment and review comments are listed apart, so one marker serves both.
///
/// A run with an id (`--id`) has a marker of its own,
/// `<!-- steward-summary:<id> -->`, so several runs on one pull request
/// keep their comments apart; a run without one keeps the plain marker.
package struct SummaryMarker: Sendable, Hashable {
    /// The marker `GitHubHost` uses outside tests for a run without an id.
    static let steward = SummaryMarker(line: "<!-- steward-summary -->")

    /// The most bytes, and so characters, an id has.
    package static let maximumIDLength = 64

    /// One line, without its line ending.
    let line: String

    /// Whether `id` can key a marker: 1 to 64 of the ASCII letters and
    /// digits, `.`, `_` and `-`. None of them is `>`, so the HTML comment
    /// can't end before the marker does.
    package static func isValid(id: String) -> Bool {
        (1...maximumIDLength).contains(id.utf8.count) && id.utf8.allSatisfy(isAllowedInID)
    }

    /// Whether `byte` may be in an id. Internal, so a test can try every
    /// byte, not only those that are characters by themselves.
    static func isAllowedInID(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
            true
        default:
            false
        }
    }

    /// The text to post: the marker line, then `body`.
    func marking(_ body: String) -> String {
        "\(line)\n\(body)"
    }

    /// The text after the marker line, or nil when `text` doesn't start with
    /// it.
    ///
    /// Compares bytes, not characters: in a `String`, `\r\n` is a single
    /// character, and comments edited in GitHub's web editor come back with
    /// CRLF line endings.
    func body(ofMarked text: String) -> String? {
        let bytes = text.utf8
        let newline = bytes.firstIndex(of: UInt8(ascii: "\n"))
        let firstLine = bytes[..<(newline ?? bytes.endIndex)]
        let content = firstLine.last == UInt8(ascii: "\r") ? firstLine.dropLast() : firstLine
        guard content.elementsEqual(line.utf8) else {
            return nil
        }
        return newline.map { String(text[bytes.index(after: $0)...]) } ?? ""
    }
}

extension SummaryMarker {
    /// The marker of a run with `id`, `<!-- steward-summary:<id> -->`, or
    /// `steward` without one.
    ///
    /// - Precondition: `id` is nil or one `isValid(id:)` accepts; any
    ///   other could end the HTML comment early. A release build doesn't
    ///   check it, so the caller passes a valid one, as the runner does
    ///   once `--id` has checked it.
    init(id: String?) {
        assert(id.map(Self.isValid(id:)) ?? true, "An id SummaryMarker.isValid(id:) refuses")
        self = id.map { SummaryMarker(line: "<!-- steward-summary:\($0) -->") } ?? .steward
    }
}

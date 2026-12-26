import GitDiffKit

extension DamageReport {
    /// Whether the diff may be missing changed lines where it's damaged,
    /// so that what it shows can't stand for the whole change: a hunk that
    /// ends before its line counts are used up, as in a diff cut short; an
    /// `@@` line in a file that isn't a valid hunk header, whose lines are
    /// then read as text; a hunk before any file header, whose lines belong
    /// to no file and which a diff cut at its start would show; a file the
    /// parser leaves out; and a reason this version doesn't know. An `@@`
    /// line before any file that isn't a hunk header is text, such as a
    /// commit message's in `git format-patch` output. A line without its
    /// marker, which is read as context, a misplaced `\ No newline at end
    /// of file`, a header value that doesn't parse, and a binary patch that
    /// ends early leave every changed line in place, but for an added line
    /// in a file without a new path, which the command-line tool refuses
    /// on its own. `severity` says whether a file was left out, not whether
    /// lines were.
    package var losesChangedLines: Bool {
        switch reason {
        case .missingLineMarker, .misplacedNoNewlineMarker, .ignoredHeaderValue, .malformedBinaryPatch: false
        case .malformedHunkHeader: file != nil
        case .hunkCutShort, .hunkWithoutFile, .headerTooLarge, .tooManyParents: true
        @unknown default: true
        }
    }

    /// Where the diff is damaged, and how, in one sentence.
    package var sentence: String {
        let path = (file?.newPath ?? file?.oldPath).map { " (\($0.string))" } ?? ""
        return "The diff is damaged at line \(lineNumber)\(path): \(Self.text(of: reason))."
    }

    private static func text(of reason: Reason) -> String {
        switch reason {
        case .hunkCutShort: "a hunk ends before its line counts are used up"
        case .missingLineMarker: "a hunk line has no +, -, or space marker"
        case .misplacedNoNewlineMarker: "a \"\\ No newline at end of file\" line is out of place"
        case .ignoredHeaderValue: "a value in the file's header doesn't parse"
        case .malformedHunkHeader: "an @@ line isn't a valid hunk header"
        case .hunkWithoutFile: "a hunk comes before any file header"
        case .malformedBinaryPatch: "a binary patch ends early"
        case .headerTooLarge: "the file's header is too large"
        case .tooManyParents: "a combined diff has more than 64 parents"
        @unknown default: "a problem this version of Steward doesn't describe (\(reason))"
        }
    }
}

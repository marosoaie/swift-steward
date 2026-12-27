import GitDiffKit

extension ChangedLineNumbers {
    /// Parses the diff at `pathArgument` ("-" for stdin) without loading it
    /// into memory at once, and throws as `StreamedChanges` does.
    init(streamingFrom pathArgument: String) throws {
        self = try StreamedChanges(streamingFrom: pathArgument, readingLineBreaks: false).lineNumbers
    }
}

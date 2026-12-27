import ArgumentParser
import Foundation
import GitDiffKit

struct Changes: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the files and line numbers a diff adds or modifies.",
        discussion: """
            Line numbers are new-side (post-change) numbers. Deleted files and \
            pure renames produce no entries; modified lines count as added \
            because git represents a modification as a removal plus an addition.

            A diff that may be missing changed lines, such as one cut short in \
            a hunk or after a file's +++ line, is an error, as an unreadable \
            one is: the command names where it's damaged on standard error, \
            prints nothing, and exits with 64. A diff cut between files or \
            hunks, inside a hunk's last line, or in a file's header before its \
            --- line can't be told from a whole one, so success doesn't show \
            that it's whole. Damage that keeps every changed line, such as a \
            context line without its space, is read as it is. Give it git diff \
            output: a patch from git format-patch or git show --format=%B is \
            refused when its commit message quotes part of a diff, a valid hunk \
            header or a file's --- and +++ lines, and one that quotes a whole \
            diff, or several such patches concatenated, can be read wrongly; \
            git show and git log -p indent the message, and are read.

            Example:
              git diff origin/main...HEAD | steward changes -
            """,
    )

    enum OutputFormat: String, CaseIterable, ExpressibleByArgument {
        case json
        case text
    }

    @Argument(help: "Path to a unified diff, or '-' for stdin.")
    var diffPath: String

    @Option(help: """
        Output format: compact line ranges (json) or one greppable path:line \
        per line (text), which escapes control characters and workflow \
        command syntax.
        """)
    var format: OutputFormat = .json

    func run() throws {
        let changes = try ChangedLineNumbers(streamingFrom: diffPath)

        switch format {
        case .json:
            let entries = changes.sortedPaths.map { path -> FileEntry in
                let ranges = changes.ranges(in: path)
                return FileEntry(
                    path: path,
                    lineCount: ranges.reduce(0) { $0 + $1.count },
                    ranges: ranges.map { RangeEntry(start: $0.lowerBound, end: $0.upperBound) },
                )
            }
            print(try JSON.encode(entries))
        case .text:
            // Nested loops so a kernel-sized result streams
            // through the buffer instead of materializing millions of lines.
            var output = BufferedStandardOutput()
            for path in changes.sortedPaths {
                let shown = readable(path)
                for range in changes.ranges(in: path) {
                    for line in range {
                        output.writeLine("\(shown):\(line)")
                    }
                }
            }
            output.flush()
        }
    }
}

// Private helpers must remain with their consumers.
private struct RangeEntry: Encodable { // swiftlint:disable:this one_declaration_per_file
    var start: Int
    var end: Int
}

// Private helpers must remain with their consumers.
private struct FileEntry: Encodable { // swiftlint:disable:this one_declaration_per_file
    var path: String
    var lineCount: Int
    var ranges: [RangeEntry]
}

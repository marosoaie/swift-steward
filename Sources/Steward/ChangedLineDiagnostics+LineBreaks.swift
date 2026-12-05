import GitDiffKit
import OutputEscaping

extension ChangedLineDiagnostics {
    /// The pull request's changed lines; the files whose every line counts
    /// as changed; and of those, the ones a carriage return breaks where
    /// git doesn't, whose diagnostics stay at their built line, since no
    /// map of git's lines places them.
    struct ChangedFiles {
        var lines: ChangedLineNumbers
        var wholeFiles: Set<String>
        var lineBroken: Set<String>
    }

    /// The pull request's changed lines and files kept whole, a file whose
    /// lines a carriage return breaks among them.
    static func changedFiles(in context: Context, log: Log) async throws -> ChangedFiles {
        let broken = try await brokenAtCarriageReturns(in: context, log: log)
        return ChangedFiles(
            lines: context.git.changedLineNumbers,
            wholeFiles: context.git.filesKeptWhole.union(broken),
            lineBroken: broken
        )
    }

    /// The head paths of the changed files whose lines a carriage return
    /// breaks where git doesn't, each of which the log names. When the
    /// changed files can't be read, the log says so, and there are none.
    static func brokenAtCarriageReturns(in context: Context, log: Log) async throws -> Set<String> {
        let broken: Set<String>
        do {
            broken = try await filesBrokenAtCarriageReturns(in: context)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log.write("""
                Couldn't read the changed files for carriage returns that break their lines: \
                \(String(errorDescription: error).escapedForReading(keeping: []))
                """)
            broken = []
        }
        broken.sorted().forEach { path in
            log.write("""
                \(path.escapedForReading(keeping: [])) holds a carriage return that git doesn't count as a line \
                break, so its diagnostics are kept whatever their line
                """)
        }
        return broken
    }

    /// The head paths of the changed text files whose contents hold a
    /// carriage return that a line feed doesn't follow. Compilers and
    /// linters count such a carriage return as a line break, and git
    /// doesn't, so the line a diagnostic in such a file names isn't the
    /// diff's line, and the file is kept whole, as one whose changed lines
    /// aren't known. A carriage return before a line feed, or at the very
    /// end, is one line break for both.
    ///
    /// The files are read a batch at a time through the context's reader,
    /// as `Rule.changedFiles` reads them. One it can't read, over
    /// `FileContents.defaultLimit` bytes or with a name that isn't UTF-8,
    /// is judged by the lines its diff shows on the new side, a line cut
    /// short counting as one that holds such a carriage return; one the
    /// diff shows as binary is kept whole already.
    static func filesBrokenAtCarriageReturns(in context: Context) async throws -> Set<String> {
        let files = context.git.diff.files.filter { file in
            file.header.change != .deleted && !file.header.isBinary
                && file.header.newMode != .symlink && file.header.newMode != .gitlink && file.header.newPath != nil
        }
        let perBatch = max(1, Rule.changedFilesBatchBytes / FileContents.defaultLimit)
        var found: Set<String> = []
        // Imperative: each batch awaits its read.
        for start in stride(from: 0, to: files.count, by: perBatch) {
            let batch = files[start..<min(start + perBatch, files.count)]
            let readable = batch.compactMap { file in
                file.header.newPath.flatMap { String(validating: $0.bytes, as: UTF8.self) }.map { (file, $0) }
            }
            let contents = readable.isEmpty ? [] : try await context.localRepository.contents(
                ofFilesAt: readable.map(\.1),
                in: context.git.head,
                limit: FileContents.defaultLimit
            )
            let read = Dictionary(zip(readable.map(\.1), contents)) { first, _ in first }
            found.formUnion(batch.compactMap { file in
                guard let path = file.header.newPath else { return nil }
                let isBroken = if let valid = String(validating: path.bytes, as: UTF8.self),
                    case .bytes(let bytes)? = read[valid] {
                    holdsLoneCarriageReturn(bytes)
                } else {
                    showsCarriageReturn(file)
                }
                return isBroken ? path.string : nil
            })
        }
        return found
    }

    /// Whether the new side of `file`, among the lines its diff shows,
    /// holds a carriage return git doesn't count, or a line cut short,
    /// which could hide one. A line's content leaves out a carriage return
    /// before its line feed.
    static func showsCarriageReturn(_ file: DiffFile) -> Bool {
        file.lines.contains { line in
            line.info.kind != .deletion && (line.info.isTruncated || line.content.contains(UInt8(ascii: "\r")))
        }
    }

    /// Whether `bytes` hold a carriage return with a byte after it that
    /// isn't a line feed.
    static func holdsLoneCarriageReturn(_ bytes: [UInt8]) -> Bool {
        bytes.indices.dropLast().contains { bytes[$0] == UInt8(ascii: "\r") && bytes[$0 + 1] != UInt8(ascii: "\n") }
    }
}

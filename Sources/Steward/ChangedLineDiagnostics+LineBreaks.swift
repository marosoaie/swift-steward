import GitDiffKit
import OutputEscaping

extension ChangedLineDiagnostics {
    /// The head paths of the files whose every line counts as changed: those
    /// `GitChanges` keeps whole, and those whose lines a carriage return
    /// breaks where git doesn't, each of which the log names. When the
    /// changed files can't be read, the log says so, and only the first
    /// are kept whole.
    static func filesKeptWhole(in context: Context, log: Log) async throws -> Set<String> {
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
        return context.git.filesKeptWhole.union(broken)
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
    /// as `Rule.changedFiles` reads them. One over
    /// `FileContents.defaultLimit` bytes, or that isn't a regular file,
    /// isn't read, and is left as it is; one the diff shows as binary is
    /// kept whole already.
    static func filesBrokenAtCarriageReturns(in context: Context) async throws -> Set<String> {
        let paths = context.git.diff.files.compactMap { file -> String? in
            guard file.header.change != .deleted, !file.header.isBinary,
                  file.header.newMode != .symlink, file.header.newMode != .gitlink,
                  let path = file.header.newPath
            else { return nil }
            return String(validating: path.bytes, as: UTF8.self)
        }
        let perBatch = max(1, Rule.changedFilesBatchBytes / FileContents.defaultLimit)
        var found: Set<String> = []
        // Imperative: each batch awaits its read.
        for start in stride(from: 0, to: paths.count, by: perBatch) {
            let batch = Array(paths[start..<min(start + perBatch, paths.count)])
            let contents = try await context.localRepository.contents(
                ofFilesAt: batch,
                in: context.git.head,
                limit: FileContents.defaultLimit
            )
            found.formUnion(zip(batch, contents).compactMap { path, contents in
                guard case .bytes(let bytes) = contents, holdsLoneCarriageReturn(bytes) else { return nil }
                return path
            })
        }
        return found
    }

    /// Whether `bytes` hold a carriage return with a byte after it that
    /// isn't a line feed.
    static func holdsLoneCarriageReturn(_ bytes: [UInt8]) -> Bool {
        bytes.indices.dropLast().contains { bytes[$0] == UInt8(ascii: "\r") && bytes[$0 + 1] != UInt8(ascii: "\n") }
    }
}

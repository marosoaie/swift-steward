import DiffDiagnostics
import Foundation
import GitDiffKit
import OutputEscaping

extension ChangedLineDiagnostics {
    /// The pull request's changed lines; the files whose every line counts
    /// as changed whatever the tool; and the changed files that hold line
    /// breaks git doesn't count, with them.
    struct ChangedFiles {
        var lines: ChangedLineNumbers
        var keptWhole: Set<String>
        var lineBreaks: [String: LineBreaks]

        /// The files whose lines a tool that counts `counted` numbers
        /// otherwise than git, whose diagnostics stay at their built line,
        /// since no map of git's lines places them.
        func lineBroken(counting counted: LineBreaks) -> Set<String> {
            Set(lineBreaks.compactMap { path, found in found.isDisjoint(with: counted) ? nil : path })
        }

        /// The files whose every line counts as changed for a tool that
        /// counts `counted`: those kept whole, and those it numbers
        /// otherwise than git.
        func wholeFiles(counting counted: LineBreaks) -> Set<String> {
            keptWhole.union(lineBroken(counting: counted))
        }
    }

    /// The pull request's changed lines and files kept whole, and the line
    /// breaks git doesn't count in each changed file that holds one of
    /// `counted`, which the log names.
    static func changedFiles(in context: Context, counting counted: LineBreaks, log: Log) async throws -> ChangedFiles {
        // A checkout's line endings, as `eol` or `core.autocrlf` make them,
        // can hold a carriage return before each line feed that the commit
        // doesn't, and a tool reads the checkout.
        let inCheckout = counted.contains(.carriageReturnBeforeLineFeed)
            ? checkoutLineBreaks(of: lineFiles(in: context), in: context.run.workspace)
            : [:]
        let lineBreaks = try await lineBreaks(in: context, log: log).merging(inCheckout) { $0.union($1) }
            .filter { _, found in !found.isDisjoint(with: counted) }
        lineBreaks.keys.sorted().forEach { path in
            log.write("""
                \(path.escapedForReading(keeping: [])) holds a line break that git doesn't count and a tool here \
                does, so that tool's diagnostics there are kept whatever their line
                """)
        }
        return ChangedFiles(
            lines: context.git.changedLineNumbers,
            keptWhole: context.git.filesKeptWhole,
            lineBreaks: lineBreaks
        )
    }

    /// The line breaks git doesn't count in each changed text file at the
    /// head. When the changed files can't be read, the log says so, and
    /// each is judged by the lines its diff shows.
    static func lineBreaks(in context: Context, log: Log) async throws -> [String: LineBreaks] {
        do {
            return try await readLineBreaks(in: context)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log.write("""
                Couldn't read the changed files for line breaks git doesn't count, so their diffs' lines are \
                read instead: \(String(errorDescription: error).escapedForReading(keeping: []))
                """)
            return lineBreaks(of: lineFiles(in: context), read: [:])
        }
    }

    /// The line breaks git doesn't count in each changed text file at the
    /// head, by its head path, for the files that hold one. Compilers and
    /// linters count some of them, each tool its own, so the line a
    /// diagnostic in such a file names isn't the diff's line.
    ///
    /// The files are read a batch at a time through the context's reader,
    /// as `Rule.changedFiles` reads them. One it can't read, over
    /// `FileContents.defaultLimit` bytes or with a name that isn't UTF-8,
    /// is judged by the lines its diff shows on the new side, a line cut
    /// short counting as one that holds any; one the diff shows as binary
    /// is kept whole already.
    static func readLineBreaks(in context: Context) async throws -> [String: LineBreaks] {
        let files = lineFiles(in: context)
        let perBatch = max(1, Rule.changedFilesBatchBytes / FileContents.defaultLimit)
        var found: [String: LineBreaks] = [:]
        // Imperative: each batch awaits its read.
        for start in stride(from: 0, to: files.count, by: perBatch) {
            let batch = Array(files[start..<min(start + perBatch, files.count)])
            let readable = batch.compactMap { file in
                file.header.newPath.flatMap { String(validating: $0.bytes, as: UTF8.self) }
            }
            let contents = readable.isEmpty ? [] : try await context.localRepository.contents(
                ofFilesAt: readable,
                in: context.git.head,
                limit: FileContents.defaultLimit
            )
            found.merge(lineBreaks(of: batch, read: Dictionary(zip(readable, contents)) { first, _ in first })) { $1 }
        }
        return found
    }

    /// The line breaks git doesn't count in the copy of each of `files` in
    /// the checkout at `workspace`, for the files whose copy, of at most
    /// `FileContents.defaultLimit` bytes, holds one.
    private static func checkoutLineBreaks(of files: [DiffFile], in workspace: String) -> [String: LineBreaks] {
        let root = workspace.hasSuffix("/") ? workspace : workspace + "/"
        return Dictionary(files.compactMap { file in
            guard let path = file.header.newPath.flatMap({ String(validating: $0.bytes, as: UTF8.self) }) else {
                return nil
            }
            let found = Blocking.withAutoreleasePool { () -> LineBreaks in
                let size = (try? FileManager.default.attributesOfItem(atPath: root + path))?[.size] as? Int
                guard let size, size <= FileContents.defaultLimit,
                      let data = FileManager.default.contents(atPath: root + path)
                else { return [] }
                return LineBreaks(inContents: Array(data))
            }
            return found.isEmpty ? nil : (path, found)
        }) { first, _ in first }
    }

    /// The changed files whose new side has lines: not deleted, binary, a
    /// link or a submodule.
    private static func lineFiles(in context: Context) -> [DiffFile] {
        context.git.diff.files.filter { file in
            file.header.change != .deleted && !file.header.isBinary
                && file.header.newMode != .symlink && file.header.newMode != .gitlink && file.header.newPath != nil
        }
    }

    /// The line breaks git doesn't count in each of `files` that holds
    /// one: in its contents, when `read` has them, and in the lines its
    /// diff shows otherwise.
    private static func lineBreaks(of files: [DiffFile], read: [String: FileContents]) -> [String: LineBreaks] {
        Dictionary(files.compactMap { file in
            guard let path = file.header.newPath else { return nil }
            let found = if let valid = String(validating: path.bytes, as: UTF8.self),
                case .bytes(let bytes)? = read[valid] {
                LineBreaks(inContents: bytes)
            } else {
                LineBreaks(shownBy: file)
            }
            return found.isEmpty ? nil : (path.string, found)
        }) { first, _ in first }
    }
}

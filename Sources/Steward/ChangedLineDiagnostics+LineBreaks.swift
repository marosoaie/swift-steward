// Private helpers must remain with their consumers.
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
        // A tool reads the checkout, which can hold a break the head
        // doesn't: one the built commit's base side added, or a carriage
        // return before each line feed, as `eol` or `core.autocrlf` make it.
        let inCheckout = checkoutLineBreaks(
            of: lineFiles(in: context),
            in: context.run.workspace,
            lineMap: context.run.lineMap,
        )
        let lineBreaks = try await lineBreaks(in: context, log: log).merging(inCheckout) { $0.union($1) }
            .filter { _, found in !found.isDisjoint(with: counted) }
        // Append to the log in sorted order.
        for path in lineBreaks.keys.sorted() {
            log.write("""
                \(path.escapedForReading(keeping: [])) holds a line break that git doesn't count and a tool here \
                does, so that tool's diagnostics there are kept whatever their line
                """)
        }
        return ChangedFiles(
            lines: context.git.changedLineNumbers,
            keptWhole: context.git.filesKeptWhole,
            lineBreaks: lineBreaks,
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
            return lineBreaks(of: lineFiles(in: context).map { ($0, nil) })
        }
    }

    /// The line breaks git doesn't count in each changed text file at the
    /// head, by its head path, for the files that hold one. Compilers and
    /// linters count some of them, each tool its own, so the line a
    /// diagnostic in such a file names isn't the diff's line.
    ///
    /// The files are read a batch at a time through the context's reader,
    /// as `Rule.changedFiles` reads them, until `limit` bytes have been
    /// read in all. One it doesn't read, past that, over
    /// `FileContents.defaultLimit` bytes or with a name that isn't UTF-8,
    /// is judged by the lines its diff shows on the new side, a line cut
    /// short counting as one that holds any; one the diff shows as binary
    /// is kept whole already. Each file is judged by its own contents,
    /// even where two paths share a key.
    static func readLineBreaks(in context: Context, limit: Int = headReadLimit) async throws -> [String: LineBreaks] {
        let files = lineFiles(in: context)
        let perBatch = max(1, Rule.changedFilesBatchBytes / FileContents.defaultLimit)
        var found: [String: LineBreaks] = [:]
        var unread = limit
        // Imperative: each batch awaits its read.
        for start in stride(from: 0, to: files.count, by: perBatch) {
            let batch = Array(files[start..<min(start + perBatch, files.count)])
            let paths = batch.map { file in
                file.header.newPath.flatMap { String(validating: $0.bytes, as: UTF8.self) }
            }
            let readable = unread > 0 ? paths.compactMap(\.self) : []
            let contents = readable.isEmpty ? [] : try await context.localRepository.contents(
                ofFilesAt: readable,
                in: context.git.head,
                limit: FileContents.defaultLimit,
            )
            // A reader of a test's own may answer for fewer paths, or more.
            guard contents.count == readable.count else {
                throw AnswerCount(answers: contents.count, paths: readable.count)
            }
            unread -= contents.reduce(0) { total, read in
                if case .bytes(let bytes) = read { total + bytes.count } else { total }
            }
            // Each file's contents by its place in the batch, not by its
            // path, which another file's can equal as a key.
            let read = Dictionary(uniqueKeysWithValues: zip(paths.indices.filter { paths[$0] != nil }, contents))
            found.merge(lineBreaks(of: batch.indices.map { (batch[$0], read[$0]) })) { $0.union($1) }
        }
        return found
    }

    /// The line breaks git doesn't count in the copy of each of `files` in
    /// the checkout at `workspace`, built from the commit `lineMap` maps,
    /// for the files whose copy holds one, by head path. A file's copy is
    /// at each path whose file `lineMap` maps to its head path, as where
    /// the base renamed it. Regular files are read a chunk at a time, in
    /// order, up to `limit` bytes in all; a copy past that, or one whose
    /// path can't be checked or that can't be read, its name not UTF-8
    /// among them, counts as holding every kind, which can't be ruled out
    /// there. A copy that isn't a regular file, or is reached through a
    /// link, which the matching of paths through links judges, isn't read,
    /// and neither is one the checkout doesn't have: each holds none. Two
    /// paths that share a key hold what each holds.
    static func checkoutLineBreaks(
        of files: [DiffFile],
        in workspace: String,
        lineMap: LineMap,
        limit: Int = checkoutReadLimit,
    ) -> [String: LineBreaks] {
        let root = workspace.hasSuffix("/") ? workspace : workspace + "/"
        let builtPaths = Dictionary(grouping: lineMap.files.keys) { lineMap.files[$0]?.headPath }
        var unread = limit
        return Dictionary(files.compactMap { file in
            guard let newPath = file.header.newPath else { return nil }
            let found = String(validating: newPath.bytes, as: UTF8.self).map { path in
                let paths = builtPaths[path, default: []] + (lineMap.files[path] == nil ? [path] : [])
                return paths.reduce(into: LineBreaks()) { found, built in
                    // A lossy path names no file there.
                    found.formUnion(built.contains("\u{FFFD}") ? .every : Blocking.withAutoreleasePool {
                        checkoutLineBreaks(at: built, under: root, unread: &unread)
                    })
                }
            } ?? .every
            return found.isEmpty ? nil : (newPath.string, found)
        }) { $0.union($1) }
    }

    /// The most bytes of head copies the rule reads, in all, but for the
    /// rest of the batch that reaches it.
    static let headReadLimit = 64 << 20

    /// The most bytes of checkout copies the rule reads, in all: past it, a
    /// copy counts as holding every kind of line break.
    static let checkoutReadLimit = 64 << 20

    /// The bytes of a checkout copy read at a time.
    static let checkoutChunk = 1 << 16

    /// The line breaks git doesn't count in the file at `relativePath`
    /// under `root`, read as `checkoutLineBreaks(of:in:lineMap:limit:)`
    /// reads it: from a regular file the path names, through directories,
    /// not links, a chunk at a time, taking what it reads from `unread`.
    /// Each chunk is scanned with the last bytes before it, as many as a
    /// break takes, so a break across two chunks is found, and one at a
    /// chunk's end is judged with the byte after it.
    private static func checkoutLineBreaks(
        at relativePath: String,
        under root: String,
        unread: inout Int,
    ) -> LineBreaks {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        let entries = components.indices.lazy.map { last in
            Entry(at: root + components[...last].joined(separator: "/"))
        }
        // The first that isn't a directory decides, the copy itself last.
        switch entries.enumerated().first(where: { $0.element != .directory }) {
        case let (offset, .regularFile)? where offset == components.count - 1: break
        case (_, .unchecked)?: return .every
        default: return []
        }
        let path = root + relativePath
        guard let handle = FileHandle(forReadingAtPath: path) else { return .every }
        defer { try? handle.close() }
        var found: LineBreaks = []
        var carried: [UInt8] = []
        // Imperative: a chunk at a time, each read after the last.
        while found != .every {
            let chunk: [UInt8]
            do {
                // A byte past what's left tells a copy that goes on past it.
                chunk = try Blocking.withAutoreleasePool {
                    try handle.read(upToCount: min(checkoutChunk, unread + 1)).map(Array.init) ?? []
                }
            } catch {
                return .every
            }
            guard !chunk.isEmpty else { break }
            guard chunk.count <= unread else { return .every }
            unread -= chunk.count
            let bytes = carried + chunk
            found.formUnion(LineBreaks(inContents: bytes))
            carried = Array(bytes.suffix(3))
        }
        return found
    }

    /// The changed files whose new side has lines, one of them added: not
    /// deleted, binary, a link or a submodule. In a file with no added
    /// line, no diagnostic is on a changed line, however a tool numbers it.
    private static func lineFiles(in context: Context) -> [DiffFile] {
        let added = context.git.changedLineNumbers.files
        return context.git.diff.files.filter { file in
            file.header.change != .deleted && !file.header.isBinary
                && file.header.newMode != .symlink && file.header.newMode != .gitlink
                && file.header.newPath.map { added[$0.string] != nil } == true
        }
    }

    /// The line breaks git doesn't count in each of `files` that holds
    /// one: in its contents, when they were read, and in the lines its diff
    /// shows otherwise. Two paths that share a key, as an NFC and an NFD
    /// spelling of one name do, hold what each holds.
    private static func lineBreaks(of files: [(DiffFile, FileContents?)]) -> [String: LineBreaks] {
        Dictionary(files.compactMap { file, contents in
            guard let path = file.header.newPath else { return nil }
            let found = if case .bytes(let bytes)? = contents {
                LineBreaks(inContents: bytes)
            } else {
                LineBreaks(shownBy: file)
            }
            return found.isEmpty ? nil : (path.string, found)
        }) { $0.union($1) }
    }
}

/// What a path in the checkout names, read without following a link.
private enum Entry {
    case directory
    case regularFile
    /// A link, or another kind of file.
    case other
    /// Nothing, as where a directory on the path isn't one.
    case absent
    /// The read failed otherwise, so what's there isn't known.
    case unchecked

    init(at path: String) {
        do {
            let type = try FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType
            self = switch type {
            case .typeDirectory?: .directory
            case .typeRegular?: .regularFile
            default: .other
            }
        } catch {
            let posix = (error as? CocoaError)?.underlying as? POSIXError
            self = [.ENOENT, .ENOTDIR].contains(posix?.code) ? .absent : .unchecked
        }
    }
}

/// A batch read that gave another number of answers than it had paths.
private struct AnswerCount: Error, CustomStringConvertible { // swiftlint:disable:this one_declaration_per_file
    let answers: Int
    let paths: Int

    var description: String { "The reader gave \(answers) answers for \(paths) paths." }
}

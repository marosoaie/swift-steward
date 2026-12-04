import GitDiffKit

extension GitChanges {
    /// `diff`, the diff from `mergeBase` to `head`, with the files git
    /// took for binary although they hold text diffed again as text; and
    /// the head paths of the files the merge base's attributes mark
    /// binary, which stay so.
    ///
    /// Git diffs some text files as binary, and a binary file has no lines
    /// in a diff, so a rule that reads changed lines would find none in
    /// it. So each file git called binary whose head contents are UTF-8 of
    /// at most `FileContents.defaultLimit` bytes is diffed again with
    /// `--text`, with the same options and attributes, and its text diff
    /// takes the binary one's place. A file the merge base's
    /// `.gitattributes` mark `-diff` or `binary` stays binary, as the base
    /// branch decided; so does one that isn't UTF-8, is larger, or whose
    /// second diff doesn't make the same change, such as a rename.
    ///
    /// Paths reach git byte for byte and literally (`--literal-pathspecs`),
    /// a renamed file's old path with its new one, so git sees the same
    /// rename. Each call takes at most 64 KiB of paths and 1,000 files, so
    /// no `xargs` splits a rename's two paths.
    static func readingText(
        in diff: Diff,
        mergeBase: String,
        head: String,
        git: Git
    ) async throws -> (diff: Diff, binaryByAttributes: Set<String>) {
        let binary = diff.files.filter { $0.header.isBinary && $0.header.newPath != nil }
        guard !binary.isEmpty else { return (diff, []) }
        let unset = try await git.pathsUnsettingDiff(
            Array(Set(binary.flatMap(\.header.pathBytes))),
            attributesFrom: mergeBase
        )
        let byAttributes = binary.filter { !Set($0.header.pathBytes).isDisjoint(with: unset) }
        let others = binary.filter { Set($0.header.pathBytes).isDisjoint(with: unset) }
        let contents = try await GitRepository(git: git).contents(
            ofFilesAt: others.compactMap { $0.header.newPath?.string },
            in: head,
            limit: FileContents.defaultLimit
        )
        let text = zip(others, contents).compactMap { file, contents -> DiffFile? in
            guard case .bytes(let bytes) = contents, String(validating: bytes, as: UTF8.self) != nil else { return nil }
            return file
        }
        let binaryByAttributes = Set(byAttributes.compactMap { $0.header.newPath?.string })
        guard !text.isEmpty else { return (diff, binaryByAttributes) }
        let arguments = Git.diffConfiguration + ["--literal-pathspecs", "--attr-source=\(mergeBase)", "diff"]
            + Git.diffOptions + ["--unified=3", "--text", mergeBase, head, "--"]
        var rediffed: [String: DiffFile] = [:]
        // Imperative: each call awaits git, which the combinators can't.
        for call in calls(for: text) {
            let output = try await git.output(arguments, appending: call)
            Diff(diff: output).files.forEach { file in
                if let path = file.header.newPath?.string { rediffed[path] = file }
            }
        }
        var read = diff
        read.files = diff.files.map { file in
            guard file.header.isBinary, let path = file.header.newPath?.string, let text = rediffed[path],
                  !text.header.isBinary, text.header.oldPath == file.header.oldPath,
                  isSameKind(text.header.change, file.header.change)
            else { return file }
            return text
        }
        return (read, binaryByAttributes)
    }

    /// Whether two changes are of one kind, whatever a rename's similarity,
    /// which git measures by lines in a text diff and by chunks in a
    /// binary one.
    private static func isSameKind(_ first: Change, _ second: Change) -> Bool {
        switch (first, second) {
        case (.added, .added), (.deleted, .deleted), (.modified, .modified), (.renamed, .renamed), (.copied, .copied):
            true
        default:
            false
        }
    }

    /// The paths of `files`, old and new, in calls of at most 64 KiB of
    /// paths and 1,000 files each, a file's paths always in one call.
    static func calls(for files: [DiffFile]) -> [[[UInt8]]] {
        files.reduce(into: (calls: [[[UInt8]]](), bytes: 0, files: 0)) { state, file in
            let paths = file.header.pathBytes
            // One more for each path's separator.
            let size = paths.reduce(0) { $0 + $1.count + 1 }
            if !state.calls.isEmpty, state.bytes + size <= GitRepository.pathBytesPerCall, state.files < 1_000 {
                state.calls[state.calls.count - 1] += paths
                state.bytes += size
                state.files += 1
            } else {
                state.calls.append(paths)
                state.bytes = size
                state.files = 1
            }
        }.calls
    }
}

extension FileHeader {
    /// The file's paths as bytes: the new one, and the old one when it
    /// differs.
    var pathBytes: [[UInt8]] {
        [newPath, oldPath].compactMap { $0?.bytes }.reduce(into: []) { paths, path in
            if !paths.contains(path) { paths.append(path) }
        }
    }
}

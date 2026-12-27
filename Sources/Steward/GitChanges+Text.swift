import GitDiffKit

extension GitChanges {
    /// `diff`, the diff from `mergeBase` to `head`, with the files git
    /// took for binary although they hold text diffed again as text; and
    /// the head paths of the files the merge base's attributes mark
    /// binary, which stay so.
    ///
    /// Git diffs some text files as binary, and a binary file has no lines
    /// in a diff, so a rule that reads changed lines would find none in
    /// it. So each file git called binary whose head contents are UTF-8 is
    /// diffed again with `--text`, with the same options and attributes,
    /// and its text diff takes the binary one's place. A file whose head
    /// path the merge base's `.gitattributes` mark `-diff` or `binary`
    /// stays binary, as the base branch decided; one renamed away from
    /// such a path is the pull request's, and is read. A file stays binary
    /// too when it isn't UTF-8, when either side is more than
    /// `FileContents.defaultLimit` bytes or isn't a regular file, so the
    /// text diff stays as small as the files, or when its second diff
    /// doesn't make the same change; `Rule.changedFiles` then counts every
    /// line of one that is UTF-8 as changed.
    ///
    /// Paths reach git byte for byte and literally (`--literal-pathspecs`,
    /// and on macOS without composing a decomposed name), a renamed file's
    /// old path with its new one, so git sees the same rename. Each call
    /// takes at most 64 KiB of paths, 1,000 files and 64 MiB of contents,
    /// so no `xargs` splits a rename's two paths.
    static func readingText(
        in diff: Diff,
        mergeBase: String,
        head: String,
        git: Git,
    ) async throws -> (diff: Diff, binaryByAttributes: Set<String>) {
        let binary = diff.files.filter { $0.header.isBinary && $0.header.newPath != nil }
        guard !binary.isEmpty else { return (diff, []) }
        let unset = try await git.pathsUnsettingDiff(
            Array(Set(binary.compactMap { $0.header.newPath?.bytes })),
            attributesFrom: mergeBase,
        )
        let isByAttributes = { (file: DiffFile) in file.header.newPath.map { unset.contains($0.bytes) } ?? false }
        let others = binary.filter { !isByAttributes($0) }
        let text = try await textFiles(others, mergeBase: mergeBase, head: head, git: git)
        let binaryByAttributes = Set(binary.filter(isByAttributes).compactMap { $0.header.newPath?.string })
        guard !text.isEmpty else { return (diff, binaryByAttributes) }
        let arguments = Git.diffConfiguration
            + ["-c", "core.precomposeUnicode=false", "--literal-pathspecs", "--attr-source=\(mergeBase)", "diff"]
            + Git.diffOptions + ["--unified=3", "--text", mergeBase, head, "--"]
        var rediffed: [[UInt8]: DiffFile] = [:]
        // Imperative: each call awaits git, which the combinators can't.
        for call in calls(for: text) {
            let output = try await git.output(arguments, appending: call)
            // Accumulate files across git calls.
            for file in Diff(diff: output).files {
                if let path = file.header.newPath?.bytes { rediffed[path] = file }
            }
        }
        // A pathspec takes in what is under it too, so the second diff can
        // print files that weren't vetted: only those that were are read.
        let vetted = Set(text.compactMap { $0.file.header.newPath?.bytes })
        var read = diff
        read.files = diff.files.map { file in
            guard
                file.header.isBinary,
                let path = file.header.newPath,
                vetted.contains(path.bytes),
                let text = rediffed[path.bytes],
                !text.header.isBinary,
                text.header.newPath == path,
                text.header.oldPath == file.header.oldPath,
                isSameKind(text.header.change, file.header.change)
            else { return file }
            return text
        }
        return (read, binaryByAttributes)
    }

    /// Those of `files` whose sides are regular files of at most
    /// `FileContents.defaultLimit` bytes, by their tree entries' sizes,
    /// and whose head contents are UTF-8, each with its two sides' size.
    /// Paths are matched as bytes; contents are read 64 files at a time,
    /// so at most 64 MiB is held at once.
    private static func textFiles(
        _ files: [DiffFile],
        mergeBase: String,
        head: String,
        git: Git,
    ) async throws -> [(file: DiffFile, size: Int)] {
        let repository = GitRepository(git: git)
        let limit = FileContents.defaultLimit
        let heads = try await repository.entries(
            named: Set(files.compactMap { $0.header.newPath?.bytes }),
            in: head,
            pathBytesPerCall: GitRepository.pathBytesPerCall,
        )
        let bases = try await repository.entries(
            named: Set(files.compactMap { $0.header.oldPath?.bytes }),
            in: mergeBase,
            pathBytesPerCall: GitRepository.pathBytesPerCall,
        )
        // A file, its head blob, and both sides' size.
        struct Candidate {
            var file: DiffFile
            var object: String
            var size: Int
        }
        let small = files.compactMap { file -> Candidate? in
            guard
                let path = file.header.newPath,
                let entry = heads[path.bytes],
                entry.isRegularFile,
                let size = entry.size,
                size <= limit
            else { return nil }
            // An added file has no base side.
            let oldSize = file.header.oldPath.map { oldPath -> Int? in
                guard let base = bases[oldPath.bytes], base.isRegularFile, let size = base.size, size <= limit else {
                    return nil
                }
                return size
            } ?? 0
            return oldSize.map { Candidate(file: file, object: entry.object, size: size + $0) }
        }
        var text: [(file: DiffFile, size: Int)] = []
        // Imperative: each batch awaits git, which the combinators can't.
        for start in stride(from: 0, to: small.count, by: 64) {
            let batch = small[start..<Swift.min(start + 64, small.count)]
            let objects = try await repository.objects(Set(batch.map(\.object)).sorted())
            text += batch.filter { candidate in
                guard let object = objects[candidate.object] else { return false }
                return object.type == "blob" && String(validating: object.bytes, as: UTF8.self) != nil
            }
            .map { ($0.file, $0.size) }
        }
        return text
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

    /// The most bytes of contents, both sides', one call's files hold.
    static let contentBytesPerCall = 64 << 20

    /// The paths of `files`, old and new, in calls of at most 64 KiB of
    /// paths, 1,000 files and `contentBytesPerCall` of their sizes each, a
    /// file's paths always in one call.
    static func calls(for files: [(file: DiffFile, size: Int)]) -> [[[UInt8]]] {
        files.reduce(into: (calls: [[[UInt8]]](), bytes: 0, files: 0, size: 0)) { state, entry in
            let paths = entry.file.header.pathBytes
            // One more for each path's separator.
            let bytes = paths.reduce(0) { $0 + $1.count + 1 }
            if
                !state.calls.isEmpty,
                state.bytes + bytes <= GitRepository.pathBytesPerCall,
                state.files < 1_000,
                state.size + entry.size <= contentBytesPerCall {
                state.calls[state.calls.count - 1] += paths
                state.bytes += bytes
                state.files += 1
                state.size += entry.size
            } else {
                state.calls.append(paths)
                state.bytes = bytes
                state.files = 1
                state.size = entry.size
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

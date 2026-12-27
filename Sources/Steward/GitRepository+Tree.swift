extension GitRepository {
    /// One record of `git ls-tree -z --long`:
    /// `<mode> SP <type> SP <object> SP <size> TAB <path> NUL`, the size
    /// padded with spaces, `-` for a directory or a submodule, or `BAD`
    /// for a blob the repository doesn't have.
    struct TreeEntry: Sendable, Hashable {
        /// Six octal digits: `100644` or `100755` for a regular file,
        /// `120000` for a symbolic link, `160000` for a submodule,
        /// `040000` for a directory.
        var mode: String
        var type: String
        var object: String
        /// Nil for a directory or a submodule, and for a blob the
        /// repository is missing, as a partial clone may be.
        var size: Int?
        /// The path from the repository's root, byte for byte.
        var path: [UInt8]

        /// Whether it's a regular file. Read from the mode, which git sets
        /// apart from the object's type, so a symbolic link, a blob whose
        /// mode is `120000`, isn't one.
        var isRegularFile: Bool {
            mode.hasPrefix("100") && type == "blob"
        }

        /// The record's entry, or nil when it isn't one `ls-tree` writes.
        init?(record: ArraySlice<UInt8>) {
            guard let tab = record.firstIndex(of: UInt8(ascii: "\t")) else { return nil }
            let fields = record[..<tab].split(separator: UInt8(ascii: " "))
            guard
                fields.count == 4,
                fields[2].count == 40 || fields[2].count == 64,
                fields[2].allSatisfy(Self.isHexDigit)
            else { return nil }
            mode = String(decoding: fields[0], as: UTF8.self)
            type = String(decoding: fields[1], as: UTF8.self)
            object = String(decoding: fields[2], as: UTF8.self)
            size = GitRepository.decimal(fields[3])
            path = Array(record[record.index(after: tab)...])
        }

        /// The entries of `ls-tree -z --long` output, skipping any record
        /// that isn't one.
        static func entries(in output: [UInt8]) -> [TreeEntry] {
            output.split(separator: 0).compactMap(TreeEntry.init(record:))
        }

        private static func isHexDigit(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
        }
    }

    /// The tree entries of `commit` whose paths are among `names`, by
    /// path.
    ///
    /// Paths reach git byte for byte, through `xargs -0`, and are taken
    /// literally (`--literal-pathspecs`): `a*.swift` is the file of that
    /// name, and `:(glob)` is no magic. Git on macOS mustn't compose a
    /// decomposed name it's given (`core.precomposeUnicode`, which Linux's
    /// git ignores). `--full-tree` makes them the root's, wherever the
    /// checkout is, and `-t` lists a directory even when another path
    /// leads into it. Entries are matched to `names` as bytes, since git
    /// answers `./a` with `a` and `dir/` with what's in it, and Swift's
    /// `==` takes a name's precomposed and decomposed spellings for one.
    ///
    /// Each call stays far within any `xargs`'s command line, and a path
    /// too long for one has a call of its own, whose failure fails the
    /// read. `xargs` may still split a call by count, as macOS's does past
    /// 5,000 paths: harmless, since entries are matched by path.
    ///
    /// A tree that names one path twice, with different entries, fails the
    /// read: it's damaged (`git fsck` reports `duplicateEntries`), and
    /// which one a checkout would hold is anyone's guess.
    func entries(
        named names: Set<[UInt8]>,
        in commit: String,
        pathBytesPerCall: Int,
    ) async throws -> [[UInt8]: TreeEntry] {
        var entries: [[UInt8]: TreeEntry] = [:]
        // Imperative: each call awaits git, which the combinators can't.
        for paths in Self.calls(for: names.sorted { $0.lexicographicallyPrecedes($1) }, upTo: pathBytesPerCall) {
            let output = try await git.output(
                [
                    "--literal-pathspecs",
                    "-c",
                    "core.precomposeUnicode=false",
                    "ls-tree",
                    "-z",
                    "-t",
                    "--long",
                    "--full-tree",
                    "--end-of-options",
                    "\(commit)^{commit}",
                    "--",
                ],
                appending: paths,
            )
            // Check for conflicting entries across calls before inserting.
            for entry in TreeEntry.entries(in: output) where names.contains(entry.path) {
                // The same entry twice is only `-t` listing a directory
                // again, for a path inside it in a later call.
                if let earlier = entries[entry.path], earlier != entry {
                    throw ContextError.unexpectedGitOutput(
                        arguments: ["ls-tree"],
                        reason: """
                            it listed \(String(decoding: entry.path, as: UTF8.self)) twice, as different \
                            entries: the tree is damaged (git fsck reports duplicateEntries)
                            """,
                    )
                }
                entries[entry.path] = entry
            }
        }
        return entries
    }

    /// `paths` split into calls of at most `bytes` bytes of paths each,
    /// but for a longer path, which has a call of its own.
    static func calls(for paths: [[UInt8]], upTo bytes: Int) -> [[[UInt8]]] {
        paths.reduce(into: (calls: [[[UInt8]]](), bytes: 0)) { state, path in
            // One more for the separator the arguments come with.
            let size = path.count + 1
            // Paths in memory can't sum past `Int.max`; `bytes` minus
            // anything could, were it negative.
            if !state.calls.isEmpty, state.bytes + size <= bytes {
                state.calls[state.calls.count - 1].append(path)
                state.bytes += size
            } else {
                state.calls.append([path])
                state.bytes = size
            }
        }
        .calls
    }
}

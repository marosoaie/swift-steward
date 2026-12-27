import Foundation
import GitDiffKit

extension Git {
    /// Options that fix the shape of `git diff`'s output, so a user's
    /// configuration (`diff.noprefix`, `color.ui=always`, an external diff
    /// tool, `diff.submodule=log`, `diff.interHunkContext`, `diff.algorithm`,
    /// `diff.ignoreSubmodules`, `diff.renameLimit`, …) can't break parsing,
    /// merge hunks, move them, hide a file, or split a rename. `-l1000` is
    /// git's default rename limit. Callers add the context lines they need.
    static let diffOptions = [
        "--no-color",
        "--no-ext-diff",
        "--no-textconv",
        "--no-relative",
        "--src-prefix=a/",
        "--dst-prefix=b/",
        "-M",
        "-l1000",
        "--submodule=short",
        "--ignore-submodules=none",
        "--inter-hunk-context=0",
        "--diff-algorithm=myers",
        "--indent-heuristic",
        "-O/dev/null",
    ]

    /// Settings with no command-line option that change `git diff`'s bytes,
    /// set back to git's defaults: `core.quotePath=false` writes paths raw,
    /// `diff.suppressBlankEmpty` drops the space of a blank context line,
    /// and git diffs a file over `core.bigFileThreshold` as binary. An
    /// attributes file outside the repository, `core.attributesFile` or by
    /// default `~/.config/git/attributes`, could mark files `-diff`; so
    /// could the checkout's own `.gitattributes`, which `diff` reads from a
    /// commit instead.
    static let diffConfiguration = [
        "-c",
        "core.quotePath=true",
        "-c",
        "diff.suppressBlankEmpty=false",
        "-c",
        "core.bigFileThreshold=512m",
        "-c",
        "core.attributesFile=/dev/null",
    ]

    /// The SHA of the commit `revision` names, such as a SHA or `HEAD`, or
    /// nil when the repository has no such commit, or `revision` names no
    /// one commit.
    func commit(named revision: String) async throws -> String? {
        let arguments = ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(revision)^{commit}"]
        let outcome = try await run(arguments, into: [UInt8]()) { $0.append(contentsOf: $1) }
        // Status 1: no such commit, or an unborn HEAD. `cat-file -e` would
        // exit with 128 for that too, the status of a directory that isn't
        // a repository.
        if outcome.status == 1 { return nil }
        try Self.requireSuccess(outcome, arguments)
        let sha = String(decoding: outcome.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // `^HEAD` passes `--verify` as a commit to leave out, and comes back
        // as `^<sha>`, which `git diff` reads as the other end of a range:
        // a line map from it would run the wrong way.
        return !sha.isEmpty && sha.allSatisfy(\.isHexDigit) ? sha : nil
    }

    /// Whether the repository is a shallow clone, whose history stops
    /// short of the root commits.
    func isShallow() async throws -> Bool {
        let output = try await output(["rev-parse", "--is-shallow-repository"])
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// The newest commit that `commit` reaches and `other` doesn't, and that
    /// has no parents in the repository: a root, or a shallow clone's cut.
    func parentlessCommit(reachableFrom commit: String, notFrom other: String) async throws -> String? {
        let output = try await output(["rev-list", "--parents", commit, "^\(other)", "--"])
        // A line per commit: its SHA, then its parents'.
        return String(decoding: output, as: UTF8.self)
            .split(separator: "\n")
            .first { !$0.contains(" ") }
            .map(String.init)
    }

    /// The best common ancestors of two commits, none of them another's
    /// ancestor: more than one when branches merged each other's earlier
    /// commits, and none when the history the repository has holds none.
    func mergeBases(of first: String, and second: String) async throws -> [String] {
        let arguments = ["merge-base", "--all", first, second]
        let outcome = try await run(arguments, into: [UInt8]()) { $0.append(contentsOf: $1) }
        // Status 1 with no output: no common ancestor. Anything else is an error.
        if outcome.status == 1, outcome.output.isEmpty { return [] }
        try Self.requireSuccess(outcome, arguments)
        return String(decoding: outcome.output, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// The paths among `paths` whose `diff` attribute the `.gitattributes`
    /// of the commit `source` unset, as `-diff` and `binary` do: the files
    /// git diffs as binary whatever they hold. Read as `diff` reads
    /// attributes, without the user's attributes file (git 2.40 or later
    /// for `--source`). Paths go to git on its standard input, byte for
    /// byte, so none may hold a NUL.
    func pathsUnsettingDiff(_ paths: [[UInt8]], attributesFrom source: String) async throws -> Set<[UInt8]> {
        guard !paths.isEmpty else { return [] }
        let arguments = [
            "-c",
            "core.attributesFile=/dev/null",
            "check-attr",
            "--source=\(source)",
            "-z",
            "--stdin",
            "diff",
        ]
        let outcome = try await run(arguments, input: paths.flatMap { $0 + [0] }, into: [UInt8]()) {
            $0.append(contentsOf: $1)
        }
        try Self.requireSuccess(outcome, arguments)
        // `<path> NUL diff NUL <value> NUL` for each path.
        let fields = outcome.output.split(separator: 0, omittingEmptySubsequences: false)
        return Set(stride(from: 0, to: fields.count - 2, by: 3).compactMap { index in
            fields[index + 2].elementsEqual("unset".utf8) ? Array(fields[index]) : nil
        })
    }

    /// Streams the diff from commit `old` to commit `new` through a parser
    /// whose consumer starts as `consumer`, and returns the consumer.
    ///
    /// The `.gitattributes` files are those of the commit `attributes`
    /// (`--attr-source`, git 2.41 or later), not the checkout's: a pull
    /// request could add one that marks its files `-diff`, and git would
    /// show none of their lines. Callers pass the merge base, whose
    /// attributes the base branch decided.
    func diff<Consumer: DiffEventConsumer & Sendable>(
        from old: String,
        to new: String,
        attributesFrom attributes: String,
        options: [String] = [],
        into consumer: Consumer,
        parsing parsingOptions: ParsingOptions,
    ) async throws -> Consumer {
        let arguments = Self.diffConfiguration + ["--attr-source=\(attributes)", "diff"] + Self.diffOptions + options
            + [old, new, "--"]
        let parser = DiffEventParser(consumer: consumer, options: parsingOptions)
        let outcome = try await run(arguments, into: parser) { $0.consume($1) }
        try Self.requireSuccess(outcome, arguments)
        var finished = outcome.output
        return finished.finalize()
    }
}

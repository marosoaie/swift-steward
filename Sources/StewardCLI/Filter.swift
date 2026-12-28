import ArgumentParser
import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
import OutputEscaping

struct Filter: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Keep only the log diagnostics that land on lines the diff touches.",
        discussion: """
            The log is scanned for clang-style diagnostics \
            ("path:line:col: warning: message"), the format emitted by swiftc, \
            xcodebuild, SwiftLint, and SwiftFormat; all other log lines are \
            ignored. Terminal colours are removed first, so a coloured log \
            parses like a plain one. Pick a --tool to additionally extract the violated rule \
            (SwiftLint rule identifier, SwiftFormat rule name, clang warning \
            flag) into the output. A log path is matched to the diff path \
            it names once --repo-root is stripped from it; a path that then \
            names no diff path is matched by component-aligned suffix of \
            what follows the root, and one that doesn't start with the root \
            by suffix of the whole path, to every diff path it ends with. \
            A changed file whose path a \
            log can't name so as to be read back, one with a line feed, an \
            escape character, or a part that reads as a line number, or a \
            leading colon, is \
            named on standard error, and fails the command \
            under --fail-on; a sonar report, which is JSON, can name any \
            when its issues give their project key. \
            A file the diff shows as binary has no lines to match, and a \
            symbolic link it adds or changes puts its target's code at its \
            path, so the diagnostics of either are kept whatever their line, \
            and the file is named on standard error; so are those of a path \
            under such a link, read from --repo-root or the top level as \
            written. The command can't see the checkout, so it follows no \
            link, and knows none the diff only renames, which has no mode \
            line. A file the diff adds a line to, whose new lines, among \
            those the diff shows, hold a line break that the --tool counts \
            and git doesn't, keeps its diagnostics whatever their line too, \
            and is named on standard error: every tool counts a carriage \
            return that a line feed doesn't follow, swiftlint one before a \
            line feed too, swiftformat a vertical tab or form feed, and \
            sonar U+2028, U+2029 and U+0085. A build log that carries a \
            linter's output is matched with the build log's line breaks: \
            filter it again with that linter's --tool. The diff doesn't \
            show a checkout's line endings, which `eol` or `core.autocrlf` \
            can make CR LF, so with swiftlint, run it on a checkout whose \
            endings are the commit's. A submodule the diff adds or changes \
            is named on standard error, with how many diagnostics are under \
            it: its files' lines aren't in the diff, so they can't be \
            matched, and they fail --fail-on as kept ones do. Make the diff \
            with --ignore-submodules=none --submodule=short, so that it \
            shows each changed submodule.

            Example:
              steward filter lint.log --diff pr.diff --tool swiftlint --format github
            """,
    )

    enum OutputFormat: String, CaseIterable, ExpressibleByArgument {
        case json
        case github
        case text
    }

    enum Tool: String, CaseIterable, ExpressibleByArgument {
        case generic
        case xcodebuild
        case swiftlint
        case swiftformat
        case sonar

        /// The line breaks the tool counts that git doesn't.
        var lineBreaks: LineBreaks {
            switch self {
            case .generic, .xcodebuild: .loneCarriageReturn
            case .swiftformat: [.loneCarriageReturn, .verticalTabsAndFormFeeds]
            case .swiftlint: [.loneCarriageReturn, .carriageReturnBeforeLineFeed]
            case .sonar: [.loneCarriageReturn, .unicodeLineBreaks]
            }
        }

        func makeParser() -> any ReportParsing {
            switch self {
            case .generic: ClangStyleLogParser()
            case .xcodebuild: XcodeLogParser()
            case .swiftlint: SwiftLintLogParser()
            case .swiftformat: SwiftFormatLogParser()
            case .sonar: SonarReportParser()
            }
        }
    }

    @Argument(help: "Path to a build or lint log, or '-' for stdin.")
    var logPath: String

    @Option(help: """
        Path to the unified diff to filter against, or '-' for stdin. One that may be missing changed lines, \
        such as one cut short in a hunk, is an error, as an unreadable one is: it exits with code 64 even \
        without --fail-on, with where it's damaged on standard error. A diff cut between files or hunks, \
        inside a hunk's last line, or in a file's header before its --- line can't be told from a whole one. \
        Give it git diff output: a patch from git format-patch or git show --format=%B is refused if its \
        message quotes part of a diff, a valid hunk header or a file's --- and +++ lines; one quoting a whole \
        diff, or several concatenated, can be read wrongly.
        """)
    var diff: String

    @Option(help: """
        The tool that produced the log. Tool-specific parsers also extract \
        the violated rule; generic handles any clang-style log, and sonar \
        reads a SonarQube /api/issues/search JSON report or issue array. \
        Invalid SonarQube input exits with code 64 even without --fail-on.
        """)
    var tool: Tool = .generic

    @Option(help: """
        Output format: structured (json), GitHub workflow annotation \
        commands (github), or clang-style lines (text), which escape \
        control characters and workflow command syntax.
        """)
    var format: OutputFormat = .json

    @Option(help: """
        The top level of the repository the diff is of, as `git rev-parse \
        --show-toplevel` prints it, stripped from absolute log paths before \
        matching, as given and with its symbolic links resolved. A directory \
        above it can send a file's diagnostics to another file, and one \
        below it matches nothing under it. Without it, a log path is \
        checked against every diff path it ends with.
        """)
    var repoRoot: String?

    @Option(help: "Also match diagnostics within this many lines of a change.")
    var tolerance: Int = 0

    @Option(help: "Exit with code 1 if any matched diagnostic is at or above this severity.")
    var failOn: Diagnostic.Severity?

    func validate() throws {
        guard tolerance >= 0 else {
            throw ValidationError("'--tolerance' must be a non-negative integer.")
        }
        guard !(diff == "-" && logPath == "-") else {
            throw ValidationError("Only one of the log and the diff can come from stdin.")
        }
    }

    private func readDiagnostics() throws -> [Diagnostic] {
        var logParser = tool.makeParser()
        try forEachChunk(ofInput: logPath) { logParser.consume($0) }
        switch logParser.finalizeReport() {
        case .success(let parsed): return parsed
        case .failure(let error):
            let source = logPath == "-" ? "stdin" : "'\(readable(logPath))'"
            // Match the exit status for an unreadable input file.
            throw ValidationError("Cannot parse \(source). \(error)")
        }
    }

    func run() throws {
        let streamed = try StreamedChanges(streamingFrom: diff)
        // A binary file's changed lines aren't known, and a link the pull
        // request adds or changes put all of its target's code there, so
        // all of their diagnostics are kept.
        let diagnostics = try readDiagnostics()
        let linked = Self.paths(of: diagnostics, under: streamed.linkPaths, repoRoots: repoRoots)
        // A file with no added line has no diagnostic on a changed line,
        // however a tool numbers its lines.
        let lineBroken = streamed.lineBreaks.compactMap { path, found in
            found.isDisjoint(with: tool.lineBreaks) || streamed.lineNumbers.files[path] == nil ? nil : path
        }.sorted()
        let every = (streamed.binaryPaths + streamed.linkPaths + linked + lineBroken)
            .map { ($0, LineRangeSet([1...Int.max])) }
        let changes = ChangedLineNumbers(files: streamed.lineNumbers.files.merging(every) { _, all in all })
        let (matched, unmatched) = DiagnosticMatcher.match(
            diagnostics,
            against: changes,
            repoRoots: repoRoots,
            tolerance: tolerance,
            collectingUnmatched: !streamed.submodulePaths.isEmpty,
        )
        // A changed file a log can't name: its diagnostics can't be matched,
        // so say so rather than print nothing for it. A Sonar report is
        // JSON, which carries any path when its issues give their `project`
        // key.
        let unreadable = tool == .sonar ? [] : changes.sortedPaths.filter(DiagnosticPathResolver.isUnreadableInLogs)
        // A submodule's files' lines aren't in the diff: its diagnostics
        // can't be matched, so say so, and fail on them as on kept ones.
        let underSubmodules = DiagnosticPathResolver.diagnostics(
            unmatched,
            under: Set(streamed.submodulePaths),
            repoRoots: repoRoots,
        )
        writeNotes(about: streamed, lineBroken: lineBroken, unreadable: unreadable, underSubmodules: underSubmodules)

        switch format {
        case .json:
            print(try JSON.encode(matched))
        case .github:
            matched.forEach { print(githubAnnotation(for: $0)) }
        case .text:
            matched.forEach { diagnostic in
                let column = diagnostic.column.map { ":\($0)" } ?? ""
                let rule = diagnostic.rule.map { " (\($0))" } ?? ""
                // The whole line at once, so only a `::` that starts it is escaped.
                print(readable("""
                    \(diagnostic.path):\(diagnostic.line)\(column): \
                    \(diagnostic.severity.rawValue): \(diagnostic.message)\(rule)
                    """))
            }
        }

        let failsUnderSubmodule = underSubmodules.values.joined().contains { diagnostic in
            failOn.map { diagnostic.severity >= $0 } ?? false
        }
        let failsMatched = matched.contains { diagnostic in failOn.map { diagnostic.severity >= $0 } ?? false }
        if failOn != nil, !unreadable.isEmpty || failsUnderSubmodule || failsMatched {
            throw ExitCode(1)
        }
    }

    /// Names on standard error each file whose diagnostics are kept
    /// whatever their line, each a log can't name, and each submodule, with
    /// the diagnostics `underSubmodules` holds under it.
    private func writeNotes(
        about streamed: StreamedChanges,
        lineBroken: [String],
        unreadable: [String],
        underSubmodules: [String: [Diagnostic]],
    ) {
        streamed.binaryPaths.forEach { path in
            writeError(readable("""
                steward: the diff shows '\(path)' as binary, so its changed lines aren't known; \
                its diagnostics are kept whatever their line
                """))
        }
        streamed.linkPaths.forEach { path in
            writeError(readable("""
                steward: the diff adds or changes '\(path)' as a symbolic link; \
                its diagnostics, and those of paths under it, are kept whatever their line
                """))
        }
        lineBroken.forEach { path in
            writeError(readable("""
                steward: '\(path)' holds a line break that git doesn't count and the log's tool does, so the \
                line a diagnostic names isn't the diff's; its diagnostics are kept whatever their line
                """))
        }
        unreadable.forEach { path in
            writeError(readable("""
                steward: a log can't name '\(path)' so that its diagnostics are found; \
                none of them can be matched to its changed lines
                """))
        }
        streamed.submodulePaths.forEach { path in
            let count = underSubmodules[path]?.count ?? 0
            writeError(readable("""
                steward: the diff adds or changes '\(path)' as a submodule, so its changed lines aren't known; \
                \(count) \(count == 1 ? "diagnostic" : "diagnostics") under it can't be matched
                """))
        }
    }

    /// The repository root's spellings to strip from log paths: as given,
    /// and with its symbolic links resolved. None without `--repo-root`.
    private var repoRoots: [String] {
        repoRoot.map(DiagnosticPathResolver.spellings(of:)) ?? []
    }

    /// The paths, from the top level, of `diagnostics` that go through one
    /// of `links`, read as written: under one of `repoRoots`, or relative,
    /// and starting with a link, on component boundaries.
    static func paths(of diagnostics: [Diagnostic], under links: [String], repoRoots: [String]) -> [String] {
        guard !links.isEmpty else { return [] }
        let matcher = ComponentMatcher(links)
        let resolver = DiagnosticPathResolver(paths: [String](), repoRoots: repoRoots)
        return Set(diagnostics.compactMap(\.path)).compactMap { logPath in
            resolver.pathFromRoot(of: logPath).map(DiagnosticPathResolver.normalized).flatMap { path in
                matcher.prefixLength(in: DiagnosticPathResolver.components(of: path)).map { _ in path }
            }
        }
        .sorted()
    }

    /// Formats a diagnostic as a GitHub Actions workflow command; GitHub
    /// renders these as PR annotations with no further tooling.
    private func githubAnnotation(for diagnostic: MatchedDiagnostic) -> String {
        let command =
            switch diagnostic.severity {
            case .error: "error"
            case .warning: "warning"
            case .note: "notice"
            }
        var properties = "file=\(RunnerOutput.escapedProperty(diagnostic.path)),line=\(diagnostic.line)"
        if let column = diagnostic.column {
            properties += ",col=\(column)"
        }
        if let rule = diagnostic.rule {
            properties += ",title=\(RunnerOutput.escapedProperty(rule))"
        }
        return "::\(command) \(properties)::\(RunnerOutput.escapedData(diagnostic.message))"
    }
}

extension Diagnostic.Severity: ExpressibleByArgument {}

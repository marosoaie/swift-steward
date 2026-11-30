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
            flag) into the output. Absolute log paths are matched to \
            repo-relative diff paths once the repository root, by default \
            the one that holds the current directory, is stripped from \
            them; a path that \
            doesn't start with it, or then names no diff path, is matched \
            by component-aligned suffix of the whole path, to every diff \
            path it ends with. A changed file whose path a \
            log can't name so as to be read back, one with a line feed, an \
            escape character, or a part that reads as a line number and a \
            severity, is named on standard error, and fails the command \
            under --fail-on; a sonar report, which is JSON, can name any.

            Example:
              steward filter lint.log --diff pr.diff --tool swiftlint --format github
            """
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

        func makeParser() -> any LogParsing {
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

    @Option(help: "Path to the unified diff to filter against, or '-' for stdin.")
    var diff: String

    @Option(help: """
        The tool that produced the log. Tool-specific parsers also extract \
        the violated rule; generic handles any clang-style log, and sonar \
        reads a SonarQube /api/issues/search JSON report.
        """)
    var tool: Tool = .generic

    @Option(help: """
        Output format: structured (json), GitHub workflow annotation \
        commands (github), or clang-style lines (text), which escape \
        control characters and workflow command syntax.
        """)
    var format: OutputFormat = .json

    @Option(help: """
        The repository's root, stripped from absolute log paths before \
        matching, as given and with its symbolic links resolved. Defaults \
        to the nearest directory at or above the current one that holds \
        .git.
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

    func run() throws {
        let changes = try ChangedLineNumbers(streamingFrom: diff)
        var logParser = tool.makeParser()
        try forEachChunk(ofInput: logPath) { logParser.consume($0) }
        let matched = DiagnosticMatcher.match(
            logParser.finalize(),
            against: changes,
            repoRoots: repoRoots,
            tolerance: tolerance
        )
        // A changed file a log can't name: its diagnostics can't be matched,
        // so say so rather than print nothing for it. A Sonar report is
        // JSON, which carries any path.
        let unreadable = tool == .sonar ? [] : changes.sortedPaths.filter(DiagnosticPathResolver.isUnreadableInLogs)
        unreadable.forEach { path in
            writeError(readable("""
                steward: a log can't name '\(path)' so that its diagnostics are found; \
                none of them can be matched to its changed lines
                """))
        }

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

        if let failOn, !unreadable.isEmpty || matched.contains(where: { $0.severity >= failOn }) {
            throw ExitCode(1)
        }
    }

    /// The repository root's spellings to strip from log paths: the one
    /// given, or the repository's that holds the current directory, each
    /// also with its symbolic links resolved.
    private var repoRoots: [String] {
        (repoRoot.map { [$0] } ?? Self.repositoryRoot).flatMap(DiagnosticPathResolver.spellings(of:))
    }

    /// The nearest directory at or above the current one that holds `.git`,
    /// as the system names it, and as the shell does when `PWD`, climbed as
    /// far, names the same directory: a process that changes directory can
    /// leave the `PWD` it inherited behind. None outside a repository: a
    /// subdirectory taken for the root would strip part of a diff's path.
    private static var repositoryRoot: [String] {
        let resolved = { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().path }
        let up = { (path: String, levels: Int) in
            (0..<levels).reduce(URL(fileURLWithPath: path, isDirectory: true)) { url, _ in
                url.deletingLastPathComponent()
            }.path
        }
        let current = FileManager.default.currentDirectoryPath
        guard let levels = URL(fileURLWithPath: current).pathComponents.indices.first(where: { levels in
            FileManager.default.fileExists(atPath: "\(up(current, levels))/.git")
        }) else { return [] }
        let root = up(current, levels)
        let shell = ProcessInfo.processInfo.environment["PWD"].map { up($0, levels) }
        return [shell.flatMap { resolved($0) == resolved(root) ? $0 : nil }, root].compactMap(\.self)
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

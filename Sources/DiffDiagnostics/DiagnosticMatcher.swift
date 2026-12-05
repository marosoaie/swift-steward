import BuildLogKit
import Foundation
import GitDiffKit

/// A diagnostic that landed on a line the PR touched, with its path resolved
/// to the repo-relative form used by the diff (what code-review UIs expect).
public struct MatchedDiagnostic: Sendable, Hashable, Codable {
    /// Repo-relative path, as spelled on the diff's new side.
    public var path: String
    /// The 1-based line, one the pull request adds.
    public var line: Int
    /// The 1-based column, when the log gives one.
    public var column: Int?
    /// How serious the tool says the diagnostic is.
    public var severity: Diagnostic.Severity
    /// The tool's message, as `Diagnostic.message`.
    public var message: String
    /// The violated rule, when the log parser extracted one
    /// (see `Diagnostic.rule`).
    public var rule: String?

    /// Creates a matched diagnostic from its parts.
    public init(
        path: String,
        line: Int,
        column: Int? = nil,
        severity: Diagnostic.Severity,
        message: String,
        rule: String? = nil
    ) {
        self.path = path
        self.line = line
        self.column = column
        self.severity = severity
        self.message = message
        self.rule = rule
    }

    // The wire format keys the path as "file" — the vocabulary GitHub-style
    // annotation consumers expect.
    private enum CodingKeys: String, CodingKey {
        case path = "file"
        case line
        case column
        case severity
        case message
        case rule
    }
}

/// Filters diagnostics down to the ones that touch changed lines.
public enum DiagnosticMatcher {
    /// Returns the diagnostics that land on changed lines, with their paths
    /// rewritten to the diff's repo-relative form and the result sorted by
    /// path, line, column, and message. A diagnostic without a path and a
    /// line lands on none.
    ///
    /// - Parameters:
    ///   - diagnostics: All diagnostics found in the log.
    ///   - changes: Added/modified lines from the PR diff.
    ///   - repoRoot: If set, the top level of the repository the diff is of,
    ///     stripped from absolute log paths before comparing; a directory
    ///     above it can send a file's diagnostics to another file, and one
    ///     below it matches nothing under it.
    ///     Paths are read lexically first, so `src/../include/a.h` is
    ///     `include/a.h`, and a path with `..` is also matched as written,
    ///     since after a symbolic link `..` climbs from its target. Paths
    ///     that still don't match exactly fall back to suffix matching, on
    ///     what follows the root or, for a path not under it, the whole
    ///     path, so in most setups you can omit it; a path that ends with
    ///     several changed paths is checked against each of them.
    ///   - tolerance: Also match diagnostics within this many lines of a
    ///     changed line. 0 (exact) is the right default for compiler
    ///     warnings; 1–2 can help for whole-declaration lints that anchor a
    ///     line or two away from the edit.
    /// - Returns: The matching diagnostics, repo-relative and sorted.
    public static func match(
        _ diagnostics: [Diagnostic],
        against changes: ChangedLineNumbers,
        repoRoot: String? = nil,
        tolerance: Int = 0
    ) -> [MatchedDiagnostic] {
        match(diagnostics, against: changes, repoRoots: repoRoot.map { [$0] } ?? [], tolerance: tolerance)
    }

    /// `match(_:against:repoRoot:tolerance:)` with each of `repoRoots`, the
    /// checkout's directory as logs may spell it, tried as the prefix.
    package static func match(
        _ diagnostics: [Diagnostic],
        against changes: ChangedLineNumbers,
        repoRoots: [String],
        tolerance: Int = 0
    ) -> [MatchedDiagnostic] {
        var resolver = DiagnosticPathResolver(paths: changes.files.keys, repoRoots: repoRoots)
        return diagnostics.flatMap { diagnostic -> [MatchedDiagnostic] in
            guard let logPath = diagnostic.path, let line = diagnostic.line else { return [] }
            return resolver.resolve(logPath)
                .filter { changes.contains(line: line, in: $0, tolerance: tolerance) }
                .map { path in
                    MatchedDiagnostic(
                        path: path,
                        line: line,
                        column: diagnostic.column,
                        severity: diagnostic.severity,
                        message: diagnostic.message,
                        rule: diagnostic.rule
                    )
                }
        }
        .sorted(by: isOrdered)
    }

    /// Whether `first` comes before `second` in a match's order: by path,
    /// line, column and message.
    package static func isOrdered(_ first: MatchedDiagnostic, before second: MatchedDiagnostic) -> Bool {
        (first.path, first.line, first.column ?? 0, first.message)
            < (second.path, second.line, second.column ?? 0, second.message)
    }
}

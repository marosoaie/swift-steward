import BuildLogKit
import Foundation
import GitDiffKit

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
        tolerance: Int = 0,
    ) -> [MatchedDiagnostic] {
        match(
            diagnostics,
            against: changes,
            repoRoots: repoRoot.map { [$0] } ?? [],
            tolerance: tolerance,
            collectingUnmatched: false,
        ).matched
    }

    /// `match(_:against:repoRoot:tolerance:)` with each of `repoRoots`, the
    /// checkout's directory as logs may spell it, tried as the prefix.
    /// Collect unmatched originals only when a caller needs to check them
    /// against submodules. A match may have rewritten the path.
    package static func match(
        _ diagnostics: [Diagnostic],
        against changes: ChangedLineNumbers,
        repoRoots: [String],
        tolerance: Int,
        collectingUnmatched: Bool,
    ) -> (matched: [MatchedDiagnostic], unmatched: [Diagnostic]) {
        var resolver = DiagnosticPathResolver(paths: changes.files.keys, repoRoots: repoRoots)
        var matched: [MatchedDiagnostic] = []
        var unmatched: [Diagnostic] = []
        // The resolver caches paths across inputs. One input can match several
        // files, so only classify it after checking every candidate.
        for diagnostic in diagnostics {
            let previousCount = matched.count
            if let logPath = diagnostic.path, let line = diagnostic.line {
                let paths = resolver.resolve(logPath).filter { changes.contains(line: line, in: $0, tolerance: tolerance) }
                matched.append(contentsOf: paths.map { path in
                    MatchedDiagnostic(
                        path: path,
                        line: line,
                        column: diagnostic.column,
                        severity: diagnostic.severity,
                        message: diagnostic.message,
                        rule: diagnostic.rule,
                    )
                })
            }
            if collectingUnmatched, matched.count == previousCount {
                unmatched.append(diagnostic)
            }
        }
        matched.sort(by: isOrdered)
        return (matched, unmatched)
    }

    /// Whether `first` comes before `second` in a match's order: by path,
    /// line, column and message.
    package static func isOrdered(_ first: MatchedDiagnostic, before second: MatchedDiagnostic) -> Bool {
        (first.path, first.line, first.column ?? 0, first.message)
            < (second.path, second.line, second.column ?? 0, second.message)
    }
}

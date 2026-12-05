import BuildLogKit
import DiffDiagnostics
import OutputEscaping

extension ChangedLineDiagnostics {
    /// A finding for each of `submodules`, the submodules the pull request
    /// adds or changes, in path order: which of their files' lines changed
    /// can't be known, so the diagnostics under each, in `under`, aren't
    /// matched. Its kind is the one its most severe diagnostic would have
    /// in a file kept whole: a failure at or above `threshold`, and below
    /// it a warning for a warning and a message for a note; a message when
    /// there's none.
    static func submoduleFindings(
        _ submodules: Set<String>,
        under: [String: Set<Diagnostic>],
        failingOn threshold: DiagnosticSeverity
    ) -> [Finding] {
        submodules.sorted().map { path in
            let diagnostics = under[path] ?? []
            let subject = """
                \(Markdown.codeSpan(path.escapedForReading(keeping: []))) is a submodule the pull request adds or \
                changes, so which of its lines changed can't be known
                """
            guard let severity = diagnostics.map({ DiagnosticSeverity($0.severity) }).max() else {
                return Finding(kind: .message, text: "\(subject). No report has a diagnostic under it.",
                               location: Location(path: path))
            }
            let kind: Finding.Kind = severity >= threshold ? .failure : severity == .warning ? .warning : .message
            let name = switch severity {
            case .error: "an error"
            case .warning: "a warning"
            case .note: "a note"
            }
            let matched = diagnostics.count == 1 ? "isn't" : "aren't"
            return Finding(
                kind: kind,
                text: """
                    \(subject), and \(count(diagnostics.count, "diagnostic")) under it, the most severe \(name), \
                    \(matched) matched.
                    """,
                location: Location(path: path)
            )
        }
    }
}

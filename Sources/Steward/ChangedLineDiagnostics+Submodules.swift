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
        failingOn threshold: DiagnosticSeverity,
    ) -> [Finding] {
        submodules.sorted().map { path in
            let diagnostics = under[path] ?? []
            let subject = """
                \(Markdown.codeSpan(path.escapedForReading(keeping: []))) is a submodule the pull request adds or \
                changes, so which of its lines changed can't be known
                """
            guard let severity = diagnostics.map({ DiagnosticSeverity($0.severity) }).max() else {
                return Finding(
                    kind: .message,
                    text: "\(subject). No report has a diagnostic under it.",
                    location: Location(path: path),
                )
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
                location: Location(path: path),
            )
        }
    }

    /// Where the file each of `diagnostics` names is in the checkout at
    /// `workspace`, its links followed as the system follows them: under
    /// which of `submodules`, known by each directory's identity, so any
    /// spelling the volume takes for it counts; under none; or absent, for
    /// a file the checkout doesn't have. Git keeps no path past a link, so
    /// a directory with its links followed can be a submodule only at the
    /// depth of the submodule's path. Each directory is placed once,
    /// however many files in it, or in directories in it, a log names.
    static func submodulePlaces(
        of diagnostics: [Diagnostic],
        in submodules: Set<String>,
        workspace: String,
    ) -> [String: DiagnosticPathResolver.CheckoutPlace] {
        guard !submodules.isEmpty else { return [:] }
        let root = workspace.hasSuffix("/") ? String(workspace.dropLast()) : workspace
        let identities = Dictionary(submodules.compactMap { path in
            identity(at: root + "/" + path).map { ($0, path) }
        }) { first, _ in first }
        let depths = Set(identities.values.map { DiagnosticPathResolver.components(of: $0).count })
        let realPath = realPathInCheckout(at: workspace)
        // What each directory placed so far is under, by its path.
        var placed: [String: String?] = [:]
        // Imperative: up from a file's directory to the first placed, then
        // down again, placing each.
        return Set(diagnostics.compactMap(\.path)).reduce(into: [:]) { places, logPath in
            guard let real = realPath(logPath) else {
                places[logPath] = .absent
                return
            }
            let components = DiagnosticPathResolver.components(of: real).dropLast()
            var unplaced: [(depth: Int, path: String)] = []
            var submodule: String?
            for depth in stride(from: components.count, to: 0, by: -1) {
                let path = components.prefix(depth).joined(separator: "/")
                if let known = placed[path] {
                    submodule = known
                    break
                }
                unplaced.append((depth, path))
            }
            for (depth, path) in unplaced.reversed() {
                submodule = submodule ?? (depths.contains(depth) ? identity(at: root + "/" + path) : nil)
                    .flatMap { identities[$0] }
                placed[path] = submodule
            }
            places[logPath] = submodule.map { .under($0) } ?? .underNone
        }
    }
}

import Foundation

/// Parses SonarQube issue reports as returned by the Web API
/// (`GET /api/issues/search`) — either the raw response object or a merged
/// top-level array of issues (e.g. pages combined with `jq`).
///
/// Unlike the line-oriented parsers, the input is one JSON document, so
/// chunks are buffered and decoded on `finalize()`; reports are small
/// compared to build logs. Unmatchable issues are skipped: file-level
/// findings without a line number, and issues carrying a `resolution`
/// (fetch with `resolved=false` to avoid downloading those at all).
///
/// Issue paths come from `component` (`projectKey:relative/path`), and
/// either part may contain `:`. An issue that gives its `project` key, as
/// the API's issues do, has the path that follows that key and its `:`.
/// Otherwise, or when the component doesn't start with that key, the key
/// ends at the last `:` before the path's first `/` and within a key's
/// 400 characters, since keys have no `/` and are no longer than that. So
/// without the `project` key, a `:` in a path's first directory reads as
/// part of the key.
///
/// A path with no `/` is a file at the top level, and its own `:`s can't
/// be told from the key's. Such an issue gives one diagnostic for each `:`
/// a key could end at, longest path first, leaving out paths longer than a
/// file name's 255 characters; keys have at most 400 characters, which
/// bounds how many. Having no `/`, each can only name a top-level file:
/// the file's own lands, and the rest land nowhere unless a changed
/// top-level file has one of their names. A component that leaves no path
/// is read whole.
///
/// Paths are relative to `sonar.projectBaseDir` — when that is not the
/// repository root, the matcher's suffix matching usually still resolves
/// them.
public struct SonarReportParser: LogParsing, Sendable {
    private var buffer: [UInt8] = []

    /// Creates a parser that hasn't read anything yet.
    public init() {}

    /// Feeds the next chunk of the report; it may end anywhere.
    public mutating func consume(_ chunk: ArraySlice<UInt8>) {
        buffer.append(contentsOf: chunk)
    }

    /// Decodes the report and returns its issues' diagnostics, in its order.
    /// If the document or any issue fails to decode, returns an empty array.
    public mutating func finalize() -> [Diagnostic] {
        (try? finalizeReport().get()) ?? []
    }

    package mutating func finalizeReport() -> Result<[Diagnostic], ReportError> {
        defer { buffer.removeAll(keepingCapacity: false) }
        let data = Data(buffer)
        let decoder = JSONDecoder()
        guard
            let issues = (try? decoder.decode(Response.self, from: data).issues)
            ?? (try? decoder.decode([Issue].self, from: data))
        else {
            return .failure(.malformedSonar)
        }
        var seen = Set<Diagnostic>()
        var diagnostics: [Diagnostic] = []
        // Preserve first-seen order while tracking duplicates.
        for diagnostic in issues.lazy.flatMap(\.diagnostics) where seen.insert(diagnostic).inserted {
            diagnostics.append(diagnostic)
        }
        return .success(diagnostics)
    }

    private struct Response: Decodable {
        var issues: [Issue]
    }

    private struct TextRange: Decodable {
        var startLine: Int?
        var startOffset: Int?
    }

    private struct Impact: Decodable {
        var severity: String?
    }

    private struct Issue: Decodable {
        var rule: String?
        var severity: String?
        var component: String
        var project: String?
        var line: Int?
        var message: String?
        var resolution: String?
        var textRange: TextRange?
        var impacts: [Impact]?

        var diagnostics: [Diagnostic] {
            guard resolution == nil, let line = line ?? textRange?.startLine else { return [] }
            return paths.map { path in
                Diagnostic(
                    path: path,
                    line: line,
                    column: column,
                    severity: mappedSeverity,
                    message: message ?? rule ?? "SonarQube issue",
                    rule: rule,
                )
            }
        }

        /// The paths `component` can name, as the type's documentation
        /// reads them. Scalars, not `Character`s: a `:` that a combining
        /// mark follows still separates.
        private var paths: [String] {
            let scalars = component.unicodeScalars
            if let project, !project.isEmpty, scalars.starts(with: (project + ":").unicodeScalars) {
                let path = scalars.dropFirst(project.unicodeScalars.count + 1)
                if !path.isEmpty { return [String(Substring(path))] }
            }
            // SonarQube's longest key, and the `:` after it, bound how many
            // readings a long run of colons gives. A key's letters, digits
            // and punctuation are one scalar each.
            let readings = scalars.prefix(401).prefix { $0 != "/" }.indices
                .filter { scalars[$0] == ":" }
                .map { scalars[scalars.index(after: $0)...] }
                .filter { !$0.isEmpty }
            // A longer reading of a path with a `/` names no changed file,
            // so it would land on every changed file it ends with, which the
            // right reading, named exactly, doesn't.
            if scalars.contains("/"), let path = readings.last { return [String(Substring(path))] }
            // A reading with no `/` can only name a top-level file, whose
            // name has at most 255 scalars on any file system; leaving out
            // longer ones also bounds what a long component costs.
            let names = readings.filter { $0.dropFirst(255).isEmpty }
            return names.isEmpty ? [component] : names.map { String(Substring($0)) }
        }

        /// The 1-based column of the issue's 0-based start offset; nil when
        /// there's none, or for an offset so large that one more overflows.
        private var column: Int? {
            textRange?.startOffset.flatMap { offset in
                let (column, overflow) = offset.addingReportingOverflow(1)
                return overflow ? nil : column
            }
        }

        private var mappedSeverity: Diagnostic.Severity {
            // Legacy taxonomy first; newer servers may send only `impacts`
            // (the 10.x+ scale).
            switch severity ?? "" {
            case "BLOCKER", "CRITICAL": return .error
            case "MAJOR", "MINOR": return .warning
            case "INFO": return .note
            default: break
            }
            let impactSeverities = impacts?.compactMap(\.severity) ?? []
            if impactSeverities.contains(where: { $0 == "BLOCKER" || $0 == "HIGH" }) { return .error }
            if impactSeverities.contains(where: { $0 == "MEDIUM" || $0 == "LOW" }) { return .warning }
            return .note
        }
    }
}

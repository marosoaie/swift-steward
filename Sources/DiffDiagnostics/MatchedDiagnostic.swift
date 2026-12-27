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
        rule: String? = nil,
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

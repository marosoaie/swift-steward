import PullRequestHosting

extension ReviewComments {
    /// The review comment `finding` would get, at its line, or nil when its
    /// location has none.
    static func draft(of finding: Finding) -> ReviewComment.Draft? {
        guard let path = finding.location?.path, let line = finding.location?.line else { return nil }
        return ReviewComment.Draft(path: path, line: line, body: body(of: finding))
    }

    /// The comment's text: the finding's, after the icon of its table in
    /// the summary, if it has one.
    static func body(of finding: Finding) -> String {
        Summary.tables.first { $0.kind == finding.kind }.map { "\($0.icon) \(finding.text)" } ?? finding.text
    }
}

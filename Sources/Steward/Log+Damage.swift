import DiffDiagnostics
import GitDiffKit

extension Log {
    /// Logs the damage the diff parser found in the pull request's diff
    /// (docs/danger.md, section 6). Damage that may have lost changed lines
    /// becomes a warning, since the rules then saw an incomplete diff; a
    /// recovery that kept them is a line of the log.
    func record(_ damage: [DamageReport]) {
        damage.forEach { report in
            if report.losesChangedLines {
                warning(report.explanation)
            } else {
                write(report.explanation)
            }
        }
    }
}

extension DamageReport {
    /// Where the diff is damaged, how, and, where it may have lost changed
    /// lines, what that means for the rules, as the run's log says it.
    var explanation: String {
        switch severity {
        case .error: "\(sentence) Steward left the file out, so the rules didn't see it."
        case .info where losesChangedLines:
            "\(sentence) Changed lines may be missing there, so the rules didn't see them."
        case .info: sentence
        }
    }
}

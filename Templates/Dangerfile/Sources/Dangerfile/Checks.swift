import Foundation
import Steward

/// The rules Steward checks this repository's pull requests with, in the
/// order they run and their findings show.
///
/// In a GitHub Actions `pull_request` workflow, `swift run --package-path
/// Dangerfile` posts the summary as a comment on the pull request; anywhere
/// else it's a dry run that prints the summary. Each rule is a static
/// property, so a test can call it on its own (see Tests/DangerfileTests).
@main
struct Checks: Dangerfile {
    static var rules: [Rule] {
        description
        changelog
        conflictMarkers
        // Enable after adding both log-producing steps from the quickstart.
        // diagnostics
    }

    /// Missing logs fail the rule. In CI the workflow supplies a fresh directory.
    static let diagnostics: Rule = diagnosticsRule(environment: ProcessInfo.processInfo.environment)

    /// Local runs may omit the directory. Actions must supply it.
    static func diagnosticsRule(environment: [String: String]) -> Rule {
        let directory = environment["STEWARD_LOG_DIR"]
        let local = environment["GITHUB_ACTIONS"] != "true"
        guard directory?.hasPrefix("/") ?? local else {
            return Rule("Diagnostic log directory") { _ in
                [.failure("Set STEWARD_LOG_DIR to an absolute directory. Only local runs may omit it.")]
            }
        }
        // Local runs without an override resolve both logs from the checkout.
        let prefix = directory.map { "\($0)/" } ?? ""
        return Rule.diagnosticsOnChangedLines(in: [.xcodebuild("\(prefix)build.log"), .swiftLint("\(prefix)swiftlint.log")])
    }

    /// A pull request that's ready for review says what it changes and why.
    /// Drafts are exempt; the workflow runs on `ready_for_review`, and on
    /// `edited`, so writing the description clears the failure.
    static let description = Rule("Description") { context in
        let pullRequest = context.pullRequest
        guard !pullRequest.isDraft, pullRequest.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [] }
        return [.failure("Describe what this pull request changes and why.")]
    }

    /// A change to the sources, moving a file out of them included, comes
    /// with a changelog entry. Deleting the changelog isn't one.
    static let changelog = Rule("Changelog") { context in
        let git = context.git
        let changed = git.createdFiles + git.modifiedFiles
        let touched = changed + git.deletedFiles + git.renamedFiles.map(\.from)
        guard touched.contains(where: { $0.hasPrefix("Sources/") }), !changed.contains("CHANGELOG.md")
        else { return [] }
        return [.warning("Add an entry to CHANGELOG.md for the changes under `Sources/`.")]
    }

    /// No added line, in any file, is a merge conflict's marker as git
    /// writes them: seven `<` or `>` and a label.
    static let conflictMarkers = Rule("Conflict markers") { context in
        context.git.diff.files.flatMap { file in
            file.lines.compactMap { line -> Finding? in
                guard
                    line.info.kind == .addition,
                    line.content.starts(with: "<<<<<<< ".utf8) || line.content.starts(with: ">>>>>>> ".utf8),
                    let path = file.header.newPath?.string,
                    let number = line.info.newNumber
                else { return nil }
                return .failure("Resolve this merge conflict.", at: Location(path: path, line: number))
            }
        }
    }
}

import Foundation
import Steward

/// The rules Steward checks this repository's pull requests with, in the
/// order they run and their findings show.
///
/// pr.yml's tests-and-diagnostics job runs them through steward-action,
/// which posts the summary as a comment on the pull request; anywhere else,
/// `swift run --package-path Dangerfile` is a dry run that prints it.
@main
struct Checks: Dangerfile {
    static var rules: [Rule] {
        configuredRules(environment: ProcessInfo.processInfo.environment)
    }

    @RuleBuilder
    static func configuredRules(environment: [String: String]) -> [Rule] {
        diagnosticsRule(environment: environment)
        releaseVersion
        thirdPartyNotices
        json
    }

    /// The build's and SwiftLint's diagnostics on the lines the pull request
    /// changes, from the logs the job writes before it runs Steward. Warnings
    /// fail too, as `steward filter --fail-on warning` did: the build has
    /// none, and scripts/style requires a clean lint run.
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
        return Rule.diagnosticsOnChangedLines(
            in: [.xcodebuild("\(prefix)build.log"), .swiftLint("\(prefix)swiftlint.log")],
            failingOn: .warning,
        )
    }

    /// The file that holds `Release.version`, which only the release
    /// procedure changes (AGENTS.md).
    static let releaseFile = "Sources/StewardVersion/Release.swift"

    /// A pull request that changes the release version gets a warning,
    /// since only a release pull request, which the maintainer asks for,
    /// changes it.
    static let releaseVersion = Rule("Release version") { context in
        guard context.git.modifiedFiles.contains(releaseFile) else { return [] }
        return [.warning("""
            Only a release pull request changes `Release.version`, through the release procedure in \
            AGENTS.md: check that this is one.
            """, at: Location(path: releaseFile))]
    }

    /// Material from another project comes with its licence and an entry in
    /// THIRD_PARTY_NOTICES.md (AGENTS.md), so a pull request that adds a
    /// licence or notice file without touching that list gets a warning at
    /// each one.
    static let thirdPartyNotices = Rule("Third-party notices") { context in
        let git = context.git
        guard !(git.createdFiles + git.modifiedFiles).contains("THIRD_PARTY_NOTICES.md") else { return [] }
        return git.createdFiles.filter(isLicence).map { path in
            .warning("Add an entry to THIRD_PARTY_NOTICES.md for the material this covers.", at: Location(path: path))
        }
    }

    /// Each JSON file the pull request creates or changes parses, as
    /// Foundation parses it: the event payloads and API responses the tests
    /// decode, which an edit can break without a test noticing until one
    /// reads that file. Foundation lets a trailing comma pass. A link or a
    /// submodule named `.json`, or a file over 1 MiB, isn't read: the rule
    /// warns at it, as every `changedFiles` rule does.
    static let json = Rule.changedFiles("JSON", in: "**/*.json") { file in
        guard (try? JSONSerialization.jsonObject(with: Data(file.contents), options: .fragmentsAllowed)) == nil
        else { return [] }
        return [.failure("It doesn't parse as JSON.", at: Location(path: file.path))]
    }

    /// Whether the file at `path` is a licence or a notice, by the names
    /// projects give them: `LICENSE`, `LICENCE.md`, `COPYING`, `NOTICE.txt`.
    static func isLicence(_ path: String) -> Bool {
        let name = path.split(separator: "/", omittingEmptySubsequences: false).last.map { $0.uppercased() } ?? ""
        return ["LICENSE", "LICENCE", "COPYING", "NOTICE"].contains { name.hasPrefix($0) }
    }
}

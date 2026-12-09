import Foundation

/// A Dangerfile: the rules a repository checks its pull requests with.
///
/// Conform one type in a package's executable target and mark it `@main`;
/// `main()` is the whole runner. `swift run` in a GitHub Actions
/// `pull_request` workflow checks the pull request and posts the summary
/// as a comment, with `GITHUB_TOKEN`, and review comments for the
/// findings that ask for them; anywhere else it's a dry run that prints
/// the summary and never posts.
///
/// ```swift
/// import Steward
///
/// @main
/// struct PullRequestChecks: Dangerfile {
///     static var rules: [Rule] {
///         Rule("Changelog") { context in
///             guard !context.git.modifiedFiles.contains("CHANGELOG.md") else { return [] }
///             return [.warning("Add a CHANGELOG entry.")]
///         }
///     }
/// }
/// ```
///
/// The run exits with status 0 when no finding is a failure, 1 when one
/// is (a rule that throws counts), and 2 when Steward couldn't do its job,
/// for example when the event isn't a pull request's. A summary or review
/// comments that can't be posted are only a warning, unless
/// `--fail-on-post-error` says otherwise. Options:
///
/// - `--base <ref>`: in a dry run, the commit the pull request would merge
///   into; by default the `origin` remote's default branch.
/// - `--pull-request <number>`: in a dry run, read this pull request
///   through the API (with `GITHUB_TOKEN`, when set) instead of building a
///   placeholder from the head commit.
/// - `--report <path>`: also write the `Report` there, as JSON.
/// - `--fail-on-post-error`: exit with status 2 when posting the summary
///   or the review comments fails, instead of only warning.
/// - `--summary-author <login>`: the account the token posts as, whose
///   summary comments and review comments are this run's to update; by
///   default `github-actions[bot]`, the account of a workflow's
///   `GITHUB_TOKEN`.
/// - `--id <id>`: an id for this run, which keeps its summary comment and
///   review comments apart from those of runs with another id or none,
///   for several jobs on one pull request: 1 to 64 ASCII letters, digits,
///   `.`, `_` and `-`, written `--id=<id>` when it starts with `-`; by
///   default none.
public protocol Dangerfile {
    /// The rules, in the order they run and their findings are shown.
    @RuleBuilder static var rules: [Rule] { get }
}

extension Dangerfile {
    /// Runs the rules over the pull request, as `Dangerfile` describes, and
    /// exits with the run's status.
    @concurrent
    public static func main() async {
        // @concurrent: under NonisolatedNonsendingByDefault a plain async
        // main is nonisolated(nonsending), which @main doesn't take as an
        // entry point.
        exit(await Runner.standard().run(rules).rawValue)
    }
}

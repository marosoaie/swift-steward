# Migrating from danger-swift

Steward does what danger-swift does: Swift rules check a pull request,
their findings appear in one comment, and a failure fails the check. It
differs in where the rules live and how they report. This page maps a
danger-swift Dangerfile, and how it runs, onto Steward. It names
danger-swift's API, as of 3.23.1, only to map it;
[danger.md](danger.md), section 7, has the reasons behind each
difference.

## What changes

- **No danger-js, no Node.** danger-swift evaluates the Dangerfile and
  hands the results to danger-js, which posts them. In Steward, the
  Dangerfile package's executable reads the pull request, runs the rules,
  and posts the comment itself.
- **A package, not a script.** The rules live in `Dangerfile/`, an
  ordinary SwiftPM package beside your own, built with `swift build` and
  tested with `swift test`.
- **Rules return findings.** There's no global `danger` and no global
  `warn`: a rule is a name and a closure from the pull request's context
  to the findings it returns.
- **GitHub Actions, on Linux or macOS runners.** Steward talks to GitHub
  only, and its CI mode needs an Actions `pull_request` event.

## Setting up

Follow the [quickstart](quickstart.md): it copies the template package to
`Dangerfile/`, and sets up the workflow. Then move your rules into
`Dangerfile/Sources/Dangerfile/Checks.swift`, and remove what danger-swift
needed:

- `Dangerfile.swift`, and any files it pulled in with `// fileImport:`;
  in Steward they're more files in the `Dangerfile` target. A rule or
  script that skipped `Dangerfile.swift` by name must skip `Dangerfile/`
  instead.
- In your `Package.swift`, the `DangerDeps` library product, the
  `DangerDependencies` target, and the danger-swift and plugin packages.
- The danger-js install, and the step that ran `danger-swift ci` or the
  `danger/swift` Action.

**A `pull_request_target` workflow**, which lets danger comment on
pull requests from forks, has no equivalent. Steward runs on
`pull_request` only, where a fork's pull request gets a read-only token,
so it posts no comment there: the findings show only as annotations in
Files changed and in the job summary. For forks' pull requests, a
project can today:

- accept the annotations and the job summary; or
- keep its danger workflow for them, beside Steward's, for now. GitHub
  is starting to block `pull_request_target` by default in public
  repositories, so that may need a policy that allows it.

A second workflow, on `workflow_run`, that posts a fork's findings is
designed ([danger.md](danger.md#4-the-report-s4)) but not built. The old
workflow runs from the base branch, so it still runs on the pull request
that removes it, and posts danger's comment beside Steward's.

## A Dangerfile, side by side

A danger-swift Dangerfile that asks for a changelog entry and refuses new
Objective-C files:

```swift
// Dangerfile.swift, with danger-swift
import Danger

let danger = Danger()
let git = danger.git

if (git.createdFiles + git.modifiedFiles).contains(where: { $0.hasPrefix("Sources/") }),
   !git.modifiedFiles.contains("CHANGELOG.md") {
    warn("Add a CHANGELOG entry.")
}
for file in git.createdFiles where file.hasSuffix(".m") {
    fail(message: "Write this file in Swift.", file: file, line: 1)
}
```

The same checks with Steward, each a rule:

```swift
// Dangerfile/Sources/Dangerfile/Checks.swift
import Steward

@main
struct Checks: Dangerfile {
    static var rules: [Rule] {
        changelog
        noObjectiveC
    }

    static let changelog = Rule("Changelog") { context in
        let git = context.git
        guard (git.createdFiles + git.modifiedFiles).contains(where: { $0.hasPrefix("Sources/") }),
              !git.modifiedFiles.contains("CHANGELOG.md")
        else { return [] }
        return [.warning("Add a CHANGELOG entry.")]
    }

    static let noObjectiveC = Rule("No new Objective-C") { context in
        context.git.createdFiles
            .filter { $0.hasSuffix(".m") }
            .map { .failure("Write this file in Swift.", at: Location(path: $0)) }
    }
}
```

Each rule is a static property, so a test can call it by name
([Testing a Dangerfile's rules](rule-tests.md)). Rules run in the order
`rules` lists them. The summary has a table each for failures, warnings,
and messages, then the Markdown, and in each, findings keep the rules'
order.

## The context

`danger` becomes the `context` each rule's closure receives. Steward
reads the pull request from the event that started the workflow, and the
changes from the local checkout, once, before the first rule runs.

| danger-swift | Steward | Notes |
|---|---|---|
| `danger.git.modifiedFiles`, `.createdFiles`, `.deletedFiles` | `context.git.modifiedFiles`, `.createdFiles`, `.deletedFiles` | `[String]`, repository-relative. Renamed files are in `modifiedFiles` under their new path, and in `renamedFiles` |
| `File`, and its `fileType` (`.swift`, `.m`, …) | `String`, and `hasSuffix(".swift")` | `File` was a `String` already; Steward has no `fileType` |
| `danger.git.commits` | `context.git.commits` | A `Commit` has `subject` and `body` rather than `message`, and a `sha` that's never `nil` |
| `danger.utils.diff(forFile:sourceBranch:)` | `context.git.file(at:)`, or `context.git.diff` | The pull request's whole diff, parsed once: files, hunks, and lines with their old and new numbers |
| `danger.github.pullRequest.title`, `.body`, `.number`, `.htmlUrl` | `context.pullRequest.title`, `.body`, `.number`, `.webURL` | `body` is empty rather than `nil` |
| `danger.github.pullRequest.user.login` | `context.pullRequest.author` | |
| `.additions`, `.deletions`, `.changedFiles`, `.commitCount` | `.additions`, `.deletions`, `.changedFiles`, `.commits` | Never `nil` |
| `.draft`, `.state`, `.isMerged` | `.isDraft`, `.state` (`.open`, `.closed`, `.merged`) | |
| `.base.ref`, `.base.sha`, `.base.repo` (and `head`) | `.base.name`, `.base.commit`, `.base.repository` (and `head`) | `repository` is `owner/name` |
| `danger.github.issue.labels` | `context.pullRequest.labels` | Label names, as they were when the event fired |
| `danger.github.commits` | `context.git.commits` | From git, not the API |
| `danger.utils.readFile(_:)` | `try await context.contents(ofFileAt: path)`, whose `.bytes` hold the head's file | Read through git, from the pull request's head, or its merge base with `at: .mergeBase`; a link, a submodule, or a file over 1 MiB is reported, not read. From disk, under `context.run.workspace`, a file is the merge commit's, so one the base branch also changed reads as merged |
| `danger.utils.exec(_:arguments:)`, `.spawn(_:arguments:)` | Foundation's `Process` | Rules are `async throws`: a tool that fails can throw |
| `danger.utils.environment` | `ProcessInfo.processInfo.environment` | |

## Messages, warnings, and failures

`message`, `warn`, `fail`, and `markdown` become findings a rule returns:
`.message("…")`, `.warning("…")`, `.failure("…")`, and `.markdown("…")`.

- A failure fails the check: the run exits with status 1. Warnings and
  messages don't.
- A rule that throws becomes a failure that names it, and the other
  rules still run.
- A rule can't read other rules' findings, as `danger.fails` and
  `danger.warnings` did. A test checks what a rule returns instead.
- A rule with several checks builds an array, or becomes several rules,
  so each finding names the rule that found it.
- When a later push fixes everything, Steward updates its comment to say
  there are no findings, rather than deleting it.

## Inline comments

`warn(message:file:line:)` and the other `file:line:` variants become a
finding with a location:

```swift
.warning("Avoid force unwrapping.", at: Location(path: "Sources/App.swift", line: 12))
```

In CI, Steward annotates a finding with a location, so it shows on its
line in the Files changed tab: a failure as an error, a warning as a
warning, and a message as a notice, unless its review comment shows it
there instead (below, from 0.5.2). One with a path but no line is listed
with the check run instead. The finding is also a row of the
summary comment that links to that line in the pull request's head
commit. The line is the head's, as the Files changed tab shows it, and
the path is repository-relative. A rule that reads a file from disk
reads the merge commit's, so it maps each line to the head's first, with
`context.run.lineMap.headLocation(ofLine:inFile:)`
([The merge commit](quickstart.md#the-merge-commit)). GitHub shows 10
error, 10 warning, and 10 notice annotations per step; the summary
comment keeps every finding.
A `markdown` finding, or one without a location, is in the summary only.

Since 0.5.0, Steward posts a finding as a review comment on its line
when the finding or its rule opts in (`.postingReviewComment()`,
`.postingReviewComments()`). From 0.5.2, a finding whose comment is
posted has no annotation, so it shows once; 0.5.0 and 0.5.1 show both.
A comment carries the finding's text, not a suggested change, so
`suggestion(code:file:line:)` has no equivalent.

## Plugins become rules

A danger-swift plugin is a package whose functions read `Danger()` and
report with `warn` and `fail`, added through `DangerDeps` or an
`// package:` comment on an import. In Steward, a plugin is a package
with a library target that depends on the `Steward` product and returns
rules:

```swift
// A library of your own, depending on Steward
import Steward

public enum TeamRules {
    /// Fails a pull request that changes more than `limit` lines.
    public static func size(limit: Int) -> Rule {
        Rule("Size") { context in
            let changed = context.pullRequest.additions + context.pullRequest.deletions
            guard changed > limit else { return [] }
            return [.failure("This pull request changes \(changed) lines; split it below \(limit).")]
        }
    }
}
```

Add the package to `dependencies:` in `Dangerfile/Package.swift`, its
product to the `Dangerfile` target, and its rules to `rules`, beside your
own: `TeamRules.size(limit: 500)`. `rules` also takes an array, so a
plugin can hand over several rules at once. Both depend on
swift-steward, so their requirements must share a version, such as 0.6.x.

**SwiftLint.** danger-swift's `SwiftLint.lint(…)` runs SwiftLint itself.
Steward's built-in rule reads the report an earlier step of the workflow
wrote, and keeps the violations on lines the pull request changes:

```swift
Rule.diagnosticsOnChangedLines(in: [.swiftLint("swiftlint.log")])
```

Write `swiftlint lint`'s output, its default `xcode` reporter, to
`swiftlint.log` in a step before Steward's. The `danger/swift` Action's
image brought SwiftLint along, but a runner doesn't have it: the quickstart's
[diagnostics section](quickstart.md#2-write-the-rules) has a step that
runs SwiftLint's own image on an Ubuntu runner, and says what to do on
macOS.
`strict: true`, which makes every violation fail, is
`failingOn: .warning`. The same rule reads `xcodebuild` and
`swift build` output, SwiftFormat's, and SonarQube's issues.

## Running locally and in CI

| danger-swift | Steward |
|---|---|
| `danger-swift ci`, or the `danger/swift` Action | The [steward-action](https://github.com/marosoaie/steward-action), or the quickstart's [workflow without it](quickstart.md#without-the-action) |
| The `danger/swift` Action's `args:`, such as `--failOnErrors` and `--no-publish-check` | Nothing: a failure always fails the run, and Steward adds no check of its own beside the job's |
| `danger-swift local` | `swift run --package-path Dangerfile`, outside Actions: a dry run of the branch you're on, against the `origin` remote's default branch (`--base <ref>` for another), which prints the summary and never posts |
| `danger-swift pr <url>` | Check out the pull request's branch, then add `--pull-request <number>` to the dry run, so the rules see its title, description, and labels |
| `danger-swift edit` | Open `Dangerfile/Package.swift` in Xcode |
| `DANGER_GITHUB_API_TOKEN` or `GITHUB_TOKEN` | `GITHUB_TOKEN`, which the Action sets from its `token` input |
| danger-js's `--id`, for several Dangerfiles on one pull request | `--id <id>` on each run, from 0.6.0: each keeps a summary comment and review comments of its own ([Several Dangerfiles on one pull request](quickstart.md#several-dangerfiles-on-one-pull-request)) |

Options to the Dangerfile go after its product name:
`swift run --package-path Dangerfile Dangerfile --help` lists them. A
dry run exits as a CI run does: 0 without failures, 1 with one, 2 when
Steward couldn't do its job. The workflow needs `pull-requests: write`
for the comment; the quickstart's [Permissions](quickstart.md#permissions)
section has the rest.

## What has no equivalent yet

- `suggestion(code:file:line:)`: a review comment carries a finding's
  text, not a suggested change.
- GitHub's API from rules: `danger.github.api`, `reviews`, and
  `requestedReviewers`. The pull request's data comes from the event.
- GitLab and Bitbucket, and CI services other than GitHub Actions.
- Events other than `pull_request`, such as `push` or
  `pull_request_target`, and its activity types beyond `opened`,
  `synchronize`, `reopened`, `edited`, `ready_for_review`, and `stacked`,
  which GitHub sends when a pull request joins a stack.
- A comment on a pull request from a fork: its token is read-only, so
  the rules run and the job summary has the findings, but nothing is
  posted.
- A dry run of a pull request without checking it out, as
  `danger-swift pr` does.

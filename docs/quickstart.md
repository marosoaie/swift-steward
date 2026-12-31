# Steward quickstart

Steward checks a pull request with rules written in Swift, in a package
beside your own, and posts what they find as one comment on the pull
request; a finding on a line also shows there in Files changed.
There's no Node and no separate binary: the package's executable is the
runner. This page sets one up for GitHub Actions.
[danger.md](danger.md) is the design behind it.

To try a check locally first, [filter a build log](first-filter.md),
[ask for tests](first-policy.md) or
[check a Swift declaration](first-swift-rule.md).

You need Swift 6.2 or later, on macOS 26 or Linux, git 2.41 or later,
an `xargs` with `-0` (macOS's, GNU's, and BusyBox's all have it), and
GitHub Actions `pull_request` workflows.

## 1. Add the Dangerfile package

From your repository's root, copy the template and check that it builds
and its tests pass:

```sh
curl -fsSL https://github.com/marosoaie/swift-steward/archive/refs/tags/v0.6.1.tar.gz \
  | tar -xz --strip-components=2 swift-steward-0.6.1/Templates/Dangerfile
swift build --package-path Dangerfile
swift test --package-path Dangerfile
```

That gives you this layout:

```text
your-repository/
├── Package.swift                      your own package
├── Sources/
└── Dangerfile/
    ├── .gitignore                     keeps .build out
    ├── Package.swift                  depends on swift-steward
    ├── Package.resolved               written by the first build
    ├── README.md                      how to test and run the rules
    ├── Sources/Dangerfile/Checks.swift
    └── Tests/DangerfileTests/
```

`Dangerfile/` is an ordinary package: an executable target that depends on
the `Steward` library, and a test target that depends on `StewardTesting`.
It sits beside your package, not inside it, so it never joins your app's
build, and your app never builds Steward. Commit all of it, with the
`Package.resolved` the first build wrote: it pins the revisions of
Steward and every package under it that your rules run with. It's Swift
sources in your repository, though, so scripts, linters and rules that
pick files by path see it now; exclude `Dangerfile/` where they should
skip it.

**Steward's version.** The template depends on swift-steward 0.6.x, at
the release `Package.resolved` pins, and
`swift package update --package-path Dangerfile` takes 0.6.x's fixes.
Under 0.x a minor release may break, so moving to the next one is an
edit of the requirement in `Dangerfile/Package.swift`.

## 2. Write the rules

The rules are in `Dangerfile/Sources/Dangerfile/Checks.swift`. The
template has three examples; keep, change, or delete them:

| Rule | Finds | Reads |
|---|---|---|
| `description` | A failure when a pull request that's ready for review has no description | `context.pullRequest` |
| `changelog` | A warning when the pull request changes `Sources/` but not `CHANGELOG.md` | `context.git`'s file lists |
| `conflictMarkers` | A failure at each added line that starts a merge conflict's marker | `context.git.diff`, line by line |

A rule is a name and a closure from the context to findings: failures,
which fail the check, warnings, messages, and Markdown. A finding's text
is Markdown, so put text from the pull request, such as a file name, in
it through `Markdown.escaped(_:)`, or `Markdown.codeSpan(_:)` to show it
as code: then it shows as written and can't mention anyone. A finding
with a `Location` links to that file and line in the pull request's head
commit.
Each rule is a static property listed in `rules`, so its test can call it
by name: the template has a test for each rule, and one for the whole
Dangerfile. [Testing a Dangerfile's rules](rule-tests.md) says how to
write them.

A helper that lists several rules, to share them or to keep `rules`
short, needs `@RuleBuilder` written before it: only `rules` gets the
attribute, from the `Dangerfile` protocol. Without it, the compiler
reports "missing return in getter expected to return '[Rule]'".

```swift
@RuleBuilder
static var reviewRules: [Rule] {
    description
    changelog
}
```

`rules` then lists `reviewRules` as it lists a rule.

**Diagnostics on changed lines.** `Rule.diagnosticsOnChangedLines(in:)`,
built in and commented out in the template, reports the build and lint
diagnostics that land on lines the pull request changes. Keep both logs outside the
checkout so a checked-in file or symbolic link cannot redirect the writes.
Create a fresh directory for this job and pass its path to the writers and
the Action. Run lint and Steward even when the build fails so the report
includes the compiler errors.

```yaml
- name: Create diagnostic directory
  id: logs
  shell: bash
  run: |
    directory=$(mktemp -d "${RUNNER_TEMP:?}/steward-logs.XXXXXX")
    echo "directory=$directory" >> "$GITHUB_OUTPUT"
- name: Build
  env:
    STEWARD_LOG_DIR: ${{ steps.logs.outputs.directory }}
  # Bash, for pipefail: without it a failed build passes the step, and a
  # container job's default shell, sh, has none. Colours, which Swift 6.4
  # writes even into a file, are fine: Steward reads past them.
  shell: bash
  run: swift build 2>&1 | tee "${STEWARD_LOG_DIR:?}/build.log"
- name: SwiftLint
  env:
    STEWARD_LOG_DIR: ${{ steps.logs.outputs.directory }}
  if: ${{ !cancelled() && steps.logs.outcome == 'success' }}
  # The image's entrypoint is swiftlint, so `lint` follows its name. The
  # checkout is mounted at its own path, so the report's paths are the
  # runner's. Status 2 is error-level violations, Steward's to judge; any
  # other failure means SwiftLint didn't run, and fails the step.
  run: >-
    docker run --rm -v "$PWD:$PWD" -w "$PWD" ghcr.io/realm/swiftlint:0.65.1
    lint --quiet > "${STEWARD_LOG_DIR:?}/swiftlint.log" || [ $? -eq 2 ]
- uses: marosoaie/steward-action@v0.3.0
  env:
    STEWARD_LOG_DIR: ${{ steps.logs.outputs.directory }}
  if: ${{ !cancelled() && steps.logs.outcome == 'success' }}
```

Without the Action, the step that runs `swift run --package-path
Dangerfile` takes the same `env:` and `if:`. A lint step mustn't fail on
violations, since Steward decides which fail, and only on changed lines;
it must fail when the linter can't run, or Steward would read an empty
report as a clean one. The SwiftLint step needs Docker, which an Ubuntu
runner has, but a `container:` job and a macOS runner don't. On macOS,
run `brew install swiftlint`, then
`swiftlint lint --quiet > "${STEWARD_LOG_DIR:?}/swiftlint.log" || [ $? -eq 2 ]`.

In `Dangerfile/Sources/Dangerfile/Checks.swift`, look for `// diagnostics`
inside `rules`. If present, uncomment it. **Templates from v0.6.1 and earlier**
instead have a commented call to `Rule.diagnosticsOnChangedLines` with
checkout-relative paths. Replace that commented call and its instructions
with the single line `diagnostics`. Then add these members inside `Checks`,
outside `rules` (the template already imports Foundation).

```swift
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
```

The Action passes the environment through. GitHub Actions runs fail if
`STEWARD_LOG_DIR` is missing or relative. Without it a local run reads both
files from the checkout root. To use a separate directory locally, pass its
absolute path to the command. A missing file fails the rule, even when a
file of the same name exists in the checkout.

The two whole-run tests in `ChecksTests.swift` have no log files. To keep
testing the original three rules independently of the runner environment,
add this nested type inside `ChecksTests` and replace both `Checks.run`
calls with `FixtureChecks.run`. Test the diagnostic rule separately with
fixture logs and `Checks.diagnosticsRule(environment:)`.

```swift
private struct FixtureChecks: Dangerfile {
    static var rules: [Rule] {
        Checks.description
        Checks.changelog
        Checks.conflictMarkers
    }
}
```

Use one source per log. `.xcodebuild` reads the
output of `xcodebuild`, `swift build`, or `swiftc`; `.swiftLint` the
output of `swiftlint lint`; `.swiftFormat` that of `swiftformat --lint`;
and `.sonar` a SonarQube issues report. A diagnostic at or above
`failingOn:` (errors, by default) is a failure; below it, a warning or a
message. Changed lines are the ones the pull request's Files tab marks
as added, so a renamed file's are only its edits. A build log's errors
elsewhere, on a line the pull request broke without changing it or with
no line at all, such as a linker's, are one more failure that lists
them; a lint report's are left out.

**Review comments.** A finding on a line shows in Files changed as an
annotation. To post it there as a review comment instead, which people
are notified of and can reply to, opt in: `.postingReviewComments()` on
a rule or on a group's rules, or `.postingReviewComment()` on one
finding. Review comments are in Steward 0.5.0 and later; before 0.5.2,
a finding with one also keeps its annotation. A finding that gets no
comment, such as one past the 25 a run posts, keeps its annotation.

```swift
static var rules: [Rule] {
    conflictMarkers.postingReviewComments()
    Rule.group(whenChangesMatch: "Sources/**") {
        diagnostics
    }
    .postingReviewComments()
}
```

Only a finding at a line the pull request adds or rewrites gets one,
and at most 25 a run, normally in one review, so people get one
notification; every finding is still in the summary. Later runs edit a
comment whose finding changed and delete those of fixed findings, so
the pull request shows only what's still there. A pull request from a
fork gets none, as it gets no summary comment.
[Section 9 of the design](danger.md#9-review-comments-step-54) has the
rest.

### Rules about Swift source

For rules about the code itself, such as "a class is `final`" or "a
public function has a doc comment", add
[steward-lang-swift](https://github.com/marosoaie/steward-lang-swift). It
parses each Swift file the pull request changes with swift-syntax into
its types, functions, members and imports, and keeps what a rule finds
about the code the pull request changed. In `Dangerfile/Package.swift`,
add it beside swift-steward. Its README's
[Setting up](https://github.com/marosoaie/steward-lang-swift#setting-up)
shows the requirement and the Steward minor release it goes with; for
the template's Steward 0.6, that's:

```swift
.package(url: "https://github.com/marosoaie/steward-lang-swift.git", .upToNextMinor(from: "0.7.0")),
```

Add its library to the `Dangerfile` target's dependencies:

```swift
.product(name: "StewardSwift", package: "steward-lang-swift"),
```

Then, in `Checks.swift`, `import StewardSwift` in place of
`import Steward`, which it brings with it, and list rules such as this
one, from its README's worked rules, in `rules`:

```swift
/// A class is `final`, unless it's `open`.
static let finalClasses = Rule.swiftSource("Final classes") { file in
    file.types
        .filter { $0.kind == .class && !$0.isFinal && $0.access.level < .open }
        .map { .warning("Class \(Markdown.codeSpan($0.name)) isn't `final`.", at: $0.location) }
}
```

A rule like this reads the files, so its test gives each Swift file the
diff changes in the fixture's `files:`. So do the template's tests of
the whole Dangerfile once `rules` lists it, since a file the diff lists
but `files:` leaves out is a failure: "the head has no such file"
([A rule that reads files](rule-tests.md#a-rule-that-reads-files)).

The template leaves it out because swift-syntax is a large build: on an
M4, it takes the template's cold build from about 16 s to about 26 s,
which a repository with no rules about Swift source shouldn't pay.
steward-action builds the Dangerfile from scratch on every run, so each
run pays it, and more on a hosted runner: on an Ubuntu runner, the
template's rules build in about half a minute and rules that build
swift-syntax in about two minutes
([its README's Building](https://github.com/marosoaie/steward-action/blob/v0.3.0/README.md#building)).
The committed `Package.resolved` keeps every run on the same versions.
Each steward-lang-swift release builds against one Steward minor
release, so moving to Steward's next minor release waits for a
steward-lang-swift release that builds against it. steward-lang-swift's
[README](https://github.com/marosoaie/steward-lang-swift#readme) lists
what a rule can read, has more worked rules, and shows how to test them.

## 3. Run it on pull requests

### With the Action

[`marosoaie/steward-action`](https://github.com/marosoaie/steward-action)
uses the runner's Swift, trusts the checkout for git, fetches the history
Steward needs, builds the Dangerfile, runs it, and uploads its
report, so the workflow is short. Save this as
`.github/workflows/steward.yml`:

```yaml
name: Steward

on:
  pull_request:
    types: [opened, synchronize, reopened, edited, ready_for_review]

permissions:
  contents: read
  pull-requests: write

concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.number }}
  cancel-in-progress: true

jobs:
  steward:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: marosoaie/steward-action@v0.3.0
```

**Pinning the Action.** Pin an exact tag, as above, or a full commit
SHA: under 0.x a minor release may break, and a branch name would run
whatever lands there next. The Action has no moving `v1` tag.

With the package at `Dangerfile/` and its executable called `Dangerfile`,
as the template has them, the Action needs no `with:`; its
[README](https://github.com/marosoaie/steward-action#inputs) lists the
inputs for other layouts and tokens. It works the same on
`runs-on: macos-26`, with the selected Xcode's Swift.

### Without the Action

The same workflow, with the steps written out. As with the Action, each
run builds the Dangerfile from scratch. It runs in the `swift:6.2`
container on Ubuntu:

```yaml
name: Steward

on:
  pull_request:
    types: [opened, synchronize, reopened, edited, ready_for_review]

permissions:
  contents: read
  pull-requests: write

concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.number }}
  cancel-in-progress: true

jobs:
  steward:
    runs-on: ubuntu-latest
    container: swift:6.2
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0
      # The checkout belongs to the runner's user, not the container's, and
      # git won't read it until it's trusted.
      - run: git config --global --add safe.directory "$GITHUB_WORKSPACE"
      - run: swift run --package-path Dangerfile
        env:
          GITHUB_TOKEN: ${{ github.token }}
```

On a macOS runner (`runs-on: macos-26`), leave out `container:` and the
`safe.directory` step: there the checkout and the job have the same user.
To keep the findings as JSON, as the Action does, run
`swift run --package-path Dangerfile Dangerfile --report steward-report.json`
and upload the file with `actions/upload-artifact`; a summary too long for
the comment then points at it.

The sections below explain each part of the workflow.

## Events

`types:` replaces `pull_request`'s default activity types, so it lists
them (`opened`, `synchronize`, `reopened`) and adds two:

- **`edited`**: the title, the description, or the base branch changed.
  Rules about them, such as the template's `description`, run again
  without a push.
- **`ready_for_review`**: a draft was marked ready. Rules that treat drafts
  differently, as `description` does, run again.

Steward also runs on `stacked`, which GitHub sends when a pull request
joins a
[stack](https://docs.github.com/en/pull-requests/get-started/about-stacked-prs),
as it does on `synchronize`.

Steward refuses every other activity type (`labeled`, for one) and every
other event, `push` and `pull_request_target` included, and exits with
status 2. The pull request's data, labels included, comes from the event
as it was when the event fired.

## Permissions

- `contents: read` lets the job check out the repository, and
  `pull-requests: write` lets Steward create, update, and delete its
  summary comment and review comments. Set both explicitly: a new
  repository gives `GITHUB_TOKEN` read-only permissions by default.
  `issues: write` won't do instead: on a pull request, GitHub refuses it
  with 403.
- When posting fails, a missing permission included, Steward warns and the
  exit status still follows the findings; the job summary has them either
  way. The Action's `fail-on-post-error: true`, or
  `--fail-on-post-error` without it, makes a failed post fail the job.
- A pull request from a fork gets a read-only token: the rules run, and
  Steward posts nothing, with a notice that says so. Findings on a line
  still show in Files changed, since annotations need no token.
  A Dependabot pull request gets a read-only token too, and the post
  fails with a warning.
- With a personal access token or a GitHub App's token instead of the
  workflow's own, name the account the token posts as, so Steward finds
  the summary and review comments it posted before: the Action's `token`
  and `summary-author` inputs, or, without the Action, that token in
  `GITHUB_TOKEN` and `--summary-author <login>`. With the wrong account,
  each run posts the summary again: once it has, Steward warns, naming
  the account to set, and posts no review comments, which it would post
  again too. With `fail-on-post-error: true`, or `--fail-on-post-error`,
  that fails the job. A summary that `--summary-author` posted before,
  as after a change of token, is updated instead, and Steward warns
  only once it has posted a review, whose comments each run then posts
  again. Read the security model below first.

## Security model

- **A pull request decides its own check.** The workflow, the
  `Dangerfile/` package and the build all come from the pull request's
  merge commit, so a pull request can change its rules, or the steps
  that write the logs, and pass. Steward reads `.gitattributes` from the
  merge base, so a pull request can't hide its lines with one, but its
  check is still its own code's verdict. Protect the base branch with
  required reviews, so a person sees changes to the rules and the
  workflow before they merge.
- **A pull request from a fork can't post.** It gets a read-only
  `GITHUB_TOKEN` and none of the repository's secrets, so Steward posts
  nothing (see Permissions). Steward refuses `pull_request_target`,
  whose token can write even on a fork's pull request.
- **Steward's token is visible to the pull request's code.** The
  Dangerfile is the pull request's code, so it can read the token it runs
  with: the Action's `token` input, or `GITHUB_TOKEN` without the Action.
  Give a token of your own only what a pull request's author may do:
  comment on this repository's pull requests, and nothing more.

## One run per pull request at a time

The `concurrency` group lets one run per pull request go on and cancels
the one before it. GitHub's comment API has no locking, so two runs with
the same id, or both without one ([Several Dangerfiles on one pull
request](#several-dangerfiles-on-one-pull-request)), posting to one pull
request at the same time can leave a duplicate summary, or none until
the next run; without the group, that's unsupported. The group's name
includes the workflow's, because groups are shared by every workflow in
the repository: two workflows that both named theirs after the pull
request would cancel each other. A run whose pull request got a newer
head in the meantime doesn't post at all, and leaves the summary to the
newer run.

## Several Dangerfiles on one pull request

A run finds and replaces the summary comment and review comments that
runs before it posted. So when two workflows, two jobs, or the entries
of a matrix each run Steward on one pull request, give each run an id of
its own, with `--id <id>`: 1 to 64 ASCII letters, digits, `.`, `_` and
`-`, such as `--id ios`, or each matrix entry's value (below). A run
with an id keeps a summary comment and review comments of its own, which
runs with another id, or none, never touch, and its summary's headline
starts with the id. Review comments don't name the id, so two jobs'
comments on one line are told apart only by their text. Without ids,
every run would overwrite the others' summary, delete their review
comments, and post its own again on every run, so at most one of the
runs can go without one.

Runs with different ids may run at once, as a matrix's entries do in
one workflow run; the `concurrency` group still has to keep two runs
with the same id apart (above). Each run posts its review comments in a
review of its own, as the same account, and two reviews at once haven't
been tried: if GitHub refuses a run's review, that run warns, or fails
with `fail-on-post-error`, and posts those review comments on its next
run. The 25 review comments a run posts at most are per id, so several
jobs can leave 25 each.

Without the Action, `--id` goes after the Dangerfile's product name:
`swift run --package-path Dangerfile Dangerfile --id ios`, or
`--id=<id>` for an id that starts with `-`. In a matrix, the value
reaches the command through `env:` rather than `${{ }}` inside `run:`,
so no matrix value can become part of the script:

```yaml
      - run: swift run --package-path Dangerfile Dangerfile --id="$STEWARD_ID"
        env:
          GITHUB_TOKEN: ${{ github.token }}
          STEWARD_ID: ${{ matrix.platform }}
```

Each value has to be a valid id: one such as `iOS Simulator`, with its
space, fails the run, with status 2, before it posts anything. `--id` is
in Steward 0.6.0 and later. With steward-action v0.3.0 or later, the id
goes in the Action's `id` input instead, as
`id: ${{ matrix.platform }}` under `with:`; `${{ }}` is safe there,
since the Action passes the input on through `env:`. Its README's
[Several Steward jobs](https://github.com/marosoaie/steward-action/blob/v0.3.0/README.md#several-steward-jobs)
has the rest, such as how an id renames the report's artifact. A run
finds only the comments with its own id, so after a job's id is added
or changed, the comments it posted before stay on open pull requests
until someone deletes them.

## History

Steward reads the pull request's changes as GitHub's Files changed tab
shows them, the diff from the merge base to the head, and maps the
build's line numbers from the merge commit to the head (see below). So
the checkout needs the head, the base, their merge base, and the merge
commit. `actions/checkout` fetches only the merge commit by default;
Steward then stops, saying the history is too shallow. `fetch-depth: 0`
fetches all of it. A partial history has to reach the merge base on every
path from the head: Steward refuses one whose cut could pass the base's
commits off as the pull request's. The Action needs no `fetch-depth`:
when the checkout is shallow, it fetches the whole history of the base
and head commits itself, with the credentials `actions/checkout` keeps.
In a private repository checked out with `persist-credentials: false`,
give the checkout `fetch-depth: 0` instead.

Two branches that merge each other can have more than one merge base, and
each can give a different diff. Steward doesn't pick one: the run, or the
dry run, stops with exit code 2 and names them. Merge the latest base
branch into the pull request's branch, which leaves one.

## The merge commit

In a `pull_request` run, `actions/checkout` checks out the merge commit
GitHub prepares (`refs/pull/<number>/merge`), the pull request merged
into the latest base, not the pull request's head:

- `context.git` is the pull request as reviewers see it, from the merge
  base to the head, and findings' line numbers are the head's.
- A rule that reads a file from disk, such as `Package.swift`, reads the
  merge commit's. That's the head's file unless the base changed the same
  file since the branch was cut. `try await context.contents(ofFileAt:)`
  reads the head's instead, through git, so its lines are the head's,
  and `at: .mergeBase` the file as it was before the pull request. To
  report a line of a file from disk, map it with
  `context.run.lineMap.headLocation(ofLine:inFile:)`, which gives the
  head's location, or nil for a line the head doesn't have, such as one
  the base changed: leave those out, as the diagnostics rule does.
- Build logs have the merge commit's line numbers. The diagnostics rule
  maps them to the head, and leaves out diagnostics on lines that only the
  base changed. A log made from another checkout, in another job for
  example, names its commit with `builtAt:`.
- A pull request with merge conflicts has no merge commit, and GitHub
  doesn't run its `pull_request` workflows until the conflicts are
  resolved.

## A dry run

Outside GitHub Actions, the Dangerfile is a dry run: it checks the branch
you're on, prints the summary, and never posts. Its output escapes the
control characters and workflow-command syntax it finds in the pull
request's text, such as a terminal escape as `\u{1B}`, so it can't
rewrite your terminal or pass for a command in a CI log.

```sh
swift run --package-path Dangerfile
```

The pull request's changes are those from the merge base with
`origin/HEAD`, the remote's default branch, to `HEAD`. Options go after
the product's name, after `swift run`'s own:

```sh
swift run --package-path Dangerfile Dangerfile --base origin/develop
swift run --package-path Dangerfile Dangerfile --pull-request 42
swift run --package-path Dangerfile Dangerfile --help
```

Without `--pull-request`, there's no event to read the pull request from,
so Steward builds a placeholder from the head commit: its subject as the
title, its body as the description, the git user as the author, and no
labels. The summary says so. That's why the template's `description` rule
fails for a head commit with no body. `--pull-request <number>` reads the
real pull request from GitHub, with `GITHUB_TOKEN` if it's set, which a
private repository needs. The repository is `GITHUB_REPOSITORY`, or else
the `origin` remote's; set `GITHUB_REPOSITORY=owner/name` when `origin`
uses an SSH host alias.

A dry run exits as a run in Actions does, so it also works as a pre-push
check:

| Status | Meaning |
|---|---|
| 0 | No failures |
| 1 | At least one failure, a rule that threw included |
| 2 | Steward couldn't do its job, such as building the pull request's context |

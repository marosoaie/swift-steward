# Steward: a pure-Swift Danger

GitDiffKit's `ChangedLines` is `ChangedLineNumbers` from GitDiffKit
0.4.0, and Steward's `changedLines` and `linesAfterDeletions` are
`changedLineNumbers` and `lineNumbersAfterDeletions`
([steward-lang-swift#26](https://github.com/marosoaie/steward-lang-swift/issues/26)).
This document uses the current names, so a search finds them; the
answered questions keep the names they were answered under.

**Status: reviewed (plan step 4.1).** Step 4.2 built the context,
step 4.3 the DSL, the runner, and the dry run, step 4.4 the sticky
comment, step 4.5 the built-in diagnostics rule, step 4.6 the
`Steward` and `StewardTesting` products, and step 4.7 the template
package and the [quickstart](quickstart.md); steps 4.8–4.10 build on
what this document settles. Each section ends with
a recommendation and the alternatives weighed. The maintainer answered
all ten [questions](#answered-questions) on 2026-10-26, each as
recommended (7 with a documentation requirement added), the four
step 4.2 raised in swift-steward#27 the same day, each as recommended,
the seven step 4.3 raised in swift-steward#28, also that day and as
recommended, the four step 4.4 raised in swift-steward#29 on
2026-10-27, as recommended too, the ten step 4.5 raised in
swift-steward#30 the same day, as recommended (six as built, four
changed), the nine step 4.6 raised in swift-steward#31 the same
day, as recommended and as built, the seven step 4.7 raised in
swift-steward#32 that day too, also as recommended and as built, the
nine step 4.9 raised in swift-steward#36 on 2026-10-28, as recommended
and as built, the two step 4.10 raised in swift-steward#37 the same
day, as recommended, the five step 5.0 raised in swift-steward#38
that day too, as recommended and as built, and the fifteen of step
5.1's API review on 2026-11-08, as recommended. The sections reflect
the answers. Step 5.4 added review comments (section 9), deciding
questions 109–112 as the maintainer answered them on 2026-12-07.
Claims about danger-swift, GitHub, and SwiftPM were checked against
their sources or by experiment; [Checks](#checks) lists how.

"v1" below, written before the version reset (question 69), means the
first release's scope, or the Action's `v1` tag, which `v0.1.0`
replaced (question 83).

## Decisions at a glance

| # | Topic | Recommendation | Alternatives considered |
|---|---|---|---|
| S1 | Rule shape | **Decided 2026-10-26; groups 2026-11-13.** `Rule`: a name plus a pure `@Sendable (Context) async throws -> [Finding]`; rules composed with a result builder; a thrown error becomes a failure of that rule; a group runs its rules only where a changed path or a condition holds, and logs the ones it skips | An `inout` report; a `Rule` protocol; danger-swift's global `danger` and free `warn()` |
| S2 | Context | **Paths, the dry-run placeholder, `Run`'s fields, and the activity types decided 2026-10-26.** One immutable `Context`: `pullRequest` from the event payload (no API call), `git` from the local checkout through the full model, eagerly; `String` paths in the file lists, bytes in `diff`; a placeholder pull request in a local dry run without `--pull-request`; `Run` carries the line map and the API and server URLs; `ready_for_review` joins the accepted activity types | Lazy git data; reading the PR through the API; a `github` namespace; `[DiffPath]` lists |
| S3 | Line numbers | **Decided 2026-10-26; the built-in rule's paths and severities 2026-10-27.** Head coordinates everywhere: `context.git` is `base...head`, and build-log lines are mapped from the built tree (the merge commit by default, or the head when only the head is checked out) to the head before matching; Steward leaves `safe.directory` to the workflow. The built-in rule resolves a path the checkout has exactly before trying suffixes, and fails on diagnostics at or above a severity, errors by default | Merge coordinates throughout; build the head instead; two diffs |
| S4 | Report | **Generator decided 2026-10-26:** `Steward <version>`, the version the CLI prints. A `Codable` `Report` of findings (not rendered text), versioned, with fixed snake-case keys; v1 runs evaluate → report → post in one process; a later fork flow posts from `workflow_run` and takes the target from its trusted payload | Pre-rendered Markdown in the artifact; `pull_request_target` |
| S5 | Summary comment | **Clean case, markers, the headline's notes, and the size budget's step decided 2026-10-26; the author option and the budget's API 2026-10-27; a run's id 2026-12-09.** The 3.5 marker on the first line, keyed by a run's `--id` when it has one, only the token's own comments (`--summary-author` names another account); danger-style tables per kind with head-commit links; 65,536 UTF-8 bytes, cut from the end, everything in the job summary or the report artifact; "all clear" in place of a resolved summary; skip posting when the head moved | Lists instead of tables; deleting or always posting when clean |
| S6 | Posting failures | **Decided 2026-10-26; the wait's API and the fork notice 2026-10-27; the annotations 2026-10-28; shared rule names 2026-11-13.** Findings alone decide the exit code (0 clean, 1 failures, 2 Steward broken); a posting failure is a warning annotation plus the job summary, one retry for transient errors, waiting as long as `retryAfter` says, and `--fail-on-post-error` opts into failing; on fork pull requests the rules run and posting is skipped with a notice; in CI, each finding with a location is also an annotation on its head line (5.0), unless its review comment is posted (section 9); a run whose rules share a name warns once, before they run | Always fail; fail on configuration errors only; refusing to run on forks |
| S7 | danger-swift mapping | Same vocabulary, reshaped: static factories for the four kinds, `context.git` and `context.pullRequest` for `danger.git` and `danger.github.pullRequest`, packages instead of `fileImport`/inline deps; no suggestions or API access in v1, and review comments opt-in since 5.4 | Source compatibility (ruled out by the plan) |
| S8 | Packaging and the Action | `Steward` and `StewardTesting` products; the user's `Dangerfile/` is an ordinary package beside theirs; **decided 2026-10-26:** the Action in a separate `steward-action` repository (decision 3), both products in 4.6, and `Steward` re-exports `GitDiffKit` and `PullRequestHosting`; **`StewardTesting` decided 2026-10-27:** an actor for the fake host, a typed error for a damaged fixture diff, fixed fixture values, and `package` hooks into the runner; **the template decided 2026-10-27:** `Templates/Dangerfile`, copied with one `curl \| tar` line, on `branch: "main"` until a release ships `Steward`, and built and tested in CI against the pull request's own code; **the dogfood decided 2026-10-28:** this repository's `Dangerfile/` depends on its own checkout and git-diff-parser's on `main`, pinned, each run by the Action in the job that builds and lints, failing on warnings on changed lines; **since 0.1.0 (2026-11-03):** the template and git-diff-parser's Dangerfile on 0.1.x | `action.yml` at swift-steward's root with a moving `v1` tag |
| 5.4 | Review comments | **Decided 2026-12-07.** Opt-in on a rule or a list of rules such as a group (`postingReviewComments()`), or on a single finding (`postingReviewComment()`), resolved into the findings when a rule is evaluated and carried in the report as `review_comment`; posted after the summary comment, on lines the pull request adds or rewrites, at most 25 a run, in one review, or one per file when GitHub refuses that; kept in step with the findings, a fixed finding's comment deleted | A parameter on the factories; a destination type; new kinds; resolving threads through GraphQL |

## Context and constraints

The plan's decisions (2026-10-22) fix the frame:

- **Rules live in the user's repository**, in a SwiftPM package
  (`Dangerfile/`) whose executable depends on the `Steward` library and
  *is* the runner: `swift run`. No Node, no danger-js, no separate binary.
- **The DSL is familiar but not source-compatible** with danger-swift:
  `warn`/`fail`/`message`/`markdown`, `git.modifiedFiles`,
  `github.pullRequest`, reshaped by the Swift API Design Guidelines,
  value types, and no globals.
- **v1 output** is one sticky summary comment plus a non-zero exit code
  when a rule fails. **v1 CI** is GitHub Actions on same-repository pull
  requests, talking to GitHub only through the `PullRequestHost` seam.
- **Names** (decision 1): the module is `Steward`, with `StewardTesting`
  for rule tests; no type may be called `Steward`, because it would
  shadow the module.

What already exists and this design builds on:

- **The full diff model** from git-diff-parser
  ([`docs/diff-model.md`](https://github.com/marosoaie/git-diff-parser/blob/main/docs/diff-model.md),
  reviewed): `Diff { files: [DiffFile] }`, each file a `FileHeader`
  (change kind, `DiffPath` byte paths, modes, binary flag), hunks, and
  `DiffLine`s with old and new line numbers; a `damage` event reports
  local recoveries (`.info`) and abandoned files (`.error`), which tools
  log. It lands in library 0.2.0, which raises swift-steward's macOS
  floor to 26 (step 2.9).
- **The host seam** (step 3.5, [`docs/github-api.md`](github-api.md#the-host-seam)):
  `PullRequestHost` reads a `PullRequest` and finds, creates, updates,
  and deletes the summary comment, which `GitHubHost` recognizes by its
  first line, `<!-- steward-summary -->`, or, from 0.6.0, for a run with
  an `--id`, `<!-- steward-summary:<id> -->`. Errors are
  `PullRequestHostError` values whose `kind` says what a caller can do.
  `PullRequest` maps from an Actions event payload as well as from
  `pulls/get`.
- **The diagnostics pipeline**: `BuildLogKit` parses xcodebuild,
  SwiftLint, SwiftFormat, and SonarQube output into `Diagnostic`s, and
  `DiagnosticMatcher` keeps the ones on a diff's changed lines. The
  built-in rule (4.5) wraps them.

The repository's conventions apply throughout: structs and enums only,
behavior injected as `@Sendable` closures rather than subclassed,
functional style over loops, strict concurrency with no warnings,
macOS and Linux, and no third-party dependencies in libraries
(swift-argument-parser is allowed in the CLI target only, so `Steward`
can't use it).

## 1. The shape of a rule (S1)

A Dangerfile is a list of checks over one pull request. The plan names
two shapes; three more come up in practice:

| Shape | A rule is | Reports by |
|---|---|---|
| **A. Pure function** | `(Context) -> [Finding]` | returning findings |
| **B. `inout` report** | `(Context, inout Report) -> Void` | `report.warn(…)` |
| C. Protocol | a type conforming to `protocol Rule` | returning findings |
| D. Result builder for findings | a `@FindingsBuilder` closure | listing findings as statements |
| E. danger-swift's | top-level code | global `warn(…)` into a global `danger` |

E is ruled out by the conventions: its results live in global mutable
state. C makes every heterogeneous list `[any Rule]` (the package enables
`ExistentialAny`), and configuration that a protocol would carry in
stored properties is just as easily captured by a closure, which is how
`ClangStyleLogParser` injects its `refine` hook. D reads well in small
examples, but a result builder can't contain `guard`, `return`, `break`,
or `while`, its type errors point at the wrong line, and long bodies hit
"unable to type-check this expression in reasonable time", which the
library already had to work around once (`20ba4fd`).

That leaves A and B. They're equally testable, since each rule is a value
called with a context, and B's `report.warn("…")` is the closest to
danger-swift. A wins on the conventions: rules are expressions, so the
functional style the repository asks for falls out of them (`filter` the
files, `map` them to findings), and a rule can't read or drop another
rule's findings because it never sees them.

**Decided (A),** as recommended (question 1, answered 2026-10-26):

```swift
/// One check over a pull request.
public struct Rule: Sendable {
    /// Names the rule in the report and the log.
    public var name: String
    /// The check itself. A thrown error becomes a failure of this rule.
    public var evaluate: @Sendable (Context) async throws -> [Finding]

    public init(_ name: String, evaluate: @escaping @Sendable (Context) async throws -> [Finding])
    // Step C5 of the steward-lang-swift plan: a check that also writes to the run's log.
    public init(_ name: String, check: @escaping @Sendable (Context, Log) async throws -> [Finding])
}

/// One thing a rule wants the pull request's author to see.
public struct Finding: Sendable, Hashable, Codable {
    @nonexhaustive
    public enum Kind: String, Sendable, Hashable, Codable { case failure, warning, message, markdown }
    public var kind: Kind
    public var text: String          // GitHub-flavored Markdown
    public var location: Location?   // a file, and optionally a line, on the head side
    public var rule: String?         // filled in by the runner

    public static func failure(_ text: String, at location: Location? = nil) -> Finding
    public static func warning(_ text: String, at location: Location? = nil) -> Finding
    public static func message(_ text: String, at location: Location? = nil) -> Finding
    public static func markdown(_ text: String, at location: Location? = nil) -> Finding
    // Rule.changedFiles' sentence for a file it skips (step C10)
    public static func skipped(_ path: String, _ reason: String, by rule: String, as kind: Kind = .warning) -> Finding
}
```

A Dangerfile package's executable conforms one type to a protocol whose
`main()` is the runner, the way swift-argument-parser's
`AsyncParsableCommand` provides `main()`:

```swift
import Steward

@main
struct PullRequestChecks: Dangerfile {
    static var rules: [Rule] {
        Rule.diagnosticsOnChangedLines(in: [.xcodebuild("build.log"), .swiftLint("swiftlint.log")])

        Rule("Changelog") { context in
            guard !context.git.modifiedFiles.contains("CHANGELOG.md") else { return [] }
            return [.warning("Add a CHANGELOG entry.")]
        }

        Rule("No new Objective-C") { context in
            context.git.createdFiles
                .filter { $0.hasSuffix(".m") }
                .map { .failure("Write \($0) in Swift.", at: Location(path: $0)) }
        }
    }
}
```

`Dangerfile` declares `@RuleBuilder static var rules: [Rule] { get }`,
so conformers get the builder without writing it; a helper that lists
rules the same way writes the attribute itself (swift-steward#51). The
builder is over one concrete type, so it stays cheap to type-check, and
it accepts `if`, `for`, and arrays of rules (a shared helper can add
several at once). The two hand-written rules above, with this builder
and stub types, type-check under Swift 6.4 in Swift 6 mode,
implicit-member `.failure` inside `map` included. A finding, or an array
of findings, among the rules but outside any rule doesn't compile, and
the compiler says where it belongs (`'buildExpression' is unavailable: a
finding belongs inside a rule: …`) instead of that no overload matches
(swift-steward#50, questions 96–98).

The details:

- **Familiar names.** The four kinds keep danger-swift's vocabulary as
  static factories: `[.warning("…")]` reads close to `warn("…")`. Pure
  free functions `warn(_:)` and friends were weighed (a stray call would
  even warn about its unused result), but the API guidelines prefer
  members when there is an obvious type, and two spellings of one thing
  is one too many.
- **Errors degrade locally.** A rule that throws doesn't stop the run: the
  runner records `.failure("Rule “Changelog” failed: …")` for it and goes
  on, so one broken rule shows up in the summary instead of hiding the
  others. A rule can't make the check pass by crashing. Cancellation (the
  job was cancelled) stops the run without posting.
- **Order and concurrency.** Rules run one after another in declaration
  order, and findings keep that order. Rules that run tools
  (`swiftlint`, `xcodebuild`) then don't compete for the runner's cores,
  and logs read top to bottom. Because rules and the context are
  `Sendable`, running them in a task group later wouldn't change the API.
- **Async and throwing**, because real rules read logs, run processes,
  and parse files. A pure rule just doesn't use either.
- **No exit codes or I/O in rules.** The runner owns the exit status,
  posting, and the log; a rule only answers questions about the context.
  The one exception is the log's lines: a rule made with
  `Rule(_:check:)` may write some, below.

*Trade-off:* a rule with several independent checks either returns an
array it builds up (`var findings: [Finding] = []`) or becomes several
rules. The second is usually better anyway: each finding names its rule
in the report. The maintainer chose this shape and this error and order
behavior on 2026-10-26 (questions 1 and 2). **Decided 2026-10-26
(question 20):** `markdown(_:at:)` takes a location like the other three
factories, since section 7 maps danger-swift's `markdown(message:file:line:)`
to it.

**Groups (swift-steward#48, decided 2026-11-13, questions 87–94).**
Rules that concern one part of a repository go in a group, which runs
them only where its condition holds and otherwise skips them:

```swift
static var rules: [Rule] {
    CommitMessageRule.rule
    Rule.group(whenChangesMatch: "mbk/**") {
        MBKImagesRule.rule
        Rule("MBK strings") { context in
            try context.git.changes(matching: "mbk/**/*.xcstrings").modifiedFiles.map { path in
                .message("Check the translations in \(Markdown.codeSpan(path)).", at: Location(path: path))
            }
        }
    }
    Rule.group(when: isReadyForReview, skipReason: "the pull request is a draft") {
        ReviewReadinessRule.rule
    }
}

static func isReadyForReview(_ context: Context) -> Bool {
    !context.pullRequest.isDraft
}
```

- **Two forms.** `Rule.group(whenChangesMatch:_:)` runs its rules when a
  file the pull request changes matches a `PathPattern`: a created or
  modified file, a deleted file by its old path, a renamed file by
  either, and a copy by its new path. `Rule.group(when:skipReason:_:)`
  takes any condition on the context, which may throw. A group returns
  `[Rule]`, which the builder accepts, so groups nest and sit inside `if`
  and `for`. Matching nothing, they skip; a damaged diff runs a path
  group, since the file it lost might have matched.
- **The log, not the report.** A skipped rule writes `MBK images:
  skipped, no changed file matches mbk/**` (or `skipped, <skipReason>`)
  where a rule that ran writes its count, on standard error in CI and in
  a dry run alike. The report and the summary list findings, so they
  don't change. A dry run matches its own diff, from the merge base of
  `--base` and `HEAD`.
- **Nesting.** A rule keeps the conditions of every group around it,
  outermost first, in an internal property apart from its check. The run
  checks them in order, runs the rule only when all hold, and logs the
  first false one's reason.
- **Errors are the rule's.** What a condition throws, a malformed
  pattern included, is each of its rules' failure, as a rule's own error
  is (`Rule “MBK images” failed: The path pattern “mbk/[x” has an
  unescaped “[”…`), and none of them runs.
- **The pattern** is git's `:(glob)` pathspec dialect, anchored at the
  root and compared as git's bytes, so case-sensitive: `*` within a
  component, `?` one byte, `**` as a whole component any number of
  directories, and a pattern without wildcards matches that file or
  everything under that directory. It matches exactly what `git ls-files
  ':(glob)<pattern>'` lists, which the tests check against git. Classes
  (`[...]`) aren't supported yet: a literal `[` is `\[`, and `\` escapes
  any character. Malformed, and so a failure where used: an empty
  pattern, a leading `/`, an empty, `.` or `..` component, an unescaped
  `[`, a trailing `\`, and a `**` that isn't a whole component. Matching
  keeps the set of pattern positions each path byte reaches, so it never
  backtracks.
- **For rules and their tests.** `context.git.changes(matching:)` is the
  same `GitChanges` with only the matching files, so its lists and
  `file(at:)` work as before. `rule.applies(to:)` says whether the run
  would call a rule, and getting `evaluate` gives what a run gives: no
  findings where a group doesn't hold. Setting `evaluate` replaces the
  check and keeps the groups.

The condition is named because SwiftLint's
`multiple_closures_with_trailing_closure`, on by default, flags an inline
closure before the trailing group (question 95). An inline condition
works the same.

**Rules over changed files (step C4 of the steward-lang-swift plan,
2026-11-18).** A rule that checks each changed file's contents, such as
a licence header or a file that must parse, is one call:

```swift
Rule.changedFiles("JSON", in: "**/*.json") { file in
    (try? JSONSerialization.jsonObject(with: Data(file.contents), options: .fragmentsAllowed)) == nil
        ? [.failure("It doesn't parse as JSON.", at: Location(path: file.path))] : []
}
```

- **Which files.** Each file whose head path matches the pattern and not
  `excluding:`: a created, copied, modified or renamed file, never a
  deleted one. A pure rename or a mode change counts, with no changed
  lines. Each file is checked once, in diff order.
- **What the check gets.** A `ChangedFile`: the path, the bytes at the
  head, the lines the pull request adds or rewrites, as
  `changedLineNumbers(in:)` gives them, and the lines that follow what it
  deletes, as `lineNumbersAfterDeletions(in:)` gives them (step C9, below).
- **Skipped, in the report and the log.** A symbolic link or a
  submodule, which has no contents to check, and a file over `limit:`
  (1 MiB by default). Git gives no mode for a link or a submodule it
  only renames, so a rename without one is skipped too when the head
  has no regular file there. Each skip is a finding at the file, a
  warning unless `reportingSkipsAs:` names another kind (step C8, below),
  and a line in the log, as
  `JSON: skipped big.json, 2097152 bytes, over the limit of 1048576`.
- **Failed, never skipped.** A file the diff lists at the head that the
  head doesn't have, or has as something other than the regular file
  the diff says it is. Also
  a name that isn't UTF-8: `GitChanges`' lists decode it lossily, so
  `caf<E9>.swift` reads as `caf\u{FFFD}.swift`, which may be another
  file. Its failure names it in git's quoting, `caf\351.swift`.
- **Read in batches.** `LocalRepository` has a batch read beside the
  single one. A reader that doesn't give its own reads each path in
  turn; the git reader runs the same two git processes for a batch as
  for one file, and one more `ls-tree` for each further 64 KiB of paths,
  and on macOS for each further 5,000 paths.
  A batch holds up to 64 MiB of files at `limit:` per file, 64 files at
  the default, which the git reader holds twice while it parses them, so
  memory stays bounded, at about twice that, however many files match.
- **Errors.** What the check throws is the rule's failure, as for any
  rule, and the files after it aren't checked; so is a malformed
  pattern.
- **A log of its own.** A check that takes `{ file, log in }` also
  writes to the run's log, as `Rule(_:check:)`'s does: what it didn't
  check in a file, and why. The closure's parameters pick the overload,
  so `{ file in }` and `{ $0 }` work as before. It came on top of C7,
  from Fable's review of C5, so that S4's `Rule.swiftSource` can write
  "skipped, it doesn't parse" (2026-11-18).

The repository's own `Dangerfile/` checks that its JSON files parse
this way.

**Skips as findings (step C8 of the steward-lang-swift plan,
2026-11-18).** A file `Rule.changedFiles` doesn't check was a line in
the log alone, which a reviewer reading the comment never sees: a
licence rule that skipped a 2 MiB file passed it without a word. Each
skip is now a finding too, of the kind the rule asks for after
`limit:`:

```swift
Rule.changedFiles("Licence header", in: "Sources/**", limit: 64 << 10, reportingSkipsAs: .message) { file in
    …
}
```

- **A warning by default,** at the file, as
  "Rule “JSON” skipped `Fixtures/big.json`, 2097152 bytes, over the
  limit of 1048576. Raising the rule's `limit:` has it checked; a file
  the rule should never check belongs in its `excluding:` pattern." The
  text names the rule, escaped, which the summary's table doesn't, the
  file and the reason. Only a file over the limit gets the first half of
  that last sentence: no setting reads a link or a submodule. A name
  that isn't UTF-8 is given in git's quoting, at no location.
- **A file the check passes over itself is the check's to report,**
  with a finding too, as the overload with a log shows: a line in the
  log is one a reviewer never sees, and the pull request may write the
  marker that skips it. `Finding.skipped` (step C10, below) says it in
  the rule's words.
- **No silent kind.** `.message` is the quietest. A file the rule
  should never check, such as a vendored folder, belongs in
  `excluding:`, which leaves it out on purpose: no finding, no line.
- **Failures stay failures.** A file the head doesn't have as the diff
  says, and a name that isn't UTF-8 on a regular file, fail whatever
  the skips' kind.
- **The log keeps its line** for each skip, beside the finding.
- **In diff order.** Skips and the check's findings come in the order
  of the diff's files, as the files are checked.

**A check's own skips (step C10 of the steward-lang-swift plan,
2026-11-18).** S4's `Rule.swiftSource` skips files of its own, those
with syntax errors, and would otherwise copy C8's sentence, and the two
would drift. `Finding.skipped` gives that sentence, at the file, of the
kind asked for, a warning by default; `Rule.changedFiles` builds its own
skips' text in the same place:

```swift
Rule.changedFiles("Licence header", in: "Sources/**/*.swift") { file, log in
    guard !file.contents.starts(with: Array("// Generated".utf8)) else {
        log.write("Licence header: skipped \(file.path), a generated file")
        return [.skipped(file.path, "a generated file", by: "Licence header", as: .message)]
    }
    …
}
```

- **The same finding.** For a link, a submodule, or a link the diff
  renames, the factory's finding equals the rule's, for each kind. The
  wording for a file over the limit and a name that isn't UTF-8, at no
  location, stay the rule's alone.
- **The reason is Markdown, as written,** after a comma, so an
  appositive reads best: "a generated file", "with syntax errors". Text
  from the pull request in it goes through `Markdown.escaped` first; the
  rule's name is escaped and the path is a code span, as in C8.
- **No log line.** A factory with a side effect would surprise; a check
  that logs its skips, as the rule does, writes the line itself.

**A rule's log (step C5 of the steward-lang-swift plan, 2026-11-18).**
A rule says what it read and what it skipped in the run's log, which
the summary has no room for, through a second initializer whose check
gets the log beside the context (the plan's D9, option A):

```swift
Rule("Snapshots") { context, log in
    let images = context.git.modifiedFiles.filter { $0.hasSuffix(".png") }
    images.forEach { log.write("Snapshots: not comparing \($0)") }
    return images.isEmpty ? [] : [.message("Check the \(images.count) changed snapshots.")]
}
```

- **Only lines.** `Log` is public with one method, `write(_:)`. The
  run's annotations, its groups and its own lines stay the runner's: a
  rule's lines land inside the run's "Rules" group, before the line
  counting the rule's findings, and GitHub doesn't nest groups.
- **Escaped as the run's own lines are.** A line may quote the pull
  request: in CI, text that could pass for a workflow command is
  wrapped in `::stop-commands::`, and a dry run escapes control
  characters.
- **`Context` is untouched,** so `==` still compares everything a rule
  sees. `evaluate`, which tests call, gives the check a log that writes
  nothing; `Dangerfile.run(on:)` in StewardTesting returns the run's
  log.
- `Rule.changedFiles` and the built-in diagnostics rule write their
  lines this way, and a per-file check can too, through `changedFiles`'
  overload whose check gets `(ChangedFile, Log)`.

## 2. The context (S2)

`Context` is everything a rule may look at, gathered once before the
first rule runs and then immutable:

```swift
public struct Context: Sendable, Equatable {
    public var pullRequest: PullRequest   // PullRequestHosting's model
    public var git: GitChanges            // the pull request's changes, base...head
    public var run: Run                   // where Steward runs, and on which trees
    public var localRepository: any LocalRepository // the clone: files, line maps; == skips it

    public func contents(                 // a file at the head or the merge base
        ofFileAt path: String,
        at side: Side = .head,            // .head or .mergeBase
        limit: Int = FileContents.defaultLimit
    ) async throws -> FileContents
}

public protocol LocalRepository: Sendable {
    func contents(ofFileAt path: String, in commit: String, limit: Int) async throws -> FileContents
    func contents(ofFilesAt paths: [String], in commit: String, limit: Int) async throws -> [FileContents]
    // Step C7: the diagnostics rule's `builtAt:` commits, without running git itself.
    func commit(named name: String) async throws -> String?
    func lineMap(from built: String, to head: String, attributesFrom mergeBase: String) async throws -> LineMap
}                                         // defaults: single reads in turn; no commits; only the identity map

public enum FileContents: Sendable, Hashable {
    case bytes([UInt8])                   // what `git show <commit>:<path>` prints
    case noSuchFile                       // missing, or a path no file can have
    case notRegularFile                   // a symbolic link, a submodule, a directory
    case tooLarge(size: Int)              // over the limit, and not read
    public static let defaultLimit: Int   // 1 MiB
}

public struct GitChanges: Sendable {
    public var diff: Diff                 // GitDiffKit's full model
    public var commits: [Commit]          // base..head, oldest first
    public var mergeBase: String          // commit SHAs
    public var head: String

    public var createdFiles: [String] { get }
    public var modifiedFiles: [String] { get }
    public var deletedFiles: [String] { get }
    public var renamedFiles: [Rename] { get }   // from, to
    public func file(at path: String) -> DiffFile?
    public var changedLineNumbers: ChangedLineNumbers { get }   // the head's added lines, by path
    public func changedLineNumbers(in path: String) -> LineRangeSet
    public var lineNumbersAfterDeletions: ChangedLineNumbers { get }   // the head line after each deleted run
    public func lineNumbersAfterDeletions(in path: String) -> LineRangeSet
}

extension LineRangeSet {                  // GitDiffKit's merged ranges
    public func overlaps(_ lineRange: ClosedRange<Int>) -> Bool
}

public struct Commit: Sendable, Hashable {
    public var sha: String
    public var parents: [String]
    public var author: Signature          // name, email, date
    public var committer: Signature
    public var subject: String
    public var body: String
}

public struct Run: Sendable {
    public var mode: Mode                 // .actions, or .dryRun outside Actions
    public var workspace: String          // the checkout's root
    public var builtCommit: String        // the tree build logs refer to (section 3)
    public var lineMap: LineMap           // built-tree lines to head lines (section 3)
    public var apiURL: URL                // GITHUB_API_URL, for GitHub Enterprise
    public var serverURL: URL             // GITHUB_SERVER_URL, for links
}

public struct Location: Sendable, Hashable, Codable {
    public var path: String               // repository-relative, `/`-separated
    public var line: Int?                 // 1-based, head side
    public init(path: String, line: Int? = nil)
}
```

Where each part comes from (step 4.2):

- **`pullRequest`** from the event payload at `GITHUB_EVENT_PATH`, through
  the mapping `GitHubHost` already uses for `pulls/get`
  ([`EventPayloadTests`](github-api.md#tests) decodes real payloads). No
  API call, so a rule can't burn rate limit or fail on the network just
  by reading the title. The payload is a snapshot from when the event
  fired: labels added since then aren't in it. v1 accepts `pull_request`
  events only (`opened`, `synchronize`, `reopened`, plus `edited` and
  `ready_for_review` if the workflow lists them, for title and body rules
  and for draft rules; and `stacked`, which runs as `synchronize`) and
  refuses any other event or activity type with a clear message. That
  includes `pull_request_target`, which runs in the context of the
  default branch, so its checkout isn't the pull request at all.
  **Decided 2026-10-26 (question 12):** `ready_for_review` joins the
  list; `labeled` and the other activity types stay refused until
  someone needs them. **Decided 2026-12-22:** `stacked`, which GitHub
  sends when a pull request joins a stack, joins the list and runs as
  `synchronize` does ("Yes, accept stacked"), after a pull request that
  joined one failed its Steward step with the refusal.
- **`git`** from the local checkout: `git diff` from the merge base to
  the head commit, parsed by the library's full-model entry point (64 MiB
  line cap), and `git log` over the same range. Both run once, eagerly;
  memory grows with the pull request's diff, which is fine at pull
  request sizes. Damage reports are logged to standard error, and shown
  in the summary only as the diagnostics rule's failure for a diff that
  may be missing changed lines. Steward pins every git option that
  changes the output's shape rather than trusting the user's
  configuration:
  `--no-color --no-ext-diff --no-textconv --no-relative
  --src-prefix=a/ --dst-prefix=b/ -M`, so `diff.noprefix`,
  `color.ui=always`, or an external diff tool can't break parsing.
  Attributes come from the merge base's `.gitattributes`, not the
  checkout's (`--attr-source`, which needs git 2.41 or later), and not
  from the user's or the system's attributes file: a pull request could
  mark its own files `-diff`, and git would show none of their lines. The
  log is read with NUL-separated `--format` fields, so any subject parses.
- **`localRepository`**, through git (Phase 6, step C1).
  `git ls-tree` gives each path's mode, object, and size at the commit.
  Paths reach it through `xargs -0`, on standard input, because macOS's
  `Process` rewrites its arguments to their canonical decomposition
  (`é` into `e` and an accent, the Greek question mark into `;`), which
  no git setting undoes. They're taken literally (`a*.swift` is that
  file, not a pattern) and matched byte for byte, so `./a`, `dir/`, and a
  name's other Unicode spelling name nothing. A symbolic link, a
  submodule, or a directory is reported by its mode and never followed,
  and a file over the limit by its size, before anything is read.
  `git cat-file --batch`, fed object IDs only, then reads the rest: two
  git processes for most reads, however many files (another `ls-tree`
  per 64 KiB of paths, and on macOS per 5,000 paths, as many as its
  `xargs` gives a command), with no textconv, filters, or line-ending
  conversion. A blob the repository lacks, as a partial clone can, or a
  tree that names one path twice, fails the read rather than answer
  wrongly. The head is the
  pull request's head, not the merge commit the run checked out (section
  3), and the merge base is `git.mergeBase`, not the base branch's tip.
  A name that isn't UTF-8 can't be spelled as a `String`, so it's out of
  reach. The limit, 1 MiB unless a rule passes another, keeps one huge
  file from filling memory.
- **`run`** from the environment: `GITHUB_ACTIONS`, `GITHUB_WORKSPACE`,
  and `GITHUB_SHA` (the commit the workflow checked out, which for
  `pull_request` is the merge commit; see section 3). `GITHUB_API_URL` and
  `GITHUB_SERVER_URL` point the host and the summary's links at GitHub
  Enterprise without configuration. **Decided 2026-10-26 (question 11):**
  `Run` carries the line map and both URLs, as step 4.2 built it.

The file lists follow the diff model: `createdFiles` are `.added`,
`deletedFiles` `.deleted`, `renamedFiles` `.renamed` (old and new path),
and `modifiedFiles` everything else that exists on both sides, including
renamed files under their new path, which matches what a reviewer sees
as "changed" in the Files tab. Steward passes `-M` but not `-C`, so a
copy shows up as a created file. Binary and mode-only changes are listed
like any other.

**Changed lines** are the head's lines the pull request adds: git writes
a rewritten line as a deletion and an addition, so the additions cover
both, and a deletion alone leaves no line at the head. `changedLineNumbers` is
what GitDiffKit's `ChangedLineNumbers(diff:)` reads from the same diff, and the
diagnostics rule matches against it; `changedLineNumbers(in:)` reads one
file's alone, as merged ranges, and `overlaps(_:)` asks whether a range
of lines, such as a declaration's, shares a line with them:

```swift
let header = 1...3
let touchesHeader = context.git.changedLineNumbers(in: "Package.swift").overlaps(header)

let changed = context.git.changedLineNumbers
let touched = context.git.modifiedFiles.filter { changed.files[$0]?.overlaps(header) ?? false }
```

Both are computed on each call: `changedLineNumbers` from every line of the
diff, and `changedLineNumbers(in:)` by decoding every file's path to find
one. For a few paths, ask `changedLineNumbers(in:)`; for each file in turn,
read `changedLineNumbers` once, as the second example does, since asking
`changedLineNumbers(in:)` for each is quadratic in the diff's files.

`overlaps(_:)` extends GitDiffKit's type from `Steward`; were GitDiffKit
to gain the method, `Steward`'s would go in the same release. **Added
in step C3 (2026-11-18)** of the steward-lang-swift plan.

**Lines after deletions (step C9 of the steward-lang-swift plan,
2026-11-18).** A deletion leaves no line at the head, so a function
that only lost a line has no changed line, and a rule that asks whether
a declaration changed would pass it by. `lineNumbersAfterDeletions` gives,
for each run of deleted lines, the head line that now stands where the
run was, or one past the file's last line when the run was its end;
`lineNumbersAfterDeletions(in:)` gives one file's, and `ChangedFile` carries
its own:

```swift
let declaration = 12...30
let changed = file.changedLineNumbers.overlaps(declaration) || file.lineNumbersAfterDeletions.overlaps(declaration)
```

- **The line after, not both neighbours.** The test above is then true
  for a deletion inside the declaration and for any deletion directly
  above its first line, and false for one directly below its last:
  deleting a function doesn't mark the one before it. A rewritten line
  counts in both sets.
- **Any deletion above, not only an attribute.** A deleted attribute on
  a line of its own marks the declaration below it, and so does a
  deleted blank line or a whole function deleted there: only the base's
  text tells them apart, and the rule has the head's. That is the known
  false positive.
- **One past the end is in no range.** A run that was the file's end
  gives the line after its last, which no scope of the file spans, so a
  scope that runs to the end (top-level code, say) counts that line as
  its own, or a file that only lost its last lines reads as unchanged.
  An emptied file gives line 1, which it doesn't have.
- **`changedLineNumbers` keeps its meaning,** and so does the diagnostics
  rule: a diagnostic on a line that follows a deletion isn't on a
  changed line.
- **A deleted file gives nothing,** having no head path; nor does a
  created file, a pure rename, or a binary file.
- **Checked against git.** On this project's merged pull requests and
  on two ranges of public repositories, each hunk of
  `git diff --unified=0` that deletes lines gives `newStart + 1` when it
  adds none and `newStart` when it adds some. Steward reads its diff
  with context, and git trims the end two files share only without
  context, so it can place, split or join a run differently among
  repeated lines at `-U0`: two of redis's files, and the commits
  swift-steward#68 pinned. A frequent line, a blank one or a lone
  brace, can be kept in one diff and deleted and added back in the
  other. There the test reads the answer off the context diff's own
  alignment, by a rule `-U0`'s hunks confirm on every file, and checks
  that the two diffs make the same change: by each line's text, what one
  deletes less what it adds is what the other's does, as both are the
  base less the head.

**Paths are `String`s in the conveniences, bytes in `diff`.** Rules
compare paths with literals (`contains("CHANGELOG.md")`), and findings,
links, and the JSON report all need text, so the lists decode
`DiffPath`'s bytes with its lossy `string`, which the library documents.
A rule that must tell two Latin-1 names apart uses `diff` and its
`DiffPath`s. Making the lists `[DiffPath]` was weighed; it's exact, but
every rule would convert, and two paths that decode to the same string
are rare enough to document instead. **Decided 2026-10-26 (question 9):**
`String` in the conveniences and `Location`, `DiffPath` in `diff`.

**Locally** (the dry run, 4.3), the git half works as in CI: the head
is `HEAD`, and the base is `--base <ref>` (default: the remote's default
branch). The pull request half has no source, because there is no event
payload. With `--pull-request <n>` and a token, Steward reads the real
pull request through `pulls/get`. Without them, for example before the
pull request exists, something has to stand in for `context.pullRequest`:

| Option | `context.pullRequest` in a dry run without `--pull-request` | Cost |
|---|---|---|
| **A. Placeholder** | Built from the head commit: its subject as the title, its body as the description, the git user as the author, number 0, no labels, sizes from the local diff. The printed summary says it's a placeholder, and a rule can check `context.run.mode` | A rule about labels or the description may report findings locally that the real pull request wouldn't get |
| B. Optional | `PullRequest?`, `nil` in a dry run | Every rule that reads it has to unwrap it, although it's never `nil` in CI |
| C. Required | The dry run refuses to start | Local runs need the network, a token, and an already-open pull request |

**Decided (A),** as recommended (question 6, answered 2026-10-26), so
rules stay simple and a dry run works on a branch nobody has pushed yet.

Alternatives weighed:

- **Lazy git data** (run `git log` only when a rule asks): saves
  milliseconds, but makes reading a property fallible and async. Eager
  is simpler, and the diff is needed by the built-in rule anyway.
- **Reading pull request data through the API** every run: fresher labels,
  but one more request, one more failure mode, and a token for reading.
  A rule that needs live data can wait for a later version that exposes
  the host to rules; v1 doesn't.
- **A `danger.github` namespace** mirroring danger-swift (`context.github
  .pullRequest`): GitHub is the only host in v1 but sits behind the seam,
  and `PullRequest` is host-neutral, so the context says `pullRequest`.
  Host-specific extras, if they come, go in a `github` property then.
- **Reading the working tree's files**: the checkout in a `pull_request`
  run is the merge commit, not the head (section 3), so a rule that reads
  `Package.swift` from disk sees the merged file. v1 left file reading
  to Foundation, with the caveat in the quickstart (4.7). Since step C1,
  `context.contents(ofFileAt:at:)` reads either side's file through git,
  behind a protocol that a test replaces; the working tree remains the
  place for files the run writes, such as build logs.

## 3. Which tree line numbers refer to (S3)

Two trees are in play in every `pull_request` run:

- **The pull request view.** GitHub's Files changed tab shows the
  three-dot diff `base...head`: from the merge base of the two branches
  to the head commit. Its new-side line numbers are the head commit's,
  and so are the `#L` anchors of a blob link at the head SHA.
- **The merge commit.** `actions/checkout` checks out `GITHUB_SHA`, the
  test merge GitHub keeps at `refs/pull/N/merge`, whose parents are the
  base branch's tip and the head. Whatever the workflow builds and lints
  is that tree, so build logs carry its line numbers.

The two agree on a file unless the base branch changed that file *above*
the pull request's edits after the branch was cut. Then every line below
the base's change shifts in the merge tree. The repositories' own history
shows how it plays out. Of the merged pull requests in both repositories,
six merged after their base had moved, and two of those touched a file
the base had also changed (`AGENTS.md`, swift-steward#20 and
git-diff-parser#2); both times the base's edit sat below the pull
request's, so the numbers agreed. Replaying the same two library pull
requests in the other order shows the shift. Had git-diff-parser#2 (three
lines added near the top of `AGENTS.md`, two more lower down) landed
before git-diff-parser#1:

| | Hunk for `AGENTS.md` | The added line `**Doc comments on public API; …**` |
|---|---|---|
| Pull request view, `ce8bbbf...b81007f` | `@@ -91,3 +91,8 @@` | line 91 |
| Merge tree CI would build (`git merge-tree` of `ce6e916` and `b81007f`) | `@@ -96,3 +96,8 @@` | line 96 |

A linter run in that job would report line 96; the reviewer sees the line
as 91, and a link to `blob/b81007f/AGENTS.md#L96` would land five lines
off. [Checks](#checks) has the commands.

`danger.git` has to match what the reviewer sees, so `context.git` is the
pull request view: `git diff` from `merge-base(base.sha, head.sha)` to
`head.sha`, both SHAs from the event payload. Because it's three-dot, the
base moving again after the event doesn't change it. The open part is the
diagnostics.

| Option | `context.git` | Diagnostics matched in | Links point at |
|---|---|---|---|
| **A. Head coordinates, logs translated** | `base...head` | head coordinates, after mapping each log line from the built tree to the head | `blob/<head>` |
| B. Merge coordinates throughout | `base-tip...merge`, as `pr.yml`'s `filter` step did until 4.9 | merge coordinates | `blob/<merge>`, which GitHub recomputes and replaces on every push to either branch |
| C. Build the head instead | `base...head` | head coordinates; nothing to map | `blob/<head>` |
| D. Two diffs | `base...head` | merge coordinates against `base-tip...merge`, findings mapped to the head afterwards | `blob/<head>` |

**Decided (A),** as recommended (question 3, answered 2026-10-26).
Everything a rule or a reader sees is in head coordinates, and the one tree that differs, the built one, is mapped once,
at the edge:

- `Run.builtCommit` names the commit the logs came from: `GITHUB_SHA` by
  default, or the head itself, or whatever a log source declares
  (`.xcodebuild("build.log", builtAt: sha)`) when the build ran in
  another job with another checkout. **Decided 2026-10-26 (question
  13):** a workflow that checks out `head.sha` has no merge commit, so
  when the checkout lacks `GITHUB_SHA` and `HEAD` is the pull request's
  head commit, the built commit is the head, and the map is the
  identity. With `HEAD` anywhere else, or unborn, Steward can't tell
  which tree the logs came from, so it fails, saying that neither the
  merge commit nor the head is checked out. A checkout that has
  `GITHUB_SHA` keeps it as the built commit whatever `HEAD` is: the
  fallback is only for a missing one.
- When the built commit is the head, the mapping is the identity and
  nothing runs. Otherwise Steward runs `git diff -U0 -M <head> <built>`
  over the whole tree, keeps the files whose head-side path the pull
  request touched, and turns their hunks into a monotonic map from
  built-tree lines to head lines: a line outside every hunk shifts by the
  hunks above it; a line inside one, one that the base changed or the
  merge rewrote, has no head counterpart. A path the base renamed maps
  back through the rename. The diff can't be limited to the pull
  request's paths with a pathspec: git detects renames only among the
  paths a pathspec selects, so a file the base renamed would show up as
  deleted, and every diagnostic in it would be dropped.
- The built-in rule (4.5) maps each diagnostic, drops the ones with no
  head counterpart (they can't be on the pull request's changes, which
  exist in the head), and matches the rest against `context.git` with
  `DiagnosticMatcher`. Dropped diagnostics are counted in the log. A
  build log's errors that aren't on changed lines are one more failure,
  without a location (question 74).

  As built, a `DiagnosticSource` is `.xcodebuild`, `.swiftLint`,
  `.swiftFormat`, or `.sonar`, each with a path and an optional
  `builtAt:`: a struct with static factories, so kinds and options can
  be added without breaking a `switch` (decided 2026-10-27, question
  26). `.swiftLint` reads the default `xcode` reporter, as
  `steward filter --tool swiftlint` does; a parser for SwiftLint's JSON
  reporter is a later addition (question 27). A relative path starts
  from the workspace (question 28). Log paths resolve against the pull
  request's paths and the built paths the map knows. A path naming a
  file in the checkout, its symbolic links followed and each `..` taken
  as the system takes it, is that file, so a diagnostic in an untouched
  `Other/Foo.swift` never lands on a changed `Foo.swift`, and one
  through a link and `..` lands on the file the compiler read. Any other
  path resolves as `filter --repo-root <workspace>` resolves it, to
  every known path it ends with (question 32): read lexically first,
  and with `..` also as written, so a file named by what follows the
  last `..` is a candidate; the workspace is tried as given and with its
  symbolic links resolved. A changed file whose path
  a log can't name so as to be read back is a failure, unless every
  source is a Sonar report. Before the lexical reading, a path naming a
  file in the checkout is read as the system reads it, its symbolic
  links followed (question 106), so a diagnostic through an untouched
  link lands on its target's changed lines.
  Where a file's changed lines aren't known, the rule keeps every
  diagnostic in it (question 106): a file the pull request adds, one git
  shows as binary for what it holds, one the line map can't map, and a
  path through a link the pull request adds or changes. The log counts,
  besides the matched and the dropped, the diagnostics elsewhere in
  files with changed lines.
  A diagnostic at or above `failingOn:` is a failure, as one fails
  `filter --fail-on`; below it, a warning is a warning and a note a
  message. The default, `.error`, fails on errors alone, and `.warning`
  is what a workflow that gates on warnings wants (question 29). There's
  no cap on findings (question 30). The log says, for each report, how
  many diagnostics it held, matched, and dropped. An unreadable report,
  a missing `builtAt:` commit or a malformed SonarQube report produces
  one failure. The rule continues with the other reports (question 31).
  A diff that may be missing changed lines, where the diff parser found
  a hunk cut short or left out a file, is one failure too, since a
  diagnostic on a lost line would match nothing.
- **Line maps through the reader (step C7 of the steward-lang-swift
  plan, 2026-11-18, its D10 option B).** The rule resolves a `builtAt:`
  commit and reads its line map through `context.localRepository`, not
  by running git in `run.workspace`, so no rule runs git itself, and a
  fixture context tests the configuration:
  `FakeLocalRepository(_:lineMaps:)` holds maps that `LineMap(diff:)`
  reads from the head-to-built diff at `-U0`, as the git reader's are.
  A diff with context reads too, a context line ending a run of changes
  as a `-U0` hunk's edge does, but git trims the end two files share
  only without context, so with it git can align a repeated line, such
  as a blank one, elsewhere (Codex, 2026-11-18). The git reader resolves names with `git rev-parse` and reads a
  map as `Run.lineMap` is read; a reader that gives neither knows no
  commit, so such a source is the rule's failure.

  D10 asked for the seam "under a wider name": step C1's
  `RepositoryFiles`, `Context.files` and `FakeRepositoryFiles`, never
  released, are now `LocalRepository`, `Context.localRepository` and
  `FakeLocalRepository`, and the git reader is `GitRepository`. Bare
  "repository" already means the hosted `owner/name` in the public API
  (`PullRequest.Branch.repository`, `Report.repository`), and "local"
  says why `commit(named:)` can answer nil: this clone lacks the commit.

Why not the others: B makes the summary disagree with the Files changed
tab, and its links rot as soon as the merge ref moves. B is also what
`pr.yml` did until 4.9 replaced its `filter` step with Steward (question
56): the step diffed `origin/<base>...HEAD` on the merge commit, and the
check runs it annotated sit on the head commit (this repository's
`pull_request` runs report the head SHA), so in the shifted case its
annotations probably landed on the wrong lines; GitHub doesn't document
how it places them. Steward's annotations (section 6) give head lines,
and GitHub shows them there: on #38's run, a build warning on line 113
of the merge commit, in a file whose base had moved, is on line 112 of
the head, and that's where Files changed showed it. C is consistent
and free, and Steward supports it (it's the identity case), but the
build then stops testing what will actually merge, and the build job is
the user's to configure, not Steward's. D gives the same answers as A with two diffs and two
coordinate systems to keep straight.

Constraints this puts on the workflow:

- **History.** The mapping and the merge base need the head, the base
  tip, their merge base, and the built commit in the local repository.
  `actions/checkout`'s default depth of 1 has only the merge commit. The
  quickstart's workflow without the Action says `fetch-depth: 0`. The
  composite Action (4.8) fetches the whole history of the base and head
  commits when the checkout is shallow, and nothing on a full clone:
  fetching just enough, back to the merge base, was weighed and dropped
  as more code than the time it saves is worth (steward-action's
  decision 6, section 8). The history has to reach the merge base on
  every path: a shallow cut the base reaches above a commit the pull
  request's commits start from can move shared history into
  `base..head`, so Steward refuses a clone with one. For a branch that
  merged the base, that means back past the branch's fork point, not
  only the last merge.
- **One merge base.** Branches that merged each other can have several
  (`git merge-base --all`), and each can give a different diff: one
  blames the pull request for a file the base changed, another doesn't.
  Git's order is no reason to pick one, so Steward refuses more than one,
  in Actions and in a dry run, as the README's CI recipe for
  `steward filter` does. The remedy is the same for all three: merge the
  latest base branch into the pull request's branch, which makes the
  base's tip the only merge base. A shallow clone is checked for its cuts
  first, since a cut can hide that one merge base is another's ancestor.
- **Conflicts.** A pull request with conflicts has no test merge commit,
  so there's no merge tree to map from; GitHub doesn't run `pull_request`
  workflows for it then (see [Checks](#checks)).
- **Deleted files.** A finding on a deleted file has a path but no head
  line; the summary shows the path without a link.
- **Ownership.** In a container job the checkout belongs to the runner's
  user, not the container's, and git refuses to read it ("dubious
  ownership"). **Decided 2026-10-26 (question 14):** Steward doesn't
  trust the directory itself, because that's git's safety check to keep.
  It fails with git's error and names the fix to run before it,
  `git config --global --add safe.directory "$GITHUB_WORKSPACE"`. The
  Action (4.8) sets it for the workspace, and the quickstart (4.7) and
  the docs (4.10) cover workflows without the Action.

## 4. The report (S4)

Evaluating rules and posting their results are separate stages joined by
one value:

```swift
/// What one run of a Dangerfile found, ready to render or to hand to a
/// later, privileged job.
public struct Report: Sendable, Hashable, Codable {
    public var schemaVersion: Int     // 1; bumped on any breaking change
    public var repository: String     // owner/name of the base repository
    public var pullRequestNumber: Int // "pull_request" in JSON
    public var headCommit: String     // the SHA the findings describe
    public var findings: [Finding]    // rule order, then the order each rule returned them
    public var generator: String      // e.g. "Steward 0.1.0", for the log

    public var hasFailures: Bool { get }
}
```

**Decided 2026-10-26 (question 18):** `generator` is `Steward <version>`,
the version `steward --version` prints. Both read one constant,
`Release.version` in the package's internal `StewardVersion` target, so a
release still bumps the version in one place.

The JSON keys are a wire contract, so they're fixed with `CodingKeys`
rather than taken from property names: `schema_version`, `repository`,
`pull_request`, `head_commit`, `findings`, `generator`, and in a finding
`kind`, `text`, `location` (`path`, `line`), `rule`, and
`review_comment`, written only when it's true (section 9), so a report
without opt-ins is byte for byte what it was before, and a missing key
reads as false; it needed no new `schema_version`. Snake case
matches the GitHub payloads the same workflows read. The encoder sorts
keys, so one report always encodes to the same bytes. Decoding fails on
an unknown `kind` or a newer `schema_version` rather than guessing.

In v1 the stages run in one process: rules → `Report` → summary text →
`PullRequestHost`, and `--report <path>` also writes the report to a
file. The point of the seam is the fork flow in the backlog. A fork's
`pull_request` run gets a read-only token, so it can't post. The standard
answer is a second workflow on `workflow_run`, which runs from the
default branch with a write token after the first one completes, and can
download its artifacts:

1. The unprivileged `pull_request` job evaluates the rules, writes
   `report.json`, uploads it as an artifact, and exits with the findings'
   status. It needs no token and posts nothing.
2. The privileged `workflow_run` job downloads the artifact, renders the
   summary, and posts it. It never checks out or runs the pull request's
   code (actions/checkout v7 refuses to check out fork code under
   `workflow_run` by default anyway).

GitHub's documentation says to treat such artifacts as untrusted, and the
report is exactly that: a fork's author controls every byte. So the
design commits to these rules now, while the format is new:

- **The report is data, not presentation.** It carries findings, not
  rendered Markdown, so the privileged side owns the format, the marker,
  the size limit, and escaping. A pre-rendered comment in the artifact was
  weighed: simpler, but the trusted job would post attacker-chosen text
  verbatim, and the evaluating and posting sides could never differ in
  version.
- **Where to post never comes from the report.** The poster finds the
  pull request from the trusted `workflow_run` payload: the triggering
  run's head repository and head SHA, looked up through the API, because
  the payload's own `pull_requests` list can be empty for runs from forks
  (actions/runner#3444). It accepts exactly one open pull request whose
  head is that SHA in that repository, refuses a missing or ambiguous
  match, and refuses a report whose `repository` or `head_commit`
  disagrees. Otherwise a fork could aim the bot at any pull request.
- **Size and content are bounded on the trusted side**: a cap on the
  number of findings and on each text before rendering, and the summary's
  own size limit (section 5).

`pull_request_target` was the other way to get a write token for forks.
It runs with secrets in the base repository's context, GitHub warns
against running the pull request's code in it, and GitHub has announced a
default policy that blocks it in public repositories (evaluation now,
enforcement from 2026-12-02), so it isn't a path to build on.

*Trade-off:* a versioned, public JSON format is one more contract to keep
stable. It stays small (six fields and a finding), and `schema_version`
lets the two sides of a fork flow refuse each other clearly when they
drift.

## 5. The summary comment (S5)

### Finding it: the marker

Step 3.5 settled the mechanism: the summary is the comment whose first
line is exactly the run's marker line, `<!-- steward-summary -->`
without an id (below), an HTML comment GitHub doesn't render.
`GitHubHost` adds the line when posting and strips it when reading, so
the renderer never sees it. Two choices are left:

- **Whose comments count.** Steward passes `summaryAuthor`, so a comment
  only counts if the token's own account wrote it: `github-actions[bot]`
  by default, and `--summary-author <login>` for a PAT or a GitHub App
  token (the login compared ignoring case). **Decided 2026-10-27
  (question 22):** the Action (4.8) exposes the option as an input.
  danger-js has no such filter: any comment containing its `DangerID` marker and
  "Generated by" is fair game for it to overwrite or delete.
- **One summary or several.** danger-js keys its marker
  (`DangerID: danger-id-<id>;`, `--id` to change it) so several Danger
  runs on one pull request keep separate comments. **Decided 2026-10-26
  (question 7): not in v1**, with the keyed form
  `<!-- steward-summary:<id> -->` reserved. **Reversed 2026-12-09
  (question 114):** a run's `--id <id>` keys its marker with that form,
  so several jobs, workflows or matrix entries on one pull request each
  keep a summary comment and review comments of their own, and the
  summary's headline starts with the id, as code. Without an id the
  marker stays `<!-- steward-summary -->`, so pull requests posted to
  before keep their comments, and nothing migrates. Matching stays an
  exact compare of the first line: `ios` never matches `ios-2`, and a
  run with an id never touches the plain marker's comments, nor the
  reverse. An id is 1 to 64 ASCII letters, digits, `.`, `_` and `-`,
  none of which can end the HTML comment; any other is a bad option,
  and the run exits with 2. Runs without ids still find the same
  summary and overwrite each other's, as the quickstart says.

When `summaryComments(onPullRequest:)` returns more than one (two runs
raced to create one), the runner updates the oldest and deletes the rest,
as danger-js does. It updates first, so a run that fails part-way still
leaves the current summary; a duplicate it couldn't delete is collapsed
by the next run. A duplicate that's already gone, deleted by another
run for the same commit, is no failure, and the outcome counts only the
duplicates this run deleted: `deleteSummaryComment(_:)` returns whether
it deleted the comment. If the oldest was deleted since it was listed
(`notFound`), the runner posts a new one instead. Comments are listed a
hundred a page, through every page.

### What it says

Failures, warnings, and messages each get a table, in that order and only
when non-empty, then the `markdown` findings as they are, then a footer:

```markdown
**2 failures, 1 warning** on 4c95447

| | Failures |
|---|---|
| :no_entry_sign: | Write Legacy.m in Swift.<br>[`Sources/Legacy.m`](https://github.com/o/r/blob/4c95447…/Sources/Legacy.m) |
| :no_entry_sign: | Unused variable 'count'.<br>[`Sources/Counter.swift:12`](https://github.com/o/r/blob/4c95447…/Sources/Counter.swift#L12) |

| | Warnings |
|---|---|
| :warning: | Add a CHANGELOG entry. |

<sub>Steward 0.1.0 · [workflow run](https://github.com/o/r/actions/runs/123) · 4c95447</sub>
```

A run with an id, `--id ios`, starts the headline with it:
`` `ios`: **2 failures, 1 warning** on 4c95447 `` (question 114).

- **The layout and icons follow danger-js** (`:no_entry_sign:`,
  `:warning:`, `:book:`), so a team migrating from danger-swift
  recognizes the comment. Within a table, findings keep rule order.
- **Locations link to the head commit**: `blob/<head SHA>/<path>#L<n>` on
  `GITHUB_SERVER_URL`, with each path segment percent-encoded, which
  section 3 makes correct. Deleted files show their path without a link.
- **Table cells can't hold block Markdown**, so the renderer turns line
  breaks into `<br>` and escapes `|`. A rule that needs a list, a code
  block, or its own table returns a `markdown` finding instead.
- **Finding text is Markdown by contract**, and rules may mention people
  on purpose. Text from tools is plain text, so the built-in rule escapes
  it (Markdown punctuation, `@` so a compiler message can't ping
  anyone, and the `#` or `GH-` before an issue number, so it can't
  cross-reference an issue: decided 2026-10-27, question 34) before it
  becomes a finding, and puts it on one line, a space for each line
  break, so that in a review comment a log's line breaks can't start a
  heading or a list (2026-12-07). Bare URLs stay links. Rules have the same escaping
  for text they take from the pull request, such as a file name:
  `Markdown.escaped(_:)`, and `Markdown.codeSpan(_:)` to show it as code
  (decided 2026-11-12, question 85).
- **The headline counts everything**, even when the body is cut short.
  `markdown` findings count as notes:
  `**1 failure, 2 warnings, 1 message, 1 note**` (decided 2026-10-26,
  question 17).

### Size

GitHub rejects a comment body over its limit with a 422 (`rejected`).
The limit isn't documented: the API's own error says "maximum is 65536
characters", and community measurements suggest a byte limit four times
that underneath. Steward budgets **65,536 UTF-8 bytes** for the whole
body, marker included. No reading of "characters" counts more of them
than there are bytes, so that budget is safe whatever the real unit is.
Over budget, the renderer cuts from the end (markdown first, then
messages, warnings, and failures, last rows first), truncates any single
text that alone exceeds the budget, and ends with "…and 312 more
findings", pointing at where all of them are. A truncated text is shown
as code, so whatever it opens, a code block or an HTML tag, can't
swallow the rest of the comment. For the same reason, the cut falls
after a `markdown` finding only when neither it nor one before it has a
code fence or HTML, which GitHub keeps open past a blank line until a
later one closes it: the ones from the first that has either go
together. The budget is
`PullRequestHost.maximumSummarySize`, which `GitHubHost` sets to what's
left of 65,536 bytes once the marker line is added; it's public, so
another host can state its own limit (decided 2026-10-27, question 23).
The rendering also
goes to `$GITHUB_STEP_SUMMARY`, cut the same way to what's left of 1 MiB
once earlier steps' summaries are counted: GitHub drops a larger step
summary entirely instead of truncating it. When nothing fits there, the
job summary is left out with a warning. The complete list is always in
the log, and in the report when the run writes one with `--report`, as
the Action does, uploading it as an artifact. So the comment's note
points at the job summary when everything fit there, else at the report
artifact when there is one, else at the log, and the job summary's
note at the artifact or the log. **Decided 2026-10-26 (question 21):**
the budget came with the sticky comment in step 4.4.

### When there's nothing to report

| Option | Existing summary | No summary yet |
|---|---|---|
| **A. All clear** | updated to "No findings on `<sha>`", with the footer | nothing posted |
| B. Delete (danger-js's default) | deleted | nothing posted |
| C. Always post | updated | "No findings" posted on every clean pull request |

**Decided (A),** as recommended (question 5, answered 2026-10-26).
Reviewers who saw the failures find the resolution where they saw them,
and GitHub's edit history keeps the old findings; a deleted comment just
vanishes, which reads like a glitch. A clean pull request never gets a
comment, so A adds no noise.

### Stale runs

A run for an older commit can finish after a run for a newer one and
overwrite its summary. The Action's documentation sets a `concurrency`
group per pull request with `cancel-in-progress: true`, and just before
writing, the runner re-reads the pull request (`pulls/get`, one request)
and skips posting when its head is no longer `headCommit`: a newer run
will post. The skip is logged, not an error. The re-read comes after the
summary is found and before the first write, so a clean run with
nothing to post doesn't spend the request, and again before a write's
retry, a duplicate's deletion included, since a newer run may have
posted during the pause: when the oldest summary was deleted meanwhile,
the duplicate is the newer run's summary. A run that finds its head
moved then stops, leaving the rest to the newer run. A run for the same
commit can do the same, which the head can't show, so a duplicate's
deletion also lists the summary comments again before its retry: when
the one this run kept is gone, it deletes no more.

Without that `concurrency` group, concurrent runs on one pull request
with the same id, or both without one, are unsupported, even for the
same commit: GitHub's comment API has no locking and no
compare-and-set, so the sticky comment isn't race-free. The checks
above cover a run whose head moved and one run's own retries; they
can't order two runs against each other, and two runs posting at once
can leave a duplicate, or no summary until the next run posts. That's
why the Action's documentation (4.8) sets the group. Runs with
different ids (question 114) never find each other's summary, so their
summaries may be posted at once, as a matrix's entries post them;
section 9 says what hasn't been tried for their reviews.

## 6. Running, exit codes, and posting failures (S6)

### The run

`Dangerfile`'s default `main()` is the whole runner (4.3):

1. **Mode.** `GITHUB_ACTIONS=true` means a CI run; anything else is a
   dry run, which never posts, whatever the flags say.
2. **Context** (section 2) and the line map (section 3). An unsupported
   event, a missing payload, or a git failure ends the run here.
3. **Rules** (section 1), into a `Report` (section 4); `--report <path>`
   writes it out. The log and the report tell rules apart by name, so
   when rules share one, a warning before them lists each shared name
   with how many rules have it (swift-steward#52, questions 99–103).
4. **Render** the summary (section 5): to the log and appended to
   `$GITHUB_STEP_SUMMARY` in CI (a summary that can't be written only
   warns), to standard output in a dry run, escaped as the log is
   (below).
5. **Post** through `PullRequestHost`, unless this is a dry run or the
   pull request comes from a fork (v1 checks `PullRequest.isFromFork`
   first, says why it won't post in a `::notice title=Steward::` annotation, and
   carries on, so fork contributors still get a check status and the job
   summary; decided 2026-10-26, question 10, and the notice 2026-10-27,
   question 25). Posting needs
   `GITHUB_TOKEN`; a step without it warns and sends no request. After
   the summary comment come the review comments the findings ask for
   (section 9).
6. **Annotate**, in CI only: each finding with a location becomes a
   workflow command at its path and head line, titled `Steward`, so it
   shows on that line in Files changed. A failure is an `::error`, a
   warning a `::warning`, and a message a `::notice`. A location
   without a line annotates the whole file, which the check run lists
   but Files changed doesn't show. Findings without a location, and
   `markdown` ones, are in the summary only. A finding whose review
   comment is on the pull request after the run gets none (section 9,
   2026-12-07). Annotations need no token, so a fork's pull request,
   which skips posting, gets them too. The text is plain: an annotation
   shows Markdown as written, so the escapes a finding's text carries
   (section 5's backslashes and zero-width spaces) are taken out, and
   code spans and other Markdown stay as written. The text and the
   path are then escaped as workflow commands require, a property's
   value more strictly than the message, so no finding can end its
   command, start another, or add a property. GitHub shows only a
   step's first 10 errors, 10 warnings, and 10 notices (a composite
   action's steps, such as steward-action's, count as one), so Steward
   annotates last, after its own warnings about posting; the summary
   comment and the job summary keep every finding (5.0; decided
   2026-10-28, questions 64–68, as built).
7. **Exit.**

Options are a handful of hand-parsed flags (`--base`, `--pull-request`,
`--report`, `--fail-on-post-error`, `--summary-author`, `--id`,
`--help`) and environment variables
(`GITHUB_TOKEN` and the variables Actions sets), because `Steward` is a
library and AGENTS.md keeps swift-argument-parser in the CLI target. A CI
run ignores the dry run's `--base` and `--pull-request`, with a warning:
there, the event names the pull request. The log goes to standard error,
grouped with `::group::` in Actions; text that could pass for a workflow
command, such as a finding's, is logged with commands paused
(`::stop-commands::`). A dry run, whose output can still land in a log,
writes its log and summary as a terminal should show them: control
characters other than line breaks and tabs as Swift escapes (`\u{1B}`),
`##[` as `#\u{23}[`, and a `::` that starts a line as `\u{3A}:`
(question 86). The library's damage reports go there too; damage that
may have lost changed lines, such as an abandoned file (`.error`) or a
hunk cut short, becomes a `::warning::` annotation, since the rules then
saw an incomplete diff.

A dry run takes its repository, which the summary's links and
`--pull-request` need, from `GITHUB_REPOSITORY`, or else from the `origin`
remote when it's on `GITHUB_SERVER_URL`'s host, in any form git takes
(`https://`, `ssh://`, or scp-style `git@host:o/r`). Without either, the
summary shows paths without links, and `--pull-request` exits 2, asking
for the repository. An SSH host alias (`github-work:o/r`, from
`~/.ssh/config`) doesn't name the server's host, so it isn't recognized;
setting `GITHUB_REPOSITORY=o/r` covers it. Decided 2026-10-26, question
19.

### Exit codes

| Code | Meaning |
|---|---|
| 0 | No `failure` findings. Posting succeeded, was skipped, or failed without `--fail-on-post-error` |
| 1 | At least one `failure` finding, including a rule that threw |
| 2 | Steward couldn't do its job: an unknown option, a context that couldn't be built, a `--report` that couldn't be written, a cancelled run, or posting that failed with `--fail-on-post-error` |

Exit code 2 wins over 1, since a broken run says nothing reliable about
the pull request. A dry run exits the same way, so it works as a local
pre-push check.

### When posting fails

Posting can fail for reasons that say nothing about the pull request:

| `PullRequestHostError.Kind` | Typical cause | What Steward does |
|---|---|---|
| `forbidden` | The workflow lacks `pull-requests: write`; or a Dependabot pull request, which is a same-repository branch but gets a read-only token (documented) | Warns with the fix: grant `pull-requests: write` (enough for issue comments on pull requests, per the REST docs), or skip Dependabot |
| `unauthorized` | No token, or a wrong one. A missing token is caught before any request | Warns |
| `rateLimited`, `serverError`, `network` | GitHub is busy or down; `GITHUB_TOKEN` has 1,000 requests an hour per repository | Retries once, then warns. It waits as long as GitHub asks (`retry-after`, or the primary limit's reset, which the error carries as its public `retryAfter`; decided 2026-10-27, question 24), or else a minute for a rate limit and 2 seconds for the rest; a wait over a minute isn't worth the job's time, so it warns at once, saying how long GitHub asked for |
| `notFound` on update | Someone deleted the summary since it was listed | Not a failure: creates a new one |
| `rejected` | Too long despite the budget, or GitHub's spam check | Warns |
| `malformedResponse`, `unexpectedStatus` | GitHub answered something the client doesn't understand | Warns |

"Warns" means a `::warning title=Steward::` annotation on the run that
names the error; the job summary and the report artifact, written before
posting, still hold the findings. The question is the exit code.

| Option | A posting failure… |
|---|---|
| **A. Findings decide; opt-in strictness** | never changes the exit code, unless the workflow passes `--fail-on-post-error` (an Action input) |
| B. Always fails the job | exits 2 |
| C. Fails on configuration errors only | exits 2 for `forbidden`/`unauthorized`, warns for the rest |

**Decided (A),** as recommended (question 4, answered 2026-10-26). The
check's status should answer "is this pull request acceptable?", not "was GitHub reachable?". A failing pull
request stays red without the comment, because its failures set exit 1
on their own, and its findings are in the job summary. A passing one
shouldn't turn red because of an outage, or on every Dependabot pull
request, which is what C would do: Dependabot's `forbidden` looks exactly
like a missing permission. The cost is that a missing permission goes
unnoticed except through the warning annotation on every run, so the
quickstart's workflow sets `permissions:` explicitly (new repositories
default the token to read-only), and teams that want it loud set the
flag.

## 7. From danger-swift (S7)

danger-swift 3.23.1 (the latest release, 2026-10-18) evaluates the
Dangerfile, writes its results as JSON, and hands them to danger-js,
which needs Node and does all the posting. Steward replaces both halves.
The table maps every call a Dangerfile commonly makes, read from
danger-swift's source at that tag; the
[migration guide](migrating-from-danger-swift.md) (4.10) grew out of it.
`context` is the rule closure's parameter.

| danger-swift | Steward v1 | Notes |
|---|---|---|
| `let danger = Danger()` | `@main struct Checks: Dangerfile`, and each rule's `context` | No global; the runner builds the context once |
| `warn("…")`, `danger.warn("…")` | `[.warning("…")]` returned from a rule | Same for `fail` → `.failure`, `message` → `.message`, `markdown` → `.markdown` |
| `warn(message:file:line:)` (and `fail`, `message`, `markdown`) | `.warning("…", at: Location(path: file, line: line))` | A link in the summary and, in CI, an annotation on its line in Files changed, but for `markdown` (section 6), or a review comment there in its place when the finding or its rule opts in and the comment is posted (section 9) |
| `suggestion(code:file:line:)` | – | A review comment carries a finding's text, not a suggested change (backlog) |
| `danger.fails`, `.warnings`, `.messages`, `.markdowns` | – | A rule never sees other rules' findings; tests inspect what a rule returns (`StewardTesting`, 4.6) |
| `danger.git.modifiedFiles`, `.createdFiles`, `.deletedFiles` | `context.git.modifiedFiles`, `.createdFiles`, `.deletedFiles` | `[String]` in both; plus `renamedFiles` (section 2) |
| `danger.git.commits` | `context.git.commits` | Local `git log`; `subject` and `body` instead of `message`; `sha` isn't optional |
| `danger.utils.diff(forFile:sourceBranch:)` | `context.git.file(at:)` | A `DiffFile` from the full model, parsed once, against the pull request's merge base, instead of one `git diff` per call |
| `danger.utils.readFile(_:)`, `.lines(for:inFile:)` | Foundation | The working tree is the merge commit in a `pull_request` run (section 2) |
| `danger.utils.exec(_:arguments:)`, `.spawn(_:arguments:)` | Foundation's `Process` | Rules are `async throws`, so a failing tool can throw |
| `danger.utils.environment.NAME` | `ProcessInfo.processInfo.environment["NAME"]` | |
| `danger.github.pullRequest.title`, `.body`, `.number`, `.htmlUrl` | `context.pullRequest.title`, `.body`, `.number`, `.webURL` | `body` is `""` rather than `nil` when empty |
| `.pullRequest.user.login` | `context.pullRequest.author` | |
| `.pullRequest.additions`, `.deletions`, `.changedFiles`, `.commitCount` | `.additions`, `.deletions`, `.changedFiles`, `.commits` | Non-optional |
| `.pullRequest.draft`, `.state`, `.isMerged` | `.isDraft`, `.state` (`.open`, `.closed`, `.merged`) | |
| `.pullRequest.base.ref`, `.sha`, `.repo` (and `head`) | `.base.name`, `.commit`, `.repository` (and `head`) | `repository` is `owner/name` |
| `danger.github.issue.labels` | `context.pullRequest.labels` | Names only |
| `danger.github.commits` | `context.git.commits` | From git, not the API |
| `danger.github.reviews`, `.requestedReviewers` | – | Would need the API from rules; not in v1 |
| `danger.github.api` (OctoKit) | – | The host isn't exposed to rules in v1 |
| `danger.gitLab`, `.bitbucketCloud`, `.bitbucketServer` | – | GitHub only, behind the seam (backlog) |
| `SwiftLint.lint(inline: true, …)` | `Rule.diagnosticsOnChangedLines(in: [.swiftLint("swiftlint.log")])` | Reads a report the workflow already produced instead of running SwiftLint, and keeps only changed lines (4.5); also xcodebuild, SwiftFormat, Sonar. `strict: true`, which makes every violation an error, is `failingOn: .warning` |
| `// fileImport: Other.swift` | Another file in the `Dangerfile` target | It's an ordinary package |
| `import X // package: <url>`, or a `DangerDeps` library product | `dependencies:` in `Dangerfile/Package.swift` | |
| `danger-swift ci` | The composite Action (4.8), which runs `swift run` in `Dangerfile/` | |
| `danger-swift local` | `swift run` in `Dangerfile/` outside Actions: a dry run (`--base`, `--pull-request`) | |
| `danger-swift pr <url>` | – | Remote dry run is in the backlog |
| `danger-swift edit` | Open `Dangerfile/Package.swift` in Xcode | |
| `DANGER_GITHUB_API_TOKEN` | `GITHUB_TOKEN` | danger-js reads either |

The deliberate departures, in one place: no global `danger` and no
global result lists; findings returned, not reported; paths in
`Location` rather than `file:`/`line:` arguments; pull request data from
the event, not the API; no API access from rules. They follow from the
plan's decisions (value types, no globals, one summary comment) rather
than from taste, and the migration guide says so.

## 8. Packaging, rule tests, and the Action (S8)

### Products

swift-steward gains two library products:

- **`Steward`**: `Rule`, `Finding`, `Location`, `Context` and its parts,
  `Report`, the `Dangerfile` protocol and its runner, the summary
  renderer, and the built-in diagnostics rule. It depends on `GitDiffKit`
  (the full model, so library 0.2.0 and macOS 26), `BuildLogKit`,
  `DiffDiagnostics`, `PullRequestHosting`, and `GitHubAPI`. Generated
  types stay out of its public API, as they do out of the seam's.
  **Decided 2026-10-26 (question 16):** it re-exports `GitDiffKit` and
  `PullRequestHosting` with `@_exported import`, so a Dangerfile needs
  only `import Steward`. Under `MemberImportVisibility`, a member such as
  `context.pullRequest.title` is visible only in a file that imports its
  module, Swift has no supported way to re-export one, and
  `PullRequestHosting` isn't a product, so a Dangerfile couldn't import it
  itself.
- **`StewardTesting`** (built in 4.6; [rule-tests.md](rule-tests.md)
  says how to use it): builds a `Context` from fixtures (a diff
  as text, which the full model parses exactly as in a real run; a
  `PullRequest` with defaults for every field; commits) and a fake
  `PullRequestHost` that records what the runner would post. A rule the
  tests need by name is a static property (`static let changelog =
  Rule("Changelog") { … }`, listed in `rules` as `changelog`), and the
  test target reaches it with `@testable import Dangerfile`. A rule test
  is then one call:

  ```swift
  @Test("a pull request without a changelog entry gets a warning")
  func missingChangelog() async throws {
      let context = try Context.fixture(diff: """
          diff --git a/Sources/App.swift b/Sources/App.swift
          …
          """)
      let findings = try await Checks.changelog.evaluate(context)
      #expect(findings == [.warning("Add a CHANGELOG entry.")])
  }
  ```

**Decided 2026-10-26 (question 15):** both products arrive in step 4.6,
together; until then, `Steward` is a target the end-to-end tests' fixture
Dangerfile builds against.

**Decided 2026-10-27 (questions 36–44), as built:**
`FakePullRequestHost` is an actor (36); `StewardTesting` re-exports
`Steward` (37); a damaged fixture diff throws `Context.FixtureError`
(38); a fixture context without a pull request gets one sized from the
diff, and one given is used as it is (39); the fixture values are
fixed (40); a fixture run returns a `RunOutcome` whose exit status is
an `Int32` (41) and keeps a real dry run's footer (42); the fake host
injects no failures (43); and `StewardTesting` reaches the runner
through `package` hooks (44).

A user's `Dangerfile/` is an ordinary package: an executable target that
depends on `Steward`, a test target that depends on `StewardTesting`, and
any other dependencies the rules need. It lives beside the user's own
package, not inside it, so it never joins the app's build graph, and
`swift test --package-path Dangerfile` runs the rule tests. The template
(4.7), `Templates/Dangerfile`, ships exactly that, and the
[quickstart](quickstart.md) says how to copy it and run it.

**Decided 2026-10-27 (questions 45–51), as built:** the template stays
at `Templates/Dangerfile` and is copied with one `curl | tar` line (45);
it depends on `branch: "main"` until a release ships `Steward` (46); CI
builds and tests it against the pull request's own code, in two jobs
that aren't required checks (47); it has three example rules (48) and
the diagnostics rule commented out (49); and the quickstart leads with
the Action's workflow (50) and keys the raw workflow's cache on
`swift --version` too (51; the cache was dropped on 2026-12-05).

### The Action (decision 3, decided 2026-10-26)

The composite Action (4.8,
[marosoaie/steward-action](https://github.com/marosoaie/steward-action))
is glue: use the runner's Swift, or install one with swiftly on a Linux
runner that has none, trust the workspace for git, fetch the history
section 3 needs, build the Dangerfile and run it with `swift run`, and
upload the report. Until v0.2.1 (2026-12-06) it restored a cache of the
Dangerfile's `.build` first; it now builds from scratch on every run.
Its design decisions, with the alternatives weighed, are in its
[docs/decisions.md](https://github.com/marosoaie/steward-action/blob/main/docs/decisions.md).
It needs `contents: read` and `pull-requests: write`, and
`pull-requests: write` is the only permission that lets the token
comment on a pull request. The REST docs list `issues: write` as enough
for issue comments too, but on a pull request it isn't: with it alone,
creating a comment failed with 403, "Resource not accessible by
integration", in steward-action#1's CI, while `pull-requests: write`
alone created, updated, and deleted one (see [Checks](#checks)). Where
it lives was plan decision 3:

| | A. `action.yml` at swift-steward's root | B. A separate `marosoaie/steward-action` |
|---|---|---|
| Usage | `uses: marosoaie/swift-steward@v1` | `uses: marosoaie/steward-action@v1` |
| Major tag | A moving `v1` beside the package's semver tags. SwiftPM ignores a bare `v1` (checked; see [Checks](#checks)), but swift-steward already has `v1.0.0`–`v1.0.2` and `v2.0.0`, so `@v1` would name neither | The Action's own `v1`, moved on each release as GitHub recommends, meaning only "these inputs" |
| Marketplace | Not listable: GitHub asks that a listed repository hold only the action's metadata, code, and the files it needs | Listable |
| Versions | One release covers both | Independent. The Action doesn't pin Steward anyway; each Dangerfile's `Package.resolved` does |
| Upkeep | One repository | One more repository, with its own ruleset and a CI job that runs the Action against a fixture Dangerfile |

**Decided (B),** as recommended (question 8, answered 2026-10-26). The
tag clash alone decides it: a moving `v1` in
a repository whose `v1.0.x` tags mean something else would confuse
everyone, and keeping the Action's major in step with the package's means
a breaking change to a Swift API forces a new Action major for unchanged
inputs. A Marketplace listing helps the launch (5.3). The SwiftPM check
still constrains swift-steward's own tags: a two-part tag such as `v1.1`
is read as version 1.1.0, so the package must never get a moving minor
tag. Since the version reset (question 69), the Action's first release
is `v0.1.0`, and its moving `v1` waits for 1.0.

## 9. Review comments (step 5.4)

Without review comments, the summary comment and the annotations show
the findings, but nobody can reply to an annotation, and GitHub shows
only ten of each kind per step. A Dangerfile can also have a finding
posted as a review comment on its line in Files changed, where people
reply to it and resolve it. It's opt-in, and the summary doesn't change.
A finding whose review comment is on the pull request after the run,
posted, edited or left as it was, gets no annotation, since the comment
shows it on that line already; every other finding keeps its annotation
(questions 109–113).

### Opting in

A rule opts in all of its findings, a group all of its rules' findings,
and a finding itself:

```swift
static var rules: [Rule] {
    // Each of the rule's findings, whatever it returns:
    Rule.diagnosticsOnChangedLines(in: [.swiftLint("swiftlint.log")])
        .postingReviewComments()
    // Each finding of each rule in the group:
    Rule.group(whenChangesMatch: "Sources/**") {
        Rule.diagnosticsOnChangedLines(in: [.xcodebuild("build.log")])
    }
    .postingReviewComments()
    Rule("Licence header") { context in
        context.git.createdFiles.filter { $0.hasSuffix(".swift") }.map { path in
            // This finding only:
            .warning("Start with the licence header.", at: Location(path: path, line: 1))
                .postingReviewComment()
        }
    }
}
```

`Finding.postingReviewComment()` and `Rule.postingReviewComments()`
return a copy that asks, and `[Rule]`'s `postingReviewComments()` the
rules, each asking; `postsReviewComment` and `postsReviewComments`
read and set the same thing, and `Finding`'s initializer takes
`postsReviewComment:`, defaulting to false. All but that label are
declared in `Finding+ReviewComment.swift`.

- **Any single finding** can ask, whatever its kind, a `markdown` one
  included, since a review comment renders Markdown (question 111).
- **A finding gets one when it or its rule asks.** A finding can't
  decline inside a rule that asks (question 111): a rule that wants only some of its
  findings on their lines opts in those findings instead of itself.
- **The rule's opt-in is resolved when it's evaluated**: `evaluate`
  returns findings that ask, so a rule's test compares findings with
  `==` as before, and the runner and the report only ever look at
  findings. It's stored apart from the check, so setting `evaluate`,
  or putting the rule in a group, keeps it, and an error the rule
  throws becomes a failure that asks too (without a line, it gets no
  comment).
- **It works on any rule**, so a Dangerfile opts in a rule from another
  package without that package changing.

### What a run posts

Only a CI run posts, after the summary comment (section 5), with the
same host and the same rules: not in a dry run, not on a fork's pull
request, and not when the summary comment failed, which its warning
already explains, or found the head moved on. A run with no findings
and no summary comment doesn't look for review comments either, which
spares a request on every clean pull request: such a pull request never
had any, unless someone deleted the summary comment (below).

- **Where.** A finding gets a comment when it asks and its location has
  a line that the pull request adds or rewrites
  (`context.git.changedLineNumbers`, in the head's line numbers,
  section 3). GitHub refuses a whole review when one comment's line
  isn't in its diff, so findings elsewhere, and context lines the diff
  happens to show, stay in the summary and the annotations.
- **What.** The icon of the finding's table in the summary, then its
  text: `:warning: Add a CHANGELOG entry.`; a `markdown` finding's text
  alone. A text longer than the summary's budget
  (`maximumSummarySize`) is left out, not cut: it's in the summary. A
  finding with no text, or only whitespace, gets none: its comment
  would say nothing.
- **How many.** At most 25: first the findings that keep or edit one
  of Steward's comments, paired as below, so a new finding never takes
  the comment of one that's still there, even on its line, then the
  others in the report's order. The rest stay in the summary and the
  annotations, but for one identical in path, line, kind and text to a
  finding within them: that finding's comment says what it says, so it
  has no annotation. The log says how many findings that asked got
  none, and why: no text, not at a changed line, too long, or past 25.
- **Kept in step.** The run lists Steward's review comments, by the
  same marker and `--summary-author` as the summary comment
  ([docs/github-api.md](github-api.md) has the host's side), and pairs
  them with the comments it wants. One with the same path, line and
  text stays as it is. One at the same place with other text is edited;
  if it was deleted since it was listed, it's posted again. The rest
  are posted in one review of the head commit (`event: COMMENT`), so
  people get one notification. When GitHub refuses it for a line or a
  file its diff doesn't show, as it does a whole review for one
  (below), each file's go in a review of their own, a second apart and
  one notification each, so only the files with such a line go without
  (question 112); the log names each file refused, a lone one too, with
  its count of comments. Any other refusal isn't retried that way, and
  stops the files left when it comes for one file's review; the warning
  then gives that refusal. The comments left over are deleted: those
  of findings that are fixed or have gone, those GitHub no longer
  shows on a line after a push (`line` is null), and duplicates. A
  finding that's still there gets its comment again, at its new line.
- **Order and stale runs.** As for the summary: the pull request is
  re-read just before the first write, and nothing is written when its
  head moved on, nor more when the check before a retry, or before a
  file's own review, finds it so. Edits go
  first and deletions last, so a run stopped part way leaves no finding
  without the comment it had. A review GitHub refuses (HTTP 422), even
  one file's, doesn't stop the deletions, once the head is checked
  again; any other failure does. The deletions take away the comments
  at places no finding wants, so a finding that moved to another line
  then loses its old comment without getting the new one. A run with
  nothing to change only lists the comments, and the changed lines are
  read only when a finding asks.
- **Failures.** Each request is retried once, as the summary's are
  (section 6). A review whose response was lost can be posted twice;
  the next run deletes the duplicates. A failure is a
  `::warning title=Steward::Couldn't post the review comments: …`
  ("Couldn't finish posting the review comments" once some were
  posted or edited),
  and, like the summary's, changes the exit code only with
  `--fail-on-post-error`. A run whose findings ask for none only clears
  up after earlier runs: its log has no group for review comments, it
  logs only what it deleted, a failure as a plain line, and, as any
  run does, a pause before a retry and a head that moved on, and a
  Dangerfile that never opts in neither warns nor fails on review
  comments. It still lists them, with the same retry, since that's how
  the comments of a removed opt-in go: a rate-limited listing can pause
  such a run too, up to the 60 seconds Steward waits. The fork notice
  names review comments only when a finding asks.
- **Replies.** Deleting a comment that people replied to keeps their
  replies: GitHub makes the first reply the start of the thread, on the
  same line, and Steward never touches comments that aren't its own
  (checked on 2026-12-07, see [Checks](#checks)).

Limits:

- As for the summary comment: one marker per run's id, so several
  Dangerfiles on one pull request without ids of their own would delete
  each other's review comments; and a token whose account isn't
  `--summary-author` never finds its own comments, so each run would
  post them again. A run
  warns when GitHub says someone other than `--summary-author` posted
  the summary comment it created, naming the account to set, and then
  posts, edits and deletes no review comments; under
  `--fail-on-post-error` that's a failure to post (2026-12-07). A
  summary comment it updates was found as `--summary-author`'s, whatever
  the token's account, as after a change of token, so then it warns only
  when GitHub says someone else posted its review.
- The text is compared exactly, so any change to it, an icon included,
  is an edit. GitHub returns a comment's text as it was sent, line
  breaks and trailing spaces included, so an unchanged one stays.
- An edit keeps the comment's thread: its replies, and whether someone
  resolved it. A different finding that later takes the line of a
  resolved comment is written into that resolved thread, which Files
  changed shows collapsed, and it has no annotation, so it shows in the
  summary only (question 113).
- Steward's changed lines can hold lines that GitHub's diff may not
  show, such as those of a text file git takes for binary, which
  Steward diffs again as text (question 106). A finding on such a line
  makes GitHub refuse the whole review, so until that finding goes,
  each run with new comments posts them one review per file, and warns
  that the file with the line got none of its new ones, and why. Such
  findings still count toward the 25, and nothing takes their places:
  when they fill them, findings elsewhere get none either. With
  `--fail-on-post-error`, each such run exits with 2 until the finding
  goes.
- Once one finding opted in, even one that can never get one, such as
  the failure without a location of an opted-in rule that threw, the
  run's review-comment failures become warnings: a failed listing then
  warns, or, with `--fail-on-post-error`, fails the run.
- When someone deletes the summary comment and the findings are then
  fixed, the review comments stay until a run has findings again, which
  posts a summary and clears them.
- As for the summary (section 5), runs with the same id, or both
  without one, that overlap on one pull request, without the Action's
  `concurrency` group, can each find none of the other's comments and
  both post them: a second review and notification, whose duplicates
  the next run deletes. Runs one after another don't, since Steward
  never reads GitHub through a cache. Runs with different ids never
  touch each other's comments, but each posts its review as the same
  account, and two at once haven't been tried: if GitHub refuses one,
  that run warns, or fails under `--fail-on-post-error`, and posts
  those comments on its next run.
- The cap of 25 is a run's, so it's per id: several jobs with ids can
  leave 25 each.

The report carries the opt-in as each finding's `review_comment`
(section 4), so a later fork flow (section 4) posts from the report:
there a fork chooses it, as it chooses every byte of the report, and
the trusted side's checks above, changed lines and the cap, bound it.

## What the later steps take from this

| Step | Builds on |
|---|---|
| 4.2 Context | Section 2 (sources, event types, pinned git options) and section 3 (merge base, built commit, the line map, the history it needs) |
| 4.3 Runner and DSL | Section 1 (`Rule`, `Finding`, `Dangerfile`, the builder, thrown errors) and section 6 (stages, flags, exit codes, the dry run) |
| 4.4 Sticky comment | Section 5 (marker and author, duplicates, format, size, the clean case, stale runs) and section 6 (posting failures) |
| 4.5 Built-in rule | Section 3 (mapping log lines to the head, dropping unmapped ones) and section 5 (escaping tool output) |
| 4.6 `StewardTesting` | Section 8 (fixtures, the fake host) and section 1 (rules as values) |
| 4.7 Template and quickstart | Section 8 (the package's layout), section 2 (the merge-tree caveat, `edited` and `ready_for_review` events), section 6 (`permissions:`), section 5 (several Dangerfiles per pull request are unsupported, until question 114), section 3 (`safe.directory` in container jobs without the Action) |
| 4.8 Action | Section 8 (decision 3: a separate `steward-action` repository), section 3 (fetching history, `safe.directory` for the workspace), section 5 (the `concurrency` group) |
| 4.9 Dogfood | Section 3 (`pr.yml`'s `filter` step worked in merge coordinates; `failingOn: .warning` replaces its gate on warnings, question 29) |
| 4.10 Docs | Section 7 (the mapping table, the start of the migration guide), section 5 (several Dangerfiles per pull request are unsupported, until question 114), and section 3 (`safe.directory` in container jobs without the Action) |
| Backlog: fork pull requests | Section 4 (the report and the rules for an untrusted one) |

## Answered questions

The maintainer answered all ten on 2026-10-26, the four that step 4.2
raised in swift-steward#27 (numbered on from 11) the same day, and the
seven that step 4.3 raised in swift-steward#28 (numbered on from 15) that
day too, the four that step 4.4 raised in swift-steward#29 (numbered
on from 22) on 2026-10-27, the ten that step 4.5 raised in
swift-steward#30 (numbered on from 26) the same day, the nine that
step 4.6 raised in swift-steward#31 (numbered on from 35) that day too,
the seven that step 4.7 raised in swift-steward#32 (numbered on from
44) that day as well, the nine that step 4.9 raised in
swift-steward#36 (numbered on from 51) on 2026-10-28, the two that
step 4.10 raised in swift-steward#37 (62 and 63) the same day, and the
five that step 5.0 raised in swift-steward#38 (64–68) that day too, and
the fifteen of step 5.1's API review (R1–R15, numbered on from 70) on
2026-11-08, the two that step 5.1's hardening raised (85 and 86)
on 2026-11-12, and the eight that swift-steward#48's rule groups raised
(87–94) on 2026-11-13. The sections refer to them by number, and each
section above already reflects its answer. From 95 on, as the maintainer
asked on 2026-11-13, questions are decided without waiting for an
answer: each recommendation was checked independently by Fable 5.2
(`claude-fable-5-2`), and the pull request that raised it lists both
views, for the maintainer to overturn in review. Step 5.4's four
(109–112) the maintainer answered on 2026-12-07, and 113 follows a
remark of theirs that day. They approved 114 on 2026-12-09.

1. **Rule shape (S1). Answered 2026-10-26: pure closures** ("pure
   closures"). Rules are pure `(Context) async throws -> [Finding]`
   closures composed with a result builder, not an `inout` report.
2. **Broken rules and order (S1). Answered 2026-10-26: yes to both**
   ("yes and yes"). A rule that throws becomes a failure of that rule
   while the others still run, and rules run one at a time in
   declaration order.
3. **Line numbers (S3). Answered 2026-10-26: head coordinates** ("head
   indeed"). Everything is in head coordinates, and build-log lines are
   mapped from the built tree (the merge commit by default) before
   matching.
4. **Posting failures (S6). Answered 2026-10-26: findings decide**
   ("leave it to the findings by default"). A failed post leaves the exit
   code to the findings and warns; `--fail-on-post-error` opts into
   failing the job.
5. **Nothing to report (S5). Answered 2026-10-26: all clear** ("all
   clear"). An existing summary is updated to "all clear"; a clean pull
   request without one gets none.
6. **Pull request data in a local dry run (S2). Answered 2026-10-26:
   the placeholder** ("A, the placeholder built from the head commit").
   With `--pull-request <n>` and a token, a dry run reads the real pull
   request through `pulls/get`. Without them, `context.pullRequest` is
   built from the head commit (subject as title, body as description,
   git user as author, no labels, sizes from the local diff), and the
   printed summary says it's a placeholder.
7. **Several Dangerfiles per pull request (S5). Answered 2026-10-26:
   not in v1, and documented as unsupported** ("not in v1, but make a
   note of it that it's unsupported, in the docs"). One marker per pull
   request; the keyed syntax stays reserved, and the quickstart (4.7) and
   the docs (4.10) say that several Dangerfiles per pull request are
   unsupported. Reversed on 2026-12-09 by question 114.
8. **Where the Action lives (S8, plan decision 3). Answered 2026-10-26:
   a separate repository** ("separate repo indeed"), `steward-action`,
   with its own moving `v1` tag.
9. **Paths in the DSL (S2). Answered 2026-10-26: `String`, as
   recommended** ("recommended option"). The file lists and `Location`
   use `String`, decoded lossily from the model's `DiffPath` bytes;
   rules that must be exact use `DiffPath` in `diff`.
10. **Fork pull requests in v1 (S6). Answered 2026-10-26: evaluate and
    skip posting** ("evaluate and skip posting"). The rules run, posting
    is skipped with a notice, and the exit code follows the findings,
    until the fork flow (S4) lands.
11. **`Run`'s extra fields (S2). Answered 2026-10-26: keep them** ("as
    you recommended", for all four of #27's questions). `Run` carries
    `lineMap`, `apiURL`, and `serverURL` beside the three fields this
    document first sketched.
12. **Activity types (S2). Answered 2026-10-26: add `ready_for_review`.**
    It joins `opened`, `synchronize`, `reopened`, and `edited`; `labeled`
    and the others stay refused until someone needs them.
13. **A checkout without the merge commit (S3). Answered 2026-10-26: fall
    back to `HEAD`, only when it's the head.** When the checkout lacks
    `GITHUB_SHA` and `HEAD` is the pull request's head commit, the head is
    the built commit and the line map is the identity. Otherwise the
    context fails with `missingCommit(.built)`, whose message says that
    neither the merge commit nor the head is checked out.
14. **Container jobs (S3). Answered 2026-10-26: Steward doesn't set
    `safe.directory`.** It's a git safety check. The `gitFailed` error
    names the fix,
    `git config --global --add safe.directory "$GITHUB_WORKSPACE"`; the
    Action (4.8) sets it for the workspace, and the quickstart (4.7) and
    the docs (4.10) cover workflows without the Action. `pr.yml`'s Linux
    job keeps setting it.
15. **When `Steward` becomes a product (S8). Answered 2026-10-26: in 4.6,
    with `StewardTesting`** ("as you recommended", for all seven of #28's
    questions). Step 4.3 adds no product.
16. **Re-exports (S8). Answered 2026-10-26: yes.** `Steward` re-exports
    `GitDiffKit` and `PullRequestHosting` with `@_exported import`, so a
    Dangerfile needs only `import Steward`, with `MemberImportVisibility`
    on or off. Under that feature there's no supported alternative, and
    `PullRequestHosting` isn't a product.
17. **Markdown findings in the headline (S5). Answered 2026-10-26: notes,
    as they are.** The headline counts them as notes:
    `**1 failure, 2 warnings, 1 message, 1 note**`.
18. **The generator's version (S4). Answered 2026-10-26: `Steward
    <version>`.** `Report.generator` names the release `steward --version`
    prints. Both read `Release.version` in the internal `StewardVersion`
    target, so a release still bumps one constant, which AGENTS.md's
    release note names.
19. **Dry-run repository discovery (S6). Answered 2026-10-26: as it is.**
    `GITHUB_REPOSITORY`, or else an `origin` remote on
    `GITHUB_SERVER_URL`'s host. An SSH host alias isn't recognized, and
    setting `GITHUB_REPOSITORY` covers it, as section 6 and the dry run's
    declaration say.
20. **A location for `markdown` (S1, S7). Answered 2026-10-26: accepted.**
    `markdown(_:at:)` takes a location like the other three factories, as
    section 7's mapping of danger-swift's `markdown(message:file:line:)` needs.
21. **The size budget (S5). Answered 2026-10-26: step 4.4's.** The
    65,536-byte cut comes with the sticky comment; until then, the job
    summary isn't cut. (Step 4.4 built both cuts.)
22. **The summary's author (S5). Answered 2026-10-27: `--summary-author
    <login>`** ("ok, go with the recommendations", for all four of #29's
    questions). Only comments by that account count as the summary; the
    default is `github-actions[bot]`, the login is compared ignoring case,
    and the Action (4.8) exposes it as an input for a PAT or a GitHub App
    token.
23. **The comment's budget (S5). Answered 2026-10-27: public API.**
    `PullRequestHost.maximumSummarySize` is the byte budget the renderer
    cuts to. `GitHubHost` sets it to what's left of 65,536 bytes once the
    marker line is added, and another host would state its own.
24. **How long GitHub asks to wait (S6). Answered 2026-10-27: public
    API.** `PullRequestHostError.retryAfter`, set for some `rateLimited`
    and `serverError` errors, is the wait from `retry-after` or the
    primary limit's reset. The retry honors it up to a minute and warns
    without retrying past that.
25. **The fork skip (S6). Answered 2026-10-27: a notice.** A fork pull
    request's skipped post is a `::notice title=Steward::` annotation, not
    a warning: nothing is wrong, and a warning on every fork pull request
    would teach people to ignore Steward's warnings.
26. **Diagnostic sources (S3). Answered 2026-10-27: a struct, as built**
    ("ok, go with the recommendations", for all ten of #30's questions).
    `DiagnosticSource` has static factories, not public cases, so kinds
    and options can be added without breaking a `switch`.
27. **SwiftLint's reporter (S3). Answered 2026-10-27: the default
    `xcode` reporter for v1.** `.swiftLint` reads what
    `steward filter --tool swiftlint` reads, so the examples read
    `swiftlint.log`. A parser for the JSON reporter is a later addition.
28. **Relative report paths (S3). Answered 2026-10-27: from the
    workspace**, the checkout's root, not the current directory.
29. **Failing on warnings (S3, S7). Answered 2026-10-27: add it now.**
    `Rule.diagnosticsOnChangedLines(in:failingOn:)` fails on diagnostics
    at or above a `DiagnosticSeverity`, as `steward filter --fail-on`
    does. The default, `.error`, keeps errors as failures, warnings as
    warnings, and notes as messages. Dogfooding (4.9) needs `.warning` to
    replace `pr.yml`'s gate on warnings on changed lines. The severity
    is Steward's own type, since Steward doesn't re-export `BuildLogKit`
    (question 16).
30. **A cap on findings (S5). Answered 2026-10-27: none.** The summary's
    size budget (question 21) cuts them.
31. **Unreadable reports (S3). Answered 2026-10-27: one failure each.**
    A report that can't be read, or whose `builtAt:` commit the checkout
    lacks, is one failure of the rule, and the other reports are still
    read. Malformed content gives no diagnostics, and the log says how
    many each report held.

    **Amended 2026-12-26.** A SonarQube report fails as a whole if the
    document or any issue fails to decode. An empty issues array is valid.
    Line-oriented parsers still ignore unrecognized lines.
32. **Resolving paths (S3). Answered 2026-10-27: exact paths before
    suffixes.** Once the workspace is stripped, a path naming a file in
    the checkout is that file, and is dropped if the pull request didn't
    touch it; only a path with no file there, or one not in plain form
    (`./Foo.swift`), falls back to the longest known suffix.
    `steward filter` is unchanged.
33. **`Rule.evaluate` (S1). Answered 2026-10-27: computed, as built**,
    over the internal check that also takes the run's log, so the
    built-in rule logs without a change to the runner.
34. **Issue references in tool text (S5). Answered 2026-10-27: break
    them.** `Markdown.escaped` puts a zero-width space between an issue
    number and the `#` or `GH-` before it, where `gh api markdown`
    showed it stops the link; `#if` and the like are unchanged. Bare
    URLs stay links, so a pull request's URL still renders as a
    reference to it.
35. **`DiagnosticPathResolver` (S3). Answered 2026-10-27: `package`**,
    shared by `DiagnosticMatcher` and Steward, not DiffDiagnostics API.
36. **The fake host (S8). Answered 2026-10-27: an actor, as built** ("go
    with the recommendations", for all nine of #31's questions).
    `FakePullRequestHost` holds the comments, the requests, and the
    head, which the test and the run both change across `await`s; a
    struct couldn't take the run's changes, and a class with a lock is
    against the style.
37. **Re-exports (S8). Answered 2026-10-27: `StewardTesting` re-exports
    `Steward`,** so a test file imports `StewardTesting`, `Testing`, and
    the Dangerfile, much as a Dangerfile imports only `Steward`
    (question 16).
38. **A damaged fixture diff (S8). Answered 2026-10-27: it throws.**
    `Context.fixture` throws the typed `Context.FixtureError`, which lists
    where the parser found damage: a diff git couldn't have written is a
    typo in the test, and a real run's recovery (dropping the file) would
    test a diff its author didn't mean. In a real run, the diagnostics
    rule fails on damage that may lose changed lines. The error is
    nested in `Context` so it can't clash with a test's own
    `FixtureError`. If a rule about
    diff damage ever needs a test, a defaulted option that allows damage
    can come later without breaking anything.
39. **Missing fixtures (S8). Answered 2026-10-27: sized from the diff.**
    Without a pull request, the context gets `PullRequest.fixture()` with
    additions, deletions, changed files, and commits counted from the
    diff and the commits as GitHub counts them. A pull request given is
    used as it is, sizes included, so a test can set sizes that disagree
    with the diff. Without commits, there is one: the head on the base,
    with the pull request's title and description.
40. **Fixture values (S8). Answered 2026-10-27: fixed.** Base
    `ba5eba5e…`, head `4ead4ead…`, `octocat/hello-world`, author
    `octocat`, 2026-01-01T00:00:00Z, and workspace `/workspace`, so
    summaries and logs compare exactly.
41. **A fixture run's outcome (S8). Answered 2026-10-27: `RunOutcome`,
    as built.** `Dangerfile.run(on:postingTo:)` and `run(on:)` return the
    exit status, the report, the summary, and the log. `exitStatus` stays
    the `Int32` the process would exit with, and the runner's status enum
    stays internal; a public status type could join it later without
    breaking anything.
42. **A fixture dry run's footer (S5, S8). Answered 2026-10-27: kept.**
    It says "dry run with a placeholder pull request", as a real dry run
    without `--pull-request` does, so a fixture run takes the real run's
    path.
43. **Failure injection (S8). Answered 2026-10-27: none.** The fake host
    doesn't simulate GitHub's failures: a rule can't change how posting
    fails, and Steward's own tests cover that against the simulated
    GitHub.
44. **How `StewardTesting` reaches the runner (S8). Answered 2026-10-27:
    `package` hooks:** `FixtureRun` and `Runner.run(_:in:options:log:)`,
    plus the size counting, the damage sentence, and GitHub's summary
    size it shares with the runner, not public API on `Runner`.
45. **Where the template lives (S8). Answered 2026-10-27:
    `Templates/Dangerfile`, as built** ("Go with your recommendations",
    for all seven of #32's questions). Users copy it with the one
    `curl | tar` line the quickstart gives, which needs only curl and tar.
    A root `Dangerfile/` stays free for step 4.9's checks of this
    repository's own pull requests, which a user's copy mustn't get. A
    `steward init` command could come later.
46. **Steward's version in the template (S8). Answered 2026-10-27:
    `branch: "main"`** until a swift-steward release ships `Steward`;
    `Package.resolved` pins the revision a user's first build saw.
    AGENTS.md's release note says what that release switches to `from:`,
    the tarball URL included. Step 5.1 reviews `Steward`'s and
    `StewardTesting`'s API first, and no release ships them before then.
    **Since 2026-11-03:** 0.1.0 shipped them, and the template depends on
    `.upToNextMinor(from: "0.1.0")`, since a 0.x minor release may break;
    the tarball URL stays on `main`, whose template names the release.
47. **Testing the template (S8). Answered 2026-10-27: against the pull
    request's own code.** `Templates/copy-dangerfile.sh` copies the
    template as a user would and rewrites its swift-steward dependency to
    the checkout's path; the `dangerfile-template` jobs, on macOS and in
    `swift:6.2`, build it, test it, and dry-run it on the pull request.
    Neither is a required check, and a pull request merges only when
    every check is green.
48. **The example rules (S8). Answered 2026-10-27: the three, as
    built:** `description`, `changelog`, and `conflictMarkers`, which
    read the pull request, `git`'s file lists, and the diff's lines.
49. **The diagnostics rule in the template (S3, S8). Answered 2026-10-27:
    commented out**, configured, with what to add to the workflow first:
    enabled, it fails while its logs are missing.
50. **The quickstart's workflows (S8). Answered 2026-10-27: the Action's
    first**, saying the Action isn't released yet, then the workflow
    without it, which works until 4.8 tags `v1`.
51. **The raw workflow's cache (S8). Answered 2026-10-27: keyed on
    `swift --version` too.** The `swift:6.2` tag moves across patch
    releases, so a key on `Package.resolved` alone would restore modules
    another compiler built. **Since 2026-12-05:** the raw workflow has no
    cache, as steward-action's main branch keeps none
    ([steward-action#19](https://github.com/marosoaie/steward-action/pull/19)).
52. **Which rules each repository gets (S8). Answered 2026-10-28: rules
    that each enforce a line of the repository's AGENTS.md, as built**
    ("can you go with the recommended answers and continue?", for all
    nine of #36's questions). swift-steward: the diagnostics rule, a
    warning when `Release.version` changes, and a warning when a licence
    or notice file arrives without an entry in `THIRD_PARTY_NOTICES.md`.
    git-diff-parser: the diagnostics rule, a failure at each dependency
    added to the root `Package.swift`, a warning for a change under
    `Sources/` without a CHANGELOG entry, and the notices warning. No
    rule reads the title or description (question 60).
53. **swift-steward's own Dangerfile (S8). Answered 2026-10-28: it
    depends on the checkout, `path: ".."`**, so every pull request is
    checked by its own Steward, a change that breaks Steward fails its
    own check, and no pin needs moving. The Action's cache keeps the
    build of Steward from the pull request's sources incremental.
    **Since 2026-12-06:** steward-action v0.2.1 keeps no cache, so each
    run builds it from scratch.
54. **git-diff-parser's Dangerfile (S8). Answered 2026-10-28:
    swift-steward `branch: "main"`, pinned by `Package.resolved`**, as the
    quickstart tells a user; it switches to `from:` with the first
    release that ships `Steward` (AGENTS.md's release note). It builds
    against the released GitDiffKit, not the pull request's, so the
    library's checks don't break when a pull request changes GitDiffKit's
    API first. **Since 2026-11-03:** `.upToNextMinor(from: "0.1.0")`, as
    the template (question 46).
55. **Fail-on levels (S3). Answered 2026-10-28: `failingOn: .warning`
    in both**, as `--fail-on warning` did, since both repositories build
    without warnings and SwiftLint must print nothing. git-diff-parser's
    dependency rule is a failure, a changed `.package(` line such as a
    version bump included; the other rules warn. `fail-on-post-error`
    stays off (question 4).
56. **`pr.yml`'s `steward filter` steps (S3). Answered 2026-10-28:
    removed**, once Steward's findings equalled the steps' on #36's own
    runs and `DiagnosticsRuleOracleTests` held the two equal on recorded
    logs. Inline annotations for findings with a location, in place of
    `filter`'s, come in a separate pull request (the plan's backlog;
    #38, step 5.0).
57. **`ActionsRunTests` (S2). Answered 2026-10-28: kept.** The Action's
    runs prove a context is built and posted from, but only the suite
    compares it with git, and only it reaches the Linux job's depth-1
    refusal, since the Action fetches the history first.
58. **git-diff-parser's Steward job (S8). Answered 2026-10-28: the macOS
    `tests-and-lint`**, the only job that builds and lints. Its pushes to
    `main` get `pull-requests: write` too, since a job's permissions
    can't depend on the event, and use it for nothing: the Steward steps
    run on `pull_request` only.
59. **git-diff-parser's SwiftLint step (S3). Answered 2026-10-28: it
    still annotates every violation**, and a second run from SwiftLint's
    cache writes the log Steward reads.
60. **Activity types for the dogfood (S2). Answered 2026-10-28: the
    defaults.** `edited` and `ready_for_review` would rerun the whole
    macOS build and suite on every description edit, so the workflows
    keep `pull_request`'s defaults and no rule reads the title or
    description.
62. **Pinning the Action before `v1` (S8). Answered 2026-10-28: by
    commit SHA, in steward-action's README too** ("can you go with the
    recommended answers and continue?", for both of #37's questions).
    The quickstart pins the Action by the full SHA of a commit on its
    `main` branch until `v1` exists, so the Action's workflow works
    before the tag, not only the one without it (question 50).
    steward-action#2 makes its README say the same.
63. **A durable snippet check (S8). Answered 2026-10-28: not now.** #37
    compiled the docs' Swift snippets once, with a local script, and the
    template's CI jobs keep building the quickstart's package. A test or
    CI job that compiles them on every pull request waits until a
    snippet breaks.
64. **Findings without a location (S6). Answered 2026-10-28: no
    annotation** ("Go with all", for all five of #38's questions). They're
    in the summary comment and the job summary. A `::warning` without
    `file` would be listed with the run, not in Files changed, and take
    one of the step's 10 slots from Steward's own warnings.
65. **`markdown` findings (S6). Answered 2026-10-28: no annotation,**
    located or not. A markdown finding is free-form content, such as a
    table or a list, and an annotation would show its source as written.
66. **A location without a line (S6). Answered 2026-10-28: a file-level
    annotation,** with `file` and no `line`. GitHub records it on line 0
    and lists it with the check run, not in Files changed; `line=1` would
    claim a line it isn't about.
67. **When to annotate (S6). Answered 2026-10-28: last,** after posting,
    so a failed post's or a missing token's warning keeps one of the
    step's 10 slots. The summary comment keeps every finding either way.
68. **Code spans in an annotation's text (S6). Answered 2026-10-28:
    kept** with their backticks and contents, so the built-in rule's
    ``(`rule_id`)`` reads as it does in the summary. Other Markdown, such
    as emphasis or links, stays as written too.
69. **Tags after the version reset (S8). Answered 2026-11-02: exact tags
    until 1.0.** swift-steward restarts at 0.1.0 and withdraws
    v1.0.0–v2.0.0, and the Action's first release is `v0.1.0`. Under 0.x
    a minor release may break, so workflows pin an exact tag such as
    `@v0.1.0`, or a SHA (question 62); a moving `v1` waits for 1.0, which
    follows the maintainer's own external testing. This replaces the `v1`
    of questions 8 and 50.
70. **`DiffParser` and `ChangedLines.lines(in:)` (R1). Answered
    2026-11-08: removed** ("Go with all", for all fifteen of step 5.1's
    questions), in GitDiffKit 0.3.0. `ChangedLines(diff:)` stays, and
    streaming goes through `DiffEventParser(consumer:
    ChangedLines.Collector())`, as `DiffSummary`'s does.
71. **`DamageReport.Reason` (R2). Answered 2026-11-08: `@nonexhaustive`,**
    so minor releases may add reasons, and a `switch` over one needs
    `@unknown default`. GitDiffKit's other enums stay exhaustive.
72. **Coloured diffs (R3). Answered 2026-11-08: parsed as plain ones,** in
    GitDiffKit 0.3.0: git's colour codes are removed, so a coloured diff
    gives the plain one's changed lines and renders back plain.
73. **GitDiffKit's additions (R4). Answered 2026-11-08: after 1.0:**
    `Hashable` on `Change`, `LineRangeSet`, `ChangedLines` and the
    models, and `ChangedLines(diff: [UInt8])`. None breaks later.
74. **A broken build's errors elsewhere (S3, R5). Answered 2026-11-08:
    reported.** `Diagnostic`'s `path` and `line` are optional, and the
    clang-style parsers keep `error:` lines without a location. The
    built-in rule adds, per build log, one failure without a location
    that lists the log's errors that aren't on changed lines, the first
    five at their places in the log. Unlocated errors count only in a log
    without located ones, since a build system repeats a compiler's
    errors without one. Lint and Sonar reports are left out, and
    `steward filter`'s output doesn't change.
75. **A SARIF source (S3, R6). Answered 2026-11-08: after 1.0,** as an
    addition.
76. **The built-in rule's name (S3, R7). Answered 2026-11-08: a `named:`
    parameter,** `diagnosticsOnChangedLines(in:failingOn:named:)`,
    defaulting to "Diagnostics on changed lines", so two such rules can
    be told apart.
77. **A column in `Location` (S6, R8). Answered 2026-11-08: after 1.0,**
    as a second initializer, so nothing breaks.
78. **Enums that will grow (R9). Answered 2026-11-08: `@nonexhaustive`**
    on `Finding.Kind`, `Run.Mode`, `PullRequestHostError.Kind` and
    `FakePullRequestHost.Request`. `DiagnosticSeverity`,
    `Diagnostic.Severity` and `PullRequest.State` stay exhaustive.
79. **`Report.pullRequest` (S4, R10). Answered 2026-11-08: renamed
    `pullRequestNumber`;** the JSON key stays `pull_request`.
80. **Additions for real rules (S2, R11). Answered 2026-11-08: after
    1.0,** shaped on a real rule: a file's contents as the head commit
    has them, and the pull request's added lines with their text.
81. **A workspace helper in `StewardTesting` (S8, R12). Answered
    2026-11-08: after 1.0,** with question 80, which may leave tests
    needing no files.
82. **The footer's version (S5, R13). Answered 2026-11-08:
    `Release.version`,** as now: every documented install pins a
    release.
83. **"v1" in this document (R14). Answered 2026-11-08: one note,**
    under the status paragraph; the recorded answers stay as written.
84. **The `Dangerfile` name (S7, R15). Answered 2026-11-08: kept,** for
    the protocol and the package: it's Danger's word, and the one
    migrating users search for.
85. **Escaping for rules (S5). Answered 2026-11-12: public,** as an
    addition: `Markdown.escaped(_:)` and `Markdown.codeSpan(_:)`, the
    built-in rule's own escaping. A rule that puts a file name or an
    added line into a finding then shows it as written, and the text
    can't mention anyone or cross-reference an issue. The names stay as
    built ("The names look fine to me"), though in a Dangerfile that
    also imports apple/swift-markdown, the type shadows that module's
    name, `Markdown`.
86. **Command syntax in text output (S5). Answered 2026-11-12: escaped
    everywhere.** A dry run's summary and log, and `steward`'s text
    output, write `##[` as `#\u{23}[` and a `::` that starts a line as
    `\u{3A}:`, in the pass that escapes control characters, wherever
    they run. The alternative, pausing commands around that output only
    when `GITHUB_ACTIONS` is set, would miss output that reaches a
    workflow's log another way, such as a dry run's.
87. **The path group's name (S1). Answered 2026-11-13:
    `Rule.group(whenChangesMatch:_:)`** ("Please build it with the 8
    recommendations", for 87–94), which reads as prose and says what's
    matched. `forChangesIn:` suits a directory better than `**/*.swift`,
    and `matching:` reads as if the rules' names matched.
88. **The predicate form (S1). Answered 2026-11-13:
    `Rule.group(when:skipReason:_:)`,** both required, with a condition
    of type `@Sendable (Context) throws -> Bool`. The log line has the
    path form's shape, `Name: skipped, <skipReason>`, and the condition
    can use `changes(matching:)`. What it throws is the rule's failure,
    and the rule doesn't run.
89. **The pattern type (S1). Answered 2026-11-13: `PathPattern`, in
    `Steward`,** a string literal, `Sendable` and `Hashable`. Its matching
    stays internal; a public `matches(_:)` can come later.
90. **The filtered view (S2). Answered 2026-11-13:
    `GitChanges.changes(matching:) throws -> GitChanges`,** the same type
    with the diff's files limited to the matching ones, and the commits,
    merge base and head unchanged. A rename stays one entry, with both
    paths, when either matches, and the diff keeps its damage reports.
91. **Whether a rule applies (S1, S8). Answered 2026-11-13:
    `rule.applies(to:) throws -> Bool`,** true when every group around the
    rule holds, as the run decides it.
92. **`evaluate` and the groups (S1, question 33). Answered 2026-11-13:
    it honours them.** Getting it checks the groups first and returns no
    findings when one doesn't hold, and throws a condition's error, so a
    test gets what a run gets; setting it replaces the check and keeps
    the groups.
93. **The pattern's dialect and malformed patterns (S1). Answered
    2026-11-13: no classes yet, and a malformed pattern throws where it's
    used.** A literal `[` is `\[`, and `\` escapes any character, so
    classes can come later without changing a pattern that works today.
    Malformed are an empty pattern, a leading `/`, an unescaped `[` and a
    trailing `\`; building the matcher added an empty, `.` or `..`
    component, which git would rewrite away, and a `**` that isn't a
    whole component, where git's literal-prefix matching makes
    `Sources**` match everything under `Sources/`; and later a pattern
    that ends in `/` and has a `*`, `?` or `\` (question 104). Every
    accepted pattern matches exactly what git's does. The error names the
    pattern and the problem; a compile-time check would need a macro, a
    logged error would run the rules everywhere, and a trap would crash
    before any comment.
94. **The dry run (S2, S6). Answered 2026-11-13: groups match the dry
    run's diff,** as they would in CI, and the skip lines are in its log,
    on standard error. An empty diff skips every path group.
95. **SwiftLint and an inline condition (S1). Decided 2026-11-13, checked
    by Fable: keep `Rule.group(when:skipReason:_:)`, and name the
    condition in the examples.** SwiftLint's default
    `multiple_closures_with_trailing_closure` flags an inline closure
    before the trailing group. `Rule.group(skipReason:when:rules:)` would
    lint clean when written with two trailing closures, but it would drop
    the `when` label, make the first trailing closure the condition in
    one group form and the rules in the other, and reverse answer 88. A
    named condition lints clean, so the examples use one and say why.
96. **Which findings outside a rule get a message (S1). Decided
    2026-11-13, checked by Fable: a finding and an array of findings.**
    `RuleBuilder` has two unavailable `buildExpression` overloads, for a
    `Finding` and for `[Finding]`. The first alone would leave
    `[.warning("…")]`, a `[Finding]` value, and a mixed
    `[Finding.warning("a"), .warning("b")]` with errors that point the
    wrong way. Neither covers `.warning("…")` on the line after a rule,
    which Swift reads as a member of that rule. Type-checking a
    300-statement `rules` took the same time with neither, one or both.
97. **The messages (S1). Decided 2026-11-13, checked by Fable:** "a
    finding belongs inside a rule: Rule("Name") { context in [finding] }"
    and "findings belong inside a rule: Rule("Name") { context in
    findings }", lowercase and without a full stop, as the compiler's own
    messages read.
98. **Testing a compiler message (S8). Decided 2026-11-13, checked by
    Fable: in PR CI's template jobs.** After the dry run,
    `Templates/check-misplaced-findings.sh` adds the four forms to the
    template's copy, which then must fail to build with each message, on
    macOS and Linux. A test in the suite would build another package on
    every run, or depend on where SwiftPM and Xcode put module files; the
    jobs already build the copy, so the check costs seconds.
99. **Rules that share a name (S6). Decided 2026-11-13, checked by
    Fable: a warning in the log, before the rules run.** Not a finding
    or a failure: the summary and the comment don't show rule names, and
    one rule placed in two groups is a valid Dangerfile, so the report,
    the summary, the comment and the exit status stay as the rules give
    them.
100. **What counts as the same name (S6). Decided 2026-11-13, checked by
     Fable: equal `String`s,** as the log and the report compare them.
     Names that differ in case or by a trailing space are told apart
     there, so they don't warn; canonically equivalent spellings, which
     `==` takes as equal, do.
101. **Where the check runs (S6, S8). Decided 2026-11-13, checked by
     Fable: just before the "Rules" group,** outside any group, so
     Actions doesn't fold it, and in the part of the run that
     `Dangerfile.run(on:postingTo:)` shares with `main()`, so a
     Dangerfile's tests see the warning in the run's log. A run that
     ends before its rules, such as `--help` or a missing payload,
     doesn't warn.
102. **One warning, or one per name (S6). Decided 2026-11-13, checked by
     Fable: one warning listing every shared name,** once each, in the
     order it first appears, with how many rules have it. GitHub shows
     only a step's first 10 warning annotations, and a list of rules
     reused in two groups shares every name, so a warning per name could
     crowd out the findings'. No public API: a test reads the run's log,
     or compares `Set(rules.map(\.name)).count` with `rules.count`.
     Fable suggested listing at most five names; the list isn't capped,
     since it's one annotation either way.
103. **The warning's advice (S6). Decided 2026-11-13, checked by Fable:
     "List each rule once, under its own name."** It fits both causes:
     two rules given one name, and one rule listed twice. Renaming one
     copy of a rule placed in two groups would quiet the warning and
     keep the double run, whose findings are each reported twice, so
     `Rule.group`'s doc comments now say a rule placed in two groups
     runs once for each that holds.
104. **Patterns that end in `/` (S1). Decided 2026-11-13, checked by
     Fable: malformed when they have a `*`, `?` or `\`.** A file's path
     never ends in `/`, so git matches such a pattern only as a leading
     directory, by its bytes as written: `Sources/*/` matches only a
     directory named `*`, and `mbk/\*/` only one named `\*`, so in
     practice they match nothing, which #48 is against. It's
     `Sources**` (question 93) again. Escaped patterns are malformed
     too, though the first plan kept `mbk/\*/`: git showed it doesn't
     match the directory named `*`. The error suggests the pattern with
     `**` added, as in `Sources/*/**`, which matches what it means, and
     a plain `mbk/` stays. Without the slash, an escape makes a pattern
     name a file, never a directory, so `Sources/\[Legacy\]` matches
     nothing under that directory; `PathPattern`'s doc comment says to
     add `/**`.
105. **`PathPatternError` (S1, S8). Decided 2026-11-13, checked by
     Fable: public, a struct with the pattern and a `@nonexhaustive`
     `Kind`,** as `PullRequestHostError` is, so a Dangerfile's test can
     match the error by its kind (`error?.kind == .leadingSlash`) or as
     a whole, `pattern` works for kinds a minor release adds, and a
     property can join it without a break. `component` became
     `invalidComponent` before it went public, and `unescapedBracket`'s
     doc comment says it may retire once classes come.
     `PathPattern.description` became a `let`.
106. **Changed lines a diff doesn't show (S2, S3). Decided 2026-12-04,
     checked by Fable.** Git diffs some text files as binary, and a
     binary file shows no lines, so the rules that read changed lines
     found none in it. `GitChanges` diffs such a file again with
     `--text` when its head contents are UTF-8 of at most 1 MiB, with
     the old path too for a rename and `--literal-pathspecs`; one the
     merge base's `.gitattributes` mark `-diff` or `binary` (one `git
     check-attr --source=<merge base>`) stays binary, as the base
     decided. A UTF-8 file that stays binary anyway, because its base
     side is over the limit or the second diff pairs its rename
     otherwise, has every line changed for `Rule.changedFiles`. The
     built-in rule keeps every diagnostic where a file's
     changed lines aren't known: a file the pull request adds, whose
     every line is its own (a diagnostic past its end included); a file
     that stays binary for what it holds; a changed file the line map
     can't map; and a path through a link the pull request adds or
     changes, or through a directory one. Otherwise a path naming a file
     in the checkout is read with its links followed, kept when it stays
     under the workspace, so an untouched link's diagnostics land on its
     target's changed lines; the walk stops at a place the checkout
     doesn't have, and knows a changed link by its identity in the
     checkout as well as by its path, so any spelling the volume takes
     for it counts; a path from another checkout is matched against the
     links in one pass, and counts when the checkout has what follows
     the link's start, so an SDK's `include/` doesn't take a changed
     `include` link's place. A log path costs time in proportion to its
     length. What is matched, by design: a path from the workspace is
     walked in the checkout, with a climb out and straight back in at
     its start dropped; another checkout's path, or one that climbs out
     elsewhere, is matched as written and lexically; and such a path
     with a `..` after a component named like a changed link is kept as
     written. A diagnostic through a link is placed at its path as
     written. `steward filter` keeps the diagnostics of a path under a
     changed link too, read as written from the root or the top level.
     So the rule reports more than before.
     `steward filter` can't diff again, so it keeps the diagnostics of a
     file the diff it's given shows as binary, and says so on standard
     error. A summary line counting the diagnostics off the changed
     lines was considered and left out: it would show on every pull
     request that touches a file with old warnings; the count is in the
     log instead.
107. **Lines a tool breaks where git doesn't. Decided 2026-12-05.**
     Compilers and linters (swiftc, clang, SwiftLint and SwiftFormat
     were checked) count a carriage return that a line feed doesn't
     follow as a line break, and git doesn't. SwiftLint (0.65.1) also
     counts the carriage return of a CR LF ending as a break of its own,
     so in a CR LF file its line 5 is git's line 3. SwiftFormat (0.54.3)
     counts a vertical tab or a form feed between tokens, though not in
     a comment. And some of SonarQube's analyzers count U+2028 and
     U+2029 (JavaScript and TypeScript) or U+0085 (C#). In a file that
     holds such a break, the line a diagnostic names isn't the diff's
     line. Each report keeps whole, as a file whose changed lines aren't
     known (question 106), each file that holds a break its own tool
     counts, rather than having its line numbers mapped, so CR LF
     endings change nothing for a build log, SwiftFormat or SonarQube. A
     tool reads the checkout, which can hold a break the head doesn't,
     one the built commit's base side added, or CR LF endings that `eol`
     or `core.autocrlf` make, so the rule also reads each changed file's
     copy there, at the built commit's path for it, a regular file only,
     never through a link, in chunks up to 64 MiB in all; one past that,
     or one that can't be read, counts as holding every kind. Each log
     is matched with the line breaks its own tool counts, so a build log
     that carries a linter's output, as an Xcode build phase writes it,
     is matched with a build log's; such a log is read as that linter's
     report too, with that tool. Line breaks are checked in the head's
     copy and the checkout's, so a report built at another commit, with
     `builtAt:`, is matched with those; for exact handling, Steward runs
     from a checkout of the commit the report was built at. Both were
     decided as documented behaviour. The built-in rule reads each
     changed file's new contents, through the context's reader, so a
     carriage return in an unchanged line counts too, and says in the
     log which files it keeps whole for this; a file it can't read, over
     the read limit or with a name that isn't UTF-8, is judged by the
     new side's lines its diff shows, and so is every file when the
     reader fails. A diagnostic in such a file stays at its built line,
     with no map of git's lines between the built commit and the head,
     since its tools number its lines otherwise; `steward filter` reads
     only the diff, so it checks the new side's lines the diff shows,
     for the breaks its `--tool` counts, wherever they are in them, and
     names such a file on standard error; it can't see the checkout's
     line endings. For the rule, a break at the very end of a file moves
     no line, and changes nothing, but for a CR LF, whose carriage
     return ends a line of its own for SwiftLint there too, where its
     `trailing_newline` reports. For both, a file the pull request adds
     no line to keeps nothing, since none of its lines changed. A
     vertical tab or form feed is counted anywhere for SwiftFormat,
     comments included, which keeps more than it needs to. Checkout
     copies are read in the diff's order, so where the changed files
     come to more than 64 MiB, those past it are kept whole. Head copies
     are read a batch at a time until 64 MiB have been read, and a file
     past that is judged by the lines its diff shows.
108. **Submodules. Decided 2026-12-05.** A submodule the pull request
     adds or changes puts code under its path whose lines no diff here
     shows, so its diagnostics can't be matched to changed lines. The
     built-in rule gives one finding for each such submodule, of the
     kind its most severe diagnostic would have in a file kept whole
     (question 106): a failure at or above the rule's severity, below
     it a warning for a warning and a message for a note, and a message
     when no report has a diagnostic under it. Keeping each diagnostic,
     as for a changed directory link, was considered and left out: a
     bumped vendor tree would report every warning it holds. `steward
     filter` names each such submodule on standard error, with how many
     diagnostics are under it, and fails `--fail-on` on them as on kept
     ones. A diagnostic counts as under a submodule when its path, as
     written from the root or the top level, starts with the submodule's
     and no `..` after that climbs out of it, or when its file in the
     checkout is under it, its links followed
     and in whatever case the volume reads; a path the system can't
     follow there, through a directory that isn't there, or past its
     length limit as written or once its links are followed, is read
     lexically first. A path that names no file in
     the checkout is read lexically: absolute under a root, it counts
     when it starts with the submodule's from the root; relative, or
     absolute under no root, also when the submodule's path is part of
     it, with something after it, as another checkout's path is read.
     Through a link, or in another case, such a path counts once the
     file is there. The diff
     must show submodules: `git diff` with `--ignore-submodules=none
     --submodule=short`, since a `.gitmodules` entry's `ignore`, or a
     `diff.ignoreSubmodules`, `submodule.<name>.ignore` or
     `diff.submodule` setting, can leave a submodule out.

109. **A fixed finding's review comment (5.4). Answered 2026-12-07:
     deleted, as recommended.** The next run deletes the comment of a
     finding that's gone, and of one GitHub no longer shows on a line.
     Resolving its thread instead would keep the conversation in view,
     but only GraphQL resolves threads, and Steward speaks REST alone.
     People's replies stay (section 9).
110. **How many review comments a run posts (5.4). Answered 2026-12-07:
     at most 25, as recommended.** The findings past them stay in the
     summary and the annotations, and the log counts them, so a pull
     request that trips a rule on every line doesn't get hundreds of
     comments and notifications.
111. **Which findings get one (5.4). Answered 2026-12-07: a rule's
     findings and single findings, through an API that reads well.**
     The maintainer asked for the rule-level opt-in and for
     comments on individual warnings too; that's read as any single
     finding, whatever its kind, and the design says so for the
     maintainer to correct. A finding gets a comment when it or its rule
     asks (section 9). The maintainer then took the recommended answers
     (2026-12-07): no opt-out for a single finding inside a rule that
     asks, `markdown` findings post too, the names as they are, and a
     `[Rule]` overload, so a group opts in with one call.
112. **A review GitHub refuses for one line (5.4). Answered 2026-12-07:
     post again one review per file.** GitHub refuses a whole review
     for one comment on a line its diff doesn't show, and Steward's
     changed lines can hold such lines (question 106). After such a
     refusal ("Line could not be resolved", or "Path could not be
     resolved" for a file, checked on the sandbox pull request), a run
     posts each file's comments in a review of its own, a second apart,
     the head checked before each, so only the files with such a line go
     without; that costs one notification per file, only then, and the
     log names each file refused. Any other refusal ends posting, even
     of one file's review. With the cap applied before,
     a run still posts at most 25, and findings on such lines keep their
     places in it: documented, not refilled, which would take more code
     (section 9).
113. **A finding's annotation beside its review comment (5.4). Decided
     2026-12-07.** A finding with a review comment also had its
     annotation on the same line in Files changed, so its message showed
     twice. The maintainer, seeing it on git-diff-parser#35: "It's not
     such a big problem, but maybe there's an easy, clear solution." A
     finding whose review comment is on the pull request after the run,
     posted, edited or left as it was, gets no annotation. Every other
     finding keeps its annotation: those of a fork's pull request, those
     past the 25, and every finding of a run whose posting doesn't
     finish, for a newer head, a summary comment by another account than
     `--summary-author`, a review GitHub refuses for a line or a file, or
     a failed request. A run that finds every comment already in place
     writes nothing, so it doesn't check the head there; the summary's
     head check runs first, though, so only a run whose head is replaced
     after that check leaves those annotations off its commit's check
     run, which is harmless, since the comments are on the pull request.
     The summary doesn't change (section 9). A comment left unchanged or
     edited in a thread someone resolved, or left unchanged after
     someone hid it, is collapsed in Files changed, and its finding then
     has no annotation there either; it's still in the summary. So a
     different finding that later takes the line of a resolved comment,
     and is written into that thread, shows in the summary only.
114. **Several Dangerfiles per pull request, again (S5). Decided
     2026-12-09, reversing question 7.** Every run marked its summary
     comment and review comments with the same first line, so two jobs
     on one pull request overwrote each other's summary and deleted each
     other's review comments as stale. The maintainer approved a run's
     id: "Let's add this id quickly". `--id <id>` keys the marker,
     `<!-- steward-summary:<id> -->`, and the headline names the id;
     without one, nothing changes (section 5).

## Checks

How the factual claims were verified (2026-10-25/26):

- **danger-swift and danger-js**, read from source: danger-swift at tag
  `3.23.1` (`Sources/Danger/GitDSL.swift`, `Report.swift`,
  `DangerUtils.swift`, `GitHubDSL.swift`, `Plugins/SwiftLint/SwiftLint.swift`,
  the runner's `RunDangerJS.swift`), danger-js at `14.0.6`
  (`runner/templates/githubIssueTemplate.ts`, `runner/Executor.ts`,
  `platforms/github/comms/issueCommenter.ts`, `platforms/GitHub.ts`).
  `Git`'s properties, `DangerUtils`' signatures, the empty-results
  deletion (`DANGER_SKIP_WHEN_EMPTY`, `deleteMainComment`), and the token
  variables were re-read directly after a subagent's survey.
- **GitHub**, from docs.github.com: `per_page` up to 100 and the `link`
  header (REST pagination); read-only tokens for fork and Dependabot
  pull requests (events that trigger workflows; Dependabot on Actions);
  `GITHUB_SHA` and `GITHUB_REF` for `pull_request`, and checkout of the
  merge commit; no `pull_request` runs while a pull request has conflicts
  (quote checked directly); three-dot diffs in pull requests (comparing
  branches); either `issues: write` or `pull-requests: write` for issue
  comments (REST issue comments), which doesn't hold for a pull request's
  comments (the next bullet); 1 MiB per step and 20 job summaries per
  job (workflow commands, checked directly); 10 warning and 10 error
  annotations per step (checks API); `pull_request_target` running in the
  default branch's context (checked directly), and its announced default
  block for public repositories; `workflow_run` artifacts as untrusted
  data; read-only default tokens for new repositories; 1,000 requests an
  hour for `GITHUB_TOKEN`; Marketplace repositories holding only the
  action; moving major tags (managing custom actions). The comment limit
  isn't documented: "maximum is 65536 characters" is the API's error
  text, and the byte limit underneath comes from community measurements
  (github.com/orgs/community/discussions/27190), hence the byte budget.
  This repository's last three `pull_request` runs report the branch tip
  as their head SHA (for example run 40203970914 on `d40497b`), not the
  merge commit.
- **Permissions for the comment** (2026-10-27), by steward-action#1's
  CI, whose jobs each ran with one permission: with `issues: write`
  alone, creating a pull request's comment answered 403, "Resource not
  accessible by integration" (Steward runs 40567615423 and 40571827904,
  job `issues-write`); with `pull-requests: write` alone, the token
  created, updated, and deleted one, and Steward deleted a planted
  second summary (job `pull-requests-write`, the same runs).
- **Line numbers**, on both repositories' history: every merge commit
  `M` on `main` whose base had moved (`merge-base(M^1, M^2) != M^1`; six
  of them), with the files both sides changed. Two shared a file, and in
  both the base's edit was below the pull request's. The shifted case
  replays git-diff-parser#1 onto #2:

  ```sh
  # in git-diff-parser; ce8bbbf: fork point; b81007f: #1's head; ce6e916: #2's head
  git diff -U0 ce8bbbf...b81007f -- AGENTS.md            # @@ -91,3 +91,8 @@
  tree=$(git merge-tree --write-tree ce6e916 b81007f)
  git diff -U0 ce6e916 "$tree" -- AGENTS.md              # @@ -96,3 +96,8 @@
  ```

- **Renames under a pathspec**, by experiment: in a scratch repository
  where one commit renames `A.txt` to `B.txt`, `git diff -M --name-status
  HEAD~1 HEAD -- A.txt` reports `D A.txt`, and the same diff without the
  pathspec reports `R100 A.txt B.txt` (section 3's mapping).
- **Path patterns** (2026-11-12), by experiment with git 2.54's
  `git ls-files ':(glob)<pattern>'` in a scratch repository, then pinned
  by `PathPatternOracleTests`, which builds an index of paths that
  includes names that aren't UTF-8, names that differ only in case, and
  names with the pattern characters, and compares the matcher with git on
  about 100 patterns. Beside the issue's table: `?` is one byte, so it
  doesn't match `é`; `\` escapes; an unclosed `[` silently matches
  nothing; a leading `/` is an error; a path equal to the pattern, or
  under it as a directory, matches even when the pattern has wildcards;
  `//`, `./` and `..` are rewritten away; `Sources**` matches everything
  under `Sources/`; and `**/` matches no directories only where it
  starts, so `**/b` doesn't match `ab`. The matching rules come from
  `match_pathspec_item` in git's `dir.c` and `dowild` in `wildmatch.c`.
- **SwiftPM and a moving tag**, by experiment under Swift 6.4: a scratch
  library tagged `1.0.0` on one commit and `v1` on the next resolves
  `from: "1.0.0"` to `1.0.0` on the first commit (the bare `v1` is
  ignored); with only `v1`, resolution fails; adding `v1.1` on the second
  commit makes it resolve to version 1.1.0.
- **The rule-shape example**: section 1's two hand-written rules, the
  builder, and stub types type-check with `swiftc -swift-version 6
  -typecheck` under Swift 6.4.
- **Issue references in escaped text** (2026-10-27), with
  `gh api markdown` in GFM mode and this repository as context:
  - A zero-width space after the `#` stops `#12` and `owner/repo#12`
    from linking. One before the `#` doesn't.
  - One anywhere inside `GH-12` stops it.
  - GitHub links `GH-N` in any case, but not after a letter, a digit or
    `_`.
  - It reads issue numbers in ASCII digits only.
  - A dry run's summary with every form rendered no issue link except
    the one GitHub makes from a bare pull-request URL.
- **Workflow commands** (2026-10-28), from actions/runner's source on
  `main` (`ActionCommandManager.cs`, `ExecutionContext.cs`): a line is
  read as a `::` command before the older `##[` form, after leading
  whitespace, and the command ends at the second `::`. Properties split
  at `,` and each at its first `=`; their values unescape `%0D`, `%0A`,
  `%3A`, `%2C`, and `%25`, and the message only `%0D`, `%0A`, and `%25`
  (section 6). A step keeps its first 10 errors, 10 warnings, and 10
  notices, a composite action's steps counting toward the step that
  uses it, and cuts a message at 4,096 characters. A relative `file`
  passes through as it is.
- **Annotations on a shifted base** (2026-10-28), on #38's run of a
  temporary commit (`50b3a0b`, built as the merge commit `ce0e25b`):
  `GET /repos/{owner}/{repo}/check-runs/{id}/annotations` gave the
  build's warning in `Runner+Posting.swift` on head line 112, which
  build.log had on 113, below a line that `main` had replaced with two
  after the branch started; the control, in a file `main` hadn't moved,
  on 9 in both. The rule's findings were on the lines they gave, and
  Files changed showed all five there. A hostile message and a hostile
  path each made exactly one annotation, which read as written; the
  finding without a location and the `markdown` one made none. The one
  without a line came back with `start_line` 0, and Files changed didn't
  show it.
- **Review comments** (2026-12-07), on the sandbox pull request:
  deleting a review comment that had a reply kept the reply, now with
  no `in_reply_to_id`, on the same line, and its review. A comment
  posted with a CR LF and a trailing space came back byte for byte as
  sent. Resolving its thread through GraphQL and then editing the
  comment through REST left the thread resolved. Each comment was then
  deleted, leaving the pull request with no review comments, reviews or
  comments.

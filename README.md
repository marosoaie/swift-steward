# swift-steward

**Steward** checks your pull requests with rules written in Swift, and
posts what they find as one comment on the pull request; a finding on a
line also shows there in Files changed. It's a pure-Swift
[Danger](https://danger.systems):

- **No Node, no danger-js.** The rules are a SwiftPM package beside your
  own, and its executable is the whole runner: it reads the pull request,
  runs the rules, and posts the comment.
- **Runs on Linux runners**, and on macOS: in GitHub Actions, a checkout
  and one Action on `ubuntu-latest`.
- **Typed, testable rules.** A rule is a value, a name and a closure from
  the pull request's context to its findings, so a test calls it on a
  context built from a diff and checks what it returns, with `swift test`.

**Try one check locally** in a temporary Git repository. Each walkthrough
shows the expected output and how to verify it without a GitHub token.

| I want to… | Start with |
| --- | --- |
| See only warnings on changed lines | [Filter a sample build log](docs/first-filter.md) with the CLI |
| Ask for tests when a file changes | [Write a pull request rule](docs/first-policy.md) in Swift |
| Check only the Swift declarations I changed | [Inspect a function](docs/first-swift-rule.md) with StewardSwift |

A built-in rule reports the build and lint diagnostics that land on the
lines a pull request changes:

```swift
import Foundation
import Steward

@main
struct Checks: Dangerfile {
    static var rules: [Rule] {
        diagnostics

        Rule("Changelog") { context in
            guard !context.git.modifiedFiles.contains("CHANGELOG.md") else { return [] }
            return [.warning("Add a CHANGELOG entry.")]
        }

        Rule.group(whenChangesMatch: "Sources/**") {
            Rule("Tests") { context in
                try context.git.changes(matching: "Tests/**").diff.files.isEmpty
                    ? [.warning("Changes Sources without changing Tests.")] : []
            }
        }
    }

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
}
```

The [quickstart](docs/quickstart.md) shows how to write both logs under
the runner's temporary directory and pass `STEWARD_LOG_DIR` to the Action.
Without it, a local run of this example reads the logs from the checkout root.

A group runs its rules only when the pull request changes a file its
pattern matches, in git's `:(glob)` syntax, or when a condition of your
own holds, and the run's log names the rules it skipped.

The findings of a rule or of a group's rules, or one finding, can be
posted on their lines as review comments, which people can reply to,
instead of as annotations: `.postingReviewComments()`, or
`.postingReviewComment()` on a finding
([the quickstart](docs/quickstart.md#2-write-the-rules) says more).
Review comments are in 0.5.0 and later; before 0.5.2, a finding with
one also keeps its annotation.

Steward is at 0.6. Until 1.0, a minor release may change its API, so a
Dangerfile depends on 0.6.x.

## Where to start

- [Quickstart](docs/quickstart.md): add the template `Dangerfile/` package
  to your repository, write rules, and run them on pull requests.
- [Testing a Dangerfile's rules](docs/rule-tests.md) with `StewardTesting`.
- [steward-action](https://github.com/marosoaie/steward-action), the
  GitHub Action that runs a Dangerfile.
- [Migrating from danger-swift](docs/migrating-from-danger-swift.md).
- [The design](docs/danger.md), with the decisions and their alternatives.

## The `steward` command

`steward` shows only the build/lint diagnostics that a pull request actually
touches, outside a Dangerfile. Two subcommands, matching the two halves of
the problem:

1. **`changes`** — parse a unified git diff and list every file + line number
   the PR **added or modified** (deleted lines are ignored: they can't carry
   warnings).
2. **`filter`** — parse a build/lint log, intersect it with those changed
   lines, and emit only the diagnostics that land on them — ready to post as
   PR annotations or comments.

Inputs are streamed, so kernel-sized diffs and gigabyte logs are fine — a
70 MB diff parses in ~0.2 s with flat memory (see
[implementation notes](INTERNALS.md)).

### Installation

Via [Homebrew](https://github.com/marosoaie/homebrew-tap):

```sh
brew tap marosoaie/tap
brew trust marosoaie/tap   # one-time; Homebrew 6 gates third-party taps
brew install marosoaie/tap/steward
```

The tool used to be called `git-diff-parser`. `brew upgrade` moves an
existing `git-diff-parser` install over to `steward`; scripts and workflows
that call the old name need updating.

Prebuilt arm64 binaries ship with each
[release](https://github.com/marosoaie/swift-steward/releases), with SHA-256
checksums attached. They are not yet notarized, so fetch them with `curl`/`gh
release download` (browser downloads get quarantined by Gatekeeper).

Or build from source (Swift 6.2+, on macOS 26+ or Linux):

```sh
swift build -c release
# binary at .build/release/steward
```

### `changes` — what lines does the PR touch?

```sh
git diff origin/main...HEAD | steward changes -
steward changes pr.diff --format text
```

Output (`json` default, or `text` as greppable `path:line` lines, escaped
as `filter`'s section says). Changed
lines are reported as closed ranges — contiguous runs stay compact no matter
how large the edit:

```json
[
  {
    "lineCount" : 3,
    "path" : "Sources/App/Greeter.swift",
    "ranges" : [
      {
        "end" : 3,
        "start" : 3
      },
      {
        "end" : 6,
        "start" : 5
      }
    ]
  }
]
```

Line numbers are **new-side** (post-PR) numbers — the same ones your build log
and GitHub's PR view use. Modified lines count as added (git represents a
modification as remove + add). Deleted and binary files never appear; renames
appear under their new path, and only if they contain edits.

### `filter` — which diagnostics should the PR show?

```sh
steward filter build.log --diff pr.diff --format github
```

The log is scanned for the de-facto standard clang format that `swiftc`,
`xcodebuild`, SwiftLint, and SwiftFormat all emit — everything else in the
log is ignored, so pipe the raw build output straight in. Colours are fine:
terminal escape codes are removed before matching, and Swift 6.4's
`swift build` colours its diagnostics even when piped.

```
/path/to/File.swift:42:13: warning: variable 'x' was never used
```

| Option | Meaning |
|---|---|
| `--tool <tool>` | Log dialect: `generic` (default, any clang-style log), `xcodebuild`, `swiftlint`, `swiftformat`, or `sonar` (a SonarQube `/api/issues/search` JSON report). Tool-specific parsers also extract the violated rule — SwiftLint rule identifier, SwiftFormat rule name, clang warning flag, Sonar rule key — into the `rule` field (and the GitHub annotation title) |
| `--format json` | Structured output for your own PR-comment bot (default) |
| `--format github` | `::warning file=…,line=…::…` workflow commands — GitHub renders these as PR annotations automatically |
| `--format text` | clang-style lines, for humans, escaped as below |
| `--repo-root <path>` | The top level of the repository the diff is of, as `git rev-parse --show-toplevel` prints it: stripped, as given and with its symbolic links resolved, from absolute log paths, so each names its changed file exactly. A directory above it can send a file's diagnostics to another file, and one below it matches nothing under it. A path under it that then names no changed file is checked against every changed path what follows the root ends with; without it, or for a path that doesn't start with it, a log path is checked against every changed path it ends with, on component boundaries |
| `--tolerance <n>` | Also keep diagnostics within *n* lines of a change. `0` (default) is right for compiler warnings; `1`–`2` helps with lints that anchor on a declaration a line or two above the edit |
| `--fail-on <severity>` | Exit 1 if anything at/above `note`/`warning`/`error` matched — lets CI blocking be scoped to *new* problems only. A diff that may be missing changed lines exits 64 with or without it, as below, as does SonarQube input that isn't valid |

Duplicate diagnostics (same file/line/message, common in multi-target
`xcodebuild` runs) are collapsed. See `steward help <subcommand>` for
the full reference.

Paths and messages come from the diff and the log, so both commands keep
them in their place. Text output writes a control character, such as a
terminal escape or a line break in a file name, as a Swift escape
(`\u{1B}`), so each entry stays on its line and can't rewrite the
terminal. It also breaks a workflow command's syntax, writing `##[` as
`#\u{23}[` and a `::` that starts a line as `\u{3A}:`, so text output in
a workflow's log holds no command. JSON writes `##[` as `\u0023#[`, the same value, so the GitHub
Actions runner reads no workflow command in it, and annotations escape
their properties and messages as GitHub documents.

### Getting the right diff

Use the **three-dot** diff against the merge base so you only see the PR's own
changes, not what happened on main since branching:

```sh
git fetch origin main
git diff --ignore-submodules=none --submodule=short origin/main...HEAD > pr.diff
```

The two flags show each submodule the pull request adds or changes,
whatever `.gitmodules` or git's settings say.

On GitHub you can also download the PR's diff directly
(`https://github.com/OWNER/REPO/pull/N.diff`, or
`gh pr diff N > pr.diff`) — same format, parses identically.

### CI recipes

**GitHub Actions — zero-infrastructure annotations.** Emit workflow commands;
GitHub attaches them to the PR's changed lines in the Files tab. The base
branch's name reaches the scripts through `env:` rather than `${{ }}`
inside `run:`, so no branch name can become part of a script:

```yaml
- env:
    BASE_REF: ${{ github.base_ref }}
  run: git fetch origin "$BASE_REF"
- run: |
    set -o pipefail
    xcodebuild build ... 2>&1 | tee "$RUNNER_TEMP/build.log"
- env:
    BASE_REF: ${{ github.base_ref }}
  run: |
    set -eo pipefail
    shallow="$(git rev-parse --is-shallow-repository)"
    test "$shallow" = false || { echo "::error::Check out with fetch-depth: 0"; exit 1; }
    base="refs/remotes/origin/$BASE_REF"
    bases="$(git merge-base --all "$base" HEAD)" \
      || { echo "::error::No merge base with $BASE_REF"; exit 1; }
    test "$(echo "$bases" | wc -l)" -eq 1 \
      || { echo "::error::More than one merge base with $BASE_REF"; exit 1; }
    root="$(git rev-parse --show-toplevel)"
    git --attr-source="$base" \
        diff --text --no-ext-diff --no-textconv --no-color \
          --ignore-submodules=none --submodule=short "$base...HEAD" -- \
      | .build/release/steward filter "$RUNNER_TEMP/build.log" --diff - \
          --repo-root "$root" --format github --fail-on error
```

The diff is the pull request's own input, so the step takes care over
how it reads it:

- `set -eo pipefail` fails the step when a command fails, `git diff`
  among them, rather than filtering an empty diff and passing. The root
  is set on a line of its own, where `set -e` covers it.
- The log is written outside the checkout, in `$RUNNER_TEMP`, so no file
  the pull request commits, such as a `build.log` that links to
  `/dev/null`, can take its place.
- The base is named by its full ref: git would take a tag named
  `origin/<base>` for the short name first.
- The three-dot diff needs the true merge base, so check out with
  `fetch-depth: 0`. In a shallow checkout git can take an earlier commit
  for the merge base, and the diff then leaves out a line the pull
  request changes back to what that commit had, so the step refuses one.
  It also refuses a pull request with more than one merge base, as
  when two branches merge each other: git would diff against one of
  them, picked by its own order. Merging the latest base branch into the
  pull request's branch leaves one. `actions/checkout`'s default for a
  pull request, its merge commit, has one, the base's tip at the time; a
  re-run after the base has moved can find two, and is refused until the
  pull request is pushed again.
- `--attr-source` reads `.gitattributes` from the base branch (git 2.41 or
  later), not from the pull request, which could add one that marks its
  files `-diff` and hide every line it changes.
- `--text` diffs every file as text, so a source file git would take for
  binary still shows its lines. `--no-ext-diff`, `--no-textconv` and
  `--no-color` keep the output a plain patch.
- `--repo-root "$root"`, the checkout's top level, strips the checkout's
  top level from the log's paths, so a path that names a changed file
  matches that file exactly.
  It is `$GITHUB_WORKSPACE` only in the default layout: with
  `actions/checkout`'s `path:`, the workspace is the directory above.
- A submodule's changes aren't in the diff: a pull request that adds or
  moves a submodule, or puts one where a directory was, shows only its
  commit. `--ignore-submodules=none --submodule=short` show each such
  submodule, whatever `.gitmodules` or git's settings say, and the step
  names it on standard error, with how many diagnostics are under it,
  and fails `--fail-on` on them as on a file kept whole.
- `steward filter` reads the diff and the log, not the checkout, so it
  follows no symbolic link: a log path that reaches a changed file
  through a link, or names it in another case on a case-insensitive
  volume, matches nothing. The diagnostics rule, in a Dangerfile, reads
  the checkout and finds those.
- The step matches each diagnostic at the path and line the tool's log
  gives, not at ones read from the source. Where a file sets the path
  and lines a compiler reports for the code after it, with Swift's
  `#sourceLocation` or C's `#line`, those are what's matched. The
  diagnostics rule starts from the same path and line, and maps them
  from the commit the log was built at to the head.

This repository's own pull requests use Steward for this:
[pr.yml](.github/workflows/pr.yml) runs [its Dangerfile](Dangerfile/)
through steward-action, which fails on build and SwiftLint warnings on the
lines a pull request changes, lists them in its comment, and annotates
each on its line.

**SonarQube.** The scanner doesn't print per-issue diagnostics, so after
your pipeline uploads the analysis, fetch the open issues back from the
server and filter them like any other input:

```sh
curl -sf -u "$SONAR_TOKEN:" \
  "$SONAR_HOST/api/issues/search?componentKeys=$PROJECT_KEY&pullRequest=$PR_NUMBER&resolved=false&ps=500" \
  > sonar.json
steward filter sonar.json --diff pr.diff --tool sonar --format github
```

(Drop `pullRequest=` when you only analyze branches.) Issue paths are
relative to `sonar.projectBaseDir`; the usual suffix matching resolves them
when that is the repo root. An issue's path is what follows its `project`
key in its `component`. In a report you build yourself without `project`,
a `:` in a file's first directory reads as part of the key, so
`app:dir:x/File.swift` reads as `x/File.swift`, and an issue on a
top-level `a:b.swift` is also reported on a changed top-level `b.swift`.
Past 500 issues the API pages (`&p=2`, …) — merge pages with
`jq -s '[.[].issues[]]' page*.json`, a shape the parser also accepts.

Both `{"issues":[]}` and `[]` are valid empty reports. If the JSON is
broken, the API returns an error body, or any issue fails to decode,
`steward filter --tool sonar` exits with code 64 even without `--fail-on`.
No partial results are emitted. The built-in rule reports one failure
and continues checking other sources. For library callers,
`SonarReportParser.finalize()` still returns an empty array on invalid input.

**Steward, or your own bot.** In a Dangerfile, Steward's
`Rule.diagnosticsOnChangedLines` does this filtering itself (see the
[quickstart](docs/quickstart.md#2-write-the-rules)). For another bot, use
`--format json` and post each entry as an inline comment via your API of
choice; `file` is repo-relative and `line` is the new-side line number,
which is exactly what the GitHub review-comment API (`side: RIGHT`)
expects.

## Using the libraries

The package exports four library products and builds on a fifth, so other
tooling — e.g. a Danger-Swift plugin — can depend on exactly the layer it
needs:

| Product | What it does |
|---|---|
| `GitDiffKit` | Unified git diffs → changed files and line ranges (`ChangedLineNumbers`, `DiffEventParser`). From the [git-diff-parser](https://github.com/marosoaie/git-diff-parser) library |
| `BuildLogKit` | Build/lint logs → diagnostics. `ClangStyleLogParser` handles any clang-style log; `XcodeLogParser`, `SwiftLintLogParser`, and `SwiftFormatLogParser` additionally extract the violated rule. All conform to `LogParsing` |
| `DiffDiagnostics` | The join: `DiagnosticMatcher` filters diagnostics to the lines a diff touches (depends on both of the above) |
| `Steward` | A pure-Swift Danger: a `Dangerfile` package's rules, and a built-in one for build and lint diagnostics on changed lines, check a pull request in GitHub Actions and post one summary comment ([quickstart](docs/quickstart.md), [design](docs/danger.md)). Re-exports `GitDiffKit` |
| `StewardTesting` | For a Dangerfile's tests: `Context.fixture(diff:files:)` builds the context a run would, with the head's files checked against the diff, and `Dangerfile.run(on:)` runs every rule against a fake host ([how to write a rule test](docs/rule-tests.md)) |

```swift
// Package.swift
.package(url: "https://github.com/marosoaie/git-diff-parser.git", .upToNextMinor(from: "0.4.0")),
.package(url: "https://github.com/marosoaie/swift-steward.git", .upToNextMinor(from: "0.6.0")),
// target dependencies (pick what you need):
.product(name: "GitDiffKit", package: "git-diff-parser"),
.product(name: "BuildLogKit", package: "swift-steward"),
.product(name: "DiffDiagnostics", package: "swift-steward"),
```

All model types are `Sendable` and the package builds with Swift 6.2 strict
concurrency.

```swift
import BuildLogKit
import DiffDiagnostics
import GitDiffKit

// Whole-string convenience — or stream chunks through a DiffEventParser
// for inputs that shouldn't be held in memory:
var parser = DiffEventParser(consumer: ChangedLineNumbers.Collector())
while let chunk = nextChunk() { parser.consume(chunk) }   // [UInt8], ArraySlice<UInt8>, or String
let changes = parser.finalize().changedLineNumbers        // == ChangedLineNumbers(diff: wholeText)

changes.contains(line: 42, in: "Sources/App/Foo.swift")   // binary search
let kept = DiagnosticMatcher.match(
    SwiftLintLogParser.diagnostics(in: lintLog),          // rule-aware
    against: changes
)
```

## Matching semantics (the fine print)

- Log paths are usually absolute (`/Users/ci/checkout/Sources/App/Foo.swift`)
  while diff paths are repo-relative (`Sources/App/Foo.swift`). The matcher
  reads a log path lexically (`src/../include/a.h` is `include/a.h`),
  strips `--repo-root`, as given and with its symbolic links resolved, and
  tries an exact match. A path that still matches no changed path exactly
  falls back to suffixes of what follows the root, or of the whole path
  for a log read without `--repo-root` or a path that doesn't start with
  it, aligned on `/` boundaries — so `FooBar.swift` never matches
  `Bar.swift` — and is checked against every changed path it ends with, so
  a file named like another can't take its diagnostics. The root must be
  the top level of the repository the diff is of: under a directory above
  it, a file named after the checkout's directory matches exactly and
  takes the real file's diagnostics, and under one below it, what follows
  the root is too short to name a changed file, so nothing matches. After a symbolic link, `..` climbs from the link's target,
  so a path with `..` is also matched as written, by suffix: a file named
  by what follows the last `..` is a candidate whatever the link. A link
  to a deeper directory isn't followed.
- A file the diff shows as binary has no changed lines to match, and a
  symbolic link the diff adds or changes puts its target's code at its
  path, so every diagnostic of either is kept, whatever its line, and the
  file is named on standard error. So are the diagnostics of a path under
  such a link, read as written from `--repo-root` or the top level. The
  command can't see the checkout, so it follows no link: a path that
  reaches a changed file through a link, or in another case on a
  case-insensitive volume, matches nothing, and a link the diff only
  renames, which has no mode line, isn't known as one. The diagnostics
  rule reads the checkout, and finds each of these.
- A tool can count line breaks that git doesn't, so in a file that holds
  one, its line numbers aren't the diff's. Every tool counts a carriage
  return that a line feed doesn't follow. SwiftLint also counts the
  carriage return of a CR LF line ending as a break of its own,
  SwiftFormat a vertical tab or a form feed between tokens, and some of
  SonarQube's analyzers U+2028, U+2029 and U+0085. A file the diff adds
  a line to, with a line break the log's `--tool` counts in a line the
  diff shows from the new side, keeps every diagnostic, whatever its
  line, and is named on standard error. For the other tools, CR LF line
  endings change nothing, and neither does a carriage return alone at
  the very end of a file. The diagnostics rule reads each changed file
  for this, up to 1 MiB each, in batches until it has read 64 MiB, past
  which it reads the lines the diff shows, and its copy in the checkout
  too, at the built commit's path for it, which the tools read: it can
  hold a break the commit doesn't, such as CR LF endings that `eol` or
  `core.autocrlf` make. It reads the checkout's copies a chunk at a
  time, in the diff's order, up to 64 MiB in all; a copy past that, or
  one that can't be read, counts as holding every kind, so where the
  changed files come to more than that, those past it are kept whole.
  The diff shows neither a file's unchanged lines nor the checkout's
  line endings, so with `--tool swiftlint`, run SwiftLint on a checkout
  whose line endings are the commit's.
- Each log is matched with the line breaks its tool counts. A build log
  that carries a linter's output, as an Xcode build phase writes it, is
  matched with a build log's; read it as that linter's report too, with
  that tool: `.swiftLint("build.log")` beside `.xcodebuild("build.log")`
  in the rule, or a second `steward filter build.log --tool swiftlint`.
  The rule checks line breaks in
  the head's copy of each file and the checkout's, so a report built at
  another commit, with `builtAt:`, is matched with those: for exact
  handling, run Steward from a checkout of the commit the report was
  built at.
- A submodule the diff adds or changes puts code under its path whose
  lines no diff here shows, so its diagnostics can't be matched. Each
  such submodule is named on standard error, with how many diagnostics
  are under it, and they fail `--fail-on` as kept ones do. A diagnostic
  already kept for a changed file never counts toward a submodule, even
  when it matched by suffix. On unchanged lines, a longer file path like
  `Sources/Lib/A.swift` also takes precedence over a submodule named
  `Lib` inside that path. The diagnostics rule gives one finding for each,
  of the kind its most severe diagnostic would have in a file kept
  whole, or a message when
  no report has one under it. The diff must show submodules as changed
  entries: make it with `git diff --ignore-submodules=none
  --submodule=short`, since a `.gitmodules` entry's `ignore`, or a
  `diff.ignoreSubmodules`, `submodule.<name>.ignore` or `diff.submodule`
  setting, can leave one out.
- A changed file whose path a log can't name so as to be read back, one
  holding a line feed, an escape character, or a part that reads as a line
  number and a severity (`:<line>: warning:`) or, at its end, as a line
  number (`notes.txt:7`), or starting with `:`, is named on standard error,
  and fails the command under `--fail-on`. A `--tool sonar` report is JSON,
  which can name any path when its issues give their `project` key, as the
  API's do.
- Duplicate diagnostics are collapsed on their complete value — same
  location but a different message or violated rule stays distinct.
- A diff that may be missing changed lines is an error for both
  commands, as a file they can't read is, with or without `--fail-on`:
  they name where it's damaged on standard error, print nothing, and
  exit with 64. The diagnostics rule fails on one too. That's a hunk
  that ends before its line counts are used up, as in a diff cut short;
  an `@@` line in a file that isn't a valid hunk header; a hunk before
  any file header, as a diff cut at its start shows; a file the parser
  leaves out, for a header too large or a combined diff against too many
  parents; an added line in a file without a new path, such as a deleted
  one, or a submodule itself in `git diff --relative=<submodule path>`;
  and a file whose `---` or `+++` line no hunk follows, since git writes
  those lines only before one. A diff cut anywhere else can't be told
  from a whole one, so exit code 0 doesn't show that a diff is whole:
  after a `diff --git`, `index`, mode or rename line, between files or
  hunks, inside a hunk's last line, or in a hunk whose line counts the
  text after the cut happens to fill, since a line without its marker is
  read as context. Damage that keeps every changed line, such as a
  context line without its space, a header value that doesn't parse, or
  an `@@` line before any file that isn't a hunk header, is read as it
  is, and a diff with no changed lines, such as an empty one, a mode
  change or a pure rename, is no error. Nor is a merge's combined diff,
  which `git show <merge>` writes, as `git diff` does during a conflict:
  the commands read no changed lines in it, so it matches nothing. Give
  them `git diff` output, and for a merge `git diff <merge>^ <merge>`. A
  patch whose commit message isn't indented, as `git format-patch` and
  `git show --format=%B` write, is refused when the message quotes part
  of a diff, a valid hunk header or a file's `---` and `+++` lines, and
  one that quotes a whole diff, or several such patches concatenated,
  can be read wrongly; `git show` and `git log -p` indent the message,
  and are read.
- Inputs stream in constant memory, with two caveats: single lines are
  processed truncated to 1 MiB, and `filter`'s memory scales with the number
  of diagnostics in the log (not the log's size).
- `remark:` (clang) is treated as `note`; clang's `fatal error:` is an
  `error`.

## Project documentation

- [INTERNALS.md](INTERNALS.md) — implementation details: streaming design,
  benchmarks, and how the parser is validated against real-world diffs.
- [AGENTS.md](AGENTS.md) — contribution conventions and coding style, written
  for humans and coding agents alike. Read it before contributing.
- [docs/github-api.md](docs/github-api.md) — the GitHub client Steward posts
  with, generated from GitHub's OpenAPI description, and how to update it.
- [SECURITY.md](SECURITY.md) — what Steward guarantees about the pull
  request's text and logs, and how to report a vulnerability.

Steward's user docs are under [Where to start](#where-to-start).

## License

[MIT](LICENSE). GitHub's REST API description, the client generated from
it, and two test fixtures come from other projects and keep their own
licences: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

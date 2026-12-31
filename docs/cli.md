# Steward CLI

[Install the CLI](../README.md#installation) or [try a sample log](first-filter.md).
The two commands read files or standard input and run without a GitHub token.

- [List changed lines](#changes--what-lines-does-the-pr-touch)
- [Filter diagnostics](#filter--which-diagnostics-should-the-pr-show)
- [Choose the diff](#getting-the-right-diff)
- [Run in CI](#ci-recipes)
- [Check matching rules and limits](diagnostics.md#matching-semantics-the-fine-print)

## `changes` — what lines does the PR touch?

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

## `filter` — which diagnostics should the PR show?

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
| `--fail-on <severity>` | Exit 1 if anything at/above `note`/`warning`/`error` matched — lets CI blocking be scoped to *new* problems only. A diff that may be missing changed lines exits 64 with or without it, as [described here](diagnostics.md#matching-semantics-the-fine-print), as does SonarQube input that isn't valid |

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

## Getting the right diff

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
`gh pr diff N > pr.diff`) when the log was built at the PR head.
If CI built a merge commit, generate the diff in that checkout with
the [GitHub Actions recipe](#ci-recipes). It compares the checked-out
`HEAD` to the merge base with the pull request's base branch.

## CI recipes

**GitHub Actions.** This example assumes a macOS runner with a full
checkout (`fetch-depth: 0`), Bash, Git 2.41+ and the CLI built at
`.build/release/steward`. Replace `xcodebuild build ...` with your build
command. The build step fails the job if the build fails. The filter
runs after a successful build to annotate changed lines. Even when the
build exits 0, `--fail-on error` fails the step if the log contains an
error on a changed line. An invalid diff can also fail the step. The base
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
[pr.yml](../.github/workflows/pr.yml) runs [its Dangerfile](../Dangerfile/)
through steward-action, which fails on build and SwiftLint warnings on the
lines a pull request changes, lists them in its comment, and annotates
each on its line.

**SonarQube.** After your pipeline uploads the analysis, fetch open
issues from the server and filter them against your diff.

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

Steward buffers the whole JSON report. After decoding it, Steward skips
issues with a non-null `resolution` or with neither `line` nor
`textRange.startLine`. These issues are valid and produce no diagnostics.

Both `{"issues":[]}` and `[]` are valid empty reports. If the JSON is
broken, the API returns an error body, or any issue fails to decode,
`steward filter --tool sonar` exits with code 64 even without `--fail-on`.
No partial results are emitted. The built-in rule reports one failure
and continues checking other sources. For library callers,
`SonarReportParser.finalize()` still returns an empty array on invalid input.

**Steward, or your own bot.** In a Dangerfile, Steward's
`Rule.diagnosticsOnChangedLines` does this filtering itself (see the
[quickstart](quickstart.md#2-write-the-rules)). For another bot, use
`--format json` and post each entry as an inline comment via your API of
choice; `file` is repo-relative and `line` is the new-side line number,
which is exactly what the GitHub review-comment API (`side: RIGHT`)
expects.

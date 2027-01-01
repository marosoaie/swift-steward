# Diagnostics on changed lines

Start with [a sample log](first-filter.md) to see how `steward filter`
uses a diff. The [CLI](cli.md) expects the diff and log to describe the
same checkout. The [Dangerfile rule](quickstart.md#2-write-the-rules)
can map diagnostics from the merge commit to the pull request head.

- [Check matching rules and limits](#matching-semantics-the-fine-print)
- [Combine diagnostics and policy rules](#combine-diagnostics-and-policy-rules)
- [Match diagnostics in Swift](#match-diagnostics-in-swift)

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
- The CLI streams diffs and text logs, truncating individual lines to
  1 MiB. It keeps changed paths and line ranges in memory. `filter`
  also retains parsed diagnostics, so memory use grows with their count.
  For SonarQube, Steward buffers the entire JSON report before decoding it.
- `remark:` (clang) is treated as `note`; clang's `fatal error:` is an
  `error`.

## Combine diagnostics and policy rules

This Dangerfile reads build and lint logs, checks for edits to an existing
`CHANGELOG.md` and asks for changes under `Tests/` when `Sources/` changes. Follow the
[quickstart](quickstart.md#2-write-the-rules) to prepare the logs.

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

The [quickstart](quickstart.md) shows how to write both logs under
the runner's temporary directory and pass `STEWARD_LOG_DIR` to the Action.
Without it, a local run of this example reads the logs from the checkout root.

A group runs its rules only when the pull request changes a file its
pattern matches, in git's `:(glob)` syntax, or when a condition of your
own holds, and the run's log names the rules it skipped.

The findings of a rule or of a group's rules, or one finding, can be
posted on their lines as review comments, which people can reply to,
instead of as annotations: `.postingReviewComments()`, or
`.postingReviewComment()` on a finding
([the quickstart](quickstart.md#2-write-the-rules) says more).
Review comments are in 0.5.0 and later; before 0.5.2, a finding with
one also keeps its annotation.

## Match diagnostics in Swift

Add the [library products](../README.md#using-the-libraries) to your
target. In this example, `nextChunk()` supplies successive chunks of the
diff until it returns `nil`, and `lintLog` holds the SwiftLint output.

```swift
import BuildLogKit
import DiffDiagnostics
import GitDiffKit

// Whole-string convenience — or stream chunks through a DiffEventParser
// for inputs that shouldn't be held in memory:
var parser = DiffEventParser(consumer: ChangedLineNumbers.Collector())
while let chunk = nextChunk() { parser.consume(chunk) }   // [UInt8], ArraySlice<UInt8>, or String
let changes = parser.finalize().changedLineNumbers        // == ChangedLineNumbers(diff: wholeText)

let touchesLine = changes.contains(line: 42, in: "Sources/App/Foo.swift")
let kept = DiagnosticMatcher.match(
    SwiftLintLogParser.diagnostics(in: lintLog),          // rule-aware
    against: changes
)
```

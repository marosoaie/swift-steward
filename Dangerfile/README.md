# Dangerfile

This repository's own pull request checks, run by Steward through
[steward-action](https://github.com/marosoaie/steward-action) in
[pr.yml](../.github/workflows/pr.yml)'s `tests-and-diagnostics` job. The
rules are in [`Sources/Dangerfile/Checks.swift`](Sources/Dangerfile/Checks.swift),
and their tests in [`Tests/DangerfileTests`](Tests/DangerfileTests).

It's the [template](../Templates/Dangerfile) a user copies, except that it
depends on the checkout it sits in (`path: ".."`) rather than on a
release, so every pull request is checked by its own Steward. The root
package never depends on it.

From the repository's root:

```sh
swift test --package-path Dangerfile   # the rules' tests
(
  directory=$(mktemp -d) || exit 1
  trap 'rm -f "$directory/build.log" "$directory/swiftlint.log" && rmdir "$directory"' EXIT
  set -o pipefail
  result=0
  swift build --build-tests 2>&1 | tee "$directory/build.log" || result=$?
  scripts/style | tee "$directory/swiftlint.log" || result=$?
  STEWARD_LOG_DIR="$directory" swift run --package-path Dangerfile Dangerfile --base origin/main || result=$?
  exit "$result"
)
```

The subshell returns a failure if any check fails. Steward still reports
diagnostics on changed lines after a failed build. CI passes a fresh directory
under `RUNNER_TEMP` to all three steps. GitHub Actions requires `STEWARD_LOG_DIR`. Without it, local runs
read both files from the repository root. A missing log fails the rule.

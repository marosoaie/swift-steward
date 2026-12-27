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
directory=$(mktemp -d) || exit 1
swift build > "$directory/build.log" 2>&1
swiftlint lint --quiet --strict > "$directory/swiftlint.log"
STEWARD_LOG_DIR="$directory" swift run --package-path Dangerfile Dangerfile --base origin/main
```

Check the build and lint exit codes separately. Run Steward even after a
failed build to see diagnostics on changed lines. CI passes a fresh directory
under `RUNNER_TEMP` to all three steps. Without `STEWARD_LOG_DIR`, local runs
read both files from the repository root. A missing log fails the rule.

# Filter a build log to changed lines

Start with two warnings in the same file. Keep **only the warning on
line 2**, the line your change adds. You can try this with a sample log
without compiling an app or writing a rule.

**You need** Git 2.41 or later with a configured name and email and the
`steward` CLI.
Filtering local files needs no token, GitHub permissions or network access.

## Get the command

If `steward --version` already prints `0.6.1`, skip this step. Otherwise
use the [installation options](../README.md#installation) or build the
example version in a temporary directory. Building needs network access
and Swift 6.2 or later on macOS 26 or later or Linux.

```sh
tool=$(mktemp -d)
git clone --depth 1 --branch v0.6.1 https://github.com/marosoaie/swift-steward.git "$tool/swift-steward"
swift build --package-path "$tool/swift-steward" --product steward
export PATH="$(swift build --package-path "$tool/swift-steward" --show-bin-path):$PATH"
steward --version
```

## Change one line in a sample repository

Run these commands in one terminal outside GitHub Actions. They create
a temporary repository with one function on `main` and add a second
function on `add-load`. Stop if any command fails. Stay in the temporary
directory for the rest of the guide.

```sh
demo=$(mktemp -d) && cd "$demo"
git init -q -b main
printf 'func existing() {}\n' > App.swift
git add App.swift
git commit -qm 'Start with one function'
git switch -c add-load
printf 'func load() {}\n' >> App.swift
git add App.swift
git commit -qm 'Add load'
```

## Compare the log with the diff

The two lines below use the same `path:line:column: severity: message`
format as a compiler log. The diff and log describe the same checkout.

```sh
printf 'App.swift:1:6: warning: existing\nApp.swift:2:6: warning: new\n' > build.log
git diff main...HEAD > change.diff
steward filter build.log --diff change.diff --format text
```

Expect exit 0 and exactly one line.

```text
App.swift:2:6: warning: new
```

The filter matches line numbers, so even an old warning will appear if
you edit its line. It doesn't need a previous build log.

## Check the result

Compare the head with itself. This time the diff is empty, so the same
log should produce no output.

```sh
git diff HEAD HEAD | steward filter build.log --diff - --format text
```

If the first run was also empty, run `git diff main...HEAD -- App.swift`.
If `load` is missing, commit the edit on `add-load` and regenerate
`change.diff`. Check that the log names the same file. For absolute paths,
pass `--repo-root "$PWD"` when the compiler ran in this checkout.

## Use your own log

Keep the build's exit status. A failed build can leave no diagnostics on
changed lines. In GitHub Actions, checkout needs `contents: read`.
The filter itself needs no write permission, even for
`--format github` annotations. See the [CI recipes](../README.md#ci-recipes)
for choosing the diff when CI builds a merge commit.

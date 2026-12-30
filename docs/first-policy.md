# Ask for tests when a source file changes

If a pull request touches `App.swift` without touching `AppTests.swift`,
show **Add a test for App.swift**. This rule checks the changed file list.
It needs no build log and works even when the project has no Swift package.

**You need** Swift 6.2 or later on macOS 26 or later or Linux, Git 2.41
or later with a configured name and email, `xargs -0` and network access
for SwiftPM. The local run needs no remote, token or GitHub permissions.

## Change one line in a sample repository

Run these commands in one terminal outside GitHub Actions. They create
a temporary repository with one function on `main` and add a second
function on `add-load`. Continue only if setup succeeded and
`git branch --show-current` prints `add-load`. Stay in this directory.

```sh
demo=$(mktemp -d) && cd "$demo" &&
git init -q -b main &&
printf 'func existing() {}\n' > App.swift &&
git add App.swift &&
git commit -qm 'Start with one function' &&
git switch -c add-load &&
printf 'func load() {}\n' >> App.swift &&
git add App.swift &&
git commit -qm 'Add load'
```

## Write the rule

The package lives beside the code it checks. The two paths in the rule
are exact, relative to the repository root. The rule considers created
and modified files. Touching a test file doesn't prove a test ran.

```sh
mkdir -p Dangerfile/Sources/Dangerfile
cat > Dangerfile/Package.swift <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Dangerfile",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/marosoaie/swift-steward.git", .upToNextMinor(from: "0.6.0")),
    ],
    targets: [
        .executableTarget(
            name: "Dangerfile",
            dependencies: [
                .product(name: "Steward", package: "swift-steward"),
            ]
        )
    ]
)
SWIFT

cat > Dangerfile/Sources/Dangerfile/Checks.swift <<'SWIFT'
import Steward

@main
struct Checks: Dangerfile {
    static var rules: [Rule] {
        Rule("Source changes need tests") { context in
            let paths = context.git.createdFiles + context.git.modifiedFiles
            guard paths.contains("App.swift"), !paths.contains("AppTests.swift") else { return [] }
            return [.warning("Add a test for App.swift")]
        }
    }
}
SWIFT
```

## Run it locally

The placeholder repository gives Steward a name for this local checkout.
Links to `example.invalid` are illustrative. This dry run posts nothing.

```sh
GITHUB_SERVER_URL=https://example.invalid GITHUB_REPOSITORY=example/demo \
  swift run --package-path Dangerfile Dangerfile --base main
```

Look for this row in the summary.

```text
| :warning: | Add a test for App.swift |
```

The edit modified `App.swift` and left `AppTests.swift` untouched.
The warning has no file location because it asks about a missing change.

## Clear the warning

Add a test file to the change. An empty file is enough to demonstrate
what this rule checks.

```sh
touch AppTests.swift
git add AppTests.swift
git commit -qm 'Add the test file'
GITHUB_SERVER_URL=https://example.invalid GITHUB_REPOSITORY=example/demo \
  swift run --package-path Dangerfile Dangerfile --base main
```

Expect **No findings**. Both runs exit 0 because a warning alone doesn't
fail a run. If the warning persists, run `git diff main...HEAD`. Steward
compares commits, so a change you only staged won't appear. Commit the
edit on `add-load` and run the check again.

## Use it on a pull request

Adapt the rule in the [quickstart package](quickstart.md#1-add-the-dangerfile-package)
and [test it with a fixture](rule-tests.md).
For a GitHub Actions `pull_request` job, grant `contents: read`
for checkout and `pull-requests: write` to post comments. Fork runs skip
posting. The job runs code from the pull request. Keep secrets out of
untrusted runs and read the [security model](quickstart.md#security-model)
before [enabling the workflow](quickstart.md#3-run-it-on-pull-requests).

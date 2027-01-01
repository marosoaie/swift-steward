# swift-steward

**Steward checks pull requests with rules you write in Swift.** Run them
locally or let GitHub Actions update one summary comment as you push.

Suppose a pull request edits `App.swift` and leaves `AppTests.swift`
alone. This rule in a Dangerfile's `rules` block asks for a test.

```swift
Rule("Source changes need tests") { context in
    let paths = context.git.createdFiles + context.git.modifiedFiles
    guard paths.contains("App.swift"), !paths.contains("AppTests.swift") else { return [] }
    return [.warning("Add a test for App.swift")]
}
```

The local run prints this row in the summary.

```text
| :warning: | Add a test for App.swift |
```

[Run the example](docs/first-policy.md) and commit `AppTests.swift` to
clear the warning. The rule checks created and modified paths. Even an empty file
satisfies it, so keep running your tests.

## Where to start

Each walkthrough uses a temporary Git repository and needs no GitHub token.

| What do you want to check? | Try it locally | What you'll see |
| --- | --- | --- |
| Which build warnings land on lines I changed? | [Filter a sample log](docs/first-filter.md) with the `steward` CLI | Only the warning on line 2 |
| Did the pull request include a test file? | [Write a rule](docs/first-policy.md) with Steward | The warning above, then a clean run |
| Which changed Swift functions lack `async`? | [Inspect declarations](docs/first-swift-rule.md) with StewardSwift | A warning on `load` at `App.swift:2` |

## Run rules on GitHub

A Dangerfile is a Swift package that lives in your repository. It runs
without Node or a separate CLI install. You need Swift 6.2 or later
on Linux or macOS 26+, Git 2.41+ and `xargs -0`.

1. [Copy the starter package](docs/quickstart.md#1-add-the-dangerfile-package)
   and [write a rule](docs/quickstart.md#2-write-the-rules).
2. [Test with a fixture](docs/rule-tests.md) or
   [run against local commits](docs/quickstart.md#a-dry-run).
3. Review the [security model](docs/quickstart.md#security-model) before
   [setting up GitHub Actions](docs/quickstart.md#3-run-it-on-pull-requests)
   with [steward-action](https://github.com/marosoaie/steward-action).

**Permissions and trust.** The `pull_request` job runs code from the
pull request, including the rules themselves. That code can read the job
token. Review workflow and rule changes, and keep secrets out of untrusted
runs. Grant `contents: read` for checkout and `pull-requests: write` for
comments. [Fork runs skip posting](docs/quickstart.md#permissions).

**What gets reported.** Findings on changed lines can appear as annotations
or [inline review comments](docs/quickstart.md#2-write-the-rules).
A warning alone leaves the check green. You can
[combine build and lint checks with your own rules](docs/diagnostics.md#combine-diagnostics-and-policy-rules).
Keep the build's exit status too. A build can fail outside the changed lines.

## The `steward` command

The CLI works directly with diffs and logs. You can skip the Dangerfile
for this path.

<a name="changes--what-lines-does-the-pr-touch"></a>
<a name="filter--which-diagnostics-should-the-pr-show"></a>

- [`steward changes`](docs/cli.md#changes--what-lines-does-the-pr-touch) lists added and modified lines.
- [`steward filter`](docs/cli.md#filter--which-diagnostics-should-the-pr-show) keeps diagnostics on those lines. An old warning can reappear when you edit its line.

### Installation

The [Homebrew formula](https://github.com/marosoaie/homebrew-tap/blob/HEAD/Formula/steward.rb)
builds from source and requires macOS 26+ and Xcode 26+.

```sh
brew tap marosoaie/tap
brew trust marosoaie/tap   # one-time; Homebrew 6 gates third-party taps
brew install marosoaie/tap/steward
```

The tool used to be called `git-diff-parser`. `brew upgrade` moves an
existing `git-diff-parser` install over to `steward`. Scripts and workflows
that call the old name need updating.

[Releases](https://github.com/marosoaie/swift-steward/releases) include
arm64 macOS binaries and SHA-256 checksums. The binaries are unnotarized,
so Gatekeeper may block a browser download. For `curl`, copy the ZIP and
`.zip.sha256` links from the release's **Assets** list and run
`curl -fLO "URL"` for each link in an empty directory. Alternatively,
use the GitHub CLI command below.

```sh
gh release download -R marosoaie/swift-steward -p '*macos-arm64.zip*'
```

With either method, check the download for corruption in the same directory.

```sh
shasum -a 256 -c *.zip.sha256
```

Expect the ZIP filename followed by `OK`. Extract it with `unzip *.zip`.
The executable is `./steward`.

To build from a checkout with Swift 6.2+ on Linux or macOS 26+, run
`swift build -c release` and use `.build/release/steward`.

<a name="getting-the-right-diff"></a>
<a name="matching-semantics-the-fine-print"></a>

### CI recipes

For GitHub annotations, pass `--format github` to `steward filter`.
Use a diff that matches the checkout you built. See
[choosing the diff](docs/cli.md#getting-the-right-diff),
[CI recipes](docs/cli.md#ci-recipes) and
[path and line matching limits](docs/diagnostics.md#matching-semantics-the-fine-print).

## Using the libraries

Use `Steward` to write rules and `StewardTesting` for their tests.
For your own tools, [parse logs and match diagnostics](docs/diagnostics.md#match-diagnostics-in-swift)
with `BuildLogKit` and `DiffDiagnostics`. For diff parsing alone, use
[GitDiffKit](https://github.com/marosoaie/git-diff-parser).

Before 1.0, minor releases can break compatibility. Use `.upToNextMinor`
in `Package.swift` to stay within one minor release. Put the packages in
the package dependencies and the products in your target dependencies.

```swift
// Package.swift
.package(url: "https://github.com/marosoaie/git-diff-parser.git", .upToNextMinor(from: "0.4.0")),
.package(url: "https://github.com/marosoaie/swift-steward.git", .upToNextMinor(from: "0.6.0")),
// target dependencies (pick what you need):
.product(name: "GitDiffKit", package: "git-diff-parser"),
.product(name: "BuildLogKit", package: "swift-steward"),
.product(name: "DiffDiagnostics", package: "swift-steward"),
```

## Project documentation

- [Migrate from danger-swift](docs/migrating-from-danger-swift.md)
- [Steward design](docs/danger.md) and [implementation notes](INTERNALS.md)
- [GitHub client generation](docs/github-api.md)
- [Contributing](AGENTS.md) and [security policy](SECURITY.md)

## License

[MIT](LICENSE). GitHub's REST API description, the client generated from
it, and two test fixtures come from other projects and keep their own
licences: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

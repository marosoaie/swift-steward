# Check a changed Swift declaration

Both functions in this example are synchronous. A rule asks for `async`
only on the function your change adds. Expect **Make load async** on
`App.swift:2`. The rule uses syntax alone. It cannot tell whether a function
actually needs to be asynchronous.

**You need** Swift 6.2 or later on macOS 26 or later or Linux, Git 2.41
or later with a configured name and email, `xargs -0` and network access
for SwiftPM. The local run needs no remote, token or GitHub permissions.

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

## Write the rule

StewardSwift provides `Rule.swiftSource` and re-exports Steward. The
first build also compiles SwiftSyntax, which can take several minutes.

```sh
mkdir -p Dangerfile/Sources/Dangerfile
cat > Dangerfile/Package.swift <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Dangerfile",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/marosoaie/swift-steward.git", exact: "0.6.1"),
        .package(url: "https://github.com/marosoaie/steward-lang-swift.git", exact: "0.7.0"),
    ],
    targets: [
        .executableTarget(
            name: "Dangerfile",
            dependencies: [
                .product(name: "Steward", package: "swift-steward"),
                .product(name: "StewardSwift", package: "steward-lang-swift"),
            ]
        )
    ]
)
SWIFT

cat > Dangerfile/Sources/Dangerfile/Checks.swift <<'SWIFT'
import StewardSwift

@main
struct Checks: Dangerfile {
    static var rules: [Rule] {
        Rule.swiftSource("Async functions", in: "App.swift") { file in
            file.functions
                .filter { !$0.isAsync }
                .map { .warning("Make \($0.name) async", at: $0.location) }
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

Look for this row in the summary. The commit hash in the link will vary.

```text
| :warning: | Make load async<br>[`App.swift:2`](https://example.invalid/example/demo/blob/…/App.swift#L2) |
```

`file.functions` includes both functions. The default scope keeps findings
on changed declarations, so `existing` gets no warning. A syntax error or
parser refusal can cause a skip. Read the skip message before treating an
empty result as a pass.

## Clear the warning

Make the new declaration asynchronous and commit the edit.

```sh
printf 'func existing() {}\nfunc load() async {}\n' > App.swift
git add App.swift
git commit -qm 'Make load async'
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
Include the [StewardSwift dependency](quickstart.md#rules-about-swift-source)
in that package too. For a GitHub Actions `pull_request` job, grant `contents: read`
for checkout and `pull-requests: write` to post comments. Fork runs skip
posting. The job runs code from the pull request. Keep secrets out of
untrusted runs and read the [security model](quickstart.md#security-model)
before [enabling the workflow](quickstart.md#3-run-it-on-pull-requests).

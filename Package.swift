// swift-tools-version: 6.2
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .strictMemorySafety(),
]

let package = Package(
    name: "swift-steward",
    // GitDiffKit needs the 26 releases, whose standard library has
    // `Span`; Linux has no floor.
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "BuildLogKit", targets: ["BuildLogKit"]),
        .library(name: "DiffDiagnostics", targets: ["DiffDiagnostics"]),
        .executable(name: "steward", targets: ["StewardCLI"]),
        // A Dangerfile package's executable depends on Steward, and its
        // tests on StewardTesting (docs/danger.md, section 8).
        .library(name: "Steward", targets: ["Steward"]),
        .library(name: "StewardTesting", targets: ["StewardTesting"]),
    ],
    dependencies: [
        // GitDiffKit, one minor release: a 0.x minor may break the API a
        // released Steward builds against. Tagged versions only: SwiftPM
        // rejects branch and revision dependencies underneath a versioned
        // package.
        .package(url: "https://github.com/marosoaie/git-diff-parser.git", .upToNextMinor(from: "0.4.0")),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        // The GitHub client target only (decision 5). The generator itself
        // lives in Tooling/Package.swift, so packages that depend on this one
        // never build it.
        .package(url: "https://github.com/apple/swift-openapi-runtime.git", from: "1.13.3"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession.git", from: "1.4.0"),
    ],
    targets: [
        // Chunk-to-line plumbing for the streaming log parsers; internal to
        // the package (not a product). The library keeps its own copy inside
        // GitDiffKit, so its public API stays diff-only.
        .target(
            name: "StreamParsing",
            swiftSettings: swiftSettings
        ),
        // The release version, in one place: `steward --version` prints it
        // and Steward's reports name it, so a release bumps it once. Internal
        // to the package (not a product), like StreamParsing.
        .target(
            name: "StewardVersion",
            swiftSettings: swiftSettings
        ),
        // Escaping for output: workflow commands' text for the GitHub
        // Actions runner, and control characters for a terminal. Shared by
        // Steward's log and the `steward` command; internal to the package
        // (not a product), like StreamParsing.
        .target(
            name: "OutputEscaping",
            swiftSettings: swiftSettings
        ),
        // Build/lint logs → diagnostics, with tool-specific parsers for
        // xcodebuild, SwiftLint, and SwiftFormat.
        .target(
            name: "BuildLogKit",
            dependencies: ["StreamParsing"],
            swiftSettings: swiftSettings
        ),
        // The join: which diagnostics land on lines a diff touches.
        .target(
            name: "DiffDiagnostics",
            dependencies: [
                .product(name: "GitDiffKit", package: "git-diff-parser"),
                "BuildLogKit",
            ],
            swiftSettings: swiftSettings
        ),
        // The `steward` command. Not named after its product: a module
        // `steward` would collide with the `Steward` library module
        // on case-insensitive file systems.
        .executableTarget(
            name: "StewardCLI",
            dependencies: [
                .product(name: "GitDiffKit", package: "git-diff-parser"),
                "BuildLogKit",
                "DiffDiagnostics",
                "OutputEscaping",
                "StewardVersion",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: swiftSettings
        ),
        // The host seam: what Steward needs from the service hosting a pull
        // request, with no dependencies, so rules and fakes never pull in
        // the GitHub client.
        .target(
            name: "PullRequestHosting",
            swiftSettings: swiftSettings
        ),
        // The GitHub REST client, and GitHubHost, its PullRequestHosting
        // implementation. Generated/ is written by
        // Tooling/generate-github-api.sh from Specs/github and committed; CI
        // fails when it drifts from what the pipeline produces. The strict
        // settings hold for it too: the generator config and two spec fixes
        // keep it warning-free.
        .target(
            name: "GitHubAPI",
            dependencies: [
                "PullRequestHosting",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            swiftSettings: swiftSettings
        ),
        // Steward, the pure-Swift Danger (docs/danger.md): the DSL, the
        // context rules see, the runner, which checks a pull request in CI
        // and posts its summary, or prints it in a dry run, and the built-in
        // rule that reports build and lint diagnostics on changed lines. It
        // re-exports GitDiffKit and PullRequestHosting, so a Dangerfile
        // imports only Steward.
        .target(
            name: "Steward",
            dependencies: [
                .product(name: "GitDiffKit", package: "git-diff-parser"),
                "BuildLogKit",
                "DiffDiagnostics",
                "PullRequestHosting",
                "GitHubAPI",
                "OutputEscaping",
                "StewardVersion",
            ],
            swiftSettings: swiftSettings
        ),
        // Rule tests for a Dangerfile: contexts from fixture diffs, and a
        // fake host that records what a whole run posts. It re-exports
        // Steward, so a test imports only StewardTesting and the
        // Dangerfile's own module.
        .target(
            name: "StewardTesting",
            dependencies: [
                "Steward",
                // The sentence that says where a diff is damaged.
                "DiffDiagnostics",
                // The size GitHub takes, for the fake host's default.
                "GitHubAPI",
            ],
            swiftSettings: swiftSettings
        ),
        // A Dangerfile as a repository would write one, built for the
        // end-to-end tests, which run it as its own process and import its
        // rules. Not a product, so packages that depend on this one never
        // build it. It depends on Steward alone, as a Dangerfile would, so it
        // only builds while Steward re-exports what a rule reads.
        .executableTarget(
            name: "DangerfileFixture",
            dependencies: ["Steward"],
            path: "Tests/DangerfileFixture",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "StewardTests",
            dependencies: [
                "Steward",
                "StewardTesting",
                "DangerfileFixture",
                // `steward filter`, the oracle for the diagnostics rule.
                "StewardCLI",
                "StewardVersion",
                "OutputEscaping",
                .product(name: "GitDiffKit", package: "git-diff-parser"),
                "BuildLogKit",
                "DiffDiagnostics",
                "PullRequestHosting",
                // Hosts on fixture transports, so a run's requests are
                // checked, and a dry run is shown to make none.
                "GitHubAPI",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: swiftSettings
        ),
        // StewardTesting as a Dangerfile's tests use it: through its public
        // API alone, on the fixture Dangerfile's rules.
        .testTarget(
            name: "StewardTestingTests",
            dependencies: [
                "StewardTesting",
                "DangerfileFixture",
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "GitHubAPITests",
            dependencies: [
                "GitHubAPI",
                "PullRequestHosting",
                // The live write test's review comment goes on a line its diff shows.
                .product(name: "GitDiffKit", package: "git-diff-parser"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                // The opt-in live tests' transport.
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SwiftStewardTests",
            dependencies: [
                .product(name: "GitDiffKit", package: "git-diff-parser"),
                "BuildLogKit",
                "DiffDiagnostics",
                "StewardVersion",
                // Steward's diagnostics rule, checked against `steward
                // filter` on the real logs here.
                "Steward",
                // The commands' diff reader, fed in chunks of a test's size.
                "StewardCLI",
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: swiftSettings
        ),
    ]
)

import StewardTesting

/// A Dangerfile with only the built-in diagnostics rule, on the
/// workspace's `build.log`.
struct BuildChecks: Dangerfile {
    static var rules: [Rule] {
        Rule.diagnosticsOnChangedLines(in: [.xcodebuild("build.log")])
    }
}

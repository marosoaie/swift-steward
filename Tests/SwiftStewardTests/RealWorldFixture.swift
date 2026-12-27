import Foundation

/// Large diffs from notorious open-source projects, used to run the tool
/// against real-world input at scale.
enum RealWorldFixture: String, CaseIterable, Sendable {
    /// The Linux kernel v6.6 → v6.7 release patch from kernel.org —
    /// ~70 MB uncompressed, 12k files, ~900k added lines.
    case linuxKernel = "linux-6.6-to-6.7"
    /// GitHub's compare diff for redis 7.0.0 → 7.2.0 — ~7.6 MB, 1.1k files,
    /// includes renames.
    case redis = "redis-7.0.0-to-7.2.0"
    /// GitHub's compare diff for swift-argument-parser 1.0.0 → 1.5.0.
    case swiftArgumentParser = "swift-argument-parser-1.0.0-to-1.5.0"

    var remoteURL: URL {
        switch self {
        case .linuxKernel:
            URL(string: "https://cdn.kernel.org/pub/linux/kernel/v6.x/patch-6.7.xz")!
        case .redis:
            URL(string: "https://github.com/redis/redis/compare/7.0.0...7.2.0.diff")!
        case .swiftArgumentParser:
            URL(string: "https://github.com/apple/swift-argument-parser/compare/1.0.0...1.5.0.diff")!
        }
    }

    var remoteIsXZCompressed: Bool {
        self == .linuxKernel
    }
}

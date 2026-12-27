import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Materializes fixtures as uncompressed diff files on disk from a cached
/// download, fetching from the canonical remote URL on a cache miss.
enum RealWorldFixtureStore {
    static let cacheDirectory = platformCacheRoot
        .appendingPathComponent("git-diff-parser-tests", isDirectory: true)

    private static var platformCacheRoot: URL {
        #if canImport(Darwin)
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        xdgCacheHome(
            environment: ProcessInfo.processInfo.environment,
            fallbackHome: FileManager.default.homeDirectoryForCurrentUser,
        )
        #endif
    }

    /// `$XDG_CACHE_HOME`, or `$HOME/.cache` when it is unset, following the
    /// XDG Base Directory spec, which says to ignore relative paths.
    ///
    /// `fallbackHome` stands in for a missing `HOME`. It isn't consulted
    /// first because Foundation on Linux reads the passwd entry and ignores
    /// `HOME`, unlike the shell's `~` that CI caches expand.
    static func xdgCacheHome(environment: [String: String], fallbackHome: URL) -> URL {
        func absoluteDirectory(_ variable: String) -> URL? {
            environment[variable].flatMap { path in
                path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
            }
        }
        return absoluteDirectory("XDG_CACHE_HOME")
            ?? (absoluteDirectory("HOME") ?? fallbackHome).appendingPathComponent(".cache", isDirectory: true)
    }

    static func localDiffURL(for fixture: RealWorldFixture) async throws -> URL {
        let cached = cacheDirectory.appendingPathComponent(fixture.rawValue + ".diff")
        if FileManager.default.fileExists(atPath: cached.path) {
            // A crashed earlier run or a failed download must not poison
            // every subsequent run: re-validate before trusting the cache.
            if
                let head = try? FileHandle(forReadingFrom: cached).read(upToCount: 4096),
                looksLikeDiff(head) {
                return cached
            }
            try? FileManager.default.removeItem(at: cached)
        }
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let raw = try await download(fixture.remoteURL)
        let diff = fixture.remoteIsXZCompressed ? try decompressXZ(raw) : raw
        try validate(diff, from: fixture.remoteURL.absoluteString)
        try diff.write(to: cached, options: .atomic)
        return cached
    }

    private static func looksLikeDiff(_ head: Data?) -> Bool {
        guard let head, !head.isEmpty else { return false }
        return head.contains(Data("diff --git".utf8))
    }

    /// Refuses to cache a payload that is not actually a diff (error pages,
    /// truncated downloads), with a hint for manual remediation.
    private static func validate(_ diff: Data, from source: String) throws {
        guard looksLikeDiff(diff.prefix(4096)) else {
            throw FixtureError("""
                payload from \(source) does not look like a unified diff; \
                if a corrupt file was cached, delete \(cacheDirectory.path) and re-run
                """)
        }
    }

    private static func decompressXZ(_ data: Data) throws -> Data {
        #if canImport(Darwin)
        try (data as NSData).decompressed(using: .lzma) as Data
        #else
        // swift-corelibs-foundation has no Compression framework; use xz(1).
        // In the temporary folder, so a killed run can't leave it in the cache.
        let compressed = FileManager.default.temporaryDirectory
            .appendingPathComponent("git-diff-parser-tests-\(UUID().uuidString).xz")
        try data.write(to: compressed)
        defer { try? FileManager.default.removeItem(at: compressed) }
        return try Subprocess.output(of: ["xz", "--decompress", "--stdout", compressed.path])
        #endif
    }

    private static func download(_ url: URL) async throws -> Data {
        var lastError: (any Error)?
        for attempt in 1...3 {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, !data.isEmpty else {
                    throw FixtureError("GET \(url) returned status \(status)")
                }
                return data
            } catch {
                lastError = error
                if attempt < 3 {
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
        throw FixtureError("failed to download \(url): \(lastError.map(String.init(describing:)) ?? "unknown error")")
    }
}

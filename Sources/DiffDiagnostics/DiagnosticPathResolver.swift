import BuildLogKit
import Foundation

/// Resolves the paths diagnostics carry, usually absolute, to the
/// repository-relative paths a diff uses: the matching behind
/// `DiagnosticMatcher`, for callers that resolve before they match, such as
/// one that maps lines from one tree to another first.
///
/// A log path is read lexically first: `.` and empty components are
/// dropped and each `..` takes back the component before it, so a header a
/// compiler names as `src/../include/a.h` is `include/a.h`. After a
/// symbolic link, though, `..` climbs from the link's target, so a path
/// with `..` is matched as written too, by suffix: a file whose path is
/// what follows the last `..` is then a candidate whatever the link. A
/// link to a deeper directory isn't followed, unless the caller can follow
/// it (below).
/// It then resolves to itself, once a repository root is stripped from its
/// start, when that is one of the known paths. Otherwise it resolves to
/// every known path it ends with, aligned on a `/` so that `Bar.swift`
/// doesn't match `FooBar.swift`; so the root is rarely needed, and a known
/// path that only ends like another can't take that one's diagnostics. A
/// caller that can see the checkout passes `existsInCheckout`, so that a
/// path naming a file of its own resolves exactly, and never by suffix: an
/// untouched `Other/Foo.swift` then can't land on a changed `Foo.swift`.
/// One that can also follow symbolic links passes `realPathInCheckout`: a
/// path naming a file in the checkout, its links followed as the system
/// follows them, is then that file, and the lexical reading is the
/// fallback for a path that names none.
/// Results are cached per log path, so a long log costs one scan of the
/// known paths for each distinct path it names.
package struct DiagnosticPathResolver: Sendable {
    private let paths: Set<String>
    /// Known paths that resolve only when a log path names them exactly.
    private let exactPaths: Set<String>
    /// The repository roots, each ending in `/`, longest first.
    private let roots: [String]
    private let existsInCheckout: (@Sendable (String) -> Bool)?
    private let realPathInCheckout: (@Sendable (String) -> String?)?
    private var resolved: [String: [String]] = [:]

    /// Creates a resolver that resolves log paths to `paths`, stripping
    /// whichever of `repoRoots`, the checkout's directory as a log may
    /// spell it, a log path starts with. `existsInCheckout` says whether a
    /// path, once the root is stripped, names a file in the checkout; one
    /// that does and isn't among `paths` resolves to nothing. A path in
    /// `exactPaths` resolves only when a log path names it exactly, never
    /// by suffix. `realPathInCheckout` gives the checkout's path of the
    /// file a log path names, its symbolic links followed, or nil when
    /// there's none.
    package init(
        paths: some Sequence<String>,
        exactPaths: some Sequence<String> = [],
        repoRoots: [String] = [],
        existsInCheckout: (@Sendable (String) -> Bool)? = nil,
        realPathInCheckout: (@Sendable (String) -> String?)? = nil,
    ) {
        self.paths = Set(paths)
        self.exactPaths = Set(exactPaths)
        // A root that reads as nothing, such as `.`, would be `/`, and strip
        // the start of every absolute path.
        roots = Set(repoRoots.map { Self.normalized($0) }.filter { !$0.isEmpty })
            .map { $0.hasSuffix("/") ? $0 : $0 + "/" }
            .sorted { $0.count > $1.count }
        self.existsInCheckout = existsInCheckout
        self.realPathInCheckout = realPathInCheckout
    }

    /// `logPath` with its `.` and empty components dropped and its `..`
    /// kept, from the repository's top level: with a root stripped from
    /// its start, or as it is when relative; nil when it's absolute and
    /// starts with no root.
    package func pathFromRoot(of logPath: String) -> String? {
        let path = Self.withoutDots(logPath)
        if let root = roots.first(where: { path.hasPrefix($0) }) { return String(path.dropFirst(root.count)) }
        return Self.isAbsolute(path) ? nil : path
    }

    /// The known paths `logPath` names: one, when it names it exactly, and
    /// every known path it ends with otherwise, sorted; none when it names
    /// none of them.
    package mutating func resolve(_ logPath: String) -> [String] {
        if let cached = resolved[logPath] { return cached }
        let paths = resolvedUncached(logPath)
        resolved[logPath] = paths
        return paths
    }

    private func resolvedUncached(_ logPath: String) -> [String] {
        if let real = realPathInCheckout?(logPath) { return candidates(for: real) }
        let lexical = candidates(for: Self.normalized(logPath))
        // After a symbolic link, `..` climbs from the link's target, which
        // the lexical reading can't know: the path as written is matched
        // too, so a file named by what follows the last `..` is a candidate.
        guard Self.components(of: logPath).contains("..") else { return lexical }
        return Set(lexical).union(candidates(for: Self.withoutDots(logPath))).sorted()
    }

    /// `path` with its `.` and empty components dropped and its `..` kept.
    package static func withoutDots(_ path: String) -> String {
        (isAbsolute(path) ? "/" : "") + components(of: path).filter { $0 != "." }.joined(separator: "/")
    }

    /// The parts of `path` between its `/`s, split as the system splits
    /// it, by byte: a `/` that a combining mark follows, which with it is
    /// one `Character`, still separates.
    package static func components(of path: String) -> [Substring] {
        path.unicodeScalars.split(separator: "/").map { Substring($0) }
    }

    private static func isAbsolute(_ path: String) -> Bool {
        path.utf8.first == UInt8(ascii: "/")
    }

    /// The known paths `logPath` names: what follows a root, when known;
    /// none, when that names another file in the checkout; and otherwise
    /// every known path what follows the root ends with, or the whole of
    /// `logPath` when it starts with no root. A path under the root never
    /// reaches into the root's own components, so a file at the top level
    /// can't take the diagnostics of a changed file of the same name in a
    /// directory named like the root's last.
    private func candidates(for logPath: String) -> [String] {
        let path = roots.first { logPath.hasPrefix($0) }.map { String(logPath.dropFirst($0.count)) } ?? logPath
        if paths.contains(path) || exactPaths.contains(path) { return [path] }
        if existsInCheckout?(path) == true { return [] }
        return paths.filter { path == $0 || path.hasSuffix("/" + $0) }.sorted()
    }

    /// `path` read lexically: `.` and empty components dropped, and each
    /// `..` taking back the component before it. A `..` with nothing before
    /// it stays in a relative path and goes in an absolute one, as at `/`,
    /// so a path never climbs above where it starts.
    package static func normalized(_ path: String) -> String {
        let isAbsolute = isAbsolute(path)
        let components = components(of: path).reduce(into: [Substring]()) { kept, component in
            switch component {
            case ".":
                break
            case "..":
                if let last = kept.last, last != ".." {
                    kept.removeLast()
                } else if !isAbsolute {
                    kept.append(component)
                }
            default:
                kept.append(component)
            }
        }
        return (isAbsolute ? "/" : "") + components.joined(separator: "/")
    }

    /// The spellings a log may give the directory at `path`: as given, and
    /// with its symbolic links resolved. On macOS, Foundation's resolution
    /// also drops a leading `/private`, so `/private/tmp/x` gives `/tmp/x`,
    /// the spelling a shell started in `/tmp/x` prints; the physical one,
    /// `/private/tmp/x`, is a spelling too. An empty path, which a failed
    /// `$(git rev-parse --show-toplevel)` gives, has none: Foundation would
    /// read it as the working directory.
    package static func spellings(of path: String) -> [String] {
        guard !path.isEmpty else { return [] }
        let resolve = { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().path }
        let resolved = resolve(path)
        let physical = "/private" + resolved
        let isPhysical = resolve(physical) == resolved && FileManager.default.fileExists(atPath: physical)
        return [path, resolved, isPhysical ? physical : path].reduce(into: []) { spellings, spelling in
            if !spellings.contains(spelling) { spellings.append(spelling) }
        }
    }

    /// Whether a line-oriented log that names `path` can't be read back as
    /// naming it: whether a diagnostic line naming it, absolute or from the
    /// top level, with a column or without one, as SwiftLint writes a
    /// violation that has none, doesn't parse to that path. So it is when
    /// the path holds a line feed, which ends the log's line, an escape
    /// character, which starts a terminal escape that is removed with what
    /// follows, or a part that reads as a diagnostic's place and severity
    /// (`:<line>: warning:`), or as its line (`notes.txt:7`), where the
    /// parser ends the path, or when it starts with `:`, where no path
    /// starts. A diagnostic in such a file goes to another path or to none,
    /// so it can't be matched to the file's lines.
    package static func isUnreadableInLogs(_ path: String) -> Bool {
        // Printable ASCII without a colon is read back whole, each byte a
        // character of its own, without a parser and its regex for each.
        guard !path.utf8.allSatisfy({ (0x20...0x7E).contains($0) && $0 != UInt8(ascii: ":") }) else {
            return false
        }
        let spellings = ["/\(path)", path]
        var parser = ClangStyleLogParser()
        for spelling in spellings {
            parser.consume("\(spelling):1:1: warning: w\n\(spelling):1: warning: w\n")
        }
        return parser.finalize().map(\.path) != spellings.flatMap { [$0, $0] }
    }
}

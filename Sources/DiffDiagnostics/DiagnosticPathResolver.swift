import Foundation

/// Resolves the paths diagnostics carry, usually absolute, to the
/// repository-relative paths a diff uses: the matching behind
/// `DiagnosticMatcher`, for callers that resolve before they match, such as
/// one that maps lines from one tree to another first.
///
/// A log path is read lexically first: `.` and empty components are
/// dropped and each `..` takes back the component before it, so a header a
/// compiler names as `src/../include/a.h` is `include/a.h`.
/// It then resolves to itself, once a repository root is stripped from its
/// start, when that is one of the known paths. Otherwise it resolves to
/// every known path it ends with, aligned on a `/` so that `Bar.swift`
/// doesn't match `FooBar.swift`; so the root is rarely needed, and a known
/// path that only ends like another can't take that one's diagnostics. A
/// caller that can see the checkout passes `existsInCheckout`, so that a
/// path naming a file of its own resolves exactly, and never by suffix: an
/// untouched `Other/Foo.swift` then can't land on a changed `Foo.swift`.
/// Results are cached per log path, so a long log costs one scan of the
/// known paths for each distinct path it names.
package struct DiagnosticPathResolver: Sendable {
    private let paths: Set<String>
    /// The repository roots, each ending in `/`, longest first.
    private let roots: [String]
    private let existsInCheckout: (@Sendable (String) -> Bool)?
    private var resolved: [String: [String]] = [:]

    /// Creates a resolver that resolves log paths to `paths`, stripping
    /// whichever of `repoRoots`, the checkout's directory as a log may
    /// spell it, a log path starts with. `existsInCheckout` says whether a
    /// path, once the root is stripped, names a file in the checkout; one
    /// that does and isn't among `paths` resolves to nothing.
    package init(
        paths: some Sequence<String>,
        repoRoots: [String] = [],
        existsInCheckout: (@Sendable (String) -> Bool)? = nil
    ) {
        self.paths = Set(paths)
        roots = Set(repoRoots.map { Self.normalized($0) }.map { $0.hasSuffix("/") ? $0 : $0 + "/" })
            .sorted { $0.count > $1.count }
        self.existsInCheckout = existsInCheckout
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
        let normalized = Self.normalized(logPath)
        let path = roots.first { normalized.hasPrefix($0) }.map { String(normalized.dropFirst($0.count)) } ?? normalized
        if paths.contains(path) { return [path] }
        if existsInCheckout?(path) == true { return [] }
        return paths.filter { path == $0 || path.hasSuffix("/" + $0) }.sorted()
    }

    /// `path` read lexically: `.` and empty components dropped, and each
    /// `..` taking back the component before it. A `..` with nothing before
    /// it stays in a relative path and goes in an absolute one, as at `/`,
    /// so a path never climbs above where it starts.
    package static func normalized(_ path: String) -> String {
        let isAbsolute = path.hasPrefix("/")
        let components = path.split(separator: "/").reduce(into: [Substring]()) { kept, component in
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
    /// also drops a leading `/private`, so `/private/tmp/x` gives `/tmp/x`
    /// too, the spelling a shell started in `/tmp/x` prints.
    package static func spellings(of path: String) -> [String] {
        let resolved = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().path
        return resolved == path ? [path] : [path, resolved]
    }

    /// Whether a line-oriented log that names `path` can be read back as
    /// naming it. It can't when the path holds a line feed, which ends the
    /// log's line, or an escape character, which starts a terminal escape
    /// that is removed with what follows; or a part that reads as a
    /// diagnostic's line and severity (`:<line>: warning:`), where a reader
    /// ends the path. A diagnostic in such a file goes to another path or
    /// to none, so it can't be matched to the file's lines. Other control
    /// characters, such as a tab, are read as part of the path.
    package static func isUnreadableInLogs(_ path: String) -> Bool {
        path.unicodeScalars.contains { $0 == "\n" || $0 == "\u{1B}" }
            || path.contains(#/:\d+(?::\d+)?:\s*(?:fatal error|error|warning|note|remark):/#)
    }
}

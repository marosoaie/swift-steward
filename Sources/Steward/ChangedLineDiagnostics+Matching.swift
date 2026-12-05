import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit

extension ChangedLineDiagnostics {
    /// What becomes of `diagnostics` against the lines `changes` adds.
    ///
    /// Log paths resolve against the pull request's paths and every path
    /// the line map knows, so a file the base renamed is found under its
    /// built path. Its head path, which the built commit doesn't have, is
    /// matched only when a log names it exactly: a log from the built
    /// commit that ends with it names another file. A path naming a file in
    /// the checkout, its symbolic links followed and each `..` taken as the
    /// system takes it, is that file, and so is one that names it once
    /// `workspace` is stripped, as given or with its symbolic links
    /// resolved; any other resolves as
    /// `steward filter --repo-root <workspace>` resolves it, to every known
    /// path it ends with, each checked.
    static func matched(
        _ diagnostics: [Diagnostic],
        lineMap: LineMap,
        changes: ChangedLineNumbers,
        workspace: String,
        wholeFiles: Set<String> = [],
        lineBroken: Set<String> = [],
        links: Set<String> = []
    ) -> Matches {
        // Kept files are known paths even with no changed line, as a
        // binary one has.
        let changed = Set(changes.files.keys).union(wholeFiles)
        var resolver = resolver(known: changed, lineMap: lineMap, workspace: workspace)
        // A changed file the line map can't map, binary or with a hunk cut
        // short, keeps its built lines: which head lines they are isn't
        // known.
        let unmapped = Set(lineMap.files.values.compactMap { $0.shifts == nil ? $0.headPath : nil })
            .intersection(changed)
        // Where each log path through a link the pull request adds or
        // changes is kept: the pull request put that code there, whatever
        // the link's target.
        let linkPlaces = placesThroughLinks(of: diagnostics, links: links, resolver: resolver, workspace: workspace)
        let linked = Set(linkPlaces.values)
        let isKept = { (path: String) in
            wholeFiles.contains(path) || unmapped.contains(path) || linked.contains(path)
        }
        // A diagnostic whose path resolves to none of these is in a file
        // that neither side changed: its lines are the head's, and none of
        // them is on a changed line.
        let located = diagnostics.compactMap { diagnostic -> (Diagnostic, [Location?])? in
            guard let path = diagnostic.path, let line = diagnostic.line else { return nil }
            if let place = linkPlaces[path] { return (diagnostic, [Location(path: place, line: line)]) }
            let paths = resolver.resolve(path)
            // Two built paths can be one head path, when the base renamed
            // the file: each place counts once.
            let locations = paths.map { built in
                place(line, of: built, lineMap: lineMap, unmapped: unmapped, lineBroken: lineBroken)
            }
            .reduce(into: [Location?]()) { unique, location in
                if !unique.contains(location) { unique.append(location) }
            }
            return paths.isEmpty ? nil : (diagnostic, locations)
        }
        let mapped = located.flatMap { diagnostic, locations in
            locations.compactMap { location -> (original: Diagnostic, atHead: Diagnostic)? in
                // Only the pull request's own paths, which then resolve
                // exactly: a suffix match on a head path could pick another
                // file.
                guard let location, let line = location.line,
                      changes.files[location.path] != nil || isKept(location.path)
                else { return nil }
                var atHead = diagnostic
                atHead.path = location.path
                atHead.line = line
                return (diagnostic, atHead)
            }
        }
        let counted = changes.withEveryLine(of: Set(mapped.compactMap(\.atHead.path).filter(isKept)))
        let kept = onChangedLines(mapped, counted: counted)
        let onChangedLines = Set(kept.map(\.0))
        let errors = diagnostics.filter { $0.severity == .error }
        let hasLocatedErrors = errors.contains { $0.path != nil }
        return Matches(
            onChangedLines: kept.map(\.1).sorted(by: DiagnosticMatcher.isOrdered),
            offChangedLines: Set(mapped.map(\.original)).subtracting(onChangedLines).count,
            dropped: located.count { $0.1.allSatisfy { $0 == nil } },
            errorsElsewhere: errors.filter { error in
                error.path == nil ? !hasLocatedErrors : !onChangedLines.contains(error)
            }
        )
    }

    /// Where `line` of `built` is at the head: by the line map, or as it is
    /// in a file its tool numbers otherwise than git, or the map can't map.
    private static func place(
        _ line: Int,
        of built: String,
        lineMap: LineMap,
        unmapped: Set<String>,
        lineBroken: Set<String>
    ) -> Location? {
        let head = lineMap.files[built]?.headPath ?? built
        if lineBroken.contains(head) { return Location(path: head, line: line) }
        return lineMap.headLocation(ofLine: line, inFile: built)
            ?? lineMap.files[built]?.headPath.flatMap { unmapped.contains($0) ? Location(path: $0, line: line) : nil }
    }

    /// Each of `mapped`, a diagnostic and its place at the head, whose place
    /// is on one of `counted`'s lines, with its match. A place is a head
    /// path already, so it's matched as it is, not resolved again.
    private static func onChangedLines(
        _ mapped: [(original: Diagnostic, atHead: Diagnostic)],
        counted: ChangedLineNumbers
    ) -> [(Diagnostic, MatchedDiagnostic)] {
        mapped.compactMap { original, atHead in
            guard let path = atHead.path, let line = atHead.line, counted.contains(line: line, in: path) else {
                return nil
            }
            return (original, MatchedDiagnostic(
                path: path,
                line: line,
                column: atHead.column,
                severity: atHead.severity,
                message: atHead.message,
                rule: atHead.rule
            ))
        }
    }

    /// The longest path, in bytes, a log path is checked for through a link
    /// in the checkout: no system opens a longer one.
    static let longestPath = 4_096

    /// A resolver of log paths to the `known` head paths and the paths
    /// `lineMap` knows. A file the base renamed is known by its built path;
    /// its head path, which the built commit doesn't have, resolves only
    /// when a log names it exactly.
    private static func resolver(known: Set<String>, lineMap: LineMap, workspace: String) -> DiagnosticPathResolver {
        let renamedAway = Set(lineMap.files.compactMap { built, file in file.headPath == built ? nil : file.headPath })
            .subtracting(lineMap.files.keys)
        return DiagnosticPathResolver(
            paths: known.union(lineMap.files.keys).subtracting(renamedAway),
            exactPaths: renamedAway,
            repoRoots: DiagnosticPathResolver.spellings(of: workspace),
            existsInCheckout: existsInCheckout(at: workspace),
            realPathInCheckout: realPathInCheckout(at: workspace)
        )
    }

    /// Where each distinct path of `diagnostics` that goes through one of
    /// `links` is kept, by the path.
    private static func placesThroughLinks(
        of diagnostics: [Diagnostic],
        links: Set<String>,
        resolver: DiagnosticPathResolver,
        workspace: String
    ) -> [String: String] {
        guard !links.isEmpty else { return [:] }
        let checkout = Checkout(workspace: workspace, links: links)
        return Dictionary(
            Set(diagnostics.compactMap(\.path)).compactMap { path in
                placeThroughLink(path, in: checkout, resolver: resolver).map { (path, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// The checkout at `workspace`, without a trailing `/`, and the links
    /// the pull request adds or changes: by path; matched by component,
    /// each read from its end, so that where one ends in a path read from
    /// its end, one starts in the path; and by what the checkout has at
    /// each, so that a link is known by any spelling the file system
    /// takes for it.
    private struct Checkout {
        let root: String
        /// The root as a path may spell it, its links resolved or not.
        let spellings: [String]
        let links: Set<String>
        /// Each link's last component.
        let linkNames: Set<Substring>
        let reversedLinks: ComponentMatcher
        let identities: Set<[Int]>

        init(workspace: String, links: Set<String>) {
            root = workspace.hasSuffix("/") ? String(workspace.dropLast()) : workspace
            spellings = DiagnosticPathResolver.spellings(of: root)
            self.links = links
            linkNames = Set(links.compactMap { DiagnosticPathResolver.components(of: $0).last })
            reversedLinks = ComponentMatcher(links.map { link in
                DiagnosticPathResolver.components(of: link).reversed().joined(separator: "/")
            })
            identities = Set(links.compactMap { [root] link in ChangedLineDiagnostics.identity(at: root + "/" + link) })
        }

        /// `path`, from the top level, without a climb at its start that
        /// comes straight back into the checkout by the names of the
        /// checkout's own directories, as `../<checkout>/` does.
        func returned(_ path: String) -> String {
            let components = DiagnosticPathResolver.components(of: path)
            let climb = components.prefix { $0 == ".." }.count
            let rootComponents = DiagnosticPathResolver.components(of: root)
            guard climb > 0, climb <= rootComponents.count,
                  components.dropFirst(climb).prefix(climb).elementsEqual(rootComponents.suffix(climb))
            else { return path }
            return components.dropFirst(2 * climb).joined(separator: "/")
        }

        /// Where a walk goes on through a link to `target`: its components,
        /// and whether they start from the top level, as an absolute target
        /// in the checkout, named by one of the root's spellings, does, or
        /// from the link's directory; nil for a target elsewhere.
        func walkOn(to target: String) -> (components: [Substring], fromTopLevel: Bool)? {
            guard target.hasPrefix("/") else { return (DiagnosticPathResolver.components(of: target), false) }
            return spellings.lazy.compactMap { spelling -> String? in
                guard target != spelling else { return "" }
                return target.hasPrefix(spelling + "/") ? String(target.dropFirst(spelling.count + 1)) : nil
            }
            .first
            .map { (DiagnosticPathResolver.components(of: $0), true) }
        }
    }

    /// Where a diagnostic at `logPath` is kept, when the path goes
    /// through one of the checkout's changed links: the path, as written,
    /// from the repository's top level, or from the link on. A path in the
    /// checkout is walked as the system walks it, with a climb out and
    /// straight back in at its start dropped. One from another checkout,
    /// or one from the workspace whose walk leaves the checkout, is
    /// matched as written and with each `..` taken lexically: it counts
    /// when a link is part of it, on component boundaries, as the suffix
    /// match reads such a path, and the checkout has what follows the
    /// link's start, the link itself or a file through it. Each start
    /// where a link matches is tried, first to last, so a link named like
    /// a part of the other checkout's root can't stand in for the one
    /// after it. An outside path that only holds a link's name, such as an
    /// SDK's `include/`, doesn't count, unless a `..` follows that name:
    /// such a path is kept as written, since the `..` would climb from the
    /// link's target, which neither reading follows.
    private static func placeThroughLink(
        _ logPath: String,
        in checkout: Checkout,
        resolver: DiagnosticPathResolver
    ) -> String? {
        if let path = resolver.pathFromRoot(of: logPath).map(checkout.returned) {
            switch walk(path, in: checkout) {
            case .throughLink:
                return DiagnosticPathResolver.withoutDots(path)
            case .notThroughLink:
                return nil
            case .aboveCheckout:
                break
            }
        }
        // Read with each `..` taken lexically, and as written, where a `..`
        // after a link climbs from its target, as the system climbs.
        let normalized = DiagnosticPathResolver.normalized(logPath)
        let written = DiagnosticPathResolver.withoutDots(logPath)
        let tails = tails(of: normalized, in: checkout)
            + (written == normalized ? [] : tails(of: written, in: checkout))
        let components = DiagnosticPathResolver.components(of: written)
        let followsLinkName = components.firstIndex(where: checkout.linkNames.contains)
            .map { components[$0...].contains("..") } ?? false
        return tails.lazy.first { CheckoutEntry(at: checkout.root + "/" + $0) != .missing }
            ?? (followsLinkName ? written : nil)
    }

    /// The parts of `path` that start where a changed link does, in
    /// order, each a slice of it. One longer than any path the system
    /// opens names nothing in the checkout, and isn't one.
    private static func tails(of path: String, in checkout: Checkout) -> [String] {
        let components = DiagnosticPathResolver.components(of: path)
        let starts = checkout.reversedLinks.ends(in: components.reversed()).reversed().map { components.count - 1 - $0 }
        return starts
            .map { components[$0].startIndex }
            .filter { path.utf8.distance(from: $0, to: path.utf8.endIndex) <= longestPath }
            .map { String(path[$0...]) }
    }

    /// Where a walk of a path from the checkout's top level goes.
    private enum Walk {
        /// Through one of the checkout's changed links.
        case throughLink
        /// Through none of them.
        case notThroughLink
        /// Above the checkout's top level, with a `..`.
        case aboveCheckout
    }

    /// Where `path`, from the checkout's top level, goes as the system
    /// walks it: a component at a time, each `..` back from where the walk
    /// is, through the checkout's own links to where they lead, at most 40
    /// of them. A place the checkout doesn't have ends the walk, since
    /// nothing below it can be a link, and so does a `..` above the
    /// checkout. Each step reads one place, and a link one more, for its
    /// identity.
    private static func walk(_ path: String, in checkout: Checkout) -> Walk {
        // The components still to walk, the next one last, and the places
        // walked, from the top level, the current one last.
        var pending = Array(DiagnosticPathResolver.components(of: path).filter { $0 != "." }.reversed())
        var places: [String] = []
        var hops = 0
        // Imperative: each step depends on what the checkout holds.
        while let component = pending.popLast() {
            if component == ".." {
                guard places.popLast() != nil else { return .aboveCheckout }
                continue
            }
            let place = places.last.map { $0 + "/" + component } ?? String(component)
            if checkout.links.contains(place) { return .throughLink }
            switch CheckoutEntry(at: checkout.root + "/" + place) {
            case .missing:
                return .notThroughLink
            case .other:
                places.append(place)
            case .link(let target):
                if identity(at: checkout.root + "/" + place).map(checkout.identities.contains) == true {
                    return .throughLink
                }
                hops += 1
                guard hops <= 40, let next = checkout.walkOn(to: target) else { return .notThroughLink }
                if next.fromTopLevel { places = [] }
                pending += next.components.filter { $0 != "." }.reversed()
            }
        }
        return .notThroughLink
    }

    /// The device and the file number of the entry at `path` itself, a link
    /// not followed, or nil when there's none.
    static func identity(at path: String) -> [Int]? {
        Blocking.withAutoreleasePool {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let device = (attributes[.systemNumber] as? NSNumber)?.intValue,
                  let file = (attributes[.systemFileNumber] as? NSNumber)?.intValue
            else { return nil }
            return [device, file]
        }
    }

    /// The path, from the checkout at `workspace`, of the file a log path
    /// names, absolute or from the workspace, as the system reads it: its
    /// symbolic links followed and each `..` taken after the link before
    /// it; nil when no file is there, or it's outside the checkout. A path
    /// the system can't follow, through a directory that isn't there, or
    /// past its length limit as written or once its links are followed,
    /// is read lexically, and the links of what that names are followed.
    /// Both sides are resolved alike.
    static func realPathInCheckout(at workspace: String) -> @Sendable (String) -> String? {
        let directory = URL(fileURLWithPath: workspace, isDirectory: true)
        let resolved = systemRealPath(directory.path) ?? directory.resolvingSymlinksInPath().path
        let root = resolved.hasSuffix("/") ? resolved : resolved + "/"
        return { logPath in
            // Joined as text: a URL relative to the directory takes each
            // `..` before it follows a link.
            let joined = logPath.hasPrefix("/") ? logPath : directory.path + "/" + logPath
            guard let real = systemRealPath(joined) ?? systemRealPath(DiagnosticPathResolver.normalized(joined)),
                  real.hasPrefix(root), real.count > root.count
            else { return nil }
            return String(real.dropFirst(root.count))
        }
    }

    /// The path the system resolves `path` to, with `realpath(3)`, which
    /// reads a path, and gives one, up to the system's own length limit,
    /// and follows as many links as the system does; nil when it names
    /// nothing there, its real path is longer than that, or it holds a
    /// NUL, which would cut it short. On macOS, the data volume is
    /// at `/` and at `/System/Volumes/Data` alike, through its firmlinks,
    /// and `realpath(3)` keeps whichever a path gave: the second is left
    /// out, so both sides spell a file one way.
    static func systemRealPath(_ path: String) -> String? {
        guard !path.utf8.contains(0), let resolved = unsafe realpath(path, nil) else { return nil }
        defer { unsafe free(resolved) }
        let real = unsafe String(cString: resolved)
        #if canImport(Darwin)
        let dataVolume = "/System/Volumes/Data"
        if real.hasPrefix(dataVolume + "/") { return String(real.dropFirst(dataVolume.count)) }
        #endif
        return real
    }

    /// Whether a path, once the workspace is stripped and the path read
    /// lexically, names a file in the checkout at `workspace`. Only a path
    /// in plain form is checked: one that is absolute, or still starts with
    /// `..`, is outside the workspace, so it's left to the suffix match.
    private static func existsInCheckout(at workspace: String) -> @Sendable (String) -> Bool {
        let root = URL(fileURLWithPath: workspace, isDirectory: true)
        return { path in
            let components = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
            return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
        }
    }
}

extension ChangedLineNumbers {
    /// These changed lines, with every line of each file at `paths`.
    func withEveryLine(of paths: Set<String>) -> ChangedLineNumbers {
        ChangedLineNumbers(files: files.merging(paths.map { ($0, LineRangeSet([1...Int.max])) }) { _, every in every })
    }
}

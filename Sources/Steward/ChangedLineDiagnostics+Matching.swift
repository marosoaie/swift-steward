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
                lineMap.headLocation(ofLine: line, inFile: built)
                    ?? lineMap.files[built]?.headPath.flatMap {
                        unmapped.contains($0) ? Location(path: $0, line: line) : nil
                    }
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
        let onChangedLines = Set(mapped.filter { _, atHead in
            guard let path = atHead.path, let line = atHead.line else { return false }
            return counted.contains(line: line, in: path)
        }.map(\.original))
        let errors = diagnostics.filter { $0.severity == .error }
        let hasLocatedErrors = errors.contains { $0.path != nil }
        return Matches(
            onChangedLines: DiagnosticMatcher.match(mapped.map(\.atHead), against: counted),
            offChangedLines: Set(mapped.map(\.original)).subtracting(onChangedLines).count,
            dropped: located.count { $0.1.allSatisfy { $0 == nil } },
            errorsElsewhere: errors.filter { error in
                error.path == nil ? !hasLocatedErrors : !onChangedLines.contains(error)
            }
        )
    }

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
        return Dictionary(
            Set(diagnostics.compactMap(\.path)).compactMap { path in
                placeThroughLink(path, links: links, resolver: resolver, workspace: workspace).map { (path, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Where a diagnostic at `logPath` is kept, when the path goes
    /// through one of `links`, the links the pull request adds or changes:
    /// the path from the repository's top level. A path in the checkout is
    /// walked as the system walks it; one from another checkout counts
    /// when a link is part of it, on component boundaries, as the suffix
    /// match reads such a path.
    private static func placeThroughLink(
        _ logPath: String,
        links: Set<String>,
        resolver: DiagnosticPathResolver,
        workspace: String
    ) -> String? {
        if let path = resolver.pathFromRoot(of: logPath) {
            let root = URL(fileURLWithPath: workspace, isDirectory: true)
            return walksThroughLink(path, links: links, in: root) ? DiagnosticPathResolver.normalized(path) : nil
        }
        let components = DiagnosticPathResolver.normalized(logPath).split(separator: "/")
        return components.indices.first { start in
            components[start...].indices.contains { links.contains(components[start...$0].joined(separator: "/")) }
        }
        .map { components[$0...].joined(separator: "/") }
    }

    /// Whether `path`, from the checkout at `root`, goes through one of
    /// `links` as the system walks it: a component at a time, each `..`
    /// back from where the walk is, through the checkout's own links to
    /// where they lead, at most 40 of them, and never above `root`.
    private static func walksThroughLink(_ path: String, links: Set<String>, in root: URL) -> Bool {
        var pending = path.split(separator: "/").map(String.init)
        var walked: [String] = []
        var hops = 0
        // Imperative: each step depends on what the checkout holds.
        while !pending.isEmpty {
            let component = pending.removeFirst()
            if component == ".." {
                guard walked.popLast() != nil else { return false }
                continue
            }
            walked.append(component)
            let place = walked.joined(separator: "/")
            if links.contains(place) { return true }
            guard let target = try? FileManager.default.destinationOfSymbolicLink(
                atPath: root.appendingPathComponent(place).path
            ) else { continue }
            hops += 1
            guard hops <= 40, !target.hasPrefix("/") else { return false }
            walked.removeLast()
            pending = target.split(separator: "/").map(String.init).filter { $0 != "." } + pending
        }
        return false
    }

    /// The path, from the checkout at `workspace`, of the file a log path
    /// names, absolute or from the workspace, with its symbolic links
    /// followed as the system follows them and each `..` taken after the
    /// link before it; nil when no file is there, or it's outside the
    /// checkout. Both sides are resolved alike, so a `/private` that macOS's
    /// resolution drops is dropped from both.
    private static func realPathInCheckout(at workspace: String) -> @Sendable (String) -> String? {
        let directory = URL(fileURLWithPath: workspace, isDirectory: true)
        let resolved = directory.resolvingSymlinksInPath().path
        let root = resolved.hasSuffix("/") ? resolved : resolved + "/"
        return { logPath in
            let real = URL(fileURLWithPath: logPath, relativeTo: directory).resolvingSymlinksInPath().path
            guard real.hasPrefix(root), real.count > root.count, FileManager.default.fileExists(atPath: real) else {
                return nil
            }
            return String(real.dropFirst(root.count))
        }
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

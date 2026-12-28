import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
import OutputEscaping

/// The work behind `Rule.diagnosticsOnChangedLines(in:failingOn:named:)`
/// (docs/danger.md, section 3): each source's diagnostics, mapped from the
/// tree it was built from to the head commit, and matched against the
/// lines the pull request adds.
enum ChangedLineDiagnostics {
    /// The findings of every source, in the sources' order, failures at or
    /// above `threshold`, with what became of each source's diagnostics
    /// logged. A diagnostic that matches one an earlier source gave in
    /// every part, column included, is left out: two builds of one package,
    /// for two platforms, give each of its warnings twice. A source's own
    /// repeats stay, as `steward filter` keeps them. A build log's errors
    /// that aren't on changed lines are one more failure, without the ones
    /// an earlier log built at the same commit gave: at another, one place
    /// can be another line.
    static func findings(
        for sources: [DiagnosticSource],
        failingOn threshold: DiagnosticSeverity,
        in context: Context,
        log: Log,
    ) async throws -> [Finding] {
        let lineMaps = await lineMaps(for: sources, in: context)
        // Files kept whole are changed files too, with lines or not.
        let counted = sources.reduce(into: LineBreaks()) { $0.formUnion($1.tool.lineBreaks) }
        let changed = try await changedFiles(in: context, counting: counted, log: log)
        let checked = changed.lines.withEveryLine(of: changed.wholeFiles(counting: counted))
        var findings = [incomplete(context.git.diff), unreadableInLogs(checked, for: sources)].compactMap { $0 }
        var reported: Set<MatchedDiagnostic> = []
        var reportedElsewhere: [String: Set<Diagnostic>] = [:]
        var underSubmodules: [String: Set<Diagnostic>] = [:]
        // Imperative: each source awaits its read, which `reduce` can't.
        for source in sources {
            try Task.checkCancellation()
            let result = await diagnosticsOnChangedLines(
                of: source,
                in: context,
                changed: changed,
                lineMaps: lineMaps,
                log: log,
            )
            switch result {
            case .success(let matches):
                let matched = matches.onChangedLines
                let new = matched.filter { !reported.contains($0) }
                reported.formUnion(matched)
                if new.count < matched.count {
                    log.write("""
                        \(source.kind) \(source.path): \(count(matched.count - new.count, "diagnostic")) \
                        on changed lines left out, the same as one an earlier report gave
                        """)
                }
                findings += new.map { finding(for: $0, failingOn: threshold) }
                underSubmodules.merge(matches.underSubmodules) { $0.union($1) }
                let elsewhere = matches.errorsElsewhere
                // By commit, not name: `HEAD` and no name can be one commit.
                let built = source.builtCommit.flatMap { try? lineMaps[$0]?.get().commit } ?? context.run.builtCommit
                let earlier = reportedElsewhere[built, default: []]
                let errors = elsewhere.filter { !earlier.contains($0) }
                reportedElsewhere[built] = earlier.union(elsewhere)
                if errors.count < elsewhere.count {
                    log.write("""
                        \(source.kind) \(source.path): \(count(elsewhere.count - errors.count, "error")) \
                        elsewhere left out, the same as one an earlier report gave
                        """)
                }
                if !errors.isEmpty {
                    findings.append(.failure(text(forErrors: errors, in: source, workspace: context.run.workspace)))
                }
            case .failure(let unreadable): findings.append(.failure(unreadable.text))
            }
        }
        return findings + submoduleFindings(context.git.changedSubmodules, under: underSubmodules, failingOn: threshold)
    }

    /// What became of the source's diagnostics, or why it couldn't be read.
    /// A lint's errors elsewhere are the norm, so they're left out.
    private static func diagnosticsOnChangedLines(
        of source: DiagnosticSource,
        in context: Context,
        changed: ChangedFiles,
        lineMaps: [String: Result<BuiltLineMap, LineMapError>],
        log: Log,
    ) async -> Result<Matches, UnreadableSource> {
        let lineMap: LineMap
        let resolved = source.builtCommit.flatMap { lineMaps[$0] }
            ?? .success((context.run.builtCommit, context.run.lineMap))
        switch resolved {
        case .success(let built): lineMap = built.lineMap
        case .failure(let error): return .failure(UnreadableSource(text: error.text(for: source)))
        }
        let diagnostics: [Diagnostic]
        do {
            diagnostics = try await source.diagnostics(relativeTo: context.run.workspace)
        } catch let error as ReportError {
            return .failure(UnreadableSource(
                text: "\(Markdown.codeSpan(source.path)): \(Markdown.escaped(error.description))",
            ))
        } catch {
            let reason = Markdown.escaped(String(errorDescription: error))
            return .failure(UnreadableSource(
                text: "Couldn't read the \(source.kind) \(Markdown.codeSpan(source.path)): \(reason)",
            ))
        }
        var matches = matched(
            diagnostics,
            lineMap: lineMap,
            changes: changed.lines,
            workspace: context.run.workspace,
            wholeFiles: changed.wholeFiles(counting: source.tool.lineBreaks),
            lineBroken: changed.lineBroken(counting: source.tool.lineBreaks),
            links: context.git.changedLinks,
        )
        log.write("""
            \(source.kind) \(source.path): \(count(diagnostics.count, "diagnostic")), \
            \(matches.onChangedLines.count) on changed lines, \
            \(matches.offChangedLines) elsewhere in changed files, \
            \(matches.dropped) dropped for lines the head commit doesn't have
            """)
        if source.tool != .xcodebuild { matches.errorsElsewhere = [] }
        let submodules = context.git.changedSubmodules
        guard !submodules.isEmpty else { return .success(matches) }
        let unmatched = diagnostics.filter { !matches.matchedInputs.contains($0) }
        let places = submodulePlaces(of: unmatched, in: submodules, workspace: context.run.workspace)
        matches.underSubmodules = DiagnosticPathResolver.diagnostics(
            unmatched,
            under: submodules,
            knownFiles: Set(changed.lines.files.keys).union(lineMap.files.keys),
            repoRoots: DiagnosticPathResolver.spellings(of: context.run.workspace),
            inCheckout: { places[$0] ?? .absent },
        )
        .mapValues(Set.init)
        return .success(matches)
    }

    /// What became of a report's diagnostics.
    struct Matches {
        /// Originals before rewriting paths and mapping lines to the head.
        var matchedInputs: Set<Diagnostic>
        /// The diagnostics on lines the pull request adds, at their head
        /// locations and sorted as `DiagnosticMatcher` sorts them, and
        /// those anywhere in a file whose changed lines aren't known: one
        /// the pull request adds, one git shows as binary for what it holds
        /// or the line map can't map, and one through a link the pull
        /// request adds or changes.
        var onChangedLines: [MatchedDiagnostic]
        /// How many are in files the pull request changes, but on none of
        /// its changed lines.
        var offChangedLines: Int
        /// How many were dropped because the head commit doesn't have their
        /// lines: the base or the merge changed them, or their file is new
        /// in the built commit.
        var dropped: Int
        /// In log order, the errors that aren't on those lines. Unlocated
        /// errors count only in a log without located ones, such as a
        /// linker's failure: a build system repeats a compiler's errors
        /// without a location, as Swift 6.4's "SwiftCompile … failed" and
        /// "Build failed".
        var errorsElsewhere: [Diagnostic]
        /// The diagnostics under each submodule the pull request adds or
        /// changes, by its path, whose lines can't be matched.
        var underSubmodules: [String: Set<Diagnostic>] = [:]
    }

    /// A source that gave no diagnostics, with its failure finding's text.
    private struct UnreadableSource: Error {
        let text: String
    }

    /// Why a source's commit has no line map.
    private enum LineMapError: Error {
        /// The checkout has no commit by that name.
        case missingCommit
        /// Git failed, as the description says.
        case git(String)

        func text(for source: DiagnosticSource) -> String {
            let commit = Markdown.codeSpan(source.builtCommit ?? "")
            let subject = "The \(source.kind) \(Markdown.codeSpan(source.path)), built at \(commit)"
            return switch self {
            case .missingCommit: "\(subject), can't be read: the checkout has no such commit."
            case .git(let reason):
                "\(subject), can't be read: its lines don't map to the head. \(Markdown.escaped(reason))"
            }
        }
    }

    /// A commit a source names, and the line map from it to the head.
    private typealias BuiltLineMap = (commit: String, lineMap: LineMap)

    /// The line maps from the commits the sources name with `builtAt:` to
    /// the head, by the names they give, each read once through the
    /// context's reader.
    private static func lineMaps(
        for sources: [DiagnosticSource],
        in context: Context,
    ) async -> [String: Result<BuiltLineMap, LineMapError>] {
        var maps: [String: Result<BuiltLineMap, LineMapError>] = [:]
        // Imperative: each map awaits the reader, which `reduce` can't.
        for name in Set(sources.compactMap(\.builtCommit)).sorted() {
            maps[name] = await lineMap(builtAt: name, in: context)
        }
        return maps
    }

    private static func lineMap(builtAt name: String, in context: Context) async -> Result<BuiltLineMap, LineMapError> {
        do {
            let repository = context.localRepository
            guard let built = try await repository.commit(named: name) else { return .failure(.missingCommit) }
            if built == context.run.builtCommit { return .success((built, context.run.lineMap)) }
            let map = try await repository.lineMap(
                from: built,
                to: context.git.head,
                attributesFrom: context.git.mergeBase,
            )
            return .success((built, map))
        } catch {
            return .failure(.git(String(errorDescription: error)))
        }
    }

    /// A finding at the diagnostic's head location: a failure at or above
    /// `threshold`, and below it a warning for a warning and a message for
    /// a note. Its text is the tool's message, on one line and escaped, so
    /// nothing in a log renders as Markdown or HTML, mentions anyone, or
    /// links an issue; and the rule, if any, as a code span.
    static func finding(for diagnostic: MatchedDiagnostic, failingOn threshold: DiagnosticSeverity) -> Finding {
        let severity = DiagnosticSeverity(diagnostic.severity)
        let kind: Finding.Kind = if severity >= threshold {
            .failure
        } else {
            severity == .warning ? .warning : .message
        }
        let message = escapedOnOneLine(diagnostic.message)
        let text = switch (message.isEmpty, diagnostic.rule.map(Markdown.codeSpan)) {
        case (_, nil): message
        case (true, let rule?): rule
        case (false, let rule?): "\(message) (\(rule))"
        }
        return Finding(kind: kind, text: text, location: Location(path: diagnostic.path, line: diagnostic.line))
    }

    /// `message`, a tool's, escaped, with a space for each of its line
    /// breaks (`Character.isNewline`): in a review comment, a line break
    /// could start a heading, a list or another block, and one a log holds
    /// is part of the message, not the finding's layout.
    static func escapedOnOneLine(_ message: String) -> String {
        Markdown.escaped(String(message.map { $0.isNewline ? " " : $0 }))
    }

    /// A failure for a diff that may be missing changed lines, naming the
    /// first place it's damaged so, or nil: a diagnostic on a line it lost
    /// would match nothing, and the rule would pass.
    static func incomplete(_ diff: Diff) -> Finding? {
        diff.damage.first(where: \.losesChangedLines).map { damage in
            .failure("""
                \(escapedOnOneLine(damage.sentence)) Changed lines may be missing there, so Steward can't tell \
                whether a diagnostic is on one.
                """)
        }
    }

    /// A failure naming the files the pull request adds lines to whose paths
    /// a log can't name so as to be read back, one with a line feed, an
    /// escape character, or a part that reads as a line number, or starts
    /// with `:`, or nil when there are none or every source is a Sonar
    /// report, whose JSON carries any path when its issues give their
    /// `project` key. A diagnostic in such a file goes
    /// to another path or to none, so the rule can't tell whether one is on
    /// its changed lines.
    static func unreadableInLogs(_ changes: ChangedLineNumbers, for sources: [DiagnosticSource]) -> Finding? {
        guard sources.contains(where: { $0.tool != .sonar }) else { return nil }
        let paths = changes.sortedPaths.filter(DiagnosticPathResolver.isUnreadableInLogs)
        guard !paths.isEmpty else { return nil }
        let listed = paths.prefix(5).map { Markdown.codeSpan($0.escapedForReading(keeping: [])) }
        let more = paths.count > listed.count ? ["and \(paths.count - listed.count) more"] : []
        let subject = """
            A build log can't name these files so that their diagnostics are found, so Steward can't tell \
            whether any is on the lines the pull request adds: each path holds a line feed, an escape \
            character, or a part that reads as a diagnostic's line number, or starts with a colon. Rename them.
            """
        return .failure(([subject] + listed + more).joined(separator: "\n"))
    }

    /// A failure's text for a build log's errors that aren't on changed
    /// lines: the first five, each after its place, when it has one,
    /// relative to `workspace`.
    static func text(forErrors errors: [Diagnostic], in source: DiagnosticSource, workspace: String) -> String {
        let root = workspace.hasSuffix("/") ? workspace : workspace + "/"
        let listed = errors.prefix(5).map { error in
            let message = escapedOnOneLine(error.message)
            guard let path = error.path, let line = error.line else { return message }
            let place = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
            return "\(Markdown.codeSpan("\(place):\(line)")): \(message)"
        }
        let more = errors.count > listed.count ? ["and \(errors.count - listed.count) more"] : []
        let subject = """
            Errors in the \(source.kind) \(Markdown.codeSpan(source.path)) that aren't on lines the pull request \
            adds:
            """
        return ([subject] + listed + more).joined(separator: "\n")
    }

    static func count(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}

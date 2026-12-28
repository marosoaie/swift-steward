extension Rule {
    /// A rule that reports the build and lint diagnostics on the lines the
    /// pull request adds, read from reports the workflow already wrote
    /// (docs/danger.md, section 3), as `steward filter` would.
    ///
    /// ```swift
    /// Rule.diagnosticsOnChangedLines(in: [.xcodebuild("build.log"), .swiftLint("swiftlint.log")])
    /// ```
    ///
    /// Each diagnostic is mapped from the commit its report was built from
    /// to the head commit, `Run.lineMap`: one on a line the base branch or
    /// the merge changed has no place in the head and is dropped. The rest
    /// match the lines the pull request adds, at their head locations, as
    /// `steward filter --repo-root <workspace>` matches them, except that a
    /// path naming a file in the checkout is that file: a diagnostic in an
    /// untouched `Other/Foo.swift` never lands on a changed `Foo.swift`,
    /// and a path through a symbolic link the pull request didn't touch is
    /// the link's target, so its diagnostics land on the target's changed
    /// lines. A path the checkout has no file at resolves to every one of
    /// the pull request's paths it ends with, as `filter` resolves it.
    ///
    /// Some files' changed lines aren't known, and every diagnostic in them
    /// is kept: one the pull request adds, all of whose lines are its own,
    /// so a diagnostic past its end is kept too; one git shows as binary
    /// for what it holds, which `context.git` couldn't read again as text;
    /// one the line map can't map; a path through a link the pull request
    /// adds or changes, which put that code there; and a file the pull
    /// request adds a line to whose contents hold a line break that the
    /// source's tool counts and git doesn't, so its lines aren't the
    /// diff's: a carriage return that a line feed doesn't follow, for every
    /// tool; one before a line feed too, for SwiftLint; a vertical tab or a
    /// form feed, for SwiftFormat; and U+2028, U+2029 and U+0085, for
    /// SonarQube; in the commit, or in the file's copy in the checkout, at
    /// the built commit's path for it, which the tools read and whose line
    /// endings `eol` or `core.autocrlf` can make CR LF. A build log that
    /// carries a linter's output is matched with a build log's line breaks,
    /// so read it as that linter's report too; a report built at another
    /// commit is matched with the checkout's, so run Steward from a
    /// checkout of that commit. A file the merge base's `.gitattributes`
    /// mark `-diff` or `binary` has no changed lines, as the base decided.
    /// A submodule the pull request adds or changes is one finding, since
    /// no diff shows its files' lines: of the kind its most severe
    /// diagnostic would have, as one in a file kept whole, or a message
    /// when none is under it. Diagnostics already kept for changed files
    /// do not count toward a submodule. On unchanged lines, a file path
    /// that contains the submodule name takes precedence over that name.
    ///
    /// A diagnostic at or above `severity` is a failure, as one fails
    /// `steward filter --fail-on <severity>`; below it, a warning is a
    /// warning and a note a message. The default, `.error`, fails on errors
    /// alone; `.warning` fails on warnings too, as a workflow that gates on
    /// warnings does. Each finding's text is the tool's message, escaped so
    /// it renders as written, with its rule, if any, as a code span. A
    /// diagnostic that several reports give alike in every part, column
    /// included, is reported once, from the first of them: two builds of
    /// one package, for two platforms, warn twice about the same line. The
    /// log says, for each report, how many diagnostics it held, matched,
    /// found elsewhere in files with changed lines, dropped, and left out as
    /// an earlier report's.
    ///
    /// A build log's errors that aren't on lines the pull request adds are
    /// one more failure, without a location, listing the first five: a
    /// build can fail on lines the pull request didn't change, or with no
    /// line at all, as on a linker's undefined symbol or Xcode's "Multiple
    /// commands produce". Errors without a location count only in a log
    /// without located ones, since a build system repeats a compiler's
    /// errors without one. A lint report's errors elsewhere are the norm,
    /// so they're left out.
    ///
    /// Each unreadable report, malformed SonarQube report or missing
    /// `builtAt:` commit produces one failure, and so does a diff that may
    /// be missing changed lines, one with a hunk cut short or a file the
    /// parser left out, naming where it's damaged: a diagnostic on a lost
    /// line would match nothing. The rule still checks the other reports.
    /// Line-oriented logs ignore unrecognized lines.
    ///
    /// `name` names the rule in the report and the log; give each of two
    /// such rules its own.
    public static func diagnosticsOnChangedLines(
        in sources: [DiagnosticSource],
        failingOn severity: DiagnosticSeverity = .error,
        named name: String = "Diagnostics on changed lines",
    ) -> Rule {
        Rule(name) { context, log in
            try await ChangedLineDiagnostics.findings(for: sources, failingOn: severity, in: context, log: log)
        }
    }
}

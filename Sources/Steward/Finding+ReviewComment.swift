// The opt-in for review comments, a finding's and a rule's: every public
// name it has but the label of `Finding`'s initializer, which is with the
// initializer.

extension Finding {
    /// Whether the run also posts the finding as a review comment on its
    /// line (docs/danger.md, section 9).
    ///
    /// Only a finding at a line the pull request adds or rewrites gets
    /// one, and only 25 of a run's, those that already have one first;
    /// every finding is in the summary either way, and in an annotation
    /// when it has a location and isn't `markdown`, unless its review
    /// comment is on the pull request after the run. A finding also asks
    /// for one when its rule does (`Rule.postsReviewComments`).
    public var postsReviewComment: Bool {
        get { reviewComment ?? false }
        set { reviewComment = newValue ? true : nil }
    }

    /// The finding, also posted as a review comment on its line.
    ///
    /// ```swift
    /// .warning("Start with the licence header.", at: Location(path: file.path, line: 1))
    ///     .postingReviewComment()
    /// ```
    public func postingReviewComment() -> Finding {
        var finding = self
        finding.postsReviewComment = true
        return finding
    }
}

extension Rule {
    /// Whether the run also posts each of the rule's findings as a review
    /// comment on its line, whether or not the finding asks for one
    /// (`Finding.postsReviewComment`).
    ///
    /// The rule's findings carry it: `evaluate` returns them asking for
    /// one. Setting `evaluate` keeps it.
    public var postsReviewComments: Bool {
        get { reviewComments }
        set { reviewComments = newValue }
    }

    /// The rule, with each of its findings also posted as a review comment
    /// on its line.
    ///
    /// Works on any rule, one from another package included:
    ///
    /// ```swift
    /// static var rules: [Rule] {
    ///     Rule.diagnosticsOnChangedLines(in: [.swiftLint("swiftlint.log")])
    ///         .postingReviewComments()
    /// }
    /// ```
    public func postingReviewComments() -> Rule {
        var rule = self
        rule.postsReviewComments = true
        return rule
    }

    /// `finding`, asking for a review comment when the rule does.
    func withReviewCommentOptIn(_ finding: Finding) -> Finding {
        postsReviewComments ? finding.postingReviewComment() : finding
    }
}

extension [Rule] {
    /// The rules, each with its findings also posted as review comments on
    /// their lines: a group's in one call.
    ///
    /// ```swift
    /// static var rules: [Rule] {
    ///     Rule.group(whenChangesMatch: "Sources/**") {
    ///         Rule.diagnosticsOnChangedLines(in: [.xcodebuild("build.log")])
    ///         Rule.diagnosticsOnChangedLines(in: [.swiftLint("swiftlint.log")])
    ///     }
    ///     .postingReviewComments()
    /// }
    /// ```
    public func postingReviewComments() -> [Rule] {
        map { $0.postingReviewComments() }
    }
}

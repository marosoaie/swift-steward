import Foundation
import Testing
@testable import Steward

extension ReviewCommentsTests {
    @Test("a finding has its comment when posting leaves it, edits it or posts it, and not when it gets none")
    func hasComment() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [
            Self.posted(601, "a.swift", 1, ":warning: Same"),
            Self.posted(602, "a.swift", 2, ":warning: Before"),
        ])
        let new = Finding.warning("New", at: Location(path: "a.swift", line: 3))
        let findings: [Finding] = [
            .warning("Same", at: Location(path: "a.swift", line: 1)).postingReviewComment(),
            .warning("After", at: Location(path: "a.swift", line: 2)).postingReviewComment(),
            new.postingReviewComment(),
            new,
            .warning("Elsewhere", at: Location(path: "a.swift", line: 41)).postingReviewComment(),
        ]
        let posting = try await Self.post(findings, to: github)
        #expect(posting.changes == ReviewComments.Changes(
            kept: 1,
            updated: 1,
            created: 1,
            reviews: ["\(Self.pullRequestURL)#pullrequestreview-1002"],
        ))
        #expect(findings.map(posting.outcome.hasComment(for:)) == [true, true, true, false, false])
    }

    @Test("once posting fails, no finding has its comment, not even one left as it was")
    func noCommentAfterFailure() async throws {
        let github = FakeGitHub(head: Self.head, reviewComments: [Self.posted(601, "a.swift", 1, ":warning: Same")])
        await github.fail("pulls/create-review", with: .status(403, message: "Resource not accessible by integration"))
        let findings: [Finding] = [
            .warning("Same", at: Location(path: "a.swift", line: 1)).postingReviewComment(),
            .warning("New", at: Location(path: "a.swift", line: 3)).postingReviewComment(),
        ]
        let posting = try await Self.post(findings, to: github)
        guard case .failed = posting.outcome else { Issue.record("\(posting.outcome)"); return }
        #expect(findings.map(posting.outcome.hasComment(for:)) == [false, false])
    }
}

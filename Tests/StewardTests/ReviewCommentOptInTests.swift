import Foundation
import Testing
@testable import Steward

/// Which findings ask for a review comment: their own opt-in and their
/// rule's, and how the report carries it.
@Suite("Opting in to review comments")
struct ReviewCommentOptInTests {
    static let location = Location(path: "a.swift", line: 3)

    @Test("a finding asks for a review comment only once it opts in, through the modifier or the initializer")
    func finding() {
        let warning = Finding.warning("w", at: Self.location)
        #expect(!warning.postsReviewComment)
        #expect(warning.postingReviewComment().postsReviewComment)
        #expect(warning.postingReviewComment() == Finding(
            kind: .warning,
            text: "w",
            location: Self.location,
            postsReviewComment: true,
        ))
        #expect(warning.postingReviewComment().postingReviewComment() == warning.postingReviewComment())
        var optedOut = warning.postingReviewComment()
        optedOut.postsReviewComment = false
        #expect(optedOut == warning)
    }

    @Test("the report says a finding asks for a review comment, and leaves the key out of one that doesn't")
    func encoding() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let asking = Finding.warning("w", at: Self.location).postingReviewComment()
        #expect(String(decoding: try encoder.encode(asking), as: UTF8.self) == """
            {"kind":"warning","location":{"line":3,"path":"a.swift"},"review_comment":true,"text":"w"}
            """)
        #expect(String(decoding: try encoder.encode(Finding.message("m")), as: UTF8.self) == """
            {"kind":"message","text":"m"}
            """)
        #expect(try JSONDecoder().decode(Finding.self, from: encoder.encode(asking)) == asking)
        let unmarked = try JSONDecoder().decode(Finding.self, from: Data(#"{"kind":"message","text":"m"}"#.utf8))
        #expect(!unmarked.postsReviewComment)
        let declined = try JSONDecoder().decode(
            Finding.self,
            from: Data(#"{"kind":"message","review_comment":false,"text":"m"}"#.utf8),
        )
        #expect(declined == unmarked)
        #expect(String(decoding: try encoder.encode(declined), as: UTF8.self) == #"{"kind":"message","text":"m"}"#)
    }

    @Test("a rule's opt-in reaches each of its findings, through evaluate and through a run")
    func rule() async throws {
        let plain = Rule("Plain") { _ in [.message("own", at: Self.location).postingReviewComment(), .warning("not")] }
        let opted = Rule("Opted") { _ in [.message("one", at: Self.location), .failure("two")] }
            .postingReviewComments()
        #expect(!plain.postsReviewComments && opted.postsReviewComments)
        #expect(try await plain.evaluate(.stub()).map(\.postsReviewComment) == [true, false])
        #expect(try await opted.evaluate(.stub()).map(\.postsReviewComment) == [true, true])

        let recording = RecordingConsole()
        let findings = try await [plain, opted].findings(
            in: .stub(),
            log: Log(mode: .dryRun, console: recording.console),
        )
        #expect(findings.map(\.postsReviewComment) == [true, false, true, true])
        _ = await recording.finish()
    }

    @Test("a group's rules all opt in with one call, as any list of rules does")
    func rules() async throws {
        let always: @Sendable (Context) throws -> Bool = { _ in true }
        let group = Rule.group(when: always, skipReason: "unused") {
            Rule("One") { _ in [.warning("one", at: Self.location)] }
            Rule("Two") { _ in [.message("two")] }
        }
        #expect(group.map(\.postsReviewComments) == [false, false])
        let opted = group.postingReviewComments()
        #expect(opted.map(\.name) == ["One", "Two"])
        #expect(opted.map(\.postsReviewComments) == [true, true])
        let recording = RecordingConsole()
        let findings = try await opted.findings(in: .stub(), log: Log(mode: .dryRun, console: recording.console))
        _ = await recording.finish()
        #expect(findings.map(\.postsReviewComment) == [true, true])
    }

    @Test("setting a rule's evaluate, or grouping it, keeps its opt-in, and a failure it throws asks too")
    func keptOptIn() async throws {
        var rule = Rule("Opted") { _ in [] }.postingReviewComments()
        rule.evaluate = { _ in [.warning("replaced", at: Self.location)] }
        #expect(try await rule.evaluate(.stub()).map(\.postsReviewComment) == [true])

        let always: @Sendable (Context) throws -> Bool = { _ in true }
        let grouped = Rule.group(when: always, skipReason: "unused") { rule }
        #expect(grouped.map(\.postsReviewComments) == [true])
        #expect(try await grouped[0].evaluate(.stub()).map(\.postsReviewComment) == [true])

        struct Broken: Error {}
        let throwing = Rule("Throws") { _ in throw Broken() }.postingReviewComments()
        let recording = RecordingConsole()
        let findings = try await throwing.findings(in: .stub(), log: Log(mode: .dryRun, console: recording.console))
        _ = await recording.finish()
        // Without a location it gets no comment, but it asks as its rule's
        // findings do.
        #expect(findings.map(\.kind) == [.failure])
        #expect(findings.map(\.postsReviewComment) == [true])
    }
}

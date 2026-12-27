import Foundation
import GitDiffKit
import StewardTesting
import Testing
@testable import Steward

/// What `Rule.changedFiles` gives for a text file whose diff stays binary.
@Suite("Rule.changedFiles on text the diff shows as binary")
struct RuleChangedFilesBinaryTests {
    /// Each file's changed lines, as a `changedFiles` rule gets them in
    /// the repository between `base` and `head`.
    private func changedLineNumbers(
        in repository: TestRepository,
        base: String,
        head: String,
    ) async throws -> [String: LineRangeSet] {
        let git = Git(directory: repository.path, environment: TestRepository.runEnvironment(adding: [:]))
        var context = try Context.fixture(diff: "")
        context.git = try await GitChanges(base: base, head: head, git: git)
        context.localRepository = GitRepository(git: git)
        let rule = Rule.changedFiles("Lines", in: "**") { file in
            [.message(
                file.changedLineNumbers.ranges.map { "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: ","),
                at: Location(path: file.path),
            )]
        }
        let findings = try await rule.check(context, Log(mode: .dryRun, console: RecordingConsole().console))
        return Dictionary(uniqueKeysWithValues: findings.compactMap { finding in
            finding.location.map { location in
                (location.path, LineRangeSet(finding.text.split(separator: ",").compactMap { range in
                    let bounds = range.split(separator: "-").compactMap { Int($0) }
                    return bounds.count == 2 ? bounds[0]...bounds[1] : nil
                }))
            }
        })
    }

    @Test("a small text file whose base side is over the limit has every line changed; a binary one none")
    func baseOverLimit() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        try repository.write(String(repeating: "let value = 1\n", count: 100_000), to: "Generated.swift")
        try repository.write(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0A, 0xFF]), to: "image.png")
        let base = try repository.commit("Start", at: 0)
        try repository.write("let a = 1 // \u{0}\nlet b = 2\n", to: "Generated.swift")
        try repository.write(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0A, 0xFE]), to: "image.png")
        let head = try repository.commit("Shrink", at: 1)

        let lines = try await changedLineNumbers(in: repository, base: base, head: head)
        #expect(lines["Generated.swift"] == LineRangeSet([1...2]))
        #expect(lines["image.png"] == LineRangeSet())
    }

    @Test("text git pairs with another file in its second diff has its new lines changed")
    func renamesPairedAgain() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let lines = (1...60).map { "let value\($0) = \($0)\n" }
        try repository.write(lines.joined(), to: "dir1/x.swift")
        let base = try repository.commit("Start", at: 0)
        try repository.git(["rm", "--quiet", "dir1/x.swift"])
        try repository.write(lines.joined() + "// \u{0}\nlet added = 1\n", to: "dir2/y.swift")
        let new = (1...10).map { "let new\($0) = \($0)\n" }
        try repository.write(lines.prefix(50).joined() + "// \u{0}\n" + new.joined(), to: "dir3/x.swift")
        try repository.write("let plain = 1\n", to: "dir4/x.swift")
        let head = try repository.commit("Move", at: 1)

        let changed = try await changedLineNumbers(in: repository, base: base, head: head)
        #expect([61, 62].allSatisfy { changed["dir2/y.swift"]?.contains($0) == true }, "\(changed)")
        #expect([51, 61].allSatisfy { changed["dir3/x.swift"]?.contains($0) == true }, "\(changed)")
    }

    @Test("every line of UTF-8 text is counted as git counts lines, a last one without a line feed too")
    func everyLine() {
        #expect(Rule.everyLine(ofText: Array("a\nb\n".utf8)) == LineRangeSet([1...2]))
        #expect(Rule.everyLine(ofText: Array("a\nb".utf8)) == LineRangeSet([1...2]))
        #expect(Rule.everyLine(ofText: []) == LineRangeSet())
        #expect(Rule.everyLine(ofText: [0xFF, 0x0A]) == LineRangeSet())
    }
}

import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
import Testing
@testable import Steward

/// The rule on files whose changed lines a plain diff doesn't show: text
/// git takes for binary, files the pull request adds, and code reached
/// through symbolic links.
@Suite("The diagnostics rule where a diff shows no lines")
struct DiagnosticsRuleUnseenLinesTests {
    private static let rule = "Diagnostics on changed lines"
    private static let time = 1_700_000_000

    /// A repository whose pull request edits `a.swift`, adds `b.swift` and
    /// a name with pathspec magic, edits `latin.c`, which isn't UTF-8, and
    /// renames and edits `r.swift`, so that git diffs each as binary;
    /// renames `Api.generated.swift`, which the base marks `-diff`, and
    /// adds to it; shrinks `big.swift`, past the limit at the base; edits
    /// `gen.swift`, which the
    /// base's attributes mark `-diff`, edits `src/x.h`, which the untouched
    /// link `include/x.h` names, and adds a link to a file and one to a
    /// directory, both into the untouched `Other/`. Checked out at the
    /// merge.
    private struct Fixture {
        let repository: TestRepository
        let base: String
        let head: String
        let built: String

        init() throws {
            repository = try TestRepository()
            let lines = (1...5).map { "let v\($0) = \($0)\n" }
            try repository.write(lines.joined(), to: "a.swift")
            try repository.write("let g = 1\nlet h = 2\nlet i = 3\n", to: "gen.swift")
            try repository.write("gen.swift -diff\n*.generated.swift -diff\n", to: ".gitattributes")
            try repository.write(lines.joined() + lines.joined(), to: "Api.generated.swift")
            try repository.write(String(repeating: "let big = 1\n", count: 100_000), to: "big.swift")
            try repository.write((1...5).map { "int x\($0);\n" }.joined(), to: "src/x.h")
            try repository.write("one\ntwo\nthree\n", to: "Other/payload.txt")
            // Not UTF-8, as a Latin-1 C file isn't.
            try repository.write(Data("int a;\nint caf".utf8) + Data([0xE9]) + Data(";\n".utf8), to: "latin.c")
            try repository.write(lines.joined(), to: "r.swift")
            try Self.link("include/x.h", to: "../src/x.h", in: repository)
            // Links the pull request only moves, so the diff gives no mode.
            try Self.link("Links/file.swift", to: "../Other/payload.txt", in: repository)
            try Self.link("Links/dir", to: "../Other", in: repository)
            // A file whose old path a directory takes at the head.
            try repository.write(lines.joined() + "let d = 1 // \u{0}\n", to: "dee")
            base = try repository.commit("Start", at: DiagnosticsRuleUnseenLinesTests.time)

            try repository.git(["switch", "--quiet", "--create", "feature"])
            var edited = lines
            edited[2] = "let v3 = 33 // \u{0}\n"
            try repository.write(edited.joined(), to: "a.swift")
            try repository.write("let b1 = 1 // \u{0}\nlet b2 = 2\nlet b3 = 3\n", to: "b.swift")
            try repository.write(Data("int a; /* \0 */\nint caf".utf8) + Data([0xE9]) + Data(";\n".utf8), to: "latin.c")
            try repository.write("let c = 1 // \u{0}\n", to: ":(glob)c*.swift")
            try repository.git(["mv", "r.swift", "moved.swift"])
            // Renamed away from a path the base marks `-diff`, and added to.
            try repository.git(["mv", "Api.generated.swift", "Api.swift"])
            try repository.write(lines.joined() + lines.joined() + "let added = 1\n", to: "Api.swift")
            try repository.git(["mv", "Links", "Moved"])
            try repository.git(["mv", "dee", "nn"])
            try repository.write(lines.joined() + "let d = 2 // \u{0}\n", to: "nn")
            // Not UTF-8, under the old path the rename's pathspec names.
            try repository.write(Data([0xFF, 0xFE, 0, 1]), to: "dee/img.png")
            // Large on the base's side only.
            try repository.write("let small = 1 // \u{0}\n", to: "big.swift")
            var moved = lines
            moved[1] = "let v2 = 22 // \u{0}\n"
            try repository.write(moved.joined(), to: "moved.swift")
            try repository.write("let g = 1\nlet h = 22\nlet i = 3\n", to: "gen.swift")
            try repository.write((1...5).map { $0 == 3 ? "int y3;\n" : "int x\($0);\n" }.joined(), to: "src/x.h")
            try Self.link("Sources/App/e.swift", to: "../../Other/payload.txt", in: repository)
            try Self.link("Sources/App/Extra", to: "../../Other", in: repository)
            head = try repository.commit("Change files", at: DiagnosticsRuleUnseenLinesTests.time + 100)

            try repository.git(["switch", "--quiet", "--create", "merged", base])
            built = try repository.merge("feature", at: DiagnosticsRuleUnseenLinesTests.time + 200)
        }

        private static func link(_ path: String, to destination: String, in repository: TestRepository) throws {
            let url = repository.url.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
            )
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
        }
    }

    /// The rule's findings for a SwiftLint report of `lines`, and its log.
    private func run(_ fixture: Fixture, lines: [String]) async throws -> (findings: [Finding], log: [String]) {
        try fixture.repository.write(lines.map { "\($0)\n" }.joined(), to: "reports/swiftlint.log")
        let context = try await Context.actions(environment: fixture.repository.actionsEnvironment(
            base: fixture.base,
            head: fixture.head,
            built: fixture.built,
        ))
        let console = RecordingConsole()
        let rule = Rule.diagnosticsOnChangedLines(in: [.swiftLint("reports/swiftlint.log")])
        let findings = try await [rule].findings(in: context, log: Log(mode: .dryRun, console: console.console))
        let log = await console.finish().map { entry in
            switch entry {
            case .output(let text), .error(let text): text
            }
        }
        return (findings, log.joined().split(separator: "\n").map(String.init))
    }

    private func warning(_ path: String, _ line: Int, _ message: String) -> Finding {
        Finding(kind: .warning, text: "\(message) (`r`)", location: Location(path: path, line: line), rule: Self.rule)
    }

    @Test("text git takes for binary is diffed as text, unless the base's attributes say binary")
    func textDiffedAsText() async throws {
        let fixture = try Fixture()
        defer { fixture.repository.remove() }
        let changes = try await GitChanges(
            base: fixture.base,
            head: fixture.head,
            git: Git(directory: fixture.repository.path),
        )
        let changed = changes.changedLineNumbers
        #expect(changed.files["a.swift"] == LineRangeSet([3...3]))
        #expect(changed.files["b.swift"] == LineRangeSet([1...3]))
        #expect(changed.files[":(glob)c*.swift"] == LineRangeSet([1...1]))
        #expect(changed.files["moved.swift"] == LineRangeSet([2...2]))
        #expect(changes.renamedFiles.contains(GitChanges.Rename(from: "r.swift", to: "moved.swift")))
        #expect(changes.renamedFiles.contains(GitChanges.Rename(from: "Api.generated.swift", to: "Api.swift")))
        #expect(changed.files["Api.swift"] == LineRangeSet([11...11]))
        #expect(changes.file(at: "big.swift")?.header.isBinary == true)
        #expect(changed.files["nn"] == LineRangeSet([6...6]))
        #expect(changes.file(at: "dee/img.png")?.header.isBinary == true)
        #expect(changes.file(at: "latin.c")?.header.isBinary == true)
        #expect(changes.file(at: "gen.swift")?.header.isBinary == true)
        #expect(changes.filesBinaryByAttributes == ["gen.swift"])
        #expect(changes.filesBinaryByContent == ["big.swift", "dee/img.png", "latin.c"])
        #expect(changes.changedLinks == ["Sources/App/e.swift", "Sources/App/Extra", "Moved/file.swift", "Moved/dir"])
    }

    @Test("the second diff's paths go to git in calls of at most 1,000 files and 64 KiB, a rename's two in one")
    func calls() {
        let renames = (0..<1_500).map { index in
            """
            diff --git a/old\(index) b/new\(index)
            similarity index 90%
            rename from old\(index)
            rename to new\(index)
            Binary files a/old\(index) and b/new\(index) differ

            """
        }
        let calls = GitChanges.calls(for: Diff(diff: renames.joined()).files.map { ($0, 0) })
        #expect(calls.map(\.count) == [2_000, 1_000])
        let pairs = calls.flatMap { call in
            stride(from: 0, to: call.count, by: 2).map { (call[$0], call[$0 + 1]) }
        }
        #expect(pairs.allSatisfy { new, old in new.dropFirst(3).elementsEqual(old.dropFirst(3)) })
        let long = String(repeating: "x", count: 40_000)
        let longNames = (0..<3).map { index in
            let path = "\(long)\(index)"
            return "diff --git a/\(path) b/\(path)\nBinary files a/\(path) and b/\(path) differ\n"
        }
        #expect(GitChanges.calls(for: Diff(diff: longNames.joined()).files.map { ($0, 0) }).map(\.count) == [1, 1, 1])
        let sized = Diff(diff: renames.prefix(3).joined()).files.map { ($0, GitChanges.contentBytesPerCall / 2) }
        #expect(GitChanges.calls(for: sized).map(\.count) == [4, 2])
    }

    @Test("a name that isn't UTF-8, or is decomposed, is read again by its bytes")
    func namesByBytes() async throws {
        let repository = try TestRepository()
        defer { repository.remove() }
        let base = try repository.commit("Start", at: Self.time)
        let contents = Array("let a = 1 // \u{0}\nlet b = 2\n".utf8)
        let notUTF8: [UInt8] = Array("a".utf8) + [0xFF] + Array(".swift".utf8)
        let decomposed = Array("nai\u{0308}ve.swift".utf8)
        let head = try repository.commit(
            [
                .file(notUTF8, contents, in: repository),
                .file(decomposed, contents, in: repository),
                .file(Array("a\u{FFFD}.swift".utf8), Array("let other = 1 // \u{0}\n".utf8), in: repository),
            ],
            "Add files",
            at: Self.time + 100,
        )
        let changes = try await GitChanges(base: base, head: head, git: Git(directory: repository.path))
        #expect(!changes.diff.files.contains { $0.header.isBinary })
        let lines = changes.diff.files.map { file in
            (file.header.newPath?.bytes ?? [], file.lines.count { $0.info.kind == .addition })
        }
        #expect(lines.first { $0.0 == notUTF8 }?.1 == 2)
        #expect(lines.first { $0.0 == decomposed }?.1 == 2)
        #expect(lines.first { $0.0 == Array("a\u{FFFD}.swift".utf8) }?.1 == 1)
    }

    @Test("diagnostics in text git took for binary, in added files and through changed links are found")
    func unseenLines() async throws {
        let fixture = try Fixture()
        defer { fixture.repository.remove() }
        let (findings, log) = try await run(fixture, lines: [
            "a.swift:3:1: warning: edited (r)",
            "a.swift:1:1: warning: unchanged (r)",
            "b.swift:2:1: warning: added (r)",
            "b.swift:9:1: warning: past the added file's end (r)",
            "latin.c:2:1: warning: in a file that stays binary (r)",
            "gen.swift:2:1: warning: binary by the base's attributes (r)",
            "\(fixture.repository.path)/include/x.h:3:1: warning: through an untouched link (r)",
            "include/x.h:1:1: warning: through an untouched link, unchanged (r)",
            "Sources/App/e.swift:2:1: warning: through an added link (r)",
            "Sources/App/Extra/payload.txt:3:1: warning: through an added directory link (r)",
            "Other/payload.txt:2:1: warning: the untouched target itself (r)",
            "Moved/file.swift:2:1: warning: through a moved link (r)",
            "Moved/dir/payload.txt:3:1: warning: through a moved directory link (r)",
        ])
        // The name with pathspec magic starts with a colon, which no log
        // from the top level can carry.
        #expect(findings.first?.kind == .failure)
        #expect(findings.first?.text.hasSuffix("\n`:(glob)c*.swift`") == true)
        #expect(findings.dropFirst().elementsEqual([
            warning("Moved/dir/payload.txt", 3, "through a moved directory link"),
            warning("Moved/file.swift", 2, "through a moved link"),
            warning("Sources/App/Extra/payload.txt", 3, "through an added directory link"),
            warning("Sources/App/e.swift", 2, "through an added link"),
            warning("a.swift", 3, "edited"),
            warning("b.swift", 2, "added"),
            warning("b.swift", 9, "past the added file's end"),
            warning("latin.c", 2, "in a file that stays binary"),
            warning("src/x.h", 3, "through an untouched link"),
        ]))
        #expect(log.first == """
            SwiftLint output reports/swiftlint.log: 13 diagnostics, 9 on changed lines, 2 elsewhere in changed \
            files, 0 dropped for lines the head commit doesn't have
            """)
    }
}

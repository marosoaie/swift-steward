import BuildLogKit
import DiffDiagnostics
import Foundation
import GitDiffKit
import Testing

@Suite("DiagnosticPathResolver")
struct DiagnosticPathResolverTests {
    static let paths = ["Foo.swift", "Sources/App/Foo.swift", "Sources/App/Bar.swift", "Docs/Read Me.md"]

    @Test("a known path resolves to itself, and an unknown one to nothing")
    func exactPaths() {
        var resolver = DiagnosticPathResolver(paths: Self.paths)
        #expect(resolver.resolve("Sources/App/Bar.swift") == ["Sources/App/Bar.swift"])
        #expect(resolver.resolve("Docs/Read Me.md") == ["Docs/Read Me.md"])
        #expect(resolver.resolve("Sources/App/Baz.swift").isEmpty)
        #expect(resolver.resolve("").isEmpty)
    }

    @Test("an absolute path resolves to every known path it ends with, on a component boundary")
    func suffixes() {
        var resolver = DiagnosticPathResolver(paths: Self.paths)
        #expect(resolver.resolve("/ci/Sources/App/Foo.swift") == ["Foo.swift", "Sources/App/Foo.swift"])
        #expect(resolver.resolve("/ci/Other/Foo.swift") == ["Foo.swift"])
        #expect(resolver.resolve("/ci/Sources/App/FooBar.swift").isEmpty)
        #expect(resolver.resolve("/ci/MyFoo.swift").isEmpty)
    }

    @Test("a path the checkout resolves, its links followed, is that file; one it doesn't is read lexically")
    func realPathInCheckout() {
        // As if `include/a.h` were a link to `src/a.h` in the checkout.
        let real: @Sendable (String) -> String? = { path in
            ["/ci/include/a.h": "src/a.h", "include/a.h": "src/a.h"][path]
        }
        var resolver = DiagnosticPathResolver(
            paths: ["src/a.h", "include/a.h"],
            repoRoots: ["/ci"],
            existsInCheckout: { _ in true },
            realPathInCheckout: real
        )
        #expect(resolver.resolve("/ci/include/a.h") == ["src/a.h"])
        #expect(resolver.resolve("include/a.h") == ["src/a.h"])
        #expect(resolver.resolve("/ci/lib/../include/a.h") == ["include/a.h"])
        #expect(resolver.pathFromRoot(of: "/ci/lib/../include//./a.h") == "lib/../include/a.h")
        #expect(resolver.pathFromRoot(of: "include/./a.h") == "include/a.h")
        #expect(resolver.pathFromRoot(of: "/elsewhere/a.h") == nil)
    }

    @Test("the repository root is stripped first, with or without its trailing slash")
    func repositoryRoot() {
        var withSlash = DiagnosticPathResolver(paths: Self.paths, repoRoots: ["/ci/checkout/"])
        var withoutSlash = DiagnosticPathResolver(paths: Self.paths, repoRoots: ["/ci/checkout"])
        #expect(withSlash.resolve("/ci/checkout/Foo.swift") == ["Foo.swift"])
        #expect(withoutSlash.resolve("/ci/checkout/Foo.swift") == ["Foo.swift"])
        #expect(withoutSlash.resolve("/ci/checkout/Sources/App/Foo.swift") == ["Sources/App/Foo.swift"])
        // A root that only shares a prefix with the path's directory isn't stripped.
        #expect(withoutSlash.resolve("/ci/checkout2/Sources/App/Bar.swift") == ["Sources/App/Bar.swift"])
        // Elsewhere, suffixes still resolve.
        #expect(withSlash.resolve("/elsewhere/Sources/App/Bar.swift") == ["Sources/App/Bar.swift"])
    }

    @Test("a root that reads as nothing, such as `.`, strips nothing from an absolute path")
    func emptyRoot() {
        var resolver = DiagnosticPathResolver(paths: Self.paths, repoRoots: [".", "./"])
        #expect(resolver.resolve("/Sources/App/Foo.swift") == ["Foo.swift", "Sources/App/Foo.swift"])
    }

    @Test("each spelling of the root is stripped, so a log written under either resolves exactly")
    func severalRoots() {
        var resolver = DiagnosticPathResolver(paths: Self.paths, repoRoots: ["/tmp/x", "/private/tmp/x"])
        #expect(resolver.resolve("/tmp/x/Sources/App/Foo.swift") == ["Sources/App/Foo.swift"])
        #expect(resolver.resolve("/private/tmp/x/Sources/App/Foo.swift") == ["Sources/App/Foo.swift"])
    }

    @Test("a file named like another under a directory named like the checkout doesn't take its diagnostics")
    func lookAlike() {
        let paths = ["Sources/App/Greeter.swift", "myrepo/Sources/App/Greeter.swift"]
        let logPath = "/home/runner/work/myrepo/myrepo/Sources/App/Greeter.swift"
        var withoutRoot = DiagnosticPathResolver(paths: paths)
        #expect(withoutRoot.resolve(logPath) == paths.sorted())
        var withRoot = DiagnosticPathResolver(paths: paths, repoRoots: ["/home/runner/work/myrepo/myrepo"])
        #expect(withRoot.resolve(logPath) == ["Sources/App/Greeter.swift"])
    }

    @Test("a path is read lexically first, so one through `..` resolves to the file it names")
    func lexicalPaths() {
        let paths = ["lib/include/helper.h", "Sources/App/Bar.swift"]
        var resolver = DiagnosticPathResolver(paths: paths, repoRoots: ["/ci"])
        #expect(resolver.resolve("/ci/lib/src/../include/helper.h") == ["lib/include/helper.h"])
        #expect(resolver.resolve("/ci/./Sources//App/./Bar.swift") == ["Sources/App/Bar.swift"])
        #expect(resolver.resolve("lib/src/../include/helper.h") == ["lib/include/helper.h"])
    }

    @Test(
        "reading a path lexically drops `.` and empty parts, and takes back a part for each `..`, never above it",
        arguments: [
            ("a/b/../c", "a/c"),
            ("./a/./b", "a/b"),
            ("a//b/", "a/b"),
            ("a/../../b", "../b"),
            ("../a", "../a"),
            ("/../a", "/a"),
            ("/ci/lib/src/../../x", "/ci/x"),
            ("..", ".."),
            ("/", "/"),
            ("a/b/../\u{301}c", "a/\u{301}c"),
            ("/\u{301}a/../b", "/b"),
        ]
    )
    func normalized(path: String, expected: String) {
        #expect(DiagnosticPathResolver.normalized(path) == expected)
    }

    @Test("a path naming a file in the checkout resolves exactly, never to a suffix, and the rest still by suffix")
    func checkedOutPaths() {
        let checkout: Set = ["Foo.swift", "Other/Foo.swift", "Sources/App/Foo.swift"]
        var resolver = DiagnosticPathResolver(paths: Self.paths, repoRoots: ["/ci"]) { checkout.contains($0) }
        #expect(resolver.resolve("/ci/Other/Foo.swift").isEmpty)
        #expect(resolver.resolve("/ci/Foo.swift") == ["Foo.swift"])
        #expect(resolver.resolve("/ci/Sources/App/Foo.swift") == ["Sources/App/Foo.swift"])
        // No file there, so the suffix match stands.
        #expect(resolver.resolve("/ci/Gone/Foo.swift") == ["Foo.swift"])
        #expect(resolver.resolve("/elsewhere/Other/Foo.swift") == ["Foo.swift"])
    }

    @Test("resolving the same path again gives the same answer, found or not")
    func cachedAnswers() {
        var resolver = DiagnosticPathResolver(paths: Self.paths, repoRoots: ["/ci"])
        let paths = ["/ci/Foo.swift", "/x/Sources/App/Bar.swift", "/x/Nope.swift"]
        let first = paths.map { resolver.resolve($0) }
        let second = paths.map { resolver.resolve($0) }
        #expect(first == [["Foo.swift"], ["Sources/App/Bar.swift"], []])
        #expect(second == first)
    }

    @Test("no known paths resolve nothing")
    func noPaths() {
        var resolver = DiagnosticPathResolver(paths: [String]())
        #expect(resolver.resolve("/ci/Foo.swift").isEmpty)
    }

    /// Paths, and whether a log can't name them so as to be read back.
    static let readability = [
        ("Sources/App/x:1:note:y/Greeter.swift", true),
        ("Sources/App/x:1:2: warning: y/Greeter.swift", true),
        ("a:10:fatal error:b.c", true),
        // Read back with a column, but without one the parser ends the path before `:7`.
        ("Sources/notes.txt:7", true),
        ("Sources/App/a\u{1B}]b/Greeter.swift", true),
        ("Sources/App/a\nb.swift", true),
        ("Sources/App/a\r\nb.swift", true),
        // The log parser reads every other control character as part of a path.
        ("Sources/App/a\tb.swift", false),
        ("Sources/App/a\rb.swift", false),
        // A message can't hold a carriage return, so the parser looks past the first part.
        ("a:1:note:x\rb.swift", false),
        ("Sources/App/a\u{9B}b.swift", false),
        ("Sources/App/a\u{2028}b.swift", false),
        ("Sources/App/Greeter.swift", false),
        ("Docs/Read Me.md", false),
        ("Notes/12:30:note.txt", false),
        ("Sources/Café.swift", false),
        // A path from the top level can't start with a colon.
        (":a.c", true),
        (":d/x.c", true),
        // A prepended mark joins the colon after it into one character.
        ("Sources/a.c\u{600}", true),
    ]

    @Test(
        "a path with a line feed, an escape, or a part that reads as a line number can't be read back from a log",
        arguments: readability
    )
    func unreadableInLogs(path: String, isUnreadable: Bool) {
        #expect(DiagnosticPathResolver.isUnreadableInLogs(path) == isUnreadable)
    }

    @Test(
        "a path is unreadable in logs exactly when a warning in it, absolute or from the top level, misses its line",
        arguments: readability.map(\.0)
    )
    func unreadableOracle(path: String) {
        #expect(Self.missesItsLine(path) == DiagnosticPathResolver.isUnreadableInLogs(path))
    }

    @Test(
        "a path of printable ASCII without a colon is read back, as the parser reads it, wherever the character",
        arguments: (0x20...0x7E).filter { $0 != UInt8(ascii: ":") && $0 != UInt8(ascii: "/") }
            .map { String(UnicodeScalar(UInt8($0))) }
    )
    func printableASCII(character: String) {
        for path in ["\(character)a.c", "d/a\(character)b.c", "a.c\(character)"] {
            #expect(!DiagnosticPathResolver.isUnreadableInLogs(path), "\(path.debugDescription)")
            #expect(!Self.missesItsLine(path), "\(path.debugDescription)")
        }
    }

    /// Whether a warning in `path`, named absolute or from the top level,
    /// with a column or without, misses its line.
    static func missesItsLine(_ path: String) -> Bool {
        ["/ci/\(path)", path].contains { spelling in
            ["3:1", "3"].contains { place in
                var parser = ClangStyleLogParser()
                parser.consume("\(spelling):\(place): warning: w\n")
                return DiagnosticMatcher.match(
                    parser.finalize(),
                    against: ChangedLineNumbers(files: [path: LineRangeSet([3...3])])
                ).isEmpty
            }
        }
    }

    @Test("a path the checkout resolves, its links followed, is that file; one it doesn't is read lexically")
    func realPathInCheckout() {
        // As if `include/a.h` were a link to `src/a.h` in the checkout.
        let real: @Sendable (String) -> String? = { path in
            ["/ci/include/a.h": "src/a.h", "include/a.h": "src/a.h"][path]
        }
        var resolver = DiagnosticPathResolver(
            paths: ["src/a.h", "include/a.h"],
            repoRoots: ["/ci"],
            existsInCheckout: { _ in true },
            realPathInCheckout: real
        )
        #expect(resolver.resolve("/ci/include/a.h") == ["src/a.h"])
        #expect(resolver.resolve("include/a.h") == ["src/a.h"])
        #expect(resolver.resolve("/ci/lib/../include/a.h") == ["include/a.h"])
    }

    @Test("a `/` that a combining mark follows still separates, as the system reads the path")
    func combiningMarkAfterSlash() {
        var resolver = DiagnosticPathResolver(paths: ["lib/\u{301}inc/helper.h"], repoRoots: ["/ws"])
        #expect(resolver.resolve("/ws/lib/src/../\u{301}inc/helper.h") == ["lib/\u{301}inc/helper.h"])
        #expect(DiagnosticPathResolver.components(of: "a/\u{301}b") == ["a", "\u{301}b"])
    }

    @Test("a path through `..` resolves to the file the system opens for it, after a link to a sibling directory too")
    func dotDotOracle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Each file holds its own path.
        let files = ["Foo.h", "vendor/Foo.h", "include/helper.h", "lib/include/helper.h", "vendor/include/helper.h"]
        for file in files {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(file.utf8).write(to: url)
        }
        for directory in ["Sources", "lib/src"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(directory),
                withIntermediateDirectories: true
            )
        }
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("vendor/link").path,
            withDestinationPath: "../Sources"
        )
        var resolver = DiagnosticPathResolver(paths: files, repoRoots: [root.path])

        let logPaths = [
            "vendor/link/../Foo.h", "lib/src/../include/helper.h", "vendor/../Foo.h",
            "vendor/link/../include/./helper.h", "vendor/link/..//include//helper.h",
        ]
        for logPath in logPaths {
            let opened = try String(contentsOfFile: "\(root.path)/\(logPath)", encoding: .utf8)
            #expect(resolver.resolve("\(root.path)/\(logPath)").contains(opened), "\(logPath) opens \(opened)")
        }
    }

    @Test("an empty path has no spellings, not the working directory's")
    func emptySpellings() {
        #expect(DiagnosticPathResolver.spellings(of: "").isEmpty)
    }

    @Test("a directory's spellings are as given and with its symbolic links resolved")
    func spellings() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = base.appendingPathComponent("target", isDirectory: true)
        let link = base.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let spellings = DiagnosticPathResolver.spellings(of: link.path)
        #expect(spellings.first == link.path)
        #expect(spellings.contains { $0.hasSuffix("/target") })
    }

    @Test(
        "a root's physical spelling, which on macOS starts with /private, is stripped too",
        .enabled(if: FileManager.default.fileExists(atPath: "/private/tmp"))
    )
    func physicalSpelling() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // As a shell started there prints it, without /private.
        let root = directory.resolvingSymlinksInPath().path
        #expect(!root.hasPrefix("/private/"))
        var resolver = DiagnosticPathResolver(
            paths: ["Foo.swift", "Sources/Foo.swift"],
            repoRoots: DiagnosticPathResolver.spellings(of: root)
        )
        #expect(resolver.resolve("/private\(root)/Sources/Foo.swift") == ["Sources/Foo.swift"])
    }
}

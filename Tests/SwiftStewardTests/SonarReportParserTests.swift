import Foundation
import Testing
@testable import BuildLogKit

@Suite("SonarReportParser")
struct SonarReportParserTests {
    static let report = """
        {
          "total": 5,
          "issues": [
            {
              "key": "a1",
              "rule": "swift:S1481",
              "severity": "MINOR",
              "project": "my-org:my-project",
              "component": "my-org:my-project:Sources/App/Foo.swift",
              "line": 42,
              "textRange": { "startLine": 42, "endLine": 42, "startOffset": 8, "endOffset": 14 },
              "message": "Remove this unused variable"
            },
            {
              "key": "a2",
              "rule": "swift:S2068",
              "severity": "BLOCKER",
              "project": "my-org:my-project",
              "component": "my-org:my-project:Sources/App/Secrets.swift",
              "line": 7,
              "message": "Review this hardcoded credential"
            },
            {
              "key": "a3",
              "rule": "swift:S1135",
              "severity": "INFO",
              "project": "my-org:my-project",
              "component": "my-org:my-project:Sources/App/Foo.swift",
              "line": 3,
              "message": "Complete the task associated to this TODO"
            },
            {
              "key": "file-level",
              "rule": "swift:S104",
              "severity": "MAJOR",
              "project": "my-org:my-project",
              "component": "my-org:my-project:Sources/App/Huge.swift",
              "message": "File has too many lines"
            },
            {
              "key": "already-fixed",
              "rule": "swift:S1481",
              "severity": "MAJOR",
              "project": "my-org:my-project",
              "component": "my-org:my-project:Sources/App/Foo.swift",
              "line": 99,
              "resolution": "FIXED",
              "message": "Remove this unused variable"
            }
          ]
        }
        """

    @Test("maps issues to diagnostics: path, line, column, severity, rule")
    func mapsIssues() {
        let diagnostics = SonarReportParser.diagnostics(in: Self.report)
        #expect(diagnostics == [
            Diagnostic(
                path: "Sources/App/Foo.swift",
                line: 42,
                column: 9,
                severity: .warning,
                message: "Remove this unused variable",
                rule: "swift:S1481",
            ),
            Diagnostic(
                path: "Sources/App/Secrets.swift",
                line: 7,
                severity: .error,
                message: "Review this hardcoded credential",
                rule: "swift:S2068",
            ),
            Diagnostic(
                path: "Sources/App/Foo.swift",
                line: 3,
                severity: .note,
                message: "Complete the task associated to this TODO",
                rule: "swift:S1135",
            ),
        ])
    }

    @Test("file-level and resolved issues are skipped")
    func skipsUnmatchable() {
        let paths = SonarReportParser.diagnostics(in: Self.report).map(\.path)
        #expect(!paths.contains("Sources/App/Huge.swift"))
        #expect(!SonarReportParser.diagnostics(in: Self.report).contains { $0.line == 99 })
    }

    @Test("the 10.x impacts taxonomy maps when legacy severity is absent")
    func impactsTaxonomy() {
        let report = """
            {
              "issues": [
                {
                  "component": "p:A.swift",
                  "line": 1,
                  "message": "m1",
                  "impacts": [ { "softwareQuality": "SECURITY", "severity": "HIGH" } ]
                },
                {
                  "component": "p:A.swift",
                  "line": 2,
                  "message": "m2",
                  "impacts": [ { "softwareQuality": "MAINTAINABILITY", "severity": "LOW" } ]
                },
                {
                  "component": "p:A.swift",
                  "line": 3,
                  "message": "m3",
                  "impacts": [ { "softwareQuality": "MAINTAINABILITY", "severity": "INFO" } ]
                }
              ]
            }
            """
        let severities = SonarReportParser.diagnostics(in: report).map(\.severity)
        #expect(severities == [.error, .warning, .note])
    }

    @Test("a merged top-level array of issues is accepted")
    func topLevelArray() {
        let report = """
            [ { "component": "p:A.swift", "line": 5, "severity": "MAJOR", "message": "m" } ]
            """
        let diagnostics = SonarReportParser.diagnostics(in: report)
        #expect(diagnostics.map(\.line) == [5])
    }

    @Test("garbage input yields no diagnostics instead of failing")
    func garbageInput() {
        #expect(SonarReportParser.diagnostics(in: "not json at all").isEmpty)
        #expect(SonarReportParser.diagnostics(in: "").isEmpty)
        #expect(SonarReportParser.diagnostics(in: "{\"unrelated\": true}").isEmpty)
    }

    @Test("duplicate issues collapse")
    func deduplicates() {
        let report = """
            {
              "issues": [
                { "component": "p:A.swift", "line": 1, "severity": "MAJOR", "message": "m" },
                { "component": "p:A.swift", "line": 1, "severity": "MAJOR", "message": "m" }
              ]
            }
            """
        #expect(SonarReportParser.diagnostics(in: report).count == 1)
    }

    @Test(
        "an issue's project key, colons and all, is stripped from its component, leaving the path's own colons",
        arguments: [
            ("my-org:app", "my-org:app:Sources/a:b.swift", "Sources/a:b.swift"),
            ("my-org:app", "my-org:app:a:b.swift", "a:b.swift"),
            ("app", "app:dir:x/File.swift", "dir:x/File.swift"),
            ("app", "app:Sources/File.swift", "Sources/File.swift"),
            ("app", "app:\u{301}b.swift", "\u{301}b.swift"),
        ],
    )
    func projectKey(project: String, component: String, path: String) {
        let report = """
            [ { "project": "\(project)", "component": "\(component)", "line": 1, "severity": "BLOCKER" } ]
            """
        #expect(SonarReportParser.diagnostics(in: report).map(\.path) == [path])
    }

    @Test(
        """
        without a project key, a path with a `/` follows the last `:` before it, \
        and a top-level one is read at every `:`, longest first
        """,
        arguments: [
            ("app:Sources/a:b.swift", ["Sources/a:b.swift"]),
            ("my-org:app:Sources/a:b.swift", ["Sources/a:b.swift"]),
            ("Sources/a:b.swift", ["Sources/a:b.swift"]),
            // A first directory with a `:` reads as part of the key.
            ("app:dir:x/File.swift", ["x/File.swift"]),
            ("app:a:b.swift", ["a:b.swift", "b.swift"]),
            ("my-org:app:a:b.swift", ["app:a:b.swift", "a:b.swift", "b.swift"]),
            ("File.swift", ["File.swift"]),
            // A `:` that a combining mark follows still separates.
            ("app:\u{301}b.swift", ["\u{301}b.swift"]),
        ],
    )
    func withoutProjectKey(component: String, paths: [String]) {
        let report = """
            [ { "component": "\(component)", "line": 1, "severity": "BLOCKER", "message": "m" } ]
            """
        let diagnostics = SonarReportParser.diagnostics(in: report)
        #expect(diagnostics.map(\.path) == paths)
        #expect(diagnostics.allSatisfy { $0.severity == .error && $0.line == 1 && $0.message == "m" })
    }

    @Test(
        "a project key the component doesn't start with, an empty one, or one no path follows, reads as none",
        arguments: [
            ("other", "app:a:b.swift"),
            ("", "my-org:app:Sources/a:b.swift"),
            ("app:a", "app:ab.swift"),
            ("app", "app:"),
            ("my-org:app", "my-org:app"),
            ("app", "Sources/a:b.swift"),
        ],
    )
    func unusableProjectKey(project: String, component: String) {
        let withKey = #"[ { "project": "\#(project)", "component": "\#(component)", "line": 1 } ]"#
        let withoutKey = #"[ { "component": "\#(component)", "line": 1 } ]"#
        #expect(SonarReportParser.diagnostics(in: withKey) == SonarReportParser.diagnostics(in: withoutKey))
    }

    @Test("a key has at most 400 characters and a file name 255, so a run of colons gives only the paths both allow")
    func runOfColons() {
        // 610 characters, with a `:` at every odd offset below 600: a key
        // can end at those below 401, and 255 characters or fewer follow
        // those from 355 on.
        let component = String(repeating: "a:", count: 300) + "File.swift"
        let report = #"[ { "component": "\#(component)", "line": 1 } ]"#
        let paths = SonarReportParser.diagnostics(in: report).map(\.path)
        #expect(paths == stride(from: 355, through: 399, by: 2).map { String(component.dropFirst($0 + 1)) })
    }

    @Test(
        "a key of 400 characters and a top-level file's name of 255 are read, and a longer one of either is not",
        arguments: [(400, 255), (401, 255), (400, 256)],
    )
    func longestKeyAndName(keyLength: Int, nameLength: Int) {
        let name = String(repeating: "b", count: nameLength)
        let component = "\(String(repeating: "a", count: keyLength)):\(name)"
        let report = #"[ { "component": "\#(component)", "line": 1 } ]"#
        let paths = SonarReportParser.diagnostics(in: report).map(\.path)
        #expect(paths == (keyLength <= 400 && nameLength <= 255 ? [name] : [component]))
    }

    @Test("a component that no path of a file name's length follows reads as itself")
    func longComponent() {
        let component = String(repeating: "a:", count: 10_000) + "File.swift"
        let report = #"[ { "component": "\#(component)", "line": 1 } ]"#
        #expect(SonarReportParser.diagnostics(in: report).map(\.path) == [component])
    }

    @Test("a failed decode clears the buffer before the next report", arguments: [1, 7, 4096])
    func recoverAfterMalformedReport(chunkSize: Int) throws {
        var parser = SonarReportParser()
        func feed(_ text: String) {
            let bytes = Array(text.utf8)
            // Each chunk advances the same parser.
            for start in stride(from: 0, to: bytes.count, by: chunkSize) {
                parser.consume(bytes[start..<min(start + chunkSize, bytes.count)])
            }
        }

        feed(#"{"issues":[{"component":"p:A.swift","line":1},{}]}"#)
        guard case .failure(.malformedSonar) = parser.finalizeReport() else {
            Issue.record("Expected a decoding failure for a missing component")
            return
        }
        feed(#"{"issues":[]}"#)
        let empty = try parser.finalizeReport().get()
        #expect(empty.isEmpty)
        feed(Self.report)
        #expect(parser.finalize() == SonarReportParser.diagnostics(in: Self.report))
    }

    @Test("chunked input parses identically", arguments: [1, 7, 4096])
    func chunkedEquivalence(chunkSize: Int) {
        let bytes = Array(Self.report.utf8)
        var parser = SonarReportParser()
        var index = 0
        while index < bytes.count {
            let end = min(index + chunkSize, bytes.count)
            parser.consume(bytes[index..<end])
            index = end
        }
        #expect(parser.finalize() == SonarReportParser.diagnostics(in: Self.report))
    }
}

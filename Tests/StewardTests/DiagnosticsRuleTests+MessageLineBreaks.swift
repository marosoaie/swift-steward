import Testing
@testable import Steward

/// Line breaks in a tool's message, which a finding's text holds on one
/// line.
extension DiagnosticsRuleTests {
    @Test("a line break in a tool's text is a space, so the text stays on one line", arguments: [
        "\r",
        "\u{0B}",
        "\u{0C}",
        "\u{85}",
        "\u{2028}",
        "\u{2029}",
    ])
    func lineBreakInText(lineBreak: String) async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let path = try reports.write("""
            Sources/A.swift:2:1: warning: one\(lineBreak)\(lineBreak)# two
            Sources/C.swift:1:1: error: three\(lineBreak)- four

            """, to: "build.log")

        let (findings, _) = try await run([.xcodebuild(path)])
        #expect(findings.map(\.text) == [
            "one  # two",
            """
            Errors in the xcodebuild log \(Markdown.codeSpan(path)) that aren't on lines the pull request adds:
            `Sources/C.swift:1`: three - four
            """,
        ])
    }

    @Test("a Sonar message's line feeds are spaces too, CR LF one space")
    func sonarLineFeeds() async throws {
        let reports = try Reports()
        defer { reports.remove() }
        let sonar = try reports.write("""
            {"issues": [{"rule": "swift:S1481", "severity": "MAJOR", "status": "OPEN", \
            "component": "o:r:Sources/B.swift", "line": 1, "message": "Remove this.\\n\\n# Heading\\r\\n- item"}]}
            """, to: "sonar.json")

        let (findings, _) = try await run([.sonar(sonar)])
        #expect(findings.map(\.text) == ["Remove this.  # Heading - item (`swift:S1481`)"])
    }
}

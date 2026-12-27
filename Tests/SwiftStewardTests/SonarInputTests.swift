import BuildLogKit
import Foundation
import Testing

@Suite("SonarQube input validation")
struct SonarInputTests {
    @Test("a malformed report fails filter even without a severity threshold", arguments: [
        "",
        #"{"issues":["#,
        #"{"errors":[{"msg":"private details"}]}"#,
        #"{"issues":null}"#,
        #"[{"component":"p:A.swift","line":1,"severity":"BLOCKER"},{}]"#,
        #"{"issues":[{"component":"p:A.swift","line":1},{"component":"p:B.swift","line":"two"}]}"#,
    ], [true, false])
    func malformedSonar(_ contents: String, withThreshold: Bool) throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write(FilterPathTests.newFile("A.swift"), to: "pr.diff")
        try directory.write(contents, to: "sonar.json")
        let arguments = ["filter", "sonar.json", "--diff", "pr.diff", "--tool", "sonar"]
        let result = try CommandLineTool.outputs(
            arguments: arguments + (withThreshold ? ["--fail-on", "warning"] : []),
            in: directory.url,
            exitCode: 64,
        )
        #expect(result.output.isEmpty)
        #expect(result.error.contains("SonarQube"))
        #expect(result.error.contains("sonar.json"))
        #expect(!result.error.contains("private details"))
        #expect(SonarReportParser.diagnostics(in: contents).isEmpty)
    }

    @Test("an API error piped into filter identifies stdin without printing the response")
    func malformedSonarStdin() throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write(FilterPathTests.newFile("A.swift"), to: "pr.diff")
        try directory.write(#"{"errors":[{"msg":"private details"}]}"#, to: "response.json")
        let result = try CommandLineTool.outputs(
            arguments: ["filter", "-", "--diff", "pr.diff", "--tool", "sonar"],
            in: directory.url,
            standardInput: directory.url.appendingPathComponent("response.json"),
            exitCode: 64,
        )
        #expect(result.output.isEmpty)
        #expect(result.error.contains("Cannot parse stdin"))
        #expect(!result.error.contains("private details"))
    }

    @Test("empty reports and reports with only skipped issues are valid", arguments: [
        "[]",
        #"{"issues":[]}"#,
        #"[{"component":"p:A.swift"}]"#,
        #"{"issues":[{"component":"p:A.swift","line":1,"resolution":"FIXED"}]}"#,
    ])
    func emptySonar(_ contents: String) throws {
        let directory = try FilterPathTests.Directory()
        defer { directory.remove() }
        try directory.write(FilterPathTests.newFile("A.swift"), to: "pr.diff")
        try directory.write(contents, to: "sonar.json")
        let result = try CommandLineTool.outputs(
            arguments: ["filter", "sonar.json", "--diff", "pr.diff", "--tool", "sonar", "--fail-on", "note"],
            in: directory.url,
        )
        #expect(result.error.isEmpty)
        #expect(try JSONDecoder().decode([Diagnostic].self, from: Data(result.output.utf8)).isEmpty)
    }
}

import StewardTesting
import Testing
@testable import Dangerfile

@Suite("Diagnostic log directory")
struct DiagnosticDirectoryTests {
    private static let diff = """
        diff --git a/File.swift b/File.swift
        --- a/File.swift
        +++ b/File.swift
        @@ -1 +1 @@
        -old
        +new

        """

    @Test("a failed build and lint report outside the checkout override clean checkout logs")
    func externalLogs() async throws {
        let checkout = try ReportWorkspace(logs: ["build.log": "", "swiftlint.log": ""])
        defer { checkout.remove() }
        let logs = try ReportWorkspace(logs: [
            "build.log": "File.swift:1:1: error: build failed\n",
            "swiftlint.log": "File.swift:1:1: warning: A lint warning (example)\n",
        ])
        defer { logs.remove() }
        let context = try Context.fixture(diff: Self.diff, workspace: checkout.path)
        #expect(try await Checks.diagnosticsRule(environment: [:]).evaluate(context).isEmpty)
        let findings = try await Checks.diagnosticsRule(environment: ["GITHUB_ACTIONS": "true", "STEWARD_LOG_DIR": logs.path]).evaluate(context)
        #expect(findings.map(\.kind) == [.failure, .warning])
        #expect(findings.allSatisfy { $0.location == Location(path: "File.swift", line: 1) })
    }

    @Test("Actions cannot fall back to clean checkout logs when the directory is missing")
    func missingDirectory() async throws {
        let checkout = try ReportWorkspace(logs: ["build.log": "", "swiftlint.log": ""])
        defer { checkout.remove() }
        let context = try Context.fixture(diff: Self.diff, workspace: checkout.path)
        let findings = try await Checks.diagnosticsRule(environment: ["GITHUB_ACTIONS": "true"]).evaluate(context)
        #expect(findings.map(\.kind) == [.failure])
        #expect(findings.first?.text.contains("STEWARD_LOG_DIR") == true)
    }

    @Test("empty and relative directory overrides fail", arguments: ["", ".", "logs"])
    func invalidDirectory(path: String) async throws {
        let context = try Context.fixture(diff: Self.diff)
        let findings = try await Checks.diagnosticsRule(environment: ["STEWARD_LOG_DIR": path]).evaluate(context)
        #expect(findings.map(\.kind) == [.failure])
        #expect(findings.first?.text.contains("STEWARD_LOG_DIR") == true)
    }

    @Test("a missing external log fails even if the checkout contains it", arguments: ["build.log", "swiftlint.log"])
    func missingLog(name: String) async throws {
        let checkout = try ReportWorkspace(logs: ["build.log": "", "swiftlint.log": ""])
        defer { checkout.remove() }
        let logs = try ReportWorkspace(logs: [name == "build.log" ? "swiftlint.log" : "build.log": ""])
        defer { logs.remove() }
        let context = try Context.fixture(diff: Self.diff, workspace: checkout.path)
        let findings = try await Checks.diagnosticsRule(environment: ["GITHUB_ACTIONS": "true", "STEWARD_LOG_DIR": logs.path]).evaluate(context)
        #expect(findings.map(\.kind) == [.failure])
        #expect(findings.first?.text.contains(name) == true)
    }
}

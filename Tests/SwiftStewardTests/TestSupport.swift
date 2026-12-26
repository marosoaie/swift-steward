import Foundation

/// Runs the steward executable that the test build produces into the
/// build products directory.
enum CommandLineTool {
    static var url: URL? {
        // The products directory looks different per test runner, so try two
        // anchors:
        // - `swift test`: Bundle.module sits directly in the products
        //   directory (the .xctest is never registered as a bundle there —
        //   the Swift Testing host is a runner binary in the toolchain).
        // - Xcode / xcodebuild: Bundle.module resolves to a copy embedded in
        //   SwiftStewardTests.xctest/Contents/Resources with no executables
        //   nearby, but the loaded .xctest bundle itself sits in the
        //   products directory.
        var candidates = [Bundle.module.bundleURL.deletingLastPathComponent()]
        candidates += Bundle.allBundles
            .filter { $0.bundleURL.pathExtension == "xctest" }
            .map { $0.bundleURL.deletingLastPathComponent() }
        for directory in candidates {
            let url = directory.appendingPathComponent("steward")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// The tool's standard output and standard error, run in `directory`,
    /// throwing unless it exits with `exitCode`. For small outputs only: it
    /// reads one pipe to its end before the other.
    static func outputs(
        arguments: [String],
        in directory: URL,
        standardInput: URL? = nil,
        exitCode: Int32 = 0
    ) throws -> (output: String, error: String) {
        guard let tool = url else {
            throw FixtureError("steward executable not built alongside tests")
        }
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let input = try standardInput.map { try FileHandle(forReadingFrom: $0) }
        defer { try? input?.close() }
        if let input {
            process.standardInput = input
        }
        let (stdout, stderr) = (Pipe(), Pipe())
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let output = try stdout.fileHandleForReading.readToEnd() ?? Data()
        let error = try stderr.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == exitCode else {
            throw FixtureError(
                "steward \(arguments.joined(separator: " ")) exited with \(process.terminationStatus)"
            )
        }
        return (String(decoding: output, as: UTF8.self), String(decoding: error, as: UTF8.self))
    }

    /// Returns the tool's standard output, throwing unless it exits with
    /// `exitCode`. Standard input comes from `standardInput` when given.
    static func run(arguments: [String], standardInput: URL? = nil, exitCode: Int32 = 0) throws -> Data {
        guard let tool = url else {
            throw FixtureError("steward executable not built alongside tests")
        }
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let input = try standardInput.map { try FileHandle(forReadingFrom: $0) }
        defer { try? input?.close() }
        if let input {
            process.standardInput = input
        }
        let stdout = Pipe()
        process.standardOutput = stdout
        try process.run()
        // Drain before waiting, or a full pipe buffer deadlocks the child.
        let output = try stdout.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == exitCode else {
            throw FixtureError(
                "steward \(arguments.joined(separator: " ")) exited with \(process.terminationStatus)"
            )
        }
        return output
    }
}

/// Minimal JSON shape of a `changes --format json` entry, shared by the CLI
/// end-to-end tests.
struct ChangesEntry: Decodable {
    var path: String
    var lineCount: Int
}

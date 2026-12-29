import Foundation

/// A disposable checkout or external log directory for one test.
struct ReportWorkspace {
    let path: String

    /// Writes each log, by its name, into a new directory.
    init(logs: [String: String]) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dangerfile-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // Write one fixture at a time so an I/O failure stops setup.
        for (name, text) in logs {
            try text.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        path = url.path
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }
}

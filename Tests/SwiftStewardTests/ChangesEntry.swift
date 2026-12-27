import Foundation

/// Minimal JSON shape of a `changes --format json` entry, shared by the CLI
/// end-to-end tests.
struct ChangesEntry: Decodable {
    var path: String
    var lineCount: Int
}

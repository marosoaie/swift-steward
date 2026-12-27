import Foundation

enum JSON {
    /// `value` as pretty-printed JSON. The GitHub Actions runner takes a
    /// `##[` anywhere in a line for a workflow command, so a string's `##[`
    /// is written `\u0023#[`, the same JSON value. Pretty-printing never
    /// starts a line with `::`, the other form, and escapes line breaks.
    static func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
            .replacingOccurrences(of: "##[", with: "\\u0023#[")
    }
}

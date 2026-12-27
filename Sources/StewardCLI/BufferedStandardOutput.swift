import Foundation

/// Buffered stdout so per-line output stays fast for huge results.
struct BufferedStandardOutput {
    private var buffer = ""

    mutating func writeLine(_ line: String) {
        buffer += line
        buffer += "\n"
        if buffer.utf8.count >= 1 << 16 {
            flush()
        }
    }

    mutating func flush() {
        if !buffer.isEmpty {
            // print (not fputs) keeps the build clean under strict memory
            // safety; it writes through the same buffered C stdout.
            print(buffer, terminator: "")
            buffer = ""
        }
    }
}

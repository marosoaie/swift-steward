import ArgumentParser
import Foundation
import OutputEscaping

/// Reads a file (or stdin, for "-") in fixed-size chunks so inputs never
/// have to fit in memory.
func forEachChunk(ofInput pathArgument: String, _ body: (Data) -> Void) throws {
    let chunkSize = 4 << 20
    let handle: FileHandle
    if pathArgument == "-" {
        handle = .standardInput
    } else {
        guard let opened = FileHandle(forReadingAtPath: pathArgument) else {
            throw ValidationError("Cannot read '\(readable(pathArgument))'.")
        }
        handle = opened
    }
    defer {
        if pathArgument != "-" { try? handle.close() }
    }
    do {
        while true {
            // Without a pool per iteration, the autoreleased Data chunks
            // returned by FileHandle.read all stay alive until the process
            // exits, and "streaming" quietly degrades to whole-file memory.
            let reachedEnd = try withAutoreleasePool {
                guard let data = try handle.read(upToCount: chunkSize), !data.isEmpty else {
                    return true
                }
                body(data)
                return false
            }
            if reachedEnd { break }
        }
    } catch {
        throw ValidationError("Failed reading '\(readable(pathArgument))': \(error.localizedDescription)")
    }
}

/// Runs `body` inside an autorelease pool on Darwin, and directly elsewhere.
///
/// swift-corelibs-foundation has no autorelease pools: its `Data` is freed
/// as soon as the last reference goes, so there is nothing to drain.
func withAutoreleasePool<Result>(_ body: () throws -> Result) rethrows -> Result {
    #if canImport(Darwin)
    try autoreleasepool(invoking: body)
    #else
    try body()
    #endif
}

/// `text` as the start of an output line people read: tabs as they are,
/// any other control character, line breaks included, escaped, and a
/// workflow command's syntax broken, so a path or a message from the input
/// stays on its line, can't rewrite the terminal, and can't pass for a
/// command in a workflow's log.
func readable(_ text: String) -> String {
    text.escapedForReading(keeping: ["\t"])
}

/// Writes `line`, which the caller has made `readable`, and a line break
/// to standard error.
func writeError(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

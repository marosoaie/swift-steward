import Foundation

/// Independent oracle: per-file added-line counts as computed by git's own
/// patch parser, `git apply --numstat`.
///
/// `-z` prints every path raw and NUL-terminated, so the oracle needs no
/// unquoting and shares no code with the parser it checks. Unlike
/// `git diff --numstat -M`, `git apply --numstat` prints the plain new-side
/// path for renames (verified empirically).
enum GitNumstat {
    static func addedLineCounts(forDiffAt url: URL) throws -> [String: Int] {
        let output = try Subprocess.output(of: ["git", "apply", "--numstat", "-z", url.path])

        var counts: [String: Int] = [:]
        for record in output.split(separator: 0) {
            let fields = String(decoding: record, as: UTF8.self)
                .split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            // Binary files report "-" for the added count and fail Int().
            guard fields.count == 3, let added = Int(fields[0]), added > 0 else { continue }
            counts[String(fields[2]), default: 0] += added
        }
        return counts
    }
}

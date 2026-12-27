import Foundation
import GitDiffKit
import StewardTesting
import Testing
@testable import Steward

/// How a diff aligns a file: the old lines it deletes and the new lines
/// it adds.
struct DiffAlignment {
    /// The deleted lines' numbers at the base, ascending.
    var deleted: [Int] = []
    /// The added lines' numbers at the head, ascending.
    var added: [Int] = []
    /// By each line's text, how many more times the diff deletes it than
    /// adds it, leaving out the text it deletes as often as it adds: the
    /// base less the head, the same for any diff of the two files, however
    /// it aligns them.
    var change: [[UInt8]: Int] = [:]

    init(of file: DiffFile) {
        // Build the aligned lists and counts together.
        for line in file.lines {
            switch line.info.kind {
            case .deletion:
                deleted.append(line.info.oldNumber ?? 0)
                change[Array(line.content), default: 0] += 1
            case .addition:
                added.append(line.info.newNumber ?? 0)
                change[Array(line.content), default: 0] -= 1
            case .context: break
            }
        }
        change = change.filter { $0.value != 0 }
    }

    /// The head line after each run of deleted lines. A run that
    /// starts at base line `d` keeps the `k = d - 1 - (deletions
    /// before it)` lines above it, and git writes a gap's deletions
    /// before its additions, so the line after it is one past the
    /// head's `k`th kept line: `k` plus the added lines up to there.
    var lineNumbersAfterDeletions: Set<Int> {
        let runs = deleted.indices.filter { $0 == 0 || deleted[$0 - 1] != deleted[$0] - 1 }
        // Runs and kept lines both ascend, so one pass over `added`.
        let state = runs.reduce(into: (consumed: 0, lines: Set<Int>())) { state, index in
            var line = deleted[index] - 1 - index + state.consumed
            while state.consumed < added.count, added[state.consumed] <= line {
                state.consumed += 1
                line += 1
            }
            state.lines.insert(line + 1)
        }
        return state.lines
    }
}

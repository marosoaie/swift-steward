import StewardTesting

/// A Dangerfile whose findings ask for review comments: a rule's, on a
/// line `SampleDiff.mixed` adds, and two of a rule's own, one on a line it
/// adds and one on a line it doesn't.
struct Inline: Dangerfile {
    static var rules: [Rule] {
        Rule("Imports") { _ in [.warning("Sort the imports.", at: Location(path: "Sources/App.swift", line: 2))] }
            .postingReviewComments()
        Rule("Structs") { _ in [
            .message("A new struct.", at: Location(path: "Sources/New.swift", line: 1)).postingReviewComment(),
            .message("An old struct.", at: Location(path: "Sources/App.swift", line: 4)).postingReviewComment(),
        ] }
    }
}

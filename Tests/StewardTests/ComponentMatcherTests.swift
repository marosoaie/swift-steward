import DiffDiagnostics
import Testing

/// Where the first changed link in a log path starts, in one pass.
@Suite("ComponentMatcher")
struct ComponentMatcherTests {
    /// Every path of up to six components from `a`, `b` and `c`.
    static let paths: [[Substring]] = (1...6).reduce(into: [[]]) { all, length in
        all += all.filter { $0.count == length - 1 }.flatMap { path in ["a", "b", "c"].map { path + [$0] } }
    }

    @Test(
        "the first link found starts where a search of every part from every start finds one",
        arguments: [
            ["a"], ["a/b"], ["b/a/b", "a/a"], ["a/b/a/b", "b/a", "b/b/b"], ["c/a/b", "a/b/c/a"], ["a/a/a", "a/a"],
        ]
    )
    func oracle(links: [String]) {
        let matcher = ComponentMatcher(links)
        for path in Self.paths {
            let searched = path.indices.first { start in
                path[start...].indices.contains { links.contains(path[start...$0].joined(separator: "/")) }
            }
            #expect(matcher.firstStart(in: path) == searched, "\(path)")
        }
    }

    @Test(
        "a path starts with a link when one of its runs from the start is one",
        arguments: [["a"], ["a/b"], ["b/a/b", "a/a"], ["a/b/a/b", "b/a", "b/b/b"], ["a/a/a", "a/a"]]
    )
    func prefixOracle(links: [String]) {
        let matcher = ComponentMatcher(links)
        for path in Self.paths {
            let shortest = path.indices.first { links.contains(path[...$0].joined(separator: "/")) }.map { $0 + 1 }
            #expect(matcher.prefixLength(in: path) == shortest, "\(path)")
        }
    }

    @Test(
        "the starts are where the longest link ending at each component starts",
        arguments: [["a"], ["a/b"], ["b/a/b", "a/a"], ["a/b/a/b", "b/a", "b/b/b"], ["a/a/a", "a/a"]]
    )
    func startsOracle(links: [String]) {
        let matcher = ComponentMatcher(links)
        for path in Self.paths {
            let searched = path.indices.compactMap { end in
                path[...end].indices.first { links.contains(path[$0...end].joined(separator: "/")) }
            }
            #expect(matcher.starts(in: path) == Array(Set(searched)).sorted(), "\(path)")
        }
    }

    @Test("a deep link in a long path is found in one pass")
    func deep() {
        let matcher = ComponentMatcher([Array(repeating: "a", count: 2_000).joined(separator: "/") + "/b"])
        let path = Array(repeating: Substring("a"), count: 100_000) + ["b"]
        #expect(matcher.firstStart(in: path) == 98_000)
    }
}

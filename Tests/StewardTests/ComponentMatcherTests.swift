import DiffDiagnostics
import Testing

/// Where the changed links in a log path end, in one pass.
@Suite("ComponentMatcher")
struct ComponentMatcherTests {
    /// Every path of up to six components from `a`, `b` and `c`.
    static let paths: [[Substring]] = (1...6).reduce(into: [[]]) { all, length in
        all += all.filter { $0.count == length - 1 }.flatMap { path in ["a", "b", "c"].map { path + [$0] } }
    }

    @Test(
        "the ends are where a search of every part ending at each component finds a link",
        arguments: [
            ["a"],
            ["a/b"],
            ["b/a/b", "a/a"],
            ["a/b/a/b", "b/a", "b/b/b"],
            ["c/a/b", "a/b/c/a"],
            ["a/a/a", "a/a"],
            ["c", "b/c"],
            ["c", "a/b/c", "b/c"],
        ],
    )
    func oracle(links: [String]) {
        let matcher = ComponentMatcher(links)
        for path in Self.paths {
            let searched = path.indices.filter { end in
                path[...end].indices.contains { links.contains(path[$0...end].joined(separator: "/")) }
            }
            #expect(matcher.ends(in: path) == searched, "\(path)")
        }
    }

    @Test(
        "a path starts with a link when one of its runs from the start is one",
        arguments: [["a"], ["a/b"], ["b/a/b", "a/a"], ["a/b/a/b", "b/a", "b/b/b"], ["a/a/a", "a/a"]],
    )
    func prefixOracle(links: [String]) {
        let matcher = ComponentMatcher(links)
        for path in Self.paths {
            let shortest = path.indices.first { links.contains(path[...$0].joined(separator: "/")) }.map { $0 + 1 }
            #expect(matcher.prefixLength(in: path) == shortest, "\(path)")
        }
    }

    @Test("a deep link in a long path is found in one pass")
    func deep() {
        let matcher = ComponentMatcher([Array(repeating: "a", count: 2_000).joined(separator: "/") + "/b"])
        let path = Array(repeating: Substring("a"), count: 100_000) + ["b"]
        #expect(matcher.ends(in: path) == [100_000])
    }
}

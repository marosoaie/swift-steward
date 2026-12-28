/// Paths matched against another path's components in one pass over them
/// (Aho–Corasick): where the parts of it that are paths, on component
/// boundaries, end, and how much of its start the shortest path that
/// starts it takes. The time a path takes grows with its components
/// alone, however many paths there are and however deep.
package struct ComponentMatcher: Sendable {
    /// Each component the paths hold, numbered.
    private var numbers: [Substring: Int] = [:]
    /// A trie of the paths' components: each node's children, by number.
    private var children: [[Int: Int]] = [[:]]
    /// Each node's longest proper suffix that is a node too.
    private var fallbacks = [0]
    /// Each node's depth, in components.
    private var depths = [0]
    /// The components of the longest path that ends each node's, or 0.
    private var longest = [0]

    /// A matcher of `paths`.
    package init(_ paths: some Sequence<String>) {
        // Imperative: the trie, then its fallbacks, breadth first.
        for path in paths {
            var node = 0
            for component in DiagnosticPathResolver.components(of: path) {
                let number = numbers[component] ?? numbers.count
                numbers[component] = number
                if let child = children[node][number] {
                    node = child
                    continue
                }
                children.append([:])
                fallbacks.append(0)
                depths.append(depths[node] + 1)
                longest.append(0)
                children[node][number] = children.count - 1
                node = children.count - 1
            }
            longest[node] = depths[node]
        }
        var queue = Array(children[0].values)
        var next = 0
        while next < queue.count {
            let node = queue[next]
            next += 1
            for (number, child) in children[node] {
                var fallback = fallbacks[node]
                while fallback != 0, children[fallback][number] == nil {
                    fallback = fallbacks[fallback]
                }
                fallbacks[child] = children[fallback][number] ?? 0
                if longest[child] == 0 {
                    longest[child] = longest[fallbacks[child]]
                }
                queue.append(child)
            }
        }
    }

    private func nextNode(from start: Int, reading component: Substring) -> Int {
        guard let number = numbers[component] else { return 0 }
        var node = start
        // Follow suffixes until this component extends one of them.
        while node != 0, children[node][number] == nil {
            node = fallbacks[node]
        }
        return children[node][number] ?? 0
    }

    /// The length in components of the longest path ending the input, or zero.
    package func suffixLength(in components: [Substring]) -> Int {
        longest[components.reduce(0) { nextNode(from: $0, reading: $1) }]
    }

    /// How many of `components`, from the first, the shortest of the paths
    /// that starts them takes, or nil when none does.
    package func prefixLength(in components: [Substring]) -> Int? {
        var node = 0
        // Imperative: a walk down the trie, a component at a time.
        for (index, component) in components.enumerated() {
            guard let number = numbers[component], let child = children[node][number] else { return nil }
            node = child
            if longest[node] == depths[node] { return index + 1 }
        }
        return nil
    }

    /// The components of the first part of `components`, by where it
    /// ends, that is one of the paths and ends before `limit`: the longest
    /// that ends there; nil when there's none.
    package func firstRange(in components: [Substring], endingBefore limit: Int) -> Range<Int>? {
        var node = 0
        // Imperative: the automaton's state, a component at a time.
        for (index, component) in components.enumerated() where index < limit {
            node = nextNode(from: node, reading: component)
            if longest[node] > 0 {
                return (index - longest[node] + 1)..<(index + 1)
            }
        }
        return nil
    }

    /// Where the parts of `components` that are paths end, in order: each
    /// component that ends one.
    package func ends(in components: [Substring]) -> [Int] {
        var node = 0
        var ends: [Int] = []
        // Imperative: the automaton's state, a component at a time.
        for (index, component) in components.enumerated() {
            node = nextNode(from: node, reading: component)
            if longest[node] > 0 {
                ends.append(index)
            }
        }
        return ends
    }
}

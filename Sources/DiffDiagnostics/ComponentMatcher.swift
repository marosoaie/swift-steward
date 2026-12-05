/// Paths matched against another path's components in one pass over them
/// (Aho–Corasick): where the first part of it that is one of the paths, on
/// component boundaries, starts. The time a path takes grows with its
/// components alone, however many paths there are and however deep.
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

    /// Where the parts of `components` that are paths start, in order: at
    /// each component that ends one, where the longest that ends there
    /// starts.
    package func starts(in components: [Substring]) -> [Int] {
        var node = 0
        var starts: [Int] = []
        // Imperative: the automaton's state, a component at a time.
        for (index, component) in components.enumerated() {
            guard let number = numbers[component] else {
                node = 0
                continue
            }
            while node != 0, children[node][number] == nil {
                node = fallbacks[node]
            }
            node = children[node][number] ?? 0
            if longest[node] > 0 {
                starts.append(index - longest[node] + 1)
            }
        }
        return Array(Set(starts)).sorted()
    }

    /// Where the first part of `components` that is one of the paths
    /// starts, or nil when none is.
    package func firstStart(in components: [Substring]) -> Int? {
        var node = 0
        var first: Int?
        // Imperative: the automaton's state, a component at a time.
        for (index, component) in components.enumerated() {
            guard let number = numbers[component] else {
                node = 0
                continue
            }
            while node != 0, children[node][number] == nil {
                node = fallbacks[node]
            }
            node = children[node][number] ?? 0
            if longest[node] > 0 {
                first = Swift.min(first ?? index, index - longest[node] + 1)
            }
        }
        return first
    }
}

import BuildLogKit

extension DiagnosticPathResolver {
    /// The diagnostics among `diagnostics` whose paths are under one of
    /// `directories`, by that directory. A path is read first by
    /// `inCheckout`, which gives the directory a path in the checkout is
    /// under, its links followed, when one is given; then from the top
    /// level, under one of `repoRoots` or relative, when it starts with a
    /// directory, on component boundaries; and otherwise, as another
    /// checkout's path is read, when a directory is part of it, on
    /// component boundaries, with something after it.
    package static func diagnostics(
        _ diagnostics: [Diagnostic],
        under directories: Set<String>,
        repoRoots: [String],
        inCheckout: ((String) -> String?)? = nil
    ) -> [String: [Diagnostic]] {
        guard !directories.isEmpty else { return [:] }
        let matcher = ComponentMatcher(directories)
        let resolver = DiagnosticPathResolver(paths: [String](), repoRoots: repoRoots)
        let starting = { (path: String) -> String? in
            let components = components(of: normalized(path))
            guard let length = matcher.prefixLength(in: components), length < components.count else { return nil }
            return components.prefix(length).joined(separator: "/")
        }
        let anywhere = { (path: String) -> String? in
            let components = components(of: normalized(path))
            return matcher.firstRange(in: components, endingBefore: components.count - 1)
                .map { components[$0].joined(separator: "/") }
        }
        return Dictionary(grouping: diagnostics.compactMap { diagnostic -> (String, Diagnostic)? in
            guard let path = diagnostic.path else { return nil }
            let directory = inCheckout?(path)
                ?? resolver.pathFromRoot(of: path).flatMap(starting)
                ?? anywhere(path)
            return directory.map { ($0, diagnostic) }
        }) { $0.0 }
        .mapValues { $0.map(\.1) }
    }
}

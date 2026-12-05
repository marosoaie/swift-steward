import BuildLogKit

extension DiagnosticPathResolver {
    /// The diagnostics among `diagnostics` whose paths, from the top level
    /// and read as written, are under one of `directories`, by that
    /// directory: a path under one of `repoRoots`, or relative, that
    /// starts with a directory, on component boundaries.
    package static func diagnostics(
        _ diagnostics: [Diagnostic],
        under directories: Set<String>,
        repoRoots: [String]
    ) -> [String: [Diagnostic]] {
        guard !directories.isEmpty else { return [:] }
        let matcher = ComponentMatcher(directories)
        let resolver = DiagnosticPathResolver(paths: [String](), repoRoots: repoRoots)
        return Dictionary(grouping: diagnostics.compactMap { diagnostic -> (String, Diagnostic)? in
            guard let path = diagnostic.path.flatMap(resolver.pathFromRoot).map(normalized) else { return nil }
            let components = components(of: path)
            guard let length = matcher.prefixLength(in: components), length < components.count else { return nil }
            return (components.prefix(length).joined(separator: "/"), diagnostic)
        }) { $0.0 }
        .mapValues { $0.map(\.1) }
    }
}

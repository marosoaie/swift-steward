import BuildLogKit

extension DiagnosticPathResolver {
    /// Where the file a log path names is in the checkout.
    package enum CheckoutPlace: Sendable, Equatable {
        /// Under the directory given.
        case under(String)
        /// In the checkout, under none of the directories.
        case underNone
        /// Not a file the checkout has.
        case absent
    }

    /// The diagnostics among `diagnostics` whose paths are under one of
    /// `directories`, by that directory. A path is read first by
    /// `inCheckout`, when one is given, which places a file the checkout
    /// has, its links followed. A path naming none is read from the top
    /// level, under one of `repoRoots` or relative, when it starts with a
    /// directory, on component boundaries; and otherwise, as another
    /// checkout's path is read, when a directory is part of what follows
    /// the root, or of an absolute path under none, on component
    /// boundaries, with something after it.
    package static func diagnostics(
        _ diagnostics: [Diagnostic],
        under directories: Set<String>,
        repoRoots: [String],
        inCheckout: ((String) -> CheckoutPlace)? = nil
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
        let directory = { (path: String) -> String? in
            switch inCheckout?(path) ?? .absent {
            case .under(let directory):
                return directory
            case .underNone:
                return nil
            case .absent:
                let fromRoot = resolver.pathFromRoot(of: path)
                return fromRoot.flatMap(starting) ?? anywhere(fromRoot ?? path)
            }
        }
        return Dictionary(grouping: diagnostics.compactMap { diagnostic -> (String, Diagnostic)? in
            diagnostic.path.flatMap(directory).map { ($0, diagnostic) }
        }) { $0.0 }
        .mapValues { $0.map(\.1) }
    }
}

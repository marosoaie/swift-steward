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
    /// `directories`, by that directory. A path is under one when, read
    /// from the top level, under one of `repoRoots` or relative, it starts
    /// with it, on component boundaries; or when `inCheckout`, when one is
    /// given, places its file under one, its links followed. A path naming
    /// no file in the checkout that is absolute under no root, or climbs
    /// out of the top level, is read as another checkout's path is: under
    /// a directory that is part of it, on component boundaries, with
    /// something after it.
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
            let fromRoot = resolver.pathFromRoot(of: path)
            if let directory = fromRoot.flatMap(starting) { return directory }
            switch inCheckout?(path) ?? .absent {
            case .under(let directory):
                return directory
            case .underNone:
                return nil
            case .absent:
                // From the top level, a path names its file, unless it
                // climbs out of it first.
                guard let fromRoot else { return anywhere(path) }
                return components(of: normalized(fromRoot)).first == ".." ? anywhere(fromRoot) : nil
            }
        }
        return Dictionary(grouping: diagnostics.compactMap { diagnostic -> (String, Diagnostic)? in
            diagnostic.path.flatMap(directory).map { ($0, diagnostic) }
        }) { $0.0 }
        .mapValues { $0.map(\.1) }
    }
}

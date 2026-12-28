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
    /// `directories`, by that directory. A path is under one when, read as
    /// written from the top level, under one of `repoRoots` or relative,
    /// its `..` kept, it starts with it, on component boundaries, and no
    /// `..` after it climbs out of it; or when
    /// `inCheckout`, when one is given, places its file under one, its
    /// links followed. A path naming no file in the checkout is read
    /// lexically: absolute under a root, from the top level, when it starts
    /// with one; relative, or absolute under none, as another checkout's
    /// path is, under a directory that is part of it, on component
    /// boundaries, with something after it. A more specific file suffix
    /// takes precedence over a directory inside it, even on unchanged lines.
    package static func diagnostics(
        _ diagnostics: [Diagnostic],
        under directories: Set<String>,
        knownFiles: some Sequence<String>,
        repoRoots: [String],
        inCheckout: ((String) -> CheckoutPlace)? = nil,
    ) -> [String: [Diagnostic]] {
        guard !directories.isEmpty, !diagnostics.isEmpty else { return [:] }
        let matcher = ComponentMatcher(directories)
        let files = ComponentMatcher(knownFiles)
        let resolver = DiagnosticPathResolver(paths: [String](), repoRoots: repoRoots)
        let starting = { (path: String) -> String? in
            let components = components(of: path)
            guard let length = matcher.prefixLength(in: components), length < components.count else { return nil }
            // A directory here is no link, so a `..` that climbs out of it
            // leaves it.
            let lowest = components[length...].reduce((depth: 0, lowest: 0)) { walk, component in
                let depth = walk.depth + (component == ".." ? -1 : 1)
                return (depth, Swift.min(walk.lowest, depth))
            }
            .lowest
            return lowest < 0 ? nil : components.prefix(length).joined(separator: "/")
        }
        let anywhere = { (path: String) -> String? in
            let components = components(of: path)
            guard
                let range = matcher.firstRange(in: components, endingBefore: components.count - 1),
                components.count - files.suffixLength(in: components) >= range.lowerBound
            else { return nil }
            return components[range].joined(separator: "/")
        }
        let directory = { (path: String) -> String? in
            // As written, so that a `..` after a link can't bring a path in.
            if let directory = resolver.pathFromRoot(of: path).flatMap(starting) { return directory }
            switch inCheckout?(path) ?? .absent {
            case .under(let directory):
                return directory
            case .underNone:
                return nil
            case .absent:
                let lexical = normalized(path)
                guard lexical.hasPrefix("/"), let fromRoot = resolver.pathFromRoot(of: lexical) else {
                    return anywhere(lexical)
                }
                return starting(fromRoot)
            }
        }
        return Dictionary(grouping: diagnostics.compactMap { diagnostic -> (String, Diagnostic)? in
            diagnostic.path.flatMap(directory).map { ($0, diagnostic) }
        }) { $0.0 }
            .mapValues { $0.map(\.1) }
    }
}

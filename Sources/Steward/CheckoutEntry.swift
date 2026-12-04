import Foundation

/// What a checkout has at a path: a symbolic link and its target,
/// something else, or nothing.
enum CheckoutEntry: Equatable {
    /// A symbolic link, to `target`.
    case link(target: String)
    /// A file or a directory.
    case other
    /// Nothing, or nothing the walk can reach.
    case missing

    /// What the checkout has at `path`. What Foundation makes to read it
    /// is released before this returns, so a walk of many steps keeps
    /// nothing from one step to the next.
    init(at path: String) {
        self = Blocking.withAutoreleasePool {
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
                return .link(target: target)
            }
            return FileManager.default.fileExists(atPath: path) ? .other : .missing
        }
    }
}

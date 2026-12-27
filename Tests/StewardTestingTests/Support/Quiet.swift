import StewardTesting

/// A Dangerfile that finds nothing.
struct Quiet: Dangerfile {
    static var rules: [Rule] {
        Rule("Nothing") { _ in [] }
    }
}

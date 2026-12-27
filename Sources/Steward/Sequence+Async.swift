extension Sequence {
    /// Combines `initial` with each element in turn through `next`,
    /// waiting for each to finish.
    func asyncReduce<Result>(
        _ initial: Result,
        _ next: (Result, Element) async throws -> Result,
    ) async rethrows -> Result {
        // Imperative: `reduce` takes no async closure, and the requests
        // must go one at a time.
        var result = initial
        for element in self {
            result = try await next(result, element)
        }
        return result
    }

    /// Runs `body` on each element in turn, waiting for each to finish.
    func asyncForEach(_ body: (Element) async throws -> Void) async rethrows {
        try await asyncReduce(()) { _, element in try await body(element) }
    }
}

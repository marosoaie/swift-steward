import PullRequestHosting

/// Writing to a pull request through a host for a run, which the summary
/// comment and the review comments share: checking that the head is
/// still the commit the run describes, and retrying, once, a request that
/// fails in a way waiting can fix.
protocol PullRequestPosting: Sendable {
    var host: any PullRequestHost { get }
    var pullRequest: Int { get }
    /// The SHA of the head commit the run describes.
    var headCommit: String { get }
    var log: Log { get }
    var sleep: @Sendable (Duration) async throws -> Void { get }
}

/// The head the pull request moved on to, which stops a posting.
struct MovedHead: Error {
    let head: String
}

extension PullRequestPosting {
    /// The longest pause Steward makes before a retry. A host asking for a
    /// longer wait gets no retry.
    static var longestPause: Duration { .seconds(60) }
    /// The pause before retrying a server error or a lost connection.
    static var shortPause: Duration { .seconds(2) }

    /// Throws `MovedHead` when the pull request's head is no longer
    /// `headCommit`.
    func checkHead() async throws {
        let head = try await retrying { try await host.pullRequest(number: pullRequest) }.head.commit
        guard head.lowercased() == headCommit.lowercased() else { throw MovedHead(head: head) }
    }

    /// Runs `request`, and once more after a pause when it fails in a way
    /// waiting can fix, once `check` has passed after the pause.
    func retrying<Value>(
        checking check: () async throws -> Void = {},
        _ request: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await request()
        } catch let error as PullRequestHostError {
            guard let pause = Self.pause(before: error) else { throw error }
            log.write("\(error). Trying again in \(Self.seconds(pause)).")
            try await sleep(pause)
            try await check()
            return try await request()
        }
    }

    /// How long to wait before retrying after `error`, or nil when retrying
    /// can't help, or the host asks for a longer wait than `longestPause`,
    /// before which a retry would go against its wishes.
    ///
    /// Rate limits wait as long as the host asks, or a minute when it
    /// doesn't say, as GitHub asks for its secondary limits; server errors
    /// and lost connections wait `shortPause`.
    static func pause(before error: PullRequestHostError) -> Duration? {
        let pause: Duration
        switch error.kind {
        case .rateLimited: pause = error.retryAfter ?? longestPause
        case .serverError, .network: pause = error.retryAfter ?? shortPause
        case .notFound, .unauthorized, .forbidden, .rejected, .unexpectedStatus, .malformedResponse: return nil
        }
        return pause <= longestPause ? pause : nil
    }

    static func seconds(_ duration: Duration) -> String {
        let seconds = duration.components.seconds + (duration.components.attoseconds > 0 ? 1 : 0)
        return seconds == 1 ? "1 second" : "\(seconds) seconds"
    }

    /// The warning for a posting that failed with `error`: `failure`, the
    /// error, the fix when there's one, and `rest`.
    static func warning(_ failure: String, for error: any Error, then rest: String) -> String {
        let hostError = error as? PullRequestHostError
        let asksTooLong = hostError?.retryAfter.map { $0 > longestPause } == true
        let advice: String? = switch hostError?.kind {
        case .forbidden?:
            """
            The token needs permission to comment: give the job `pull-requests: write` under `permissions:`. \
            Dependabot's pull requests always get a read-only token, so skip Steward on them.
            """
        case .unauthorized?:
            "Check the token in GITHUB_TOKEN."
        case .rateLimited? where asksTooLong, .serverError? where asksTooLong:
            hostError?.retryAfter.map {
                "GitHub asks to wait \(seconds($0)) before trying again, longer than Steward waits."
            }
        default:
            nil
        }
        return ["\(failure): \(String(errorDescription: error)).", advice, rest]
            .compactMap(\.self)
            .joined(separator: " ")
    }
}

extension Sequence {
    /// Combines `initial` with each element in turn through `next`,
    /// waiting for each to finish.
    func asyncReduce<Result>(
        _ initial: Result,
        _ next: (Result, Element) async throws -> Result
    ) async rethrows -> Result {
        // Imperative: `reduce` takes no async closure, and the requests
        // must go one at a time.
        var result = initial
        for element in self {
            result = try await next(result, element)
        }
        return result
    }
}

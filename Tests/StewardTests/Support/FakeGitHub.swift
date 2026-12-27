import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One pull request on a GitHub that lives in memory, served as the REST
/// API serves it to `GitHubHost`: `pulls/get`, and its comments and review
/// comments, listed a page at a time with a `link` header, created,
/// updated, and deleted. It records every request, and answers with a
/// failure instead when one is queued for the operation. It doesn't know
/// the diff, so it takes a review comment on any line.
///
/// Any other request, or one without the token, fails the test.
actor FakeGitHub: ClientTransport {
    /// A comment on the pull request.
    struct Comment: Sendable, Equatable {
        var id: Int64
        var body: String
        var login: String
    }

    /// A review comment on the pull request; `line` is nil once GitHub no
    /// longer shows it on a line.
    struct ReviewComment: Sendable, Equatable {
        var id: Int64
        var path: String
        var line: Int?
        var body: String
        var login: String
    }

    /// What a request to create a review asks for.
    struct Review: Sendable, Equatable {
        var commit: String
        var event: String
        var comments: [ReviewDraft]
    }

    /// A comment a review asks to post.
    struct ReviewDraft: Sendable, Equatable {
        var path: String
        var line: Int
        var side: String
        var body: String
    }

    /// A request as it arrived.
    struct Request: Sendable, Equatable, CustomStringConvertible {
        var method: String
        /// With the query, as in `/repos/o/r/issues/21/comments?page=2&per_page=100`.
        var path: String
        /// The comment text it sends, for create and update.
        var text: String?
        /// What it asks for, for a review.
        var review: Review?

        var description: String {
            "\(method) \(path)"
        }
    }

    /// An answer that isn't what the API normally gives.
    enum Failure: Sendable {
        /// An error status with GitHub's error JSON, its reasons in
        /// `errors`.
        case status(Int, message: String, errors: [String] = [], headers: [String: String] = [:])
        /// A success whose body isn't the operation's JSON.
        case malformed
        /// No response: the request never arrived.
        case network
        /// No response, but GitHub did what the request asked.
        case lostResponse
    }

    static let token = "fake-token-8d1e"
    static let owner = "marosoaie"
    static let repository = "swift-steward"

    let number: Int
    /// The account comments posted through the fake are by: the token's.
    let login: String
    /// Whether a created review's response names its author, as GitHub's does.
    let namesReviewAuthor: Bool
    /// Whether a created comment's response names its author, as GitHub's does.
    let namesCommentAuthor: Bool
    private(set) var head: String
    private(set) var comments: [Comment]
    private(set) var reviewComments: [ReviewComment]
    private(set) var requests: [Request] = []
    private var failures: [String: [Failure]] = [:]
    private var nextID: Int64 = 1_000

    init(
        number: Int = 21,
        head: String,
        comments: [Comment] = [],
        reviewComments: [ReviewComment] = [],
        login: String = "github-actions[bot]",
        namesReviewAuthor: Bool = true,
        namesCommentAuthor: Bool = true,
    ) {
        self.number = number
        self.head = head
        self.comments = comments
        self.reviewComments = reviewComments
        self.login = login
        self.namesReviewAuthor = namesReviewAuthor
        self.namesCommentAuthor = namesCommentAuthor
    }

    /// Answers the next requests of `operationID`, one each, with
    /// `failures`.
    func fail(_ operationID: String, with failures: Failure...) {
        self.failures[operationID, default: []] += failures
    }

    /// Moves the pull request's head, as a push does.
    func push(_ head: String) {
        self.head = head
    }

    /// Adds a comment, as someone else writing on the pull request does.
    @discardableResult
    func addComment(_ body: String, by login: String) -> Int64 {
        nextID += 1
        comments.append(Comment(id: nextID, body: body, login: login))
        return nextID
    }

    /// Changes a comment's body, as another run updating it does.
    func editComment(_ id: Int64, to body: String) {
        comments = comments.map { $0.id == id ? Comment(id: id, body: body, login: $0.login) : $0 }
    }

    /// Removes a comment, as someone deleting it does.
    func removeComment(_ id: Int64) {
        comments.removeAll { $0.id == id }
    }

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let data = if let body { try await Data(collecting: body, upTo: 1 << 22) } else { Data() }
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let text = object?["body"] as? String
        let review = object.flatMap(Self.review)
        let path = request.path ?? ""
        requests.append(Request(method: request.method.rawValue, path: path, text: text, review: review))
        #expect(baseURL.absoluteString == "https://api.github.com")
        #expect(request.headerFields[.authorization] == "Bearer \(Self.token)")

        if let failure = failures[operationID]?.first {
            failures[operationID]?.removeFirst()
            switch failure {
            case let .status(status, message, errors, headers):
                var error = Self.error(message, status: status)
                error["errors"] = errors.isEmpty ? nil : errors
                return try Self.json(status: status, error, headers: headers)
            case .malformed:
                return try Self.json(status: 200, ["unexpected": true])
            case .network:
                throw URLError(.networkConnectionLost)
            case .lostResponse:
                _ = try answer(request.method, URLComponents(string: path), text: text, review: review)
                throw URLError(.networkConnectionLost)
            }
        }
        return try answer(request.method, URLComponents(string: path), text: text, review: review)
    }

    private func answer(
        _ method: HTTPRequest.Method,
        _ components: URLComponents?,
        text: String?,
        review: Review?,
    ) throws -> (HTTPResponse, HTTPBody?) {
        let repositoryPath = "/repos/\(Self.owner)/\(Self.repository)/"
        let path = components?.path ?? ""
        guard path.hasPrefix(repositoryPath) else { return unexpected(method, path) }
        let route = String(path.dropFirst(repositoryPath.count))
        let commentPrefix = "issues/comments/"
        let reviewCommentPrefix = "pulls/comments/"
        let query = Dictionary(
            (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { _, last in last },
        )
        switch (method, route) {
        case (.get, "pulls/\(number)"):
            return try Self.json(status: 200, try pullRequest())
        case (.get, "issues/\(number)/comments"):
            return try Self.page(of: try comments.map(Self.object), at: route, query: query)
        case (.get, "pulls/\(number)/comments"):
            return try Self.page(of: try reviewComments.map(Self.object), at: route, query: query)
        case (.post, "pulls/\(number)/reviews"):
            return try createReview(review)
        case (.patch, _) where route.hasPrefix(reviewCommentPrefix),
             (.delete, _) where route.hasPrefix(reviewCommentPrefix):
            let id = Int64(route.dropFirst(reviewCommentPrefix.count))
            let index = reviewComments.firstIndex { $0.id == id }
            return try Self.change(
                method,
                &reviewComments,
                at: index,
                editing: { $0.body = text ?? "" },
                object: Self.object,
            )
        case (.post, "issues/\(number)/comments"):
            let comment = Comment(id: nextID + 1, body: text ?? "", login: login)
            nextID += 1
            comments.append(comment)
            var object = try Self.object(comment)
            object["user"] = namesCommentAuthor ? object["user"] : NSNull()
            return try Self.json(status: 201, object)
        case (.patch, _) where route.hasPrefix(commentPrefix), (.delete, _) where route.hasPrefix(commentPrefix):
            let id = Int64(route.dropFirst(commentPrefix.count))
            let index = comments.firstIndex { $0.id == id }
            return try Self.change(
                method,
                &comments,
                at: index,
                editing: { $0.body = text ?? "" },
                object: Self.object,
            )
        default:
            return unexpected(method, path)
        }
    }

    /// Posts a review's comments, or refuses it, as GitHub does, when it
    /// has none.
    private func createReview(_ review: Review?) throws -> (HTTPResponse, HTTPBody?) {
        guard let review, !review.comments.isEmpty else {
            return try Self.json(status: 422, Self.error("Unprocessable Entity", status: 422))
        }
        reviewComments += review.comments.enumerated().map { offset, comment in
            ReviewComment(
                id: nextID + 1 + Int64(offset),
                path: comment.path,
                line: comment.line,
                body: comment.body,
                login: login,
            )
        }
        nextID += Int64(review.comments.count) + 1
        let url = try #require(Bundle.module.url(
            forResource: "review",
            withExtension: "json",
            subdirectory: "Fixtures/comments",
        ))
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var user = try #require(object["user"] as? [String: Any])
        user["login"] = login
        object["user"] = namesReviewAuthor ? user : NSNull()
        object["id"] = nextID
        object["commit_id"] = review.commit
        let page = "https://github.com/\(Self.owner)/\(Self.repository)/pull/\(number)"
        object["html_url"] = "\(page)#pullrequestreview-\(nextID)"
        return try Self.json(status: 200, object)
    }

    private func unexpected(_ method: HTTPRequest.Method, _ path: String) -> (HTTPResponse, HTTPBody?) {
        Issue.record("\(method) \(path) isn't a request Steward should send")
        return (HTTPResponse(status: .notFound), nil)
    }

    /// The pull request as `pulls/get` returns it: a recorded one, with
    /// this one's number and head.
    private func pullRequest() throws -> [String: Any] {
        let url = try #require(Bundle.module.url(
            forResource: "swift-steward-26",
            withExtension: "json",
            subdirectory: "Fixtures/pulls",
        ))
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var headBranch = try #require(object["head"] as? [String: Any])
        headBranch["sha"] = head
        object["head"] = headBranch
        object["number"] = number
        return object
    }
}

extension FakeGitHub {
    /// Updates or deletes the comment at `index` of `comments`, as a PATCH
    /// or DELETE of `issues/comments/{id}` or `pulls/comments/{id}` does,
    /// or answers 404 when there's none.
    private static func change<Item>(
        _ method: HTTPRequest.Method,
        _ comments: inout [Item],
        at index: Int?,
        editing edit: (inout Item) -> Void,
        object: (Item) throws -> [String: Any],
    ) throws -> (HTTPResponse, HTTPBody?) {
        guard let index else { return try json(status: 404, error("Not Found", status: 404)) }
        if method == .delete {
            comments.remove(at: index)
            return (HTTPResponse(status: .noContent), nil)
        }
        edit(&comments[index])
        return try json(status: 200, try object(comments[index]))
    }

    /// The review a request body asks for, if it's one.
    private static func review(_ object: [String: Any]) -> Review? {
        guard
            let commit = object["commit_id"] as? String,
            let comments = object["comments"] as? [[String: Any]]
        else { return nil }
        return Review(
            commit: commit,
            event: object["event"] as? String ?? "",
            comments: comments.map { comment in
                ReviewDraft(
                    path: comment["path"] as? String ?? "",
                    line: comment["line"] as? Int ?? 0,
                    side: comment["side"] as? String ?? "",
                    body: comment["body"] as? String ?? "",
                )
            },
        )
    }

    /// One page of `objects`, which `route` lists, as the query asks for
    /// it, with a `link` header naming the next one when there is one.
    private static func page(
        of objects: [[String: Any]],
        at route: String,
        query: [String: String],
    ) throws -> (HTTPResponse, HTTPBody?) {
        let perPage = Int(query["per_page"] ?? "") ?? 30
        let page = Int(query["page"] ?? "") ?? 1
        let start = min(objects.count, (page - 1) * perPage)
        let slice = objects[start..<min(objects.count, start + perPage)]
        let next = "https://api.github.com/repositories/1/\(route)?per_page=\(perPage)&page=\(page + 1)"
        let link = start + perPage < objects.count ? #"<\#(next)>; rel="next""# : nil
        return try json(status: 200, Array(slice), headers: link.map { ["link": $0] } ?? [:])
    }

    /// A comment as GitHub sends it: the recorded comment by
    /// github-actions[bot], with this one's id, text, and author.
    static func object(_ comment: Comment) throws -> [String: Any] {
        let url = try #require(Bundle.module.url(
            forResource: "github-actions",
            withExtension: "json",
            subdirectory: "Fixtures/comments",
        ))
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var user = try #require(object["user"] as? [String: Any])
        user["login"] = comment.login
        object["user"] = user
        object["id"] = comment.id
        object["body"] = comment.body
        object["html_url"] = "https://github.com/\(owner)/\(repository)/pull/21#issuecomment-\(comment.id)"
        return object
    }

    /// A review comment as GitHub sends it: the recorded one, with this
    /// one's id, place, text, and author.
    static func object(_ comment: ReviewComment) throws -> [String: Any] {
        let url = try #require(Bundle.module.url(
            forResource: "review-comment",
            withExtension: "json",
            subdirectory: "Fixtures/comments",
        ))
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var user = try #require(object["user"] as? [String: Any])
        user["login"] = comment.login
        object["user"] = user
        object["id"] = comment.id
        object["path"] = comment.path
        object["line"] = comment.line ?? NSNull()
        object["body"] = comment.body
        object["html_url"] = "https://github.com/\(owner)/\(repository)/pull/21#discussion_r\(comment.id)"
        return object
    }

    /// GitHub's error JSON, which every error schema in its description
    /// requires the documentation link of.
    private static func error(_ message: String, status: Int) -> [String: Any] {
        [
            "message": message,
            "documentation_url": "https://docs.github.com/rest",
            "status": "\(status)",
        ]
    }

    private static func json(
        status: Int,
        _ object: Any,
        headers: [String: String] = [:],
    ) throws -> (HTTPResponse, HTTPBody?) {
        let fields = [HTTPField(name: .contentType, value: "application/json; charset=utf-8")]
            + (try headers.map { HTTPField(name: try #require(HTTPField.Name($0.key)), value: $0.value) })
        return (
            HTTPResponse(status: .init(code: status), headerFields: HTTPFields(fields)),
            HTTPBody(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])),
        )
    }
}

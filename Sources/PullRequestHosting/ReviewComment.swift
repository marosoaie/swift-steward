/// One of Steward's review comments: a comment on one line of a file a pull
/// request changes.
public struct ReviewComment: Sendable, Hashable, Identifiable {
    /// The host's identifier for a review comment, unique within the host.
    public struct ID: RawRepresentable, Sendable, Hashable, CustomStringConvertible {
        /// The host's number for the comment.
        public var rawValue: Int64

        /// Wraps the host's number for a review comment.
        public init(rawValue: Int64) {
            self.rawValue = rawValue
        }

        /// The number, in decimal.
        public var description: String {
            String(rawValue)
        }
    }

    /// A review comment to post as part of a review, which GitHub calls a
    /// draft review comment.
    public struct Draft: Sendable, Hashable {
        /// The file's path, relative to the repository's root.
        public var path: String
        /// The line the comment is on, in the head's version of the file.
        /// The pull request's diff has to show it, as an added line or as
        /// context.
        public var line: Int
        /// The text.
        public var body: String

        /// Creates a draft from the line it's on and its text.
        public init(path: String, line: Int, body: String) {
            self.path = path
            self.line = line
            self.body = body
        }
    }

    /// The comment's identifier, for updating or deleting it.
    public var id: ID
    /// The file's path, relative to the repository's root.
    public var path: String
    /// The line the comment is on, in the head's version of the file; nil
    /// when the host no longer shows it on a line, as when a later push
    /// changed the lines around it.
    public var line: Int?
    /// The text as posted, without the host's marker.
    public var body: String
    /// The login of whoever posted it; nil when the account no longer exists.
    public var author: String?
    /// The comment's page on the host's website.
    public var webURL: String

    /// Creates a review comment from its identifier, place, text, author,
    /// and page.
    public init(id: ID, path: String, line: Int?, body: String, author: String?, webURL: String) {
        self.id = id
        self.path = path
        self.line = line
        self.body = body
        self.author = author
        self.webURL = webURL
    }
}

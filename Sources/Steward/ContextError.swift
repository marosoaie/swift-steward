/// Why Steward couldn't build a run's context, which ends the run before
/// any rule runs.
enum ContextError: Error, Equatable, CustomStringConvertible {
    /// The commits a context needs, named in messages.
    enum CommitRole: String, Sendable {
        case base
        case head
        case built
    }

    case missingEnvironmentVariable(String)
    case invalidURL(variable: String, value: String)
    case unsupportedEvent(String)
    case unsupportedAction(String)
    case unreadableEventPayload(path: String, reason: String)
    case malformedEventPayload(path: String, reason: String)
    /// A value that should name a commit isn't a full SHA, so it never
    /// reaches git, where it could pass for an option.
    case invalidCommit(CommitRole, value: String)
    case missingCommit(CommitRole, sha: String)
    case noMergeBase(base: String, head: String, isShallow: Bool)
    /// The commits from the base to the head reach `boundary`, a commit
    /// with no parents in the shallow clone, so some are missing or some
    /// are the base's.
    case truncatedHistory(base: String, head: String, boundary: String)
    /// Each merge base can give a different diff, and git's order isn't a
    /// reason to pick one.
    case multipleMergeBases([String], base: String, head: String)
    case gitFailed(arguments: [String], status: Int32, message: String)
    /// Git succeeded, but what it printed can't be used: the repository
    /// is damaged or lacks objects, or changed as git read it.
    case unexpectedGitOutput(arguments: [String], reason: String)
    case gitUnavailable(String)
    /// A dry run's directory isn't in a git working tree.
    case notACheckout(directory: String, message: String)
    case unbornHead
    /// `--base` names no commit.
    case unknownBase(String)
    /// No `--base`, and the `origin` remote has no default branch.
    case noDefaultBase
    /// `GITHUB_REPOSITORY` isn't `owner/name`.
    case invalidRepository(String)
    /// `--pull-request` without `GITHUB_REPOSITORY` or an `origin` remote
    /// on the server's host.
    case unknownRepository(host: String)
    case unreadablePullRequest(number: Int, reason: String)

    /// What a person reading the run's log needs to know to fix it.
    var description: String {
        switch self {
        case .missingEnvironmentVariable(let name):
            "\(name) isn't set. GitHub Actions sets it in every workflow run."
        case .invalidURL(let variable, let value):
            "\(variable) is \"\(value)\", which isn't a URL."
        case .unsupportedEvent("pull_request_target"):
            """
            Steward doesn't run on pull_request_target events: they run in the base branch's \
            context, so the checkout isn't the pull request. Trigger the workflow on pull_request.
            """
        case .unsupportedEvent(let name):
            "Steward runs on pull_request events, not \(name)."
        case .unsupportedAction(let action):
            """
            Steward runs on pull_request events whose activity type is opened, synchronize, \
            reopened, edited, ready_for_review, or stacked, not \(action). If the workflow's \
            `types:` lists \(action), take it out.
            """
        case .unreadableEventPayload(let path, let reason):
            "Couldn't read the event payload at \(path): \(reason)"
        case .malformedEventPayload(let path, let reason):
            "The event payload at \(path) isn't a pull_request event's: \(reason)"
        case .invalidCommit(let role, let value):
            "The \(role.rawValue) commit \"\(value)\" isn't a full commit SHA."
        case .missingCommit(.built, let sha):
            """
            Neither the merge commit nor the pull request's head is checked out: the built commit \
            \(sha) (GITHUB_SHA) isn't in the checkout, and HEAD isn't the head commit, so Steward \
            can't tell which tree the build logs refer to. Check out the merge commit, as \
            actions/checkout does by default, or the head (`ref: ${{ github.event.pull_request.head.sha }}`).
            """
        case .missingCommit(let role, let sha):
            """
            The \(role.rawValue) commit \(sha) isn't in the checkout: its history is too shallow. \
            \(Self.historyRemedy)
            """
        case .noMergeBase(let base, let head, isShallow: true):
            """
            The base commit \(base) and the head commit \(head) have no merge base in the \
            checkout: its history is too shallow. \(Self.historyRemedy)
            """
        case .truncatedHistory(let base, let head, let boundary):
            """
            The commits from the base \(base) to the head \(head) run into the start of the \
            checkout's history at \(boundary), so they can't be told apart from the base's: \
            its history is too shallow. \(Self.historyRemedy)
            """
        case .noMergeBase(let base, let head, isShallow: false):
            "The base commit \(base) and the head commit \(head) share no history."
        case .multipleMergeBases(let mergeBases, let base, let head):
            """
            The base commit \(base) and the head commit \(head) have \(mergeBases.count) merge \
            bases (\(mergeBases.joined(separator: ", "))), as when two branches merge each other, \
            so Steward can't tell which changes are the pull request's. Merge the latest base \
            branch into the pull request's branch, which leaves one.
            """
        // Matched on the setting's name, which git's own hint spells out in
        // every language.
        case .gitFailed(let arguments, let status, let message) where message.contains("safe.directory"):
            """
            git \(arguments.joined(separator: " ")) exited with status \(status): \(message)

            The checkout belongs to a different user from the one running Steward, as in a \
            container job, and git won't read it until it's trusted. That's a git safety \
            check, so Steward leaves it to the workflow: run \
            `git config --global --add safe.directory "$GITHUB_WORKSPACE"` before Steward.
            """
        // A git older than 2.41 stops at the option with its usage and status
        // 129, and the option's name reads the same in every language.
        case .gitFailed(let arguments, let status, let message)
            where status == 129 && message.contains("--attr-source"):
            """
            git \(arguments.joined(separator: " ")) exited with status \(status): \(message.prefix { $0 != "\n" })

            Steward reads a diff's .gitattributes from the merge base with git's --attr-source \
            option, which needs git 2.41 or later, and this git is older. Install a newer git \
            before Steward, as a container job's image may need.
            """
        case .gitFailed(let arguments, let status, let message):
            "git \(arguments.joined(separator: " ")) exited with status \(status): \(message)"
        case .unexpectedGitOutput(let arguments, let reason):
            "git \(arguments.joined(separator: " ")) succeeded, but \(reason)"
        case .gitUnavailable(let reason):
            "Couldn't run git: \(reason)"
        case .notACheckout(let directory, let message):
            "A dry run checks the git checkout it runs in, and \(directory) isn't in one: \(message)"
        case .unbornHead:
            "HEAD has no commits yet, so a dry run has nothing to check."
        case .unknownBase(let reference):
            "--base \(reference) doesn't name a commit in this checkout."
        case .noDefaultBase:
            """
            The origin remote has no default branch (\(Context.defaultBase)), so a dry run can't \
            tell what the pull request merges into. Pass --base <ref>, or set the default with \
            `git remote set-head origin --auto`.
            """
        case .invalidRepository(let value):
            "GITHUB_REPOSITORY is \"\(value)\", which isn't owner/name."
        case .unknownRepository(let host):
            """
            --pull-request needs the repository: set GITHUB_REPOSITORY to owner/name, or give the \
            checkout an origin remote on \(host).
            """
        case .unreadablePullRequest(let number, let reason):
            "Couldn't read pull request #\(number): \(reason)"
        }
    }

    private static let historyRemedy = """
        Check out with `fetch-depth: 0`, or fetch the base and head commits with their \
        history back to the merge base.
        """
}

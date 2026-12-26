import Foundation
import os

/// The pull request each branch of a repository had on GitHub, for the Git
/// Worktrees card's icons (#530). Display only: nothing here decides whether a
/// worktree may go. Git alone decides that, and a branch keeps its commits
/// whatever GitHub says.
///
/// Off until the user turns on Show pull requests from GitHub in Settings:
/// asking sends GitHub the names of the user's repositories, and Purge
/// otherwise sends nothing anywhere but its update check. Off, the card only
/// tells merged from not merged, which git knows alone.
///
/// Read with the GitHub CLI the user installed and signed in to, by its
/// absolute path, with argv and no shell. `--repo` names the repository, so
/// `gh` never runs git in it or reads its config. Purge stores no token. When
/// `gh` is missing, signed out, offline or slow, nothing is known and the
/// card says so.
nonisolated enum GitHubPullRequests {
    /// Settings' switch. Missing means off.
    static let userDefaultsKey = "devTools.showPullRequestsFromGitHub"
    /// Set when the card's hint about the switch is closed.
    static let hintDismissedKey = "devTools.pullRequestHintDismissed"

    static func isEnabled(userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.bool(forKey: userDefaultsKey)
    }

    /// Whether `gh` is installed, read once per launch, so a view can ask
    /// on every render without touching the disk.
    static let isInstalled = installedGH() != nil

    /// The lookup one scan uses. The switch is read again before each `gh`
    /// run, so turning it off part way through stops the ones that haven't
    /// started. So does a lookup that ran out of time: the next would wait as
    /// long. A lookup that fails stops nothing, since the network can be back.
    static func lookup(
        gh: String,
        stillEnabled: @escaping @Sendable () -> Bool = { isEnabled() }
    ) -> FinishedWorktreeScanPolicy.PullRequestLookup {
        let ranOutOfTime = OSAllocatedUnfairLock(initialState: false)
        return { repository, branches, deadline in
            pullRequests(
                forRepository: repository, branches: branches, deadline: deadline, gh: gh,
                mayAsk: { stillEnabled() && !ranOutOfTime.withLock { $0 } },
                onFirstResult: { result in if result.timedOut { ranOutOfTime.withLock { $0 = true } } }
            )
        }
    }

    /// One repository's pull requests, by head branch.
    struct Listing: Equatable, Sendable {
        let byBranch: [String: PullRequest]
        /// False when `gh` returned as many as `limit` asked for: older pull
        /// requests may be missing, so a branch absent here may still have one.
        let isComplete: Bool

        init(byBranch: [String: PullRequest], isComplete: Bool = true) {
            self.byBranch = byBranch
            self.isComplete = isComplete
        }
    }

    struct PullRequest: Equatable, Sendable {
        let number: Int
        let state: State
    }

    enum State: String, Equatable, Sendable {
        case open = "OPEN"
        case closed = "CLOSED"
        case merged = "MERGED"
    }

    /// Where Homebrew puts `gh` on Apple silicon and on Intel.
    static let ghPaths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]

    /// One `gh pr list` call.
    static let timeout: TimeInterval = 15

    /// How many pull requests are asked for first, newest first. GitHub takes
    /// half a second for these and nine for `limit` on a busy repository, and
    /// they usually hold every branch checked out here.
    static let firstLimit = 100

    /// The most pull requests read per repository, newest first. When a
    /// repository has more, a branch missing from the listing is unknown,
    /// never read as having none.
    static let limit = 1000

    /// The installed `gh`: a regular file, not a link to anywhere unexpected,
    /// that the user may run.
    static func installedGH(paths: [String] = ghPaths) -> String? {
        paths.first { path in
            guard let real = XcodeBuildFolderScanPolicy.realPath(path) else { return false }
            return XcodeBuildFolderScanPolicy.isRegularFile(real) && FileManager.default.isExecutableFile(atPath: real)
        }
    }

    /// The latest pull request per head branch of the repository at `path`,
    /// by branch name. Nil when it can't be read: no GitHub `origin`, no
    /// `gh`, or `gh` failed or ran out of time. The newest `firstLimit` are
    /// read, then the newest `limit` only when there are more and one of
    /// `branches` isn't among them.
    static func pullRequests(
        forRepository path: String,
        branches: Set<String> = [],
        deadline: Date = .distantFuture,
        gh: String? = installedGH(),
        mayAsk: () -> Bool = { true },
        onFirstResult: (ProcessRunner.Output) -> Void = { _ in }
    ) -> Listing? {
        guard let gh, mayAsk(),
              let remote = GitWorktreeInspector.git(path, ["remote", "get-url", "origin"], deadline: deadline),
              remote.succeeded,
              let slug = gitHubSlug(fromRemoteURL: remote.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        func ask(limit: Int) -> ProcessRunner.Output? {
            guard mayAsk(), let time = GitWorktreeInspector.timeLeft(before: deadline, atMost: timeout) else { return nil }
            return ProcessRunner.run(
                executablePath: gh,
                arguments: [
                    "pr", "list", "--repo", slug, "--state", "all", "--limit", String(limit),
                    "--json", "number,state,headRefName,isCrossRepository",
                ],
                timeout: time,
                environment: environment()
            )
        }
        guard let first = ask(limit: firstLimit) else { return nil }
        onFirstResult(first)
        guard first.succeeded, let newest = listing(from: first.stdout, limit: firstLimit) else { return nil }
        if newest.isComplete || branches.allSatisfy({ newest.byBranch[$0] != nil }) { return newest }
        guard let more = ask(limit: limit), more.succeeded else { return newest }
        return listing(from: more.stdout) ?? newest
    }

    /// The app's environment without git's or GitHub's own variables, so
    /// nothing set around Purge points `gh` at another host or token, and
    /// with `gh`'s prompts and update check off.
    static func environment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("GIT_") && !$0.key.hasPrefix("GH_") && $0.key != "GITHUB_TOKEN"
        }
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        environment["NO_COLOR"] = "1"
        return environment
    }

    /// `owner/name` for a github.com remote: `https://github.com/owner/name.git`,
    /// `git@github.com:owner/name.git` or `ssh://git@github.com/owner/name`.
    /// Nil for any other host, or a name GitHub wouldn't allow.
    static func gitHubSlug(fromRemoteURL url: String) -> String? {
        let rest: Substring
        if let range = url.range(of: "^(https://|ssh://git@|git@)github\\.com[:/]", options: [.regularExpression, .caseInsensitive]) {
            rest = url[range.upperBound...]
        } else {
            return nil
        }
        var path = String(rest)
        if path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix(".git") { path.removeLast(4) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard parts.count == 2,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy(allowed.contains) })
        else { return nil }
        return parts.joined(separator: "/")
    }

    private struct Listed: Decodable {
        let number: Int
        let state: String
        let headRefName: String
        let isCrossRepository: Bool
    }

    /// The newest pull request per branch from `gh pr list --json`. One from
    /// a fork is left out: its branch name is the fork's, not this
    /// repository's.
    static func latestByBranch(inListing data: Data) -> [String: PullRequest]? {
        listing(from: data)?.byBranch
    }

    /// The listing of `gh pr list --json`, incomplete when it holds `limit`
    /// entries, forks included, since `gh` stopped there.
    static func listing(from data: Data, limit: Int = Self.limit) -> Listing? {
        guard let listed = try? JSONDecoder().decode([Listed].self, from: data) else { return nil }
        var latest: [String: PullRequest] = [:]
        for item in listed where !item.isCrossRepository {
            guard let state = State(rawValue: item.state) else { continue }
            if let known = latest[item.headRefName], known.number > item.number { continue }
            latest[item.headRefName] = PullRequest(number: item.number, state: state)
        }
        return Listing(byBranch: latest, isComplete: listed.count < limit)
    }
}

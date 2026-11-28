import Foundation
import os

/// What git says about a repository's linked worktrees, for the Finished
/// Worktrees card (#483). Read only: nothing here changes a repository.
///
/// A worktree is finished when everything in it is already somewhere git
/// keeps it: its commits are in the default branch, nothing is uncommitted,
/// no commit is missing from its upstream, and no stash was made on its
/// branch. Age is never a reason, as #61 decided.
///
/// Every call runs `/usr/bin/git` with `GitStatusChecker`'s arguments for an
/// untrusted repository, and only once `DeveloperDirectory` says the tools are
/// there, since `/usr/bin/git` is a shim that asks to install them (#298). A
/// repository whose own config names a filter or a merge driver is never run,
/// because either can start a program. Any error, timeout or output that
/// doesn't parse means not finished.
nonisolated enum GitWorktreeInspector {
    /// One entry of `git worktree list --porcelain`.
    struct Entry: Equatable, Sendable {
        let path: String
        let head: String?
        /// The branch's short name, without `refs/heads/`. Nil when detached.
        let branch: String?
        let isBare: Bool
        let isLocked: Bool
        let isPrunable: Bool
    }

    /// Why a worktree counts as finished, for its row.
    enum Finish: Equatable, Sendable {
        /// Its commit is in the default branch's history.
        case contained
        /// Merging it into this commit on the default branch changes nothing:
        /// the commit is its merge or squash.
        case mergedIn(commit: String)
    }

    /// The facts the scan and the move both need about one repository.
    struct Repository: Sendable {
        /// The main checkout.
        let path: String
        /// What the default branch is compared through, like `refs/remotes/origin/main`.
        let defaultRef: String
        /// Its short name, like `main`, for the row.
        let defaultName: String
        let defaultHead: String
        /// `git stash list --format=%gs`, one line per entry.
        let stashSubjects: [String]
    }

    static let gitPath = "/usr/bin/git"

    /// Most calls read a few refs. `status` in a big checkout takes longer.
    static let quickTimeout: TimeInterval = 20
    /// A worktree whose untracked folders take longer than this to read is
    /// left alone: it is not shown to be clean.
    static let statusTimeout: TimeInterval = 15

    /// How many default-branch commits the squash search tries per worktree.
    static let maxCommitsSearched = 500

    /// `merge-tree --write-tree` came in Git 2.38. Older git, such as Xcode
    /// 14's on macOS 13, only gets the history check.
    static let mergeTreeMinimumVersion = (2, 38)

    // MARK: - Running git

    /// The app's environment without any `GIT_` variable, so nothing set
    /// around Purge points git at another repository or object store.
    static func baseEnvironment() -> [String: String] {
        ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            .merging(["GIT_TERMINAL_PROMPT": "0"]) { _, new in new }
    }

    static func git(
        _ directory: String,
        _ arguments: [String],
        timeout: TimeInterval = quickTimeout,
        environment: [String: String]? = nil
    ) -> ProcessRunner.Output? {
        ProcessRunner.run(
            executablePath: gitPath,
            arguments: ["-C", directory, "--literal-pathspecs"]
                + GitStatusChecker.untrustedRepositoryArguments + arguments,
            timeout: timeout,
            environment: environment ?? baseEnvironment()
        )
    }

    private static func text(_ directory: String, _ arguments: [String]) -> String? {
        guard let result = git(directory, arguments), result.succeeded else { return nil }
        let text = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// `git --version` as (major, minor), read once.
    static let installedVersion: (Int, Int)? = {
        guard DeveloperDirectory.exists,
              let result = ProcessRunner.run(executablePath: gitPath, arguments: ["--version"], timeout: quickTimeout),
              result.succeeded else { return nil }
        return parseVersion(result.stdoutText)
    }()

    /// "git version 2.54.0 (Apple Git-157)" gives (2, 54).
    static func parseVersion(_ text: String) -> (Int, Int)? {
        let words = text.split(separator: " ")
        guard let index = words.firstIndex(of: "version"), index + 1 < words.count else { return nil }
        let numbers = words[index + 1].split(separator: ".").compactMap { Int($0) }
        guard numbers.count >= 2 else { return nil }
        return (numbers[0], numbers[1])
    }

    static func supportsMergeTree(_ version: (Int, Int)?) -> Bool {
        guard let version else { return false }
        return version >= mergeTreeMinimumVersion
    }

    // MARK: - Trust

    /// Whether git may run in `directory` at all: the developer tools are
    /// there, there are no submodules, which carry config of their own, and
    /// the repository's own config (worktree config included, so it is asked
    /// in the worktree) names no filter and no merge driver. Filters and
    /// drivers from the user's global or system config, such as Git LFS, are
    /// the user's own and allowed.
    static func mayRunGit(in directory: String, developerDirectoryExists: () -> Bool = { DeveloperDirectory.exists }) -> Bool {
        guard developerDirectoryExists() else { return false }
        guard !FileManager.default.fileExists(atPath: directory + "/.gitmodules") else { return false }
        guard let result = git(directory, [
            "config", "--show-scope", "--includes", "--get-regexp", "^(filter\\..*|merge\\..*\\.driver)$",
        ]), !result.timedOut else { return false }
        switch result.status {
        case 0:
            let trusted: Set<String> = ["global", "system"]
            return !result.stdoutText.split(whereSeparator: \.isNewline).contains { line in
                !trusted.contains(line.split(separator: "\t", maxSplits: 1).first.map(String.init) ?? "")
            }
        case 1:
            // Nothing matched.
            return result.stdout.isEmpty
        default:
            return false
        }
    }

    // MARK: - Repository facts

    static func parseWorktreeList(_ text: String) -> [Entry] {
        var entries: [Entry] = []
        for block in text.components(separatedBy: "\n\n") {
            var path: String?
            var head: String?
            var branch: String?
            var bare = false
            var locked = false
            var prunable = false
            for line in block.split(separator: "\n", omittingEmptySubsequences: true) {
                let (key, value) = line.firstIndex(of: " ").map {
                    (String(line[..<$0]), String(line[line.index(after: $0)...]))
                } ?? (String(line), "")
                switch key {
                case "worktree": path = value
                case "HEAD": head = value
                case "branch":
                    branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst("refs/heads/".count)) : nil
                case "bare": bare = true
                case "locked": locked = true
                case "prunable": prunable = true
                default: break
                }
            }
            guard let path, path.hasPrefix("/") else { continue }
            entries.append(Entry(path: path, head: head, branch: branch, isBare: bare, isLocked: locked, isPrunable: prunable))
        }
        return entries
    }

    /// The repository's worktrees, main checkout first, as git lists them.
    static func worktrees(ofRepository repository: String) -> [Entry]? {
        guard let result = git(repository, ["worktree", "list", "--porcelain"]), result.succeeded else { return nil }
        return parseWorktreeList(result.stdoutText)
    }

    /// The default branch: what `origin/HEAD` points at, else a local `main`,
    /// else `master`. Nil when there is none, and then nothing is finished.
    static func defaultBranch(of repository: String) -> (ref: String, name: String, head: String)? {
        if let ref = text(repository, ["symbolic-ref", "-q", "refs/remotes/origin/HEAD"]),
           ref.hasPrefix("refs/remotes/"),
           let head = text(repository, ["rev-parse", "--verify", "-q", ref + "^{commit}"]) {
            return (ref, String(ref.split(separator: "/").last ?? "main"), head)
        }
        for name in ["main", "master"] {
            let ref = "refs/heads/" + name
            if let head = text(repository, ["rev-parse", "--verify", "-q", ref + "^{commit}"]) {
                return (ref, name, head)
            }
        }
        return nil
    }

    static func repository(at path: String) -> Repository? {
        guard mayRunGit(in: path), let branch = defaultBranch(of: path),
              let stash = git(path, ["stash", "list", "--format=%gs"]), stash.succeeded else { return nil }
        return Repository(
            path: path,
            defaultRef: branch.ref,
            defaultName: branch.name,
            defaultHead: branch.head,
            stashSubjects: stash.stdoutText.split(whereSeparator: \.isNewline).map(String.init)
        )
    }

    // MARK: - Finished

    /// Whether `entry` is finished, and why. Checks, in turn: the entry is a
    /// linked worktree that is not locked, bare or missing; no git lock is
    /// held in it; its work is in the default branch; nothing in it is
    /// uncommitted or untracked (ignored files don't count); no commit is
    /// missing from its upstream; and no stash entry was made on its branch.
    static func finish(
        of entry: Entry,
        in repository: Repository,
        gitVersion: (Int, Int)? = installedVersion
    ) -> Finish? {
        guard !entry.isBare, !entry.isLocked, !entry.isPrunable, entry.path != repository.path,
              let head = entry.head, isObjectName(head) else { return nil }
        let worktree = URL(fileURLWithPath: entry.path, isDirectory: true)
        guard !AgentWorktreeScanPolicy.hasGitLock(at: worktree, fileManager: .default),
              mayRunGit(in: entry.path) else { return nil }

        // Quickest first. `status` reads the whole checkout, so it runs only
        // for a worktree whose work is already in the default branch.
        guard hasNoStash(onBranch: entry.branch, subjects: repository.stashSubjects),
              hasNothingMissingFromUpstream(entry, repository: repository.path),
              let finish = workIsInDefaultBranch(head: head, branch: entry.branch, repository: repository, gitVersion: gitVersion),
              isClean(entry.path) else { return nil }
        return finish
    }

    /// Stash entries are named "WIP on <branch>: …" or "On <branch>: …". One
    /// made on a detached HEAD says "(no branch)" and could be from any of
    /// them, so it keeps every detached worktree.
    static func hasNoStash(onBranch branch: String?, subjects: [String]) -> Bool {
        let name = branch ?? "(no branch)"
        return !subjects.contains { $0.hasPrefix("WIP on \(name):") || $0.hasPrefix("On \(name):") }
    }

    static func isClean(_ worktree: String) -> Bool {
        guard let result = git(worktree, ["status", "--porcelain", "--untracked-files=normal"], timeout: statusTimeout),
              result.succeeded else { return false }
        return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A branch with an upstream that still exists must have every commit on
    /// it. An upstream that was deleted, as GitHub does after a merge, can't
    /// be compared, and then the default-branch check decides alone: removing
    /// a worktree never removes its branch or commits.
    static func hasNothingMissingFromUpstream(_ entry: Entry, repository: String) -> Bool {
        guard let branch = entry.branch else { return true }
        guard let result = git(repository, ["for-each-ref", "--format=%(upstream)", "refs/heads/" + branch]),
              result.succeeded else { return false }
        let upstream = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !upstream.isEmpty else { return true }
        guard text(repository, ["rev-parse", "--verify", "-q", upstream + "^{commit}"]) != nil else { return true }
        return text(repository, ["rev-list", "--count", upstream + ".." + "refs/heads/" + branch]) == "0"
    }

    /// Per launch, by (repository, HEAD, default branch head). Only the
    /// default-branch answer is kept: it can't change while neither commit
    /// does. Status, stash and upstream are read every time.
    private static let finishCache = OSAllocatedUnfairLock<[String: Finish?]>(initialState: [:])

    static func workIsInDefaultBranch(
        head: String,
        branch: String?,
        repository: Repository,
        gitVersion: (Int, Int)?
    ) -> Finish? {
        let key = [repository.path, head, repository.defaultHead, String(supportsMergeTree(gitVersion))].joined(separator: "|")
        if let cached = finishCache.withLock({ $0[key] }) { return cached }
        let answer = computeFinish(head: head, branch: branch, repository: repository, gitVersion: gitVersion)
        finishCache.withLock { $0[key] = answer }
        return answer
    }

    private static func computeFinish(
        head: String,
        branch: String?,
        repository: Repository,
        gitVersion: (Int, Int)?
    ) -> Finish? {
        let repo = repository.path
        // In the default branch's history: a fast-forward or a merge commit.
        if let result = git(repo, ["merge-base", "--is-ancestor", head, repository.defaultHead]), !result.timedOut {
            if result.status == 0 { return .contained }
            guard result.status == 1 else { return nil }
        } else {
            return nil
        }
        // A detached HEAD must be in the history. A squash only has a branch to find.
        guard branch != nil, supportsMergeTree(gitVersion),
              let base = text(repo, ["merge-base", head, repository.defaultHead]), isObjectName(base) else { return nil }

        // The files the branch changed. Its merge or squash commit changed
        // every one of them, so only commits that did are tried: one or two
        // merges per worktree instead of one per commit. A squash that lost
        // a change because the default branch already had it is missed, and
        // that worktree stays.
        guard let changed = git(repo, ["diff", "--name-only", "--no-renames", "-z", base, head]), changed.succeeded else { return nil }
        let files = Set(changed.stdoutText.split(separator: "\0").map(String.init))
        guard !files.isEmpty, files.count <= maxFilesCompared else { return nil }
        guard let log = git(repo, [
            "log", "--first-parent", "-m", "--no-renames", "-z", "--name-only", "--format=%x01%H %T",
            "--max-count=\(maxCommitsSearched)", base + ".." + repository.defaultHead, "--",
        ] + files.sorted()), log.succeeded else { return nil }

        let candidates = squashCandidates(inLog: log.stdoutText, changing: files)
        guard !candidates.isEmpty else { return nil }

        // merge-tree writes the trees it makes. They go to a folder of
        // Purge's own, read through to the repository's objects, so the scan
        // writes nothing into the repository.
        guard let objects = TemporaryObjectStore(repository: repo) else { return nil }
        defer { objects.remove() }
        for (commit, tree) in candidates {
            guard let result = git(repo, ["merge-tree", "--write-tree", "--no-messages", commit, head],
                                   environment: objects.environment), !result.timedOut else { return nil }
            guard result.status == 0 else { continue }
            let merged = result.stdoutText.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            if merged == tree { return .mergedIn(commit: commit) }
        }
        return nil
    }

    /// A branch that changed more files than this is never compared.
    static let maxFilesCompared = 2000

    /// The commits in a `log --name-only -z --format=%x01%H %T` listing that
    /// changed every file in `files`, newest first, with their trees.
    static func squashCandidates(inLog text: String, changing files: Set<String>) -> [(commit: String, tree: String)] {
        text.split(separator: "\u{01}").compactMap { record -> (String, String)? in
            let fields = record.split(separator: "\0", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .newlines) }
                .filter { !$0.isEmpty }
            guard let header = fields.first else { return nil }
            let ids = header.split(separator: " ").map(String.init)
            guard ids.count == 2, isObjectName(ids[0]), isObjectName(ids[1]) else { return nil }
            return files.isSubset(of: Set(fields.dropFirst())) ? (ids[0], ids[1]) : nil
        }
    }

    static func isObjectName(_ text: String) -> Bool {
        (text.count == 40 || text.count == 64) && text.allSatisfy(\.isHexDigit)
    }

    /// A throwaway object folder for `merge-tree`, with the repository's own
    /// objects readable through git's alternates.
    struct TemporaryObjectStore {
        let folder: URL
        let environment: [String: String]

        init?(repository: String) {
            guard let commonDir = GitWorktreeInspector.text(repository, ["rev-parse", "--path-format=absolute", "--git-common-dir"]),
                  commonDir.hasPrefix("/") else { return nil }
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("purge-merge-tree-\(UUID().uuidString)", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
            self.folder = folder
            var environment = GitWorktreeInspector.baseEnvironment()
            environment["GIT_OBJECT_DIRECTORY"] = folder.path
            environment["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = commonDir + "/objects"
            self.environment = environment
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

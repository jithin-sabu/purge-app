import Foundation
import os

/// What git says about a repository's linked worktrees, for the Git Worktrees
/// card (#483, #530). Read only: nothing here changes a repository.
///
/// A worktree may go when everything in it is already somewhere git keeps
/// it: its commits are in the default branch or on its branch, which the move
/// leaves alone; nothing is uncommitted; no commit is missing from its
/// upstream; and no stash was made on its branch. It is finished when its
/// commits are in the default branch. Age is never a reason, as #61 decided.
///
/// Every call runs `/usr/bin/git` with `GitStatusChecker`'s arguments for an
/// untrusted repository, and only once `DeveloperDirectory` says the tools are
/// there, since `/usr/bin/git` is a shim that asks to install them (#298). A
/// repository whose own config names a filter or a merge driver is never run,
/// because either can start a program, and neither is a partial clone when git
/// is too old to be told not to fetch. Any error, timeout or output that
/// doesn't parse means not finished. `git` is the one place Purge starts git in
/// a repository, `GitStatusChecker` included.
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

    /// Where a worktree's commits are kept once it goes (#530).
    enum Work: Equatable, Sendable {
        /// In the default branch.
        case merged(Finish)
        /// On its branch only. The move never touches the branch, so they stay.
        case notMerged
    }

    /// Why a worktree is listed but can't be ticked (#530).
    enum KeptReason: Equatable, Sendable {
        case locked
        /// A rebase, merge, bisect, cherry-pick or revert is under way, or git holds a lock in it.
        case operationInProgress
        /// It checks out the default branch, or a branch that tracks it.
        case defaultBranch
        case stash
        /// A commit on its branch is missing from its upstream.
        case unpushed
        case uncommitted
        /// A detached HEAD outside the default branch: nothing else keeps its commits.
        case detachedNotMerged
        /// A process works in it or has a file open there, an editor has it
        /// open, or a LaunchAgent starts a program from it. The scan's policy
        /// sets this, not the inspector.
        case inUse
        /// Another repository or worktree sits inside it. Set by the policy.
        case holdsAnotherRepository
        /// Git couldn't say in time, or at all.
        case unknown
    }

    enum Verdict: Equatable, Sendable {
        case offered(Work)
        case kept(KeptReason)

        var work: Work? {
            if case .offered(let work) = self { return work }
            return nil
        }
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

    /// `worktree list --porcelain -z` came in Git 2.36. Without `-z` a path
    /// holding a newline reads as two entries, so older git lists nothing.
    static let worktreeListMinimumVersion = (2, 36)

    /// `GIT_NO_LAZY_FETCH` came in Git 2.45. Older git ignores it.
    static let noLazyFetchMinimumVersion = (2, 45)

    // MARK: - Running git

    /// The app's environment without any `GIT_` variable, so nothing set
    /// around Purge points git at another repository or object store.
    /// `GIT_NO_LAZY_FETCH` keeps a partial clone from fetching an object it
    /// lacks: the fetch runs the repository's own `core.sshCommand`. The C
    /// locale lets `config --get-regexp` match a key that isn't UTF-8. In a
    /// UTF-8 one it says nothing matched, and the filter behind it would run.
    static func baseEnvironment(
        from environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        environment.filter { !$0.key.hasPrefix("GIT_") }
            .merging(["GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "LC_ALL": "C"]) { _, new in new }
    }

    /// Nothing starts once `deadline` has passed, and nothing runs past it:
    /// a command is given `timeout` or the time left, whichever is less.
    static func git(
        _ directory: String,
        _ arguments: [String],
        timeout: TimeInterval = quickTimeout,
        environment: [String: String]? = nil,
        deadline: Date = .distantFuture
    ) -> ProcessRunner.Output? {
        guard let time = timeLeft(before: deadline, atMost: timeout) else { return nil }
        return ProcessRunner.run(
            executablePath: gitPath,
            arguments: ["-C", directory, "--literal-pathspecs"]
                + GitStatusChecker.untrustedRepositoryArguments + arguments,
            timeout: time,
            environment: environment ?? baseEnvironment()
        )
    }

    private static func text(_ directory: String, _ arguments: [String], deadline: Date = .distantFuture) -> String? {
        guard let result = git(directory, arguments, deadline: deadline), result.succeeded else { return nil }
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

    /// Filter drivers. A clean or process filter runs on a file git re-reads.
    /// The user's own Git LFS filter also runs what a repository names as an
    /// extension or a transfer agent.
    static let filterKeys = ["filter\\..*", "lfs\\.(extension|customtransfer)\\..*"]
    static let mergeDriverKeys = "merge\\..*\\.driver"

    /// What makes a repository a partial clone, for a git too old to be told
    /// not to fetch what it lacks. Empty for a git that can be.
    static func partialCloneKeys(gitVersion: (Int, Int)?) -> [String] {
        if let gitVersion, gitVersion >= noLazyFetchMinimumVersion { return [] }
        return ["extensions\\.partialclone", "remote\\..*\\.(promisor|partialclonefilter)"]
    }

    /// Whether git may run in `directory` at all: the developer tools are
    /// there, there are no submodules, which carry config of their own, and
    /// the repository's own config (worktree config included, so it is asked
    /// in the worktree) names no filter and no merge driver, and is not a
    /// partial clone this git would fetch for. Filters and drivers from the
    /// user's global or system config, such as Git LFS, are the user's own
    /// and allowed.
    static func mayRunGit(
        in directory: String,
        developerDirectoryExists: () -> Bool = { DeveloperDirectory.exists },
        gitVersion: (Int, Int)? = installedVersion,
        deadline: Date = .distantFuture
    ) -> Bool {
        guard developerDirectoryExists() else { return false }
        guard !FileManager.default.fileExists(atPath: directory + "/.gitmodules") else { return false }
        return ownConfigNamesNone(
            of: filterKeys + [mergeDriverKeys] + partialCloneKeys(gitVersion: gitVersion),
            in: directory,
            deadline: deadline
        ) ?? false
    }

    /// Whether the repository's own config names none of `keys`, each a
    /// pattern for a whole config key. Nil when git can't say.
    static func ownConfigNamesNone(
        of keys: [String],
        in directory: String,
        timeout: TimeInterval = quickTimeout,
        deadline: Date = .distantFuture
    ) -> Bool? {
        guard let result = git(directory, [
            "config", "--show-scope", "--includes", "--get-regexp", "^(" + keys.joined(separator: "|") + ")$",
        ], timeout: timeout, deadline: deadline), !result.timedOut else { return nil }
        switch result.status {
        case 0:
            return onlyTrustedScopes(inConfigListing: result.stdout)
        case 1:
            // Nothing matched.
            return result.stdout.isEmpty ? true : nil
        default:
            return nil
        }
    }

    /// Whether every line of `config --show-scope --get-regexp` comes from
    /// the global or system config. Read as bytes: a value need not be
    /// UTF-8, and text decoding would turn the whole listing into nothing.
    /// An empty listing with a match reported is refused.
    static func onlyTrustedScopes(inConfigListing data: Data) -> Bool {
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        guard !lines.isEmpty else { return false }
        let trusted: Set<String> = ["global", "system"]
        return lines.allSatisfy { line in
            let scope = line.prefix { $0 != UInt8(ascii: "\t") }
            return trusted.contains(String(decoding: scope, as: UTF8.self))
        }
    }

    // MARK: - Repository facts

    /// `git worktree list --porcelain -z`: each field ends in NUL and an
    /// empty field ends an entry, so a path may hold any character but NUL.
    static func parseWorktreeList(_ text: String) -> [Entry] {
        var entries: [Entry] = []
        var blocks: [[Substring]] = [[]]
        for field in text.split(separator: "\0", omittingEmptySubsequences: false) {
            if field.isEmpty {
                if !(blocks.last ?? []).isEmpty { blocks.append([]) }
            } else {
                blocks[blocks.count - 1].append(field)
            }
        }
        for block in blocks where !block.isEmpty {
            var path: String?
            var head: String?
            var branch: String?
            var bare = false
            var locked = false
            var prunable = false
            for line in block {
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
    static func worktrees(
        ofRepository repository: String,
        gitVersion: (Int, Int)? = installedVersion,
        deadline: Date = .distantFuture
    ) -> [Entry]? {
        guard let gitVersion, gitVersion >= worktreeListMinimumVersion,
              let result = git(repository, ["worktree", "list", "--porcelain", "-z"], deadline: deadline),
              result.succeeded else { return nil }
        return parseWorktreeList(result.stdoutText)
    }

    /// The default branch: what `origin/HEAD` points at, else a local `main`,
    /// else `master`. Each fallback is taken only when the ref before it is
    /// confirmed gone: after an error, a timeout or a broken ref there is no
    /// default branch, so nothing is compared against the wrong one.
    /// `lookup` reads a ref's commit; tests pass their own.
    static func defaultBranch(
        of repository: String,
        deadline: Date = .distantFuture,
        lookup: ((String) -> RefLookup)? = nil
    ) -> (ref: String, name: String, head: String)? {
        let resolve = lookup ?? { commit(of: $0, in: repository, deadline: deadline) }
        guard let symbolic = git(repository, ["symbolic-ref", "-q", "refs/remotes/origin/HEAD"], deadline: deadline),
              !symbolic.timedOut else { return nil }
        switch symbolic.status {
        case 0:
            let ref = symbolic.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ref.hasPrefix("refs/remotes/"),
                  case .found(let head) = resolve(ref) else { return nil }
            return (ref, String(ref.split(separator: "/").last ?? "main"), head)
        case 1:
            guard refIsAbsent("refs/remotes/origin/HEAD", in: repository, deadline: deadline) else { return nil }
        default:
            return nil
        }
        for name in ["main", "master"] {
            let ref = "refs/heads/" + name
            switch resolve(ref) {
            case .found(let head):
                return (ref, name, head)
            case .notFound:
                guard refIsAbsent(ref, in: repository, deadline: deadline) else { return nil }
            case .unknown:
                return nil
            }
        }
        return nil
    }

    enum RefLookup: Equatable {
        case found(String)
        /// Git found no commit there: the ref is gone, or broken.
        case notFound
        /// An error or a timeout: nothing is known.
        case unknown
    }

    /// The commit `ref` names, keeping why there is none.
    static func commit(of ref: String, in repository: String, deadline: Date = .distantFuture) -> RefLookup {
        guard let result = git(repository, ["rev-parse", "--verify", "-q", ref + "^{commit}"], deadline: deadline),
              !result.timedOut else { return .unknown }
        switch result.status {
        case 0:
            let head = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            return isObjectName(head) ? .found(head) : .unknown
        case 1:
            return .notFound
        default:
            return .unknown
        }
    }

    static func repository(at path: String, deadline: Date = .distantFuture) -> Repository? {
        guard mayRunGit(in: path, deadline: deadline), let branch = defaultBranch(of: path, deadline: deadline),
              let stash = git(path, ["stash", "list", "--format=%gs"], deadline: deadline), stash.succeeded else { return nil }
        return Repository(
            path: path,
            defaultRef: branch.ref,
            defaultName: branch.name,
            defaultHead: branch.head,
            stashSubjects: stashSubjects(inListing: stash.stdout)
        )
    }

    // MARK: - Finished

    /// Whether `entry` is finished, and why. Checks, in turn: the entry is a
    /// linked worktree that is not locked, bare or missing; it is not on the
    /// default branch or a branch that tracks it; no git lock is
    /// held in it and no rebase, merge, bisect, cherry-pick or revert is
    /// under way; no stash entry was made on its branch; no commit is
    /// missing from its upstream; its work is in the default branch; nothing
    /// in it is uncommitted or untracked (ignored files don't count); and its
    /// HEAD is still the commit all of that was read for.
    /// Past `deadline` no further command starts, and none runs past it:
    /// the worktree is then not finished.
    static func finish(
        of entry: Entry,
        in repository: Repository,
        gitVersion: (Int, Int)? = installedVersion,
        deadline: Date = .distantFuture
    ) -> Finish? {
        guard case .offered(.merged(let finish)) = verdict(of: entry, in: repository, gitVersion: gitVersion, deadline: deadline)
        else { return nil }
        return finish
    }

    /// Whether `entry` may go, and where its commits are kept, or why it
    /// stays (#530). Nil for an entry that is never listed: the main
    /// checkout, a bare or missing one, or one git may not run in.
    ///
    /// An entry may go when everything `finish` checks holds except that its
    /// work need not be in the default branch: a branch keeps its commits
    /// when the worktree goes, since the move never touches the branch. A
    /// detached HEAD has no branch, so it may go only when its commit is in
    /// the default branch's history.
    static func verdict(
        of entry: Entry,
        in repository: Repository,
        gitVersion: (Int, Int)? = installedVersion,
        deadline: Date = .distantFuture
    ) -> Verdict? {
        guard !entry.isBare, !entry.isPrunable, entry.path != repository.path else { return nil }
        guard !entry.isLocked else { return .kept(.locked) }
        guard let head = entry.head, isObjectName(head) else { return .kept(.unknown) }
        let worktree = URL(fileURLWithPath: entry.path, isDirectory: true)
        guard !AgentWorktreeScanPolicy.hasGitLock(at: worktree, fileManager: .default),
              !hasOperationInProgress(at: worktree) else { return .kept(.operationInProgress) }
        // A worktree git may not run in is never listed. One the deadline cut
        // short is listed as not checked, like every other check that ran out.
        guard mayRunGit(in: entry.path, deadline: deadline) else {
            return Date() < deadline ? nil : .kept(.unknown)
        }
        guard !checksOutDefaultBranch(entry.branch, in: entry.path, repository: repository, deadline: deadline) else {
            return .kept(.defaultBranch)
        }

        // Quickest first. `status` reads the whole checkout, so it runs last.
        guard hasNoStash(onBranch: entry.branch, subjects: repository.stashSubjects) else { return .kept(.stash) }
        guard hasNothingMissingFromUpstream(entry, repository: entry.path, deadline: deadline) else {
            return Date() < deadline ? .kept(.unpushed) : .kept(.unknown)
        }
        let work: Work
        if let finish = workIsInDefaultBranch(
            head: head, branch: entry.branch, repository: repository, gitVersion: gitVersion, deadline: deadline
        ) {
            work = .merged(finish)
        } else if entry.branch != nil {
            work = .notMerged
        } else {
            return Date() < deadline ? .kept(.detachedNotMerged) : .kept(.unknown)
        }
        switch cleanliness(entry.path, deadline: deadline) {
        case .clean: break
        case .changed: return .kept(.uncommitted)
        case nil: return .kept(.unknown)
        }
        // Status read the checkout as it is now. If HEAD moved since the
        // listing, or the worktree switched branch at the same commit, the
        // other checks were about something else. A stash made since the
        // repository was read counts too, and so does an upstream changed to
        // the default branch.
        guard text(entry.path, ["rev-parse", "--verify", "-q", "HEAD^{commit}"], deadline: deadline) == head,
              let branchNow = currentBranch(of: entry.path, deadline: deadline), branchNow == entry.branch,
              !checksOutDefaultBranch(entry.branch, in: entry.path, repository: repository, deadline: deadline),
              let stash = git(entry.path, ["stash", "list", "--format=%gs"], deadline: deadline), stash.succeeded
        else { return .kept(.unknown) }
        guard hasNoStash(onBranch: entry.branch, subjects: stashSubjects(inListing: stash.stdout))
        else { return .kept(.stash) }
        return .offered(work)
    }

    /// Whether `branch` is the default branch, or a branch whose upstream is
    /// the default branch. A worktree on one is a checkout someone keeps to
    /// work on that branch, not a task that ended, and its work always reads
    /// as in the default branch. A detached worktree is never one.
    ///
    /// Compared by name, so `main`, `origin/main` and a fork's `upstream/main`
    /// all count as the default branch `main`, whichever of them `defaultRef`
    /// names. The upstream is read in the worktree, where config of its own
    /// (`extensions.worktreeConfig`) can set it. When it can't be read, the
    /// branch counts as one and the worktree stays.
    static func checksOutDefaultBranch(
        _ branch: String?,
        in worktree: String,
        repository: Repository,
        deadline: Date = .distantFuture
    ) -> Bool {
        guard let branch else { return false }
        guard let defaultBranch = localName(ofDefaultRef: repository.defaultRef) else { return true }
        if branch == defaultBranch { return true }
        // The tracking ref, and the branch it fetches on the remote: a fetch
        // refspec can give the two different names.
        guard let result = git(worktree, [
            "for-each-ref", "--format=%(upstream)%0a%(upstream:remoteref)", "refs/heads/" + branch,
        ], deadline: deadline), result.succeeded,
              // A ref name need not be UTF-8. Then it can't be compared.
              let upstream = String(data: result.stdout, encoding: .utf8) else { return true }
        return upstream.split(whereSeparator: \.isNewline).contains {
            localName(ofDefaultRef: $0.trimmingCharacters(in: .whitespaces)) == defaultBranch
        }
    }

    /// The branch name a ref stands for: `main` for `refs/heads/main` and
    /// for `refs/remotes/origin/main`, `release/2` for `refs/remotes/origin/release/2`.
    /// Nil for any other ref.
    static func localName(ofDefaultRef ref: String) -> String? {
        if ref.hasPrefix("refs/heads/") { return String(ref.dropFirst("refs/heads/".count)) }
        guard ref.hasPrefix("refs/remotes/") else { return nil }
        let parts = ref.dropFirst("refs/remotes/".count).split(separator: "/", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : nil
    }

    /// The branch checked out in the worktree, as the listing names it:
    /// `.some(nil)` when detached or on a ref outside `refs/heads/`, nil when
    /// git can't say.
    static func currentBranch(of worktree: String, deadline: Date = .distantFuture) -> String?? {
        guard let result = git(worktree, ["symbolic-ref", "-q", "HEAD"], deadline: deadline), !result.timedOut else { return nil }
        switch result.status {
        case 0:
            let ref = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ref.isEmpty else { return nil }
            return .some(ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : nil)
        case 1:
            return .some(nil)
        default:
            return nil
        }
    }

    /// What git leaves in a worktree's own git dir while an operation is
    /// stopped half way. Its state would go to the Trash with the admin folder.
    static let operationMarkers = [
        "rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD",
        "sequencer", "BISECT_LOG", "BISECT_START",
    ]

    /// Whether a rebase, merge, cherry-pick, revert or bisect is under way in
    /// the worktree. True when its git dir can't be found.
    static func hasOperationInProgress(at worktree: URL) -> Bool {
        guard let gitDir = GitRepositoryFinder.gitDirectory(forRepository: worktree) else { return true }
        return operationMarkers.contains {
            var info = stat()
            return lstat(gitDir.appendingPathComponent($0).path, &info) == 0 || errno != ENOENT
        }
    }

    /// The lines of a `stash list --format=%gs`. A message need not be UTF-8,
    /// so a byte that isn't becomes a placeholder. Decoded as strict text, one
    /// such message would empty the whole list and hide every stash.
    static func stashSubjects(inListing data: Data) -> [String] {
        String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Stash entries are named "WIP on <branch>: …" or "On <branch>: …". One
    /// made on a detached HEAD says "(no branch)" and could be from any of
    /// them, so it keeps every detached worktree.
    static func hasNoStash(onBranch branch: String?, subjects: [String]) -> Bool {
        let name = branch ?? "(no branch)"
        return !subjects.contains { $0.hasPrefix("WIP on \(name):") || $0.hasPrefix("On \(name):") }
    }

    /// The time a command may take: `limit`, or less when `deadline` is
    /// nearer. Nil once the deadline has passed.
    static func timeLeft(before deadline: Date, atMost limit: TimeInterval) -> TimeInterval? {
        let remaining = deadline.timeIntervalSinceNow
        return remaining > 0 ? min(limit, remaining) : nil
    }

    static func isClean(_ worktree: String, deadline: Date = .distantFuture) -> Bool {
        cleanliness(worktree, deadline: deadline) == .clean
    }

    enum Cleanliness: Equatable {
        case clean
        /// Something is uncommitted or untracked, or git may skip an edit.
        case changed
    }

    /// Nil when git failed or ran out of time, so the row can say it couldn't
    /// tell rather than that something changed.
    ///
    /// A repository added inside this one without a `.gitmodules` file has
    /// config of its own, which `mayRunGit` never sees. `status` would start
    /// git in it to look for edits, and that git runs its filters.
    /// `--ignore-submodules=dirty` compares only the commit it is at. Such a
    /// worktree counts as changed all the same. In a new worktree the inner
    /// folder starts empty, and git never mentions what is put in it.
    ///
    /// `--work-tree`, because the worktree's own config can point git at another
    /// folder, which may well be clean. From one above the worktree, `ls-files`
    /// lists nothing at all.
    static func cleanliness(_ worktree: String, deadline: Date = .distantFuture) -> Cleanliness? {
        guard let result = git(
            worktree,
            ["--work-tree=" + worktree, "status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=dirty"],
            timeout: statusTimeout, deadline: deadline
        ), result.succeeded else { return nil }
        // Read as bytes, like the listing below: strict text decoding would
        // turn a listing with one path that isn't UTF-8 into nothing.
        guard result.stdout.isEmpty else { return .changed }
        // Status leaves out an edited file marked assume-unchanged or
        // skip-worktree (sparse checkout uses the second), so one such file
        // keeps the worktree. The index is only read, never changed.
        guard let flags = git(
            worktree,
            ["--work-tree=" + worktree, "ls-files", "-v", "--stage", "-z"],
            timeout: statusTimeout, deadline: deadline
        ), flags.succeeded else { return nil }
        return hasHiddenEdits(inFileList: flags.stdout) ? .changed : .clean
    }

    /// Whether a `git ls-files -v --stage -z` listing has something status may
    /// say nothing about: a file with a lowercase tag (assume-unchanged) or `S`
    /// (skip-worktree), or another repository's folder (mode 160000).
    /// Read as bytes: a path need not be UTF-8, and decoding the listing as
    /// text would turn it into nothing.
    static func hasHiddenEdits(inFileList data: Data) -> Bool {
        data.split(separator: 0).contains { record in
            guard let tag = record.first else { return false }
            return tag == UInt8(ascii: "S") || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(tag)
                || record.dropFirst(2).starts(with: gitlinkMode)
        }
    }

    /// A branch with an upstream that still exists must have every commit on
    /// it. An upstream that was deleted, as GitHub does after a merge, can't
    /// be compared, and then the default-branch check decides alone: removing
    /// a worktree never removes its branch or commits. `finish` passes the
    /// worktree as `repository`, since config of its own
    /// (`extensions.worktreeConfig`) can give the branch another upstream.
    static func hasNothingMissingFromUpstream(_ entry: Entry, repository: String, deadline: Date = .distantFuture) -> Bool {
        guard let branch = entry.branch else { return true }
        guard let result = git(repository, ["for-each-ref", "--format=%(upstream)", "refs/heads/" + branch], deadline: deadline),
              result.succeeded,
              // A name that isn't UTF-8 must not read as no upstream.
              let name = String(data: result.stdout, encoding: .utf8) else { return false }
        let upstream = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !upstream.isEmpty else { return true }
        // Only an upstream git says is gone passes here. One that can't be
        // read, or a timeout, keeps the worktree.
        guard let check = git(repository, ["show-ref", "--verify", "--quiet", upstream], deadline: deadline),
              !check.timedOut else { return false }
        switch check.status {
        case 0: break
        case 1: return refIsAbsent(upstream, in: repository, deadline: deadline)
        default: return false
        }
        guard text(repository, ["rev-parse", "--verify", "-q", upstream + "^{commit}"], deadline: deadline) != nil else { return false }
        return text(repository, ["rev-list", "--count", upstream + ".." + "refs/heads/" + branch], deadline: deadline) == "0"
    }

    /// `show-ref` says 1 for a ref that is broken as well as for one that is
    /// gone. Gone means no loose ref file, no line in `packed-refs`, and the
    /// repository doesn't keep its refs in a reftable, where this can't be
    /// read. Anything else keeps the worktree.
    static func refIsAbsent(_ ref: String, in repository: String, deadline: Date = .distantFuture) -> Bool {
        guard ref.hasPrefix("refs/"), !ref.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
              let commonDir = text(repository, ["rev-parse", "--path-format=absolute", "--git-common-dir"], deadline: deadline),
              commonDir.hasPrefix("/") else { return false }
        var info = stat()
        guard lstat(commonDir + "/reftable", &info) != 0, errno == ENOENT else { return false }
        guard lstat(commonDir + "/" + ref, &info) != 0, errno == ENOENT else { return false }
        if lstat(commonDir + "/packed-refs", &info) == 0 {
            guard let packed = try? String(contentsOfFile: commonDir + "/packed-refs", encoding: .utf8) else { return false }
            if packed.split(whereSeparator: \.isNewline).contains(where: { $0.hasSuffix(" " + ref) }) { return false }
        } else if errno != ENOENT {
            return false
        }
        return true
    }

    /// Per launch, by (repository, HEAD, default branch head, detached or
    /// not). Only the default-branch answer is kept: it can't change while
    /// neither commit does. A detached worktree must be in the history, so
    /// it never reuses a branch's squash answer. Status, stash and upstream
    /// are read every time. An answer cut short by a deadline is not kept.
    private static let finishCache = OSAllocatedUnfairLock<[String: Finish?]>(initialState: [:])

    static func workIsInDefaultBranch(
        head: String,
        branch: String?,
        repository: Repository,
        gitVersion: (Int, Int)?,
        deadline: Date = .distantFuture
    ) -> Finish? {
        let key = [
            repository.path, head, repository.defaultHead, String(supportsMergeTree(gitVersion)),
            branch == nil ? "detached" : "branch",
        ].joined(separator: "|")
        if let cached = finishCache.withLock({ $0[key] }) { return cached }
        var complete = true
        let answer = computeFinish(
            head: head, branch: branch, repository: repository, gitVersion: gitVersion,
            deadline: deadline, complete: &complete
        )
        // A command the deadline stopped reads as a failure, so nothing
        // learnt after the deadline is kept.
        if complete, Date() < deadline { finishCache.withLock { $0[key] = answer } }
        return answer
    }

    /// Sets `complete` to false when `deadline` stopped it before it knew.
    private static func computeFinish(
        head: String,
        branch: String?,
        repository: Repository,
        gitVersion: (Int, Int)?,
        deadline: Date,
        complete: inout Bool
    ) -> Finish? {
        let repo = repository.path
        // Only a conclusive answer may be kept. A command that failed or ran
        // out of time leaves the answer open, so the next scan asks again.
        func unknown() -> Finish? {
            complete = false
            return nil
        }
        // In the default branch's history: a fast-forward or a merge commit.
        guard let ancestry = git(repo, ["merge-base", "--is-ancestor", head, repository.defaultHead], deadline: deadline),
              !ancestry.timedOut else { return unknown() }
        switch ancestry.status {
        case 0: return .contained
        case 1: break
        default: return unknown()
        }
        // A detached HEAD must be in the history. A squash only has a branch to find.
        guard branch != nil, supportsMergeTree(gitVersion) else { return nil }
        guard let base = text(repo, ["merge-base", head, repository.defaultHead], deadline: deadline),
              isObjectName(base) else { return unknown() }

        // The files the branch changed. Its merge or squash commit changed
        // every one of them, so only commits that did are tried: one or two
        // merges per worktree instead of one per commit. A squash that lost
        // a change because the default branch already had it is missed, and
        // that worktree stays.
        guard let changed = git(repo, ["diff", "--name-only", "--no-renames", "-z", base, head], deadline: deadline),
              changed.succeeded else { return unknown() }
        let files = Set(changed.stdoutText.split(separator: "\0").map(String.init))
        guard !files.isEmpty, files.count <= maxFilesCompared else { return nil }
        guard let log = git(repo, [
            "log", "--first-parent", "-m", "--no-renames", "-z", "--name-only", "--format=%x01%H %T",
            "--max-count=\(maxCommitsSearched)", base + ".." + repository.defaultHead, "--",
        ] + files.sorted(), deadline: deadline), log.succeeded else { return unknown() }

        let candidates = squashCandidates(inLog: log.stdoutText, changing: files)
        guard !candidates.isEmpty else { return nil }

        // merge-tree opens a repository inside this one to compare its commits,
        // and an older git fetches one it lacks with that repository's config.
        // A worktree that holds one always stays, so there is nothing to learn.
        guard let holdsAnother = holdsGitlink(head, in: repo, deadline: deadline) else { return unknown() }
        guard !holdsAnother else { return nil }

        // merge-tree writes the trees it makes. They go to a folder of
        // Purge's own, read through to the repository's objects, so the scan
        // writes nothing into the repository.
        guard let objects = TemporaryObjectStore(repository: repo, deadline: deadline) else { return unknown() }
        defer { objects.remove() }
        for (commit, tree) in candidates {
            guard let result = git(repo, ["merge-tree", "--write-tree", "--no-messages", commit, head],
                                   environment: objects.environment, deadline: deadline),
                  !result.timedOut else { return unknown() }
            switch result.status {
            case 0:
                let merged = result.stdoutText.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                if merged == tree { return .mergedIn(commit: commit) }
            case 1:
                // It conflicts with this commit, so this commit isn't its squash.
                continue
            default:
                return unknown()
            }
        }
        return nil
    }

    /// The mode of an entry that is another repository's commit.
    private static let gitlinkMode = Data("160000 ".utf8)

    /// Whether the commit holds another repository. Nil when git can't say.
    static func holdsGitlink(_ commit: String, in repository: String, deadline: Date = .distantFuture) -> Bool? {
        guard let tree = git(repository, ["ls-tree", "-r", "-z", commit], deadline: deadline), tree.succeeded else { return nil }
        return tree.stdout.split(separator: 0).contains { $0.starts(with: gitlinkMode) }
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

    /// One entry for `GIT_ALTERNATE_OBJECT_DIRECTORIES`, which splits on
    /// colons: a path holding a colon, quote, backslash or newline is written
    /// C-quoted, as git reads it.
    static func alternate(_ path: String) -> String {
        guard path.contains(where: { $0 == ":" || $0 == "\"" || $0 == "\\" || $0.isNewline }) else { return path }
        var quoted = "\""
        for character in path {
            switch character {
            case "\"": quoted += "\\\""
            case "\\": quoted += "\\\\"
            case "\n": quoted += "\\n"
            default: quoted.append(character)
            }
        }
        return quoted + "\""
    }

    static func isObjectName(_ text: String) -> Bool {
        (text.count == 40 || text.count == 64) && text.allSatisfy(\.isHexDigit)
    }

    /// A throwaway object folder for `merge-tree`, with the repository's own
    /// objects readable through git's alternates.
    struct TemporaryObjectStore {
        let folder: URL
        let environment: [String: String]

        init?(repository: String, deadline: Date = .distantFuture) {
            guard let commonDir = GitWorktreeInspector.text(
                repository, ["rev-parse", "--path-format=absolute", "--git-common-dir"], deadline: deadline
            ),
                  commonDir.hasPrefix("/") else { return nil }
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("purge-merge-tree-\(UUID().uuidString)", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
            self.folder = folder
            var environment = GitWorktreeInspector.baseEnvironment()
            environment["GIT_OBJECT_DIRECTORY"] = folder.path
            environment["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = GitWorktreeInspector.alternate(commonDir + "/objects")
            self.environment = environment
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

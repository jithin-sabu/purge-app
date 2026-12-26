import Darwin
import Foundation
import os

/// Finished git worktrees, and the Xcode build folders built from them (#483).
///
/// People who do each task in its own worktree end up with dozens of them,
/// one per merged pull request, each with its build folders. #61 lists only
/// worktrees git has already let go of, and #480 only marks build folders
/// whose project is gone, so a worktree git still lists falls through both.
///
/// A worktree is offered when everything in it is already kept somewhere
/// else, which `GitWorktreeInspector` checks: its work is in the default
/// branch, by history or by a merge or squash commit, or (#530) on its
/// branch, which the move leaves alone; it holds nothing uncommitted or
/// untracked; no commit is missing from its upstream; no stash was made on
/// its branch; and it is not locked. A detached HEAD has no branch, so it
/// must be in the default branch. Nothing may be using it either: no process
/// works in it or has a file open there, Cursor doesn't have it open, and no
/// LaunchAgent starts a program from it. All of it is checked again right
/// before the move.
///
/// Every other linked worktree is kept: it is not shown (#556) and never
/// becomes a row Purge can clean. Each offered row's icon says what happened
/// to its pull request on GitHub (`GitHubPullRequests`), for display only.
///
/// Each worktree is a Check First row of its own, with the build folders
/// whose `WorkspacePath` is inside it. The move takes the worktree, then its
/// entry in the repository's `.git/worktrees`, to the Trash, so git forgets
/// it. Putting both back restores it. `git worktree prune` is never run: it
/// deletes the entry permanently, and it would forget every other missing
/// worktree of the repository too, such as one on a drive that is unplugged.
nonisolated enum FinishedWorktreeScanPolicy {
    static let explanationKey = "finished-git-worktree"

    /// One row per worktree, labelled with this prefix and its path.
    static let labelPrefix = "Finished Worktree "

    /// The repositories are found in the folders Dev Projects walks, this
    /// deep, like its project walk.
    static let walkDepth = 4

    /// How many worktrees are inspected at once.
    static let inspectionWidth = 8

    /// The Xcode build folder rows wait for the worktree checks, so they
    /// stop after this long. A worktree not reached by then isn't offered.
    static let inspectionBudget: TimeInterval = 30

    /// What a row shows, read at scan time.
    struct Facts: Equatable, Sendable {
        let name: String
        let branch: String?
        let defaultBranch: String
        /// Nil on a kept worktree whose checks stopped before git said.
        let work: GitWorktreeInspector.Work?
        /// The branch's latest pull request on GitHub, display only (#530).
        var pullRequest: GitHubPullRequests.PullRequest? = nil
        /// Whether GitHub was read for this repository, so no pull request
        /// means there is none rather than that nobody asked.
        var pullRequestsKnown = false

        init(
            name: String,
            branch: String?,
            defaultBranch: String,
            work: GitWorktreeInspector.Work?,
            pullRequest: GitHubPullRequests.PullRequest? = nil,
            pullRequestsKnown: Bool = false
        ) {
            self.name = name
            self.branch = branch
            self.defaultBranch = defaultBranch
            self.work = work
            self.pullRequest = pullRequest
            self.pullRequestsKnown = pullRequestsKnown
        }

        init(name: String, branch: String?, defaultBranch: String, finish: GitWorktreeInspector.Finish) {
            self.init(name: name, branch: branch, defaultBranch: defaultBranch, work: .merged(finish))
        }

        /// How its work got into the default branch, when git found it there.
        var finish: GitWorktreeInspector.Finish? {
            if case .merged(let finish) = work { return finish }
            return nil
        }
    }

    /// A worktree the scan offers.
    struct Found: Equatable, Sendable {
        let worktree: URL
        let facts: Facts
        /// Its repository's main checkout, which GitHub is asked about.
        let repository: String
    }

    /// A worktree the scan doesn't offer, with why it stays (#530). Not shown
    /// anywhere (#556): it is not a scan result and reaches no deletion gate.
    struct Kept: Equatable, Sendable {
        let worktree: URL
        let facts: Facts
        let reason: GitWorktreeInspector.KeptReason
    }

    /// What the card's icon and select controls go by (#530).
    enum PullRequestState: CaseIterable, Equatable, Sendable {
        case merged
        /// Git hasn't found its work in the default branch, and GitHub wasn't
        /// asked or couldn't say: Settings' switch is off, or `gh` failed.
        case notMerged
        case closed
        case noPullRequest
        case open
    }

    /// Without GitHub, only git's answer: merged or not. With it, an open
    /// pull request wins: the task is still going, even when its branch has
    /// nothing the default branch lacks. Then git's merge, then GitHub's
    /// state. Merged always comes from git (#530): a branch GitHub calls
    /// merged and git hasn't found in the default branch, such as one whose
    /// squash this Mac hasn't fetched, is not merged, and its row says
    /// GitHub merged it.
    static func state(of facts: Facts) -> PullRequestState {
        guard facts.pullRequestsKnown else { return facts.finish != nil ? .merged : .notMerged }
        if facts.pullRequest?.state == .open { return .open }
        if facts.finish != nil { return .merged }
        switch facts.pullRequest?.state {
        case .merged: return .notMerged
        case .closed: return .closed
        case .open: return .open
        case nil: return .noPullRequest
        }
    }

    // MARK: - Discovery

    /// Rows for the finished worktrees, each with the build folders built
    /// from it, and the build folders that belong to no finished worktree,
    /// which stay rows of their own. `found` is what `pullRequestFacts` asks
    /// GitHub about once the rows are sent.
    static func definitions(
        home: URL,
        access: ScanAccess,
        buildFolders: [URL],
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> (worktrees: [(label: String, paths: [URL])], otherBuildFolders: [URL], found: [Found]) {
        let found = worktrees(home: home, access: access, isCancelled: isCancelled).offered
        for item in found {
            record(item.facts, ofWorktree: item.worktree.path)
        }
        let (attached, rest) = attach(buildFolders, to: found.map(\.worktree))
        // A build folder on a worktree's row shows its name and when it was
        // built, which reading it as a row of its own records.
        for folder in attached.values.joined() {
            _ = XcodeBuildFolderScanPolicy.safetyInfo(forFolder: folder.path, home: home, access: access)
        }
        let rows = found.map { item -> (label: String, paths: [URL]) in
            (labelPrefix + item.worktree.path, [item.worktree] + (attached[item.worktree.path] ?? []))
        }
        return (rows, rest, found)
    }

    /// Every finished worktree inside home, in path order: the offered ones
    /// whose work git found in the default branch.
    static func finishedWorktrees(
        home: URL,
        access: ScanAccess,
        lister: @escaping OpenFileCheck.Lister = OpenFileCheck.liveListing,
        gitVersion: (Int, Int)? = GitWorktreeInspector.installedVersion,
        budget: TimeInterval = inspectionBudget,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> [Found] {
        worktrees(
            home: home, access: access, lister: lister, gitVersion: gitVersion, budget: budget, isCancelled: isCancelled
        ).offered.filter { $0.facts.finish != nil }
    }

    /// Reads one repository's pull requests by branch, or nil.
    typealias PullRequestLookup = @Sendable (_ repository: String, _ deadline: Date) -> GitHubPullRequests.Listing?

    /// How many repositories ask GitHub at once.
    static let pullRequestWidth = 4

    /// How long the GitHub lookups may take in all, after git's checks.
    static let pullRequestBudget = GitHubPullRequests.timeout

    /// Every linked worktree inside home, in path order: the ones that may
    /// go (#530: merged or not, since a branch keeps its commits), and the
    /// ones that stay, with why. Nothing is offered when the processes or the
    /// open files can't be read: an empty answer is not proof that nothing
    /// is using one. What may go is git's answer alone, so GitHub is not asked
    /// here.
    static func worktrees(
        home: URL,
        access: ScanAccess,
        repositoryFacts: (String, Date) -> GitWorktreeInspector.Repository? = { GitWorktreeInspector.repository(at: $0, deadline: $1) },
        lister: @escaping OpenFileCheck.Lister = OpenFileCheck.liveListing,
        gitVersion: (Int, Int)? = GitWorktreeInspector.installedVersion,
        budget: TimeInterval = inspectionBudget,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> (offered: [Found], kept: [Kept]) {
        guard DeveloperDirectory.exists else { return ([], []) }
        let deadline = Date().addingTimeInterval(budget)
        let homePath = home.standardizedFileURL.path
        let repositories = repositories(home: home, access: access, deadline: deadline)
        guard !repositories.isEmpty else { return ([], []) }

        let networkMounts = AppFolders.nonLocalMountPaths()
        // Each repository's facts once, then every linked worktree of each.
        let pairs: [(GitWorktreeInspector.Repository, GitWorktreeInspector.Entry)] = repositories.flatMap { path in autoreleasepool {
            guard !isCancelled(), mayHaveLinkedWorktrees(path, networkMounts: networkMounts),
                  let repository = repositoryFacts(path, deadline),
                  let entries = GitWorktreeInspector.worktrees(ofRepository: path, gitVersion: gitVersion, deadline: deadline) else {
                return [(GitWorktreeInspector.Repository, GitWorktreeInspector.Entry)]()
            }
            // The first entry is the main checkout, never offered. Two entries
            // for one folder can't both be right, so neither is.
            let shared = sharedFolders(entries)
            return entries.dropFirst().filter { entry in
                XcodeBuildFolderScanPolicy.FolderIdentity(entry.path).map { !shared.contains($0) } ?? false
            }.map { respelled($0, home: homePath) }.filter {
                isCandidateLocation($0.path, home: homePath, access: access)
            }.map { (repository, $0) }
        } }
        guard !pairs.isEmpty else { return ([], []) }

        let live = AgentWorktreeScanPolicy.LiveContext.current(home: home)
        guard live.processWorkingDirectories != nil else { return ([], []) }

        enum Outcome {
            case offered(Found)
            case kept(Kept)
        }

        // Each git command leaves its pipe handles to the autorelease pool,
        // which these worker threads never drain on their own. Without a pool
        // per worktree the handles pile up, several hundred in one scan, and
        // past a point every command stalls until its timeout.
        let outcomes = ConcurrentMap.values(pairs, width: inspectionWidth) { pair -> Outcome? in autoreleasepool {
            let (repository, entry) = pair
            let url = URL(fileURLWithPath: entry.path, isDirectory: true)
            guard !isCancelled(), GitWorktreeRegistration.state(of: url) == .registered else { return nil }
            func facts(_ work: GitWorktreeInspector.Work?) -> Facts {
                Facts(name: url.lastPathComponent, branch: entry.branch, defaultBranch: repository.defaultName, work: work)
            }
            func kept(_ reason: GitWorktreeInspector.KeptReason, _ work: GitWorktreeInspector.Work? = nil) -> Outcome {
                .kept(Kept(worktree: url, facts: facts(work), reason: reason))
            }
            // A cancelled scan stops starting new worktrees; the git commands
            // already running end at the deadline.
            guard Date() < deadline else { return kept(.unknown) }
            if AgentWorktreeScanPolicy.isLive(url, live: live) { return kept(.inUse) }
            guard let verdict = GitWorktreeInspector.verdict(of: entry, in: repository, gitVersion: gitVersion, deadline: deadline)
            else { return nil }
            switch verdict {
            case .kept(let reason):
                return kept(reason)
            case .offered(let work):
                switch holdsAnotherRepository(entry.path, deadline: deadline) {
                case false?: break
                case true?: return kept(.holdsAnotherRepository, work)
                case nil: return kept(.unknown, work)
                }
                guard Date() < deadline else { return kept(.unknown, work) }
                return .offered(Found(worktree: url, facts: facts(work), repository: repository.path))
            }
        } }.compactMap { $0 }
        guard !isCancelled() else { return ([], []) }

        var offered: [Found] = []
        var kept: [Kept] = []
        for outcome in outcomes {
            switch outcome {
            case .offered(let found): offered.append(found)
            case .kept(let item): kept.append(item)
            }
        }

        // One `lsof` listing for all of them. When it can't be read none is
        // offered, and each says it couldn't be checked.
        if !offered.isEmpty {
            guard let listing = ignoringGitFileWatchers(lister)() else {
                kept += offered.map { Kept(worktree: $0.worktree, facts: $0.facts, reason: .unknown) }
                return ([], sortedUnique(kept))
            }
            var worktreeBySpelling: [String: String] = [:]
            for item in offered {
                for spelling in OpenFileCheck.spellings(of: item.worktree) { worktreeBySpelling[spelling] = item.worktree.path }
            }
            var inUse = XcodeBuildFolderScanPolicy.foldersNamed(in: listing, folderBySpelling: worktreeBySpelling)
            for program in XcodeBuildFolderScanPolicy.launchAgentPrograms(home: home) {
                inUse.formUnion(XcodeBuildFolderScanPolicy.foldersHolding(program, folderBySpelling: worktreeBySpelling))
            }
            kept += offered.filter { inUse.contains($0.worktree.path) }.map {
                Kept(worktree: $0.worktree, facts: $0.facts, reason: .inUse)
            }
            offered.removeAll { inUse.contains($0.worktree.path) }
        }
        var seen: Set<String> = []
        let unique = offered
            .filter { seen.insert($0.worktree.path).inserted }
            .sorted { $0.worktree.path < $1.worktree.path }
        return (unique, sortedUnique(kept.filter { !seen.contains($0.worktree.path) }))
    }

    private static func sortedUnique(_ kept: [Kept]) -> [Kept] {
        var seen: Set<String> = []
        return kept.filter { seen.insert($0.worktree.path).inserted }.sorted { $0.worktree.path < $1.worktree.path }
    }

    /// The facts of `found` with their pull requests, by worktree path. A
    /// worktree GitHub gave no answer for is left out. Only repositories with
    /// a worktree that can go are named to GitHub: nothing shows the kept
    /// ones (#556). Blocks until every lookup is done or out of time.
    static func pullRequestFacts(of found: [Found], lookup: PullRequestLookup) -> [String: Facts] {
        let byRepository = Dictionary(grouping: found, by: \.repository)
        let repositories = byRepository.keys.sorted()
        let deadline = Date().addingTimeInterval(pullRequestBudget)
        // Threads of their own: these wait for the network while the rest of
        // the scan runs, and must not hold the threads its walks share.
        let listings = ConcurrentMap.values(repositories, width: pullRequestWidth, outer: true) { path in autoreleasepool {
            lookup(path, deadline)
        } }
        var filled: [String: Facts] = [:]
        for (path, listing) in zip(repositories, listings) {
            guard let listing else { continue }
            for item in byRepository[path] ?? [] {
                var facts = item.facts
                facts.pullRequest = facts.branch.flatMap { listing.byBranch[$0] }
                // A listing cut off at its limit can't show that a branch has
                // no pull request, only which ones it found.
                facts.pullRequestsKnown = facts.pullRequest != nil || listing.isComplete
                filled[item.worktree.path] = facts
            }
        }
        return filled
    }

    /// The same, off the caller's thread. Cancelling the task, or turning
    /// Settings' switch off, stops the lookups that haven't started.
    static func pullRequestFacts(
        of found: [Found],
        stillEnabled: @escaping @Sendable () -> Bool = { GitHubPullRequests.isEnabled() }
    ) async -> [String: Facts] {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let lookup = GitHubPullRequests.lookup(enabled: true, stillEnabled: { !cancelled.withLock { $0 } && stillEnabled() })
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue(label: "purge.pull-requests", qos: .userInitiated).async {
                    continuation.resume(returning: pullRequestFacts(of: found, lookup: lookup))
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// The folders more than one of a repository's entries name.
    static func sharedFolders(_ entries: [GitWorktreeInspector.Entry]) -> Set<XcodeBuildFolderScanPolicy.FolderIdentity> {
        var seen: Set<XcodeBuildFolderScanPolicy.FolderIdentity> = []
        var shared: Set<XcodeBuildFolderScanPolicy.FolderIdentity> = []
        for entry in entries {
            guard let identity = XcodeBuildFolderScanPolicy.FolderIdentity(entry.path) else { continue }
            if !seen.insert(identity).inserted { shared.insert(identity) }
        }
        return shared
    }

    /// Whether a `.git` file or folder sits anywhere below the worktree's
    /// own, ignored folders included. Status never looks inside another
    /// repository or an ignored folder, so another worktree or a clone there
    /// would go to the Trash with this one unchecked. Links are not followed.
    /// Nil when part of it can't be read or the walk runs past `deadline`,
    /// and then the worktree stays.
    static func holdsAnotherRepository(_ worktree: String, deadline: Date = .distantFuture) -> Bool? {
        guard let root = strdup(worktree) else { return nil }
        defer { free(root) }
        var roots: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let stream = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT, nil) else { return nil }
        defer { fts_close(stream) }
        var visited = 0
        while let entry = fts_read(stream) {
            switch Int32(entry.pointee.fts_info) {
            case FTS_DNR, FTS_ERR, FTS_NS:
                return nil
            case FTS_DC:
                // A folder loop needs a link, and no link is followed.
                return nil
            default:
                break
            }
            // Level 1 `.git` is the worktree's own file.
            if entry.pointee.fts_level >= 2, entry.pointee.fts_namelen == 4,
               String(cString: entry.pointee.fts_path).hasSuffix("/.git") {
                return true
            }
            visited += 1
            if visited % 1024 == 0, Date() >= deadline { return nil }
        }
        return errno == 0 ? false : nil
    }

    /// Git lists each worktree by its real path. One inside home is spelled
    /// from home's own path, as the rest of the scan spells it, in case the
    /// two differ, such as `/private/var` and `/var`.
    static func respelled(_ entry: GitWorktreeInspector.Entry, home: String) -> GitWorktreeInspector.Entry {
        guard !PathContainment.isSameOrInside(entry.path, home),
              let realHome = XcodeBuildFolderScanPolicy.realPath(home), realHome != home,
              PathContainment.isSameOrInside(entry.path, realHome) else { return entry }
        return GitWorktreeInspector.Entry(
            path: home + String(entry.path.dropFirst(realHome.count)),
            head: entry.head,
            branch: entry.branch,
            isBare: entry.isBare,
            isLocked: entry.isLocked,
            isPrunable: entry.isPrunable
        )
    }

    // MARK: - Git's own file watcher

    /// Git's file watcher, `git fsmonitor--daemon`, runs for each worktree
    /// where `core.fsmonitor` is on and holds the worktree's folder open
    /// while it waits for changes. It is not work in progress: it stops by
    /// itself once its worktree is moved. So the open-files check leaves it
    /// out, and nothing else. When the processes can't be listed it counts
    /// like any other process.
    static func ignoringGitFileWatchers(
        _ lister: @escaping OpenFileCheck.Lister,
        watchers: @escaping @Sendable () -> Set<String>? = gitFileWatcherPIDs
    ) -> OpenFileCheck.Lister {
        {
            guard let listing = lister() else { return nil }
            guard let pids = watchers(), !pids.isEmpty else { return listing }
            return withoutProcesses(pids, in: listing)
        }
    }

    /// Whether no process but git's own file watcher works in the worktree or
    /// has a file open there, from one `lsof` listing. `ps` runs only when
    /// that listing names the worktree at all: leaving processes out can only
    /// free a worktree, never make it busy (#498). When the listing can't be
    /// read the worktree stays.
    static func isFreeOfOtherProcesses(
        _ worktree: URL,
        lister: @escaping OpenFileCheck.Lister,
        watchers: @escaping @Sendable () -> Set<String>? = gitFileWatcherPIDs
    ) -> Bool {
        guard let listing = lister() else { return false }
        let readOnce: OpenFileCheck.Lister = { listing }
        switch OpenFileCheck.check(folders: [worktree], lister: readOnce) {
        case .free:
            return true
        case .unavailable:
            return false
        case .inUse:
            return OpenFileCheck.check(
                folders: [worktree],
                lister: ignoringGitFileWatchers(readOnce, watchers: watchers)
            ) == .free
        }
    }

    /// An `lsof -F` listing without the blocks of the processes in `pids`.
    static func withoutProcesses(_ pids: Set<String>, in listing: String) -> String {
        var skipping = false
        var kept: [Substring] = []
        for line in listing.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.first == "p" { skipping = pids.contains(String(line.dropFirst())) }
            if !skipping { kept.append(line) }
        }
        return kept.joined(separator: "\n")
    }

    /// The process ids of the user's `git fsmonitor--daemon` processes, from
    /// `ps`. Nil when `ps` can't be read.
    static let gitFileWatcherPIDs: @Sendable () -> Set<String>? = {
        guard let output = ProcessRunner.run(
            executablePath: "/bin/ps",
            arguments: ["-x", "-o", "pid=,args=", "-U", String(getuid())],
            timeout: 10
        ), output.succeeded else { return nil }
        return gitFileWatchers(inProcessList: output.stdoutText)
    }

    /// The lines of `ps -o pid=,args=` whose program is git and whose first
    /// argument is `fsmonitor--daemon`.
    static func gitFileWatchers(inProcessList text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let words = line.split(separator: " ", omittingEmptySubsequences: true)
            guard words.count >= 3, Int(words[0]) != nil,
                  (words[1] as NSString).lastPathComponent == "git",
                  words[2] == "fsmonitor--daemon" else { return nil }
            return String(words[0])
        })
    }

    /// The main checkouts of the repositories in the folders Dev Projects
    /// walks, each once. A folder holding `.git` stops the walk. A linked
    /// worktree found there leads to its main checkout, wherever that is.
    static func repositories(home: URL, access: ScanAccess, deadline: Date = .distantFuture) -> [String] {
        let roots = XcodeBuildFolderScanPolicy.searchRoots(home: home)
        let found = XcodeBuildFolderScanPolicy.walk(roots, home: home, access: access, depth: walkDepth, deadline: deadline) {
            hasGitEntry($0)
        }
        var seen: Set<XcodeBuildFolderScanPolicy.FolderIdentity> = []
        return found.compactMap { mainRepository(of: $0.path, access: access, home: home) }.filter { path in
            // Git reads the repository's own folder, so it must be one a
            // limited scan may read without a prompt.
            guard ProtectedLocations.isReadable(URL(fileURLWithPath: path, isDirectory: true), access: access, home: home),
                  let identity = XcodeBuildFolderScanPolicy.FolderIdentity(path) else { return false }
            return seen.insert(identity).inserted
        }
    }

    /// Whether git may list a linked worktree in `repository`. False only when
    /// it can't, so the scan skips git's five runs in a repository with none.
    ///
    /// Git keeps an entry for every linked worktree, a moved, missing or
    /// locked one too, in the common git dir's `worktrees` folder, and lists
    /// no other (gitrepository-layout(5), `get_worktrees` in Git's
    /// worktree.c). So there is none when `.git` is a whole repository of its
    /// own and that folder is missing or empty. Everything else goes to git:
    /// - a `.git` that is a file or a link, or whose `commondir` file names
    ///   another git dir;
    /// - a `.git` git may not accept (`is_git_directory` in setup.c). It then
    ///   uses the repository around this one, which can have worktrees;
    /// - a `worktrees` that is a link, not a folder, or can't be read;
    /// - a repository on a network drive, or with one inside its `.git`. Git
    ///   has a timeout there, and a read from here has none.
    static func mayHaveLinkedWorktrees(_ repository: String, networkMounts: Set<String>) -> Bool {
        let gitFolder = repository + "/.git"
        guard !networkMounts.contains(where: {
            PathContainment.isSameOrInside(repository, $0) || PathContainment.isSameOrInside($0, gitFolder)
        }), XcodeBuildFolderScanPolicy.isRealFolder(gitFolder) else { return true }
        var info = stat()
        guard lstat(gitFolder + "/commondir", &info) != 0, errno == ENOENT else { return true }
        for name in ["/objects", "/refs"] {
            guard XcodeBuildFolderScanPolicy.isRealFolder(gitFolder + name), access(gitFolder + name, X_OK) == 0 else { return true }
        }
        guard XcodeBuildFolderScanPolicy.isRegularFile(gitFolder + "/HEAD"),
              let head = try? String(contentsOfFile: gitFolder + "/HEAD", encoding: .utf8),
              // The first line as it stands: git takes no newline before a commit.
              head.hasPrefix("ref: refs/") || GitWorktreeInspector.isObjectName(String(head.prefix { !$0.isNewline }))
        else { return true }

        let folder = open(gitFolder + "/worktrees", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return errno != ENOENT }
        guard let stream = fdopendir(folder) else {
            close(folder)
            return true
        }
        defer { closedir(stream) }
        while true {
            // `readdir` returns nil for the end and for an error alike.
            errno = 0
            guard let entry = readdir(stream) else { return errno != 0 }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            if name != ".", name != ".." { return true }
        }
    }

    static func hasGitEntry(_ folder: String) -> Bool {
        var info = stat()
        return lstat(folder + "/.git", &info) == 0
            && ((info.st_mode & S_IFMT) == S_IFDIR || (info.st_mode & S_IFMT) == S_IFREG)
    }

    /// The main checkout of the repository `folder` belongs to: itself when
    /// its `.git` is a folder, or for a linked worktree the folder holding
    /// the common git dir its admin folder's `commondir` names. Nil for a
    /// submodule, a bare repository, or anything else.
    /// The admin folder can be anywhere, so a limited scan reads its
    /// `commondir` only where it may read without a prompt.
    static func mainRepository(
        of folder: String,
        access: ScanAccess = .full,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let dotGit = folder + "/.git"
        if XcodeBuildFolderScanPolicy.isRealFolder(dotGit) { return folder }
        guard XcodeBuildFolderScanPolicy.isRegularFile(dotGit),
              let admin = GitRepositoryFinder.gitDirectory(forRepository: URL(fileURLWithPath: folder, isDirectory: true)),
              ProtectedLocations.isReadable(admin, access: access, home: home),
              let commonDir = commonDirectory(ofAdminFolder: admin.path) else { return nil }
        return (commonDir as NSString).deletingLastPathComponent
    }

    /// The common git dir a linked worktree's admin folder names, when it is
    /// a real folder called `.git`.
    static func commonDirectory(ofAdminFolder admin: String) -> String? {
        guard let text = try? String(contentsOfFile: admin + "/commondir", encoding: .utf8) else { return nil }
        let recorded = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recorded.isEmpty else { return nil }
        let path = ((recorded.hasPrefix("/") ? recorded : admin + "/" + recorded) as NSString).standardizingPath
        guard (path as NSString).lastPathComponent == ".git", XcodeBuildFolderScanPolicy.isRealFolder(path) else { return nil }
        return path
    }

    /// Where a worktree may be offered from: inside home and outside
    /// `~/Library`, no link on the way, on a local disk, not in iCloud or a
    /// folder another sync service keeps, readable in this scan, and not
    /// excluded from scans.
    static func isCandidateLocation(
        _ path: String,
        home: String,
        access: ScanAccess,
        nonLocalMounts: Set<String>? = nil
    ) -> Bool {
        guard path.hasPrefix("/"), XcodeBuildFolderScanPolicy.isAllowedLocation(path, home: home),
              XcodeBuildFolderScanPolicy.isRealFolder(path) else { return false }
        guard let realHome = XcodeBuildFolderScanPolicy.realPath(home),
              let real = XcodeBuildFolderScanPolicy.realPath(path),
              real == realHome + String(path.dropFirst(home.count)) else { return false }
        let mounts = nonLocalMounts ?? AppFolders.nonLocalMountPaths()
        guard !mounts.contains(where: { PathContainment.isSameOrInside(path, $0) }) else { return false }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard ProtectedLocations.isReadable(url, access: access) else { return false }
        guard !ExcludedPathsStore.isExcluded(url) else { return false }
        return !isSynced(path, home: home)
    }

    /// Whether the folder, or one between it and home, is in iCloud (Desktop
    /// & Documents included) or is kept by another sync service. Trashing a
    /// synced checkout takes it off every device.
    static func isSynced(_ path: String, home: String) -> Bool {
        var folder = home
        for name in path.dropFirst(home.count).split(separator: "/") {
            folder += "/" + name
            let url = URL(fileURLWithPath: folder, isDirectory: true)
            if ScanFolders.isOffLimits(url) { return true }
            if (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true { return true }
        }
        return false
    }

    /// Splits build folders between the finished worktrees they were built
    /// from (their `WorkspacePath` is inside one) and the rest. A build folder
    /// inside a worktree is dropped: moving the worktree takes it.
    static func attach(_ buildFolders: [URL], to worktrees: [URL]) -> (byWorktree: [String: [URL]], rest: [URL]) {
        // Each worktree by its path and its real path, since Xcode writes the
        // path it was given and git the one it resolved.
        var spellings: [(spelling: String, worktree: String)] = []
        for worktree in worktrees {
            let path = worktree.path
            spellings.append((path, path))
            if let real = XcodeBuildFolderScanPolicy.realPath(path), real != path { spellings.append((real, path)) }
        }
        func owner(of path: String) -> String? {
            spellings.first { PathContainment.isSameOrInside(path, $0.spelling) }?.worktree
        }
        var byWorktree: [String: [URL]] = [:]
        var rest: [URL] = []
        for folder in buildFolders {
            if owner(of: folder.path) != nil { continue }
            if let mark = XcodeBuildFolderScanPolicy.readInfoPlist(at: folder.path + "/info.plist"),
               let worktree = owner(of: (mark.workspacePath as NSString).standardizingPath) {
                byWorktree[worktree, default: []].append(folder)
            } else {
                rest.append(folder)
            }
        }
        return (byWorktree, rest)
    }

    // MARK: - Rows

    /// The worktree a row's label names, or nil for any other row.
    static func worktreePath(inLabel label: String) -> String? {
        guard label.hasPrefix(labelPrefix) else { return nil }
        let path = String(label.dropFirst(labelPrefix.count))
        return path.hasPrefix("/") ? path : nil
    }

    private static let facts = OSAllocatedUnfairLock<[String: Facts]>(initialState: [:])

    /// Read by the view on every render, so it never touches the disk.
    static func facts(ofWorktree path: String) -> Facts? {
        facts.withLock { $0[path] }
    }

    static func record(_ facts: Facts, ofWorktree path: String) {
        self.facts.withLock { $0[path] = facts }
    }

    /// "Branch feature-x · merged into main in abc1234", "Branch feature-x ·
    /// pull request #12 open", or for a detached worktree "Detached · already
    /// in main".
    static func detail(of facts: Facts) -> String {
        let branch = facts.branch.map { String(localized: "Branch \($0)") } ?? String(localized: "Detached")
        return branch + " · " + outcome(of: facts, short: false)
    }

    /// What happened to the worktree's work, for its row and its review.
    /// `short` leaves out the default branch's name where the card says it.
    static func outcome(of facts: Facts, short: Bool) -> String {
        let pullRequest = facts.pullRequest
        let finish: String?
        switch facts.finish {
        case .contained?:
            finish = String(localized: "already in \(facts.defaultBranch)")
        case .mergedIn(let commit)?:
            let commit = String(commit.prefix(7))
            finish = short
                ? String(localized: "merged in \(commit)")
                : String(localized: "merged into \(facts.defaultBranch) in \(commit)")
        case nil:
            finish = nil
        }
        switch state(of: facts) {
        case .open:
            let number = pullRequest?.number ?? 0
            return String(localized: "pull request #\(number) open")
        case .merged:
            // Merged only ever comes from git, so `finish` is there.
            let finish = finish ?? String(localized: "already in \(facts.defaultBranch)")
            return pullRequest.map { String(localized: "#\($0.number) \(finish)") } ?? finish
        case .closed:
            let number = pullRequest?.number ?? 0
            return String(localized: "pull request #\(number) closed without merging")
        case .notMerged:
            if let pullRequest, pullRequest.state == .merged {
                return String(
                    localized: "pull request #\(pullRequest.number) merged on GitHub, not yet in \(facts.defaultBranch) here"
                )
            }
            return String(localized: "not in \(facts.defaultBranch), its branch stays")
        case .noPullRequest:
            return String(localized: "no pull request")
        }
    }

    static func safetyInfo(forWorktree path: String) -> SafetyInfo {
        let base = SafetyInfo.fromExplanationDatabase(key: explanationKey, friendlyFallback: labelPrefix + path)
        let name = URL(fileURLWithPath: path).lastPathComponent
        let explanation = facts(ofWorktree: path).map { detail(of: $0) + ". " + base.explanation } ?? base.explanation
        return SafetyInfo(
            level: .medium,
            headline: String(localized: "Git Worktree \(name)"),
            explanation: explanation,
            recoverySteps: base.recoverySteps,
            reinstallCommand: nil
        )
    }

    // MARK: - Where a worktree may be

    /// `evaluate`'s rule: a linked worktree git lists, inside home and
    /// outside `~/Library`, with no link on the way. Shape only, like the
    /// other worktree rules: whether it is finished and unused is checked
    /// when the list is built and again right before the move.
    static func isWhitelistedPath(_ path: String, home: String) -> Bool {
        guard XcodeBuildFolderScanPolicy.isAllowedLocation(path, home: home),
              XcodeBuildFolderScanPolicy.isRegularFile(path + "/.git") else { return false }
        guard let realHome = XcodeBuildFolderScanPolicy.realPath(home),
              let real = XcodeBuildFolderScanPolicy.realPath(path),
              real == realHome + String(path.dropFirst(home.count)),
              XcodeBuildFolderScanPolicy.isAllowedLocation(real, home: realHome) else { return false }
        guard !DeletionSafetyPolicy.neverDeletePrefixes(home: realHome).contains(where: { PathContainment.isSameOrInside(real, $0) }),
              !DeletionSafetyPolicy.neverDeleteExactPaths(home: realHome).contains(real) else { return false }
        return GitWorktreeRegistration.state(of: URL(fileURLWithPath: path, isDirectory: true)) == .registered
    }

    /// Whether `url` is a linked worktree git still lists.
    static func isRegisteredWorktree(_ url: URL) -> Bool {
        XcodeBuildFolderScanPolicy.isRegularFile(url.standardizedFileURL.path + "/.git")
            && GitWorktreeRegistration.state(of: url.standardizedFileURL) == .registered
    }

    // MARK: - Right before the move

    /// `FileDeleter`'s last check. Any path that is not a linked worktree
    /// git lists passes untouched. One that is passes only while everything
    /// the scan checked still holds, read again from disk and from git, and
    /// its entry in `.git/worktrees` is still its own. When the processes or
    /// the open files can't be read it stays.
    static func passesImmediateTrashBoundary(
        _ url: URL,
        home: String,
        lister: @escaping OpenFileCheck.Lister = OpenFileCheck.liveListing,
        gitVersion: (Int, Int)? = GitWorktreeInspector.installedVersion
    ) -> Bool {
        let worktree = url.standardizedFileURL
        guard isRegisteredWorktree(worktree) else { return true }
        let path = worktree.path
        guard isWhitelistedPath(path, home: home), isCandidateLocation(path, home: home, access: .full),
              adminFolder(ofWorktree: worktree) != nil,
              let repositoryPath = mainRepository(of: path),
              let repository = GitWorktreeInspector.repository(at: repositoryPath),
              let entries = GitWorktreeInspector.worktrees(ofRepository: repositoryPath, gitVersion: gitVersion),
              let identity = XcodeBuildFolderScanPolicy.FolderIdentity(path)
        else { return false }
        // Exactly one linked entry names this folder.
        let matches = entries.filter { XcodeBuildFolderScanPolicy.FolderIdentity($0.path) == identity }
        guard matches.count == 1, let entry = matches.first, entry.path != entries.first?.path,
              holdsAnotherRepository(path) == false else { return false }

        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        let live = AgentWorktreeScanPolicy.LiveContext.current(home: homeURL)
        guard live.processWorkingDirectories != nil, !AgentWorktreeScanPolicy.isLive(worktree, live: live),
              isFreeOfOtherProcesses(worktree, lister: lister),
              !XcodeBuildFolderScanPolicy.launchAgentStartsProgram(from: worktree, home: homeURL) else { return false }
        // Git's checks come last, status last of all, so the clean answer is
        // the newest thing read before the move. Merged or not (#530): a
        // worktree on a branch leaves its commits on the branch.
        guard case .offered = GitWorktreeInspector.verdict(of: entry, in: repository, gitVersion: gitVersion) else { return false }
        return true
    }

    /// A worktree's entry in its repository's `.git/worktrees`, the path
    /// that entry names as the worktree's `.git`, and which folder it was.
    struct AdminFolder: Equatable, Sendable {
        let folder: URL
        let recordedGitFile: String
        let identity: FileIdentity
    }

    /// Read right before the worktree moves, while its `.git` file is still
    /// there: the admin folder must be a real folder directly in the common
    /// git dir's `worktrees`, with no link anywhere on its path, hold no git
    /// lock, and name this worktree's `.git` as its own.
    static func adminFolder(ofWorktree worktree: URL) -> AdminFolder? {
        let path = worktree.standardizedFileURL.path
        guard let admin = GitRepositoryFinder.gitDirectory(forRepository: URL(fileURLWithPath: path, isDirectory: true)) else { return nil }
        let adminPath = (admin.path as NSString).standardizingPath
        guard XcodeBuildFolderScanPolicy.isRealFolder(adminPath),
              XcodeBuildFolderScanPolicy.realPath(adminPath) == adminPath,
              let identity = FileIdentity(path: adminPath),
              let commonDir = commonDirectory(ofAdminFolder: adminPath),
              (adminPath as NSString).deletingLastPathComponent == commonDir + "/worktrees",
              !hasLock(adminPath),
              let recorded = recordedGitFile(ofAdminFolder: adminPath),
              let ours = FileIdentity(path: path + "/.git"),
              FileIdentity(path: recorded) == ours else { return nil }
        return AdminFolder(folder: URL(fileURLWithPath: adminPath, isDirectory: true), recordedGitFile: recorded, identity: identity)
    }

    /// Read again once the worktree is in the Trash: the admin folder is
    /// the same folder, still with no link on its path and no lock, still
    /// names the same `.git`, and nothing is at that path now. Only then may
    /// it follow the worktree.
    static func adminFolderStillFollows(_ admin: AdminFolder) -> Bool {
        let path = admin.folder.path
        guard XcodeBuildFolderScanPolicy.isRealFolder(path),
              XcodeBuildFolderScanPolicy.realPath(path) == path,
              FileIdentity(path: path) == admin.identity,
              !hasLock(path),
              recordedGitFile(ofAdminFolder: path) == admin.recordedGitFile else { return false }
        var info = stat()
        return lstat(admin.recordedGitFile, &info) != 0 && errno == ENOENT
    }

    /// The admin folder's `gitdir` file, made absolute. Relative since Git
    /// 2.48, relative to the admin folder.
    static func recordedGitFile(ofAdminFolder admin: String) -> String? {
        guard let text = try? String(contentsOfFile: admin + "/gitdir", encoding: .utf8) else { return nil }
        let recorded = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recorded.isEmpty else { return nil }
        return ((recorded.hasPrefix("/") ? recorded : admin + "/" + recorded) as NSString).standardizingPath
    }

    private static func hasLock(_ admin: String) -> Bool {
        ["index.lock", "HEAD.lock", "locked"].contains { FileManager.default.fileExists(atPath: admin + "/" + $0) }
    }
}

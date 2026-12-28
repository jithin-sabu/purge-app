import Foundation
import Testing
@testable import Purge

/// Real repositories, real `git worktree add`, and the real merge strategies,
/// so the checks read what git writes (#483).
@Suite("A worktree is offered only when everything in it is already in the default branch")
struct FinishedWorktreeInspectorTests {
    private typealias Inspector = GitWorktreeInspector

    private func finish(
        _ fixture: TemporaryGitRepository,
        _ worktree: URL,
        gitVersion: (Int, Int)? = Inspector.installedVersion,
        deadline: Date = .distantFuture
    ) throws -> Inspector.Finish? {
        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        let entries = try #require(Inspector.worktrees(ofRepository: fixture.repo.path))
        let identity = try #require(FileIdentity(path: worktree.path))
        let entry = try #require(entries.first { FileIdentity(path: $0.path) == identity })
        return Inspector.finish(of: entry, in: repository, gitVersion: gitVersion, deadline: deadline)
    }

    @Test func aFastForwardedBranchIsFinished() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.git("merge", "-q", "--ff-only", "feature")

        #expect(try finish(fixture, worktree) == .contained)
    }

    @Test(.enabled(if: GitWorktreeInspector.supportsMergeTree(GitWorktreeInspector.installedVersion)))
    func aSquashMergedBranchIsFinished() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.commit("new.txt", "added\n", in: worktree)
        try fixture.squashMerge("feature")
        let squash = try fixture.git("rev-parse", "HEAD")

        #expect(try finish(fixture, worktree) == .mergedIn(commit: squash))
    }

    /// Comparing with the default branch's tip alone conflicts once the
    /// default branch changed the same lines later. The walk finds the squash.
    @Test(.enabled(if: GitWorktreeInspector.supportsMergeTree(GitWorktreeInspector.installedVersion)))
    func aSquashFoundBehindLaterChangesToTheSameLines() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.squashMerge("feature")
        let squash = try fixture.git("rev-parse", "HEAD")
        try fixture.commit("file.txt", "one\nTwo, later\nthree\n")

        #expect(try finish(fixture, worktree) == .mergedIn(commit: squash))
    }

    @Test func aDetachedWorktreeInTheHistoryIsFinished() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.commit("later.txt", "later\n")

        #expect(try finish(fixture, worktree) == .contained)
    }

    @Test func aDetachedCommitOutsideTheHistoryIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.commit("file.txt", "detached work\n", in: worktree)

        #expect(try finish(fixture, worktree) == nil)
    }

    @Test func anUnmergedBranchIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.commit("other.txt", "main moved on\n")

        #expect(try finish(fixture, worktree) == nil)
    }

    /// A squash that left part of the branch out doesn't count: merging the
    /// branch there would still change something.
    @Test func aSquashMissingPartOfTheBranchIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.commit("extra.txt", "only on the branch\n", in: worktree)
        try fixture.commit("file.txt", "one\nTWO\nthree\n", message: "Part of feature")

        #expect(try finish(fixture, worktree) == nil)
    }

    @Test func aModifiedFileKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.write("file.txt", "edited, not committed\n", in: worktree)

        #expect(try finish(fixture, worktree) == nil)
    }

    @Test func anUntrackedFileKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.write("notes.txt", "never added\n", in: worktree)

        #expect(try finish(fixture, worktree) == nil)
    }

    @Test func ignoredFilesDontCount() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try fixture.commit(".gitignore", "build/\n")
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.write("build/output.o", "rebuilt\n", in: worktree)

        #expect(try finish(fixture, worktree) == .contained)
    }

    @Test func aCommitMissingFromItsUpstreamKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let remote = fixture.root.appendingPathComponent("remote.git", isDirectory: true)
        try fixture.git("init", "-q", "--bare", remote.path)
        try fixture.git("remote", "add", "origin", remote.path)
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.git(in: worktree, "push", "-q", "-u", "origin", "feature")
        try fixture.commit("new.txt", "not pushed\n", in: worktree)
        try fixture.git("merge", "-q", "--ff-only", "feature")

        #expect(try finish(fixture, worktree) == nil)
    }

    /// GitHub deletes the branch after a merge. With nothing to compare, the
    /// default-branch check decides: the branch and its commits stay anyway.
    @Test(.enabled(if: GitWorktreeInspector.supportsMergeTree(GitWorktreeInspector.installedVersion)))
    func anUpstreamThatWasDeletedIsNoObstacle() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let remote = fixture.root.appendingPathComponent("remote.git", isDirectory: true)
        try fixture.git("init", "-q", "--bare", remote.path)
        try fixture.git("remote", "add", "origin", remote.path)
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.git(in: worktree, "push", "-q", "-u", "origin", "feature")
        try fixture.git("push", "-q", "origin", "--delete", "feature")
        try fixture.squashMerge("feature")

        #expect(try finish(fixture, worktree) != nil)
    }

    /// `show-ref` gives the same answer for a broken ref as for a deleted
    /// one. A broken upstream keeps the worktree.
    @Test func aBrokenUpstreamKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.git("branch", "feature")
        try fixture.git("config", "branch.feature.remote", "origin")
        try fixture.git("config", "branch.feature.merge", "refs/heads/feature")
        try fixture.git("config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*")
        let ref = "refs/remotes/origin/feature"
        let entry = Inspector.Entry(path: worktree.path, head: nil, branch: "feature", isBare: false, isLocked: false, isPrunable: false)

        // Gone: nothing to compare, so it passes.
        #expect(Inspector.hasNothingMissingFromUpstream(entry, repository: fixture.repo.path))

        try fixture.write(".git/" + ref, "not-a-valid-object\n")
        #expect(!Inspector.refIsAbsent(ref, in: fixture.repo.path))
        #expect(!Inspector.hasNothingMissingFromUpstream(entry, repository: fixture.repo.path))

        try FileManager.default.removeItem(at: fixture.repo.appendingPathComponent(".git/" + ref))
        try fixture.write(".git/packed-refs", "# pack-refs with: peeled fully-peeled sorted\n1111111111111111111111111111111111111111 \(ref)\n")
        #expect(!Inspector.hasNothingMissingFromUpstream(entry, repository: fixture.repo.path))
    }

    @Test func aStashMadeOnTheBranchKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.write("file.txt", "stashed\n", in: worktree)
        try fixture.git(in: worktree, "stash", "-q")

        #expect(try finish(fixture, worktree) == nil)
    }

    @Test func aStashOnAnotherBranchDoesnt() {
        #expect(Inspector.hasNoStash(onBranch: "feature", subjects: ["WIP on main: abc1234 first", "On other: note"]))
        #expect(!Inspector.hasNoStash(onBranch: "feature", subjects: ["On feature: note"]))
        #expect(!Inspector.hasNoStash(onBranch: nil, subjects: ["WIP on (no branch): abc1234 first"]))
    }

    @Test func aLockedWorktreeIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.git("worktree", "lock", worktree.path)

        #expect(try finish(fixture, worktree) == nil)
    }

    @Test func theMainCheckoutIsNeverOffered() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        let main = try #require(Inspector.worktrees(ofRepository: fixture.repo.path)?.first)
        let asListed = Inspector.Repository(
            path: main.path,
            defaultRef: repository.defaultRef,
            defaultName: repository.defaultName,
            defaultHead: repository.defaultHead,
            stashSubjects: []
        )

        #expect(Inspector.finish(of: main, in: asListed) == nil)
    }

    /// A worktree kept on `main`, such as one to open main in Xcode, always
    /// reads as in main. It is a checkout someone works in, not a task that ended.
    @Test func aWorktreeOnTheDefaultBranchIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try fixture.git("checkout", "-q", "-b", "elsewhere")
        let worktree = fixture.root.appendingPathComponent("main-checkout", isDirectory: true)
        try fixture.git("worktree", "add", "-q", worktree.path, "main")

        #expect(try finish(fixture, worktree) == nil)
    }

    /// The same checkout under another name: its upstream is the default branch.
    @Test func aBranchThatTracksTheDefaultBranchIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "trunk")
        try fixture.git("branch", "-q", "--set-upstream-to=main", "trunk")

        #expect(try finish(fixture, worktree) == nil)
    }

    @Test func aDefaultRefNamesItsLocalBranch() {
        #expect(Inspector.localName(ofDefaultRef: "refs/heads/main") == "main")
        #expect(Inspector.localName(ofDefaultRef: "refs/remotes/origin/main") == "main")
        #expect(Inspector.localName(ofDefaultRef: "refs/remotes/origin/release/2") == "release/2")
        #expect(Inspector.localName(ofDefaultRef: "refs/tags/v1") == nil)
    }

    /// A bare remote named `name` holding `main`, fetched into the fixture.
    private func addRemote(_ name: String, to fixture: TemporaryGitRepository) throws {
        let remote = fixture.root.appendingPathComponent("\(name).git", isDirectory: true)
        try fixture.git("init", "-q", "--bare", remote.path)
        try fixture.git("remote", "add", name, remote.path)
        try fixture.git("push", "-q", name, "main")
    }

    /// In a clone `defaultRef` is `origin/main`, and a branch that tracks
    /// local `main` is the same checkout under another name.
    @Test func aBranchThatTracksLocalMainInACloneIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try addRemote("origin", to: fixture)
        try fixture.git("remote", "set-head", "origin", "main")
        #expect(try #require(Inspector.repository(at: fixture.repo.path)).defaultRef == "refs/remotes/origin/main")
        let worktree = try fixture.addWorktree("wt", branch: "keep")
        try fixture.git("branch", "-q", "--set-upstream-to=main", "keep")

        #expect(try finish(fixture, worktree) == nil)
    }

    /// With no `origin/HEAD`, `defaultRef` is local `main`, and a branch that
    /// tracks `origin/main` still counts.
    @Test func aBranchThatTracksOriginMainWithoutOriginHeadIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try addRemote("origin", to: fixture)
        #expect(try #require(Inspector.repository(at: fixture.repo.path)).defaultRef == "refs/heads/main")
        let worktree = try fixture.addWorktree("wt", branch: "keep")
        try fixture.git("branch", "-q", "--set-upstream-to=origin/main", "keep")

        #expect(try finish(fixture, worktree) == nil)
    }

    /// A fetch refspec can store the remote's `main` under another name. The
    /// branch the upstream fetches on the remote is what counts.
    @Test func aBranchThatTracksMainUnderARenamedTrackingRefIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try addRemote("origin", to: fixture)
        try fixture.git("config", "remote.origin.fetch", "+refs/heads/main:refs/remotes/origin/trunk")
        try fixture.git("fetch", "-q", "origin")
        let worktree = try fixture.addWorktree("wt", branch: "keep")
        try fixture.git("config", "branch.keep.remote", "origin")
        try fixture.git("config", "branch.keep.merge", "refs/heads/main")
        #expect(try fixture.git("for-each-ref", "--format=%(upstream)", "refs/heads/keep") == "refs/remotes/origin/trunk")

        #expect(try finish(fixture, worktree) == nil)
    }

    /// With `extensions.worktreeConfig`, a worktree can set its upstream in
    /// config the main checkout never reads.
    @Test func anUpstreamSetInTheWorktreesOwnConfigCounts() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try fixture.git("config", "extensions.worktreeConfig", "true")
        let worktree = try fixture.addWorktree("wt", branch: "keep")
        try fixture.git(in: worktree, "config", "--worktree", "branch.keep.remote", ".")
        try fixture.git(in: worktree, "config", "--worktree", "branch.keep.merge", "refs/heads/main")
        #expect(try fixture.git("for-each-ref", "--format=%(upstream)", "refs/heads/keep") == "")

        #expect(try finish(fixture, worktree) == nil)
    }

    /// An upstream set only in the worktree's own config must still have
    /// every commit on the branch.
    @Test func aCommitMissingFromAnUpstreamInTheWorktreesOwnConfigKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try fixture.git("config", "extensions.worktreeConfig", "true")
        try fixture.git("branch", "base")
        let worktree = try fixture.addWorktree("wt", branch: "keep")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.git("merge", "-q", "--ff-only", "keep")
        try fixture.git(in: worktree, "config", "--worktree", "branch.keep.remote", ".")
        try fixture.git(in: worktree, "config", "--worktree", "branch.keep.merge", "refs/heads/base")
        #expect(try fixture.git("for-each-ref", "--format=%(upstream)", "refs/heads/keep") == "")

        #expect(try finish(fixture, worktree) == nil)
    }

    /// In a fork, the default branch of the repository it came from counts too.
    @Test func aBranchThatTracksAForksUpstreamMainIsNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try addRemote("upstream", to: fixture)
        let worktree = try fixture.addWorktree("wt", branch: "keep")
        try fixture.git("branch", "-q", "--set-upstream-to=upstream/main", "keep")

        #expect(try finish(fixture, worktree) == nil)
    }

    /// A finished branch that tracks its own remote branch is still offered.
    @Test func aBranchThatTracksItsOwnRemoteBranchIsStillFinished() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try addRemote("origin", to: fixture)
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.git(in: worktree, "push", "-q", "-u", "origin", "feature")
        try fixture.git("merge", "-q", "--ff-only", "feature")

        #expect(try finish(fixture, worktree) == .contained)
    }

    /// The default branch `release/2` is known by its whole name, so a local
    /// branch called `2` with no upstream is not taken for it.
    @Test func aBranchNamedLikeTheDefaultsLastPartIsNotTheDefault() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try fixture.git("branch", "2")
        let repository = Inspector.Repository(
            path: fixture.repo.path,
            defaultRef: "refs/remotes/origin/release/2",
            defaultName: "2",
            defaultHead: try fixture.git("rev-parse", "HEAD"),
            stashSubjects: []
        )

        #expect(!Inspector.checksOutDefaultBranch("2", in: fixture.repo.path, repository: repository))
        #expect(Inspector.checksOutDefaultBranch("release/2", in: fixture.repo.path, repository: repository))
    }

    /// A merge driver in the repository's own config can start a program
    /// when merge-tree runs, so git isn't run there at all.
    @Test func aRepositoryMergeDriverStopsEverything() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.git("config", "merge.custom.driver", "touch /tmp/purge-should-not-run")

        #expect(!Inspector.mayRunGit(in: fixture.repo.path))
        #expect(Inspector.repository(at: fixture.repo.path) == nil)
        #expect(!Inspector.mayRunGit(in: worktree.path))
    }

    /// A config value need not be UTF-8. Decoded as text, the listing came
    /// back empty and the repository's merge driver went unseen.
    @Test func aConfigValueThatIsNotUTF8StillStopsEverything() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let config = fixture.repo.appendingPathComponent(".git/config")
        var data = try Data(contentsOf: config)
        data.append(contentsOf: Array("[filter \"x\"]\n\tclean = ".utf8) + [0xFF] + Array("\n[merge \"y\"]\n\tdriver = true\n".utf8))
        try data.write(to: config)

        #expect(!Inspector.mayRunGit(in: fixture.repo.path))
        #expect(!Inspector.onlyTrustedScopes(inConfigListing: Data()))
        #expect(Inspector.onlyTrustedScopes(inConfigListing: Data("global\tfilter.lfs.clean git-lfs\n".utf8)))
        #expect(!Inspector.onlyTrustedScopes(inConfigListing: Data("global\tfilter.lfs.clean x\nlocal\tmerge.y.driver true\n".utf8)))
    }

    /// Git before 2.45 can't be told not to fetch what a partial clone lacks,
    /// so such a clone isn't run there at all.
    @Test func aPartialCloneNeedsAGitThatCanBeToldNotToFetch() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        for version in [(2, 39), (2, 45)] {
            #expect(Inspector.mayRunGit(in: fixture.repo.path, gitVersion: version))
            #expect(GitStatusChecker.repositoryCanRunPrograms(fixture.repo, gitVersion: version) == false)
        }
        for (key, value) in [("remote.up.promisor", "true"), ("remote.up.partialCloneFilter", "blob:none"), ("extensions.partialClone", "up")] {
            try fixture.git("config", key, value)
            #expect(!Inspector.mayRunGit(in: fixture.repo.path, gitVersion: (2, 44)), "\(key)")
            #expect(!Inspector.mayRunGit(in: fixture.repo.path, gitVersion: nil), "\(key)")
            #expect(GitStatusChecker.repositoryCanRunPrograms(fixture.repo, gitVersion: (2, 44)) == true, "\(key)")
            #expect(Inspector.mayRunGit(in: fixture.repo.path, gitVersion: (2, 45)), "\(key)")
            #expect(GitStatusChecker.repositoryCanRunPrograms(fixture.repo, gitVersion: (2, 45)) == false, "\(key)")
            try fixture.git("config", "--unset", key)
        }
    }

    /// An `origin/HEAD` that names a branch git can't read is not a reason
    /// to compare with `main` instead.
    @Test func aBrokenOriginHeadIsNoDefaultBranch() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        #expect(Inspector.defaultBranch(of: fixture.repo.path)?.name == "main")

        try fixture.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/develop")
        #expect(Inspector.defaultBranch(of: fixture.repo.path) == nil)
    }

    /// Git before 2.38 has no `merge-tree --write-tree`, so only the history counts.
    @Test func olderGitOnlyUsesTheHistory() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let squashed = try fixture.addWorktree("squashed", branch: "squashed")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: squashed)
        try fixture.squashMerge("squashed")
        let contained = try fixture.addDetachedWorktree("contained")

        #expect(try finish(fixture, squashed, gitVersion: (2, 37)) == nil)
        #expect(try finish(fixture, contained, gitVersion: (2, 37)) == .contained)
        #expect(Inspector.parseVersion("git version 2.39.5 (Apple Git-154)")! == (2, 39))
        #expect(!Inspector.supportsMergeTree((2, 37)))
        #expect(Inspector.supportsMergeTree((3, 0)))
    }

    /// merge-tree writes the trees it makes. They go to a folder of Purge's
    /// own, so the scan writes nothing into the repository.
    @Test(.enabled(if: GitWorktreeInspector.supportsMergeTree(GitWorktreeInspector.installedVersion)))
    func theSquashSearchWritesNothingIntoTheRepository() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.squashMerge("feature")
        let squash = try fixture.git("rev-parse", "HEAD")
        // A later commit that undoes part of it, so the first merge-tree,
        // with this commit, makes a tree that is new before the squash is found.
        try fixture.commit("file.txt", "one\ntwo\nthree\nfour\n")
        let before = fixture.objectFileCount()

        #expect(try finish(fixture, worktree) == .mergedIn(commit: squash))
        #expect(fixture.objectFileCount() == before)
    }

    /// The scan's time limit stops the squash search. An answer it cut short
    /// is not kept, so the check right before the move still finds the squash.
    @Test(.enabled(if: GitWorktreeInspector.supportsMergeTree(GitWorktreeInspector.installedVersion)))
    func aDeadlineStopsTheSearchAndItsAnswerIsNotKept() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.squashMerge("feature")
        let squash = try fixture.git("rev-parse", "HEAD")

        #expect(try finish(fixture, worktree, deadline: .distantPast) == nil)
        #expect(try finish(fixture, worktree) == .mergedIn(commit: squash))
        #expect(Inspector.timeLeft(before: .distantPast, atMost: 20) == nil)
        #expect(Inspector.timeLeft(before: .distantFuture, atMost: 20) == 20)
    }

    /// No git command starts after the scan's deadline, and none runs past it.
    @Test func gitStopsAtTheDeadline() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        #expect(Inspector.git(fixture.repo.path, ["status"], deadline: .distantPast) == nil)
        #expect(Inspector.repository(at: fixture.repo.path, deadline: .distantPast) == nil)

        // A command that would take a minute, started with half a second left.
        // Its own timeout is a minute too, so a call that ignores the deadline
        // runs well past the limit below.
        let start = Date()
        let result = Inspector.git(
            fixture.repo.path, ["-c", "alias.nap=!sleep 60", "nap"],
            timeout: 60,
            deadline: Date().addingTimeInterval(0.5)
        )
        #expect(result.map { $0.timedOut || !$0.succeeded } ?? true)
        #expect(Date().timeIntervalSince(start) < 45)
    }

    /// `main` can't be read while `master` exists: no fallback to `master`.
    @Test func mainUnreadableWithMasterThereIsNoDefaultBranch() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try fixture.git("branch", "master")
        let repo = fixture.repo.path
        func lookup(main: GitWorktreeInspector.RefLookup) -> (String) -> GitWorktreeInspector.RefLookup {
            { ref in ref == "refs/heads/main" ? main : Inspector.commit(of: ref, in: repo) }
        }

        // An error or a timeout reading main.
        #expect(Inspector.defaultBranch(of: repo, lookup: lookup(main: .unknown)) == nil)
        // Git finds no commit there, but main's ref file is on disk: broken, not gone.
        #expect(Inspector.defaultBranch(of: repo, lookup: lookup(main: .notFound)) == nil)

        // Once main is really gone, master is the default branch.
        try fixture.git("branch", "-m", "main", "trunk")
        #expect(Inspector.defaultBranch(of: repo)?.name == "master")
    }

    /// A lookup that learns nothing is not a missing branch, so `master`
    /// is never taken because `main` couldn't be read.
    @Test func aLookupThatLearnsNothingIsNoDefaultBranch() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let head = try fixture.git("rev-parse", "HEAD")

        #expect(Inspector.commit(of: "refs/heads/main", in: fixture.repo.path) == .found(head))
        #expect(Inspector.commit(of: "refs/heads/nope", in: fixture.repo.path) == .notFound)
        #expect(Inspector.commit(of: "refs/heads/main", in: fixture.repo.path, deadline: .distantPast) == .unknown)
        #expect(Inspector.defaultBranch(of: fixture.repo.path, deadline: .distantPast) == nil)
    }

    /// The listing named one branch; the worktree now has another at the
    /// same commit. The stash and upstream checks were about the first.
    @Test func aBranchSwitchAtTheSameCommitKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        let identity = try #require(FileIdentity(path: worktree.path))
        let entry = try #require(Inspector.worktrees(ofRepository: fixture.repo.path)?
            .first { FileIdentity(path: $0.path) == identity })
        #expect(Inspector.finish(of: entry, in: repository) == .contained)

        try fixture.git(in: worktree, "checkout", "-q", "-b", "other")
        #expect(Inspector.finish(of: entry, in: repository) == nil)
    }

    /// A stash made after the repository was read still keeps the worktree.
    @Test func aStashMadeDuringTheCheckKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        let identity = try #require(FileIdentity(path: worktree.path))
        let entry = try #require(Inspector.worktrees(ofRepository: fixture.repo.path)?
            .first { FileIdentity(path: $0.path) == identity })

        try fixture.write("file.txt", "stashed\n", in: worktree)
        try fixture.git(in: worktree, "stash", "-q")
        #expect(try fixture.git(in: worktree, "status", "--porcelain").isEmpty)
        #expect(repository.stashSubjects.isEmpty)
        #expect(Inspector.finish(of: entry, in: repository) == nil)
    }

    @Test func theCurrentBranchReadsAsTheListingNamesIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let branch = try fixture.addWorktree("wt", branch: "feature")
        let detached = try fixture.addDetachedWorktree("detached")
        #expect(Inspector.currentBranch(of: branch.path) == .some("feature"))
        #expect(Inspector.currentBranch(of: detached.path) == .some(nil))
        #expect(Inspector.currentBranch(of: branch.path, deadline: .distantPast) == nil)
    }

    @Test func anEditGitHidesFromStatusKeepsIt() throws {
        for flag in ["--skip-worktree", "--assume-unchanged"] {
            let fixture = try TemporaryGitRepository.make()
            defer { fixture.remove() }
            let worktree = try fixture.addDetachedWorktree("wt")
            #expect(try finish(fixture, worktree) == .contained)

            try fixture.git(in: worktree, "update-index", flag, "file.txt")
            try fixture.write("file.txt", "kept only here\n", in: worktree)
            #expect(try fixture.git(in: worktree, "status", "--porcelain").isEmpty, "\(flag)")
            #expect(try finish(fixture, worktree) == nil, "\(flag)")
        }
    }

    @Test func theFileListShowsWhatStatusSkips() {
        #expect(!Inspector.hasHiddenEdits(inFileList: Data("H a.txt\0H b.txt\0".utf8)))
        #expect(Inspector.hasHiddenEdits(inFileList: Data("H a.txt\0h b.txt\0".utf8)))
        #expect(Inspector.hasHiddenEdits(inFileList: Data("S a.txt\0".utf8)))
        // A path that isn't UTF-8 doesn't hide the flag on another file.
        let raw = Data("H ".utf8) + Data([0xFF]) + Data("\0h b.txt\0".utf8)
        #expect(Inspector.hasHiddenEdits(inFileList: raw))
        // With `--stage`, as the check asks for it.
        let id = String(repeating: "a", count: 40)
        #expect(!Inspector.hasHiddenEdits(inFileList: Data("H 100644 \(id) 0\ta.txt\0".utf8)))
        #expect(Inspector.hasHiddenEdits(inFileList: Data("h 100644 \(id) 0\ta.txt\0".utf8)))
        #expect(Inspector.hasHiddenEdits(inFileList: Data("H 160000 \(id) 0\tinner\0".utf8)))
    }

    /// `mayRunGit` can't see a submodule's own config, so none is run.
    @Test func submodulesStopEverything() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        #expect(Inspector.mayRunGit(in: fixture.repo.path))
        try fixture.write(".gitmodules", "[submodule \"lib\"]\n\tpath = lib\n")
        #expect(!Inspector.mayRunGit(in: fixture.repo.path))
    }

    @Test func gitGetsNoneOfTheEnvironmentsOwnGitSettings() {
        let environment = Inspector.baseEnvironment(from: [
            "GIT_DIR": "/elsewhere", "GIT_EXTERNAL_DIFF": "/bin/true", "GIT_NO_LAZY_FETCH": "0",
            "LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8", "PATH": "/usr/bin",
        ])
        #expect(environment == [
            "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "LC_ALL": "C", "LANG": "en_US.UTF-8", "PATH": "/usr/bin",
        ])
    }

    @Test func aBisectUnderWayKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        #expect(try finish(fixture, worktree) == .contained)

        try fixture.git(in: worktree, "bisect", "start")
        #expect(try finish(fixture, worktree) == nil)
    }

    @Test func anyStoppedOperationKeepsIt() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        let gitDir = try #require(GitRepositoryFinder.gitDirectory(forRepository: worktree))
        #expect(!Inspector.hasOperationInProgress(at: worktree))

        // Written out here, not taken from the code, so dropping one there fails.
        let markers = [
            "rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD",
            "sequencer", "BISECT_LOG", "BISECT_START",
        ]
        for marker in markers {
            let url = gitDir.appendingPathComponent(marker)
            try Data().write(to: url)
            #expect(Inspector.hasOperationInProgress(at: worktree), "\(marker)")
            try FileManager.default.removeItem(at: url)
        }
    }

    /// The default-branch answer is kept per launch. A detached worktree
    /// must be in the history, so it never takes a branch's squash answer.
    @Test(.enabled(if: GitWorktreeInspector.supportsMergeTree(GitWorktreeInspector.installedVersion)))
    func aDetachedWorktreeNeverReusesABranchSquash() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let branch = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: branch)
        try fixture.squashMerge("feature")
        let squash = try fixture.git("rev-parse", "HEAD")
        let head = try fixture.git(in: branch, "rev-parse", "HEAD")
        let detached = try fixture.addDetachedWorktree("detached", at: head)

        #expect(try finish(fixture, branch) == .mergedIn(commit: squash))
        #expect(try finish(fixture, detached) == nil)
    }

    @Test func aWorktreePathWithANewlineReadsAsOne() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("a\nb")

        let entries = try #require(Inspector.worktrees(ofRepository: fixture.repo.path))
        #expect(entries.count == 2)
        #expect(entries.last.map { FileIdentity(path: $0.path) } == FileIdentity(path: worktree.path))
    }

    @Test func gitBefore236ListsNothing() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        _ = try fixture.addDetachedWorktree("wt")

        #expect(Inspector.worktrees(ofRepository: fixture.repo.path, gitVersion: (2, 35)) == nil)
    }

    @Test func anAlternateWithAColonIsQuoted() {
        #expect(Inspector.alternate("/a/b/.git/objects") == "/a/b/.git/objects")
        #expect(Inspector.alternate("/a:b/.git/objects") == "\"/a:b/.git/objects\"")
        #expect(Inspector.alternate("/a\"b\\c") == "\"/a\\\"b\\\\c\"")
    }

    @Test func worktreeListParses() throws {
        let text = [
            "worktree /Users/me/repo", "HEAD 1111111111111111111111111111111111111111", "branch refs/heads/main", "",
            "worktree /Users/me/wt\nwith a newline", "HEAD 2222222222222222222222222222222222222222", "detached",
            "locked reason here", "",
            "worktree /Users/me/gone", "HEAD 3333333333333333333333333333333333333333", "branch refs/heads/old",
            "prunable gitdir file points to non-existent location", "",
        ].joined(separator: "\0") + "\0"
        let entries = Inspector.parseWorktreeList(text)
        try #require(entries.map(\.path) == ["/Users/me/repo", "/Users/me/wt\nwith a newline", "/Users/me/gone"])
        #expect(entries[0].branch == "main")
        #expect(entries[1].branch == nil && entries[1].isLocked)
        #expect(entries[2].isPrunable && entries[2].branch == "old")
    }
}

/// The scan: repositories found where Dev Projects looks, worktrees from
/// `git worktree list`, and nothing a process is using.
@Suite("The scan offers finished worktrees nobody is using")
struct FinishedWorktreeScanTests {
    private typealias Policy = FinishedWorktreeScanPolicy

    /// A home with `Developer/repo` and two worktrees next to it: `done`,
    /// detached in the history, and `open`, with an untracked file.
    private func makeHome() throws -> (fixture: TemporaryGitRepository, home: URL, done: URL, open: URL) {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        let fixture = try TemporaryGitRepository(root: home.appendingPathComponent("Developer", isDirectory: true))
        let done = try fixture.addDetachedWorktree("done")
        let open = try fixture.addDetachedWorktree("open")
        try fixture.write("draft.txt", "not added\n", in: open)
        return (fixture, home, done, open)
    }

    @Test func offersOnlyTheFinishedOne() throws {
        let (_, home, done, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let found = Policy.finishedWorktrees(home: home, access: .full, lister: { "" })

        #expect(found.map(\.worktree.lastPathComponent) == [done.lastPathComponent])
        #expect(found.first?.facts.finish == .contained)
        #expect(found.first?.facts.defaultBranch == "main")
    }

    @Test func nothingWhenTheOpenFilesCantBeRead() throws {
        let (_, home, _, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        #expect(Policy.finishedWorktrees(home: home, access: .full, lister: { nil }).isEmpty)
    }

    @Test func aWorktreeWithAFileOpenStays() throws {
        let (_, home, done, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let listing = "p123\ncvim\nn\(done.path)/file.txt\n"

        #expect(Policy.finishedWorktrees(home: home, access: .full, lister: { listing }).isEmpty)
    }

    @Test func aWorktreeOutsideHomeIsNotOffered() throws {
        let (fixture, home, _, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-outside-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try fixture.git("worktree", "add", "-q", "--detach", outside.path)

        let found = Policy.finishedWorktrees(home: home, access: .full, lister: { "" })
        #expect(!found.contains { $0.worktree.lastPathComponent == outside.lastPathComponent })
    }

    @Test func aWorktreeFindsItsMainCheckout() throws {
        let (fixture, home, done, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let main = try #require(Policy.mainRepository(of: done.path))
        #expect(FileIdentity(path: main) == FileIdentity(path: fixture.repo.path))
        #expect(Policy.mainRepository(of: fixture.repo.path) == fixture.repo.path)
    }

    /// Status never looks into an ignored folder or another repository, so
    /// a clone or another worktree there would go to the Trash unchecked.
    @Test func aWorktreeHoldingAnotherRepositoryStays() throws {
        let (fixture, home, done, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try fixture.write(".git/info/exclude", "vendor/\n")
        let clone = done.appendingPathComponent("vendor/lib", isDirectory: true)
        try FileManager.default.createDirectory(at: clone, withIntermediateDirectories: true)
        try fixture.git(in: clone, "init", "-q")
        #expect(try fixture.git(in: done, "status", "--porcelain").isEmpty)

        let found = Policy.finishedWorktrees(home: home, access: .full, lister: { "" })
        #expect(!found.contains { $0.worktree.lastPathComponent == done.lastPathComponent })
    }

    @Test func aWorktreeHoldingAnotherWorktreeStays() throws {
        let (fixture, home, done, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try fixture.write(".git/info/exclude", ".claude/\n")
        let inner = done.appendingPathComponent(".claude/worktrees/x", isDirectory: true)
        try fixture.git("worktree", "add", "-q", "--detach", inner.path)

        let found = Policy.finishedWorktrees(home: home, access: .full, lister: { "" })
        #expect(!found.contains { $0.worktree.lastPathComponent == done.lastPathComponent })
    }

    /// The repository walk stops at the scan's deadline too.
    @Test func theRepositoryWalkStopsAtTheDeadline() throws {
        let (_, home, _, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(!Policy.repositories(home: home, access: .full).isEmpty)
        #expect(Policy.repositories(home: home, access: .full, deadline: .distantPast).isEmpty)
    }

    @Test func theWalkFindsAGitEntryAtAnyDepth() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-walk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("a/b/c"), withIntermediateDirectories: true)
        try Data("gitdir: /elsewhere\n".utf8).write(to: root.appendingPathComponent(".git"))
        #expect(Policy.holdsAnotherRepository(root.path) == false)

        try Data("gitdir: /elsewhere\n".utf8).write(to: root.appendingPathComponent("a/b/c/.git"))
        #expect(Policy.holdsAnotherRepository(root.path) == true)
        #expect(Policy.holdsAnotherRepository(root.path + "/missing") == nil)
        #expect(Policy.holdsAnotherRepository(root.path, deadline: .distantPast) != false)
    }

    @Test func aSyncedFolderIsNeverACandidate() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let synced = home.appendingPathComponent("Dropbox", isDirectory: true)
        try FileManager.default.createDirectory(at: synced.appendingPathComponent("project/wt"), withIntermediateDirectories: true)
        try Data().write(to: synced.appendingPathComponent(".dropbox"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Developer/wt"), withIntermediateDirectories: true)

        #expect(Policy.isSynced(synced.path + "/project/wt", home: home.path))
        #expect(!Policy.isSynced(home.path + "/Developer/wt", home: home.path))
    }

    @Test func twoEntriesForOneFolderAreBothRefused() throws {
        let (fixture, home, done, open) = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        func entry(_ path: String) -> GitWorktreeInspector.Entry {
            .init(path: path, head: nil, branch: nil, isBare: false, isLocked: false, isPrunable: false)
        }
        let doneIdentity = try #require(XcodeBuildFolderScanPolicy.FolderIdentity(done.path))
        let shared = Policy.sharedFolders([entry(fixture.repo.path), entry(done.path), entry(done.path), entry(open.path)])
        #expect(shared == [doneIdentity])
    }

    // MARK: Build folders

    private func makeBuildFolder(at url: URL, workspace: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.appendingPathComponent("Build"), withIntermediateDirectories: true)
        try fm.createDirectory(at: url.appendingPathComponent("Logs"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["WorkspacePath": workspace, "LastAccessedDate": Date()]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url.appendingPathComponent("info.plist"))
    }

    @Test func buildFoldersGoWithTheWorktreeTheyWereBuiltFrom() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-attach-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let worktree = root.appendingPathComponent("wt", isDirectory: true)
        let other = root.appendingPathComponent("other-project", isDirectory: true)
        let fromWorktree = root.appendingPathComponent("dd-wt.noindex", isDirectory: true)
        let fromOther = root.appendingPathComponent("dd-other.noindex", isDirectory: true)
        let insideWorktree = worktree.appendingPathComponent("dd", isDirectory: true)
        try makeBuildFolder(at: fromWorktree, workspace: worktree.path + "/App.xcodeproj")
        try makeBuildFolder(at: fromOther, workspace: other.path + "/App.xcodeproj")
        try makeBuildFolder(at: insideWorktree, workspace: worktree.path + "/App.xcodeproj")

        let (attached, rest) = Policy.attach([fromWorktree, fromOther, insideWorktree], to: [worktree])

        #expect(attached[worktree.path] == [fromWorktree])
        // Its move takes the one inside, so it isn't listed twice.
        #expect(rest == [fromOther])
    }

    // MARK: Rows

    @Test func theRowIsAlwaysCheckFirst() {
        let info = Policy.safetyInfo(forWorktree: "/Users/me/Developer/wt")
        #expect(info.level == .medium)
        let explanation = SafetyInfo.fromExplanationDatabase(key: Policy.explanationKey, friendlyFallback: "")
        #expect(explanation.level == .medium)
        #expect(Policy.worktreePath(inLabel: Policy.labelPrefix + "/Users/me/wt") == "/Users/me/wt")
        #expect(Policy.worktreePath(inLabel: "Orphaned Git Worktrees") == nil)
    }

    @Test func theRowSaysHowItWasMerged() {
        let squashed = Policy.Facts(name: "wt", branch: "feature", defaultBranch: "main",
                                    finish: .mergedIn(commit: String(repeating: "a", count: 40)))
        let detached = Policy.Facts(name: "wt", branch: nil, defaultBranch: "main", finish: .contained)
        #expect(Policy.detail(of: squashed) == "Branch feature · merged into main in aaaaaaa")
        #expect(Policy.detail(of: detached) == "Detached · already in main")
    }
}

/// The deletion gate. The gate only allows worktrees inside the real home,
/// so these make their repositories there and remove them after.
@Suite("A finished worktree moves to the Trash with its git entry, and only then", .serialized)
struct FinishedWorktreeGateTests {
    private typealias Policy = FinishedWorktreeScanPolicy

    private func makeRepository(_ folders: RealHomeFolders) throws -> TemporaryGitRepository {
        let root = try folders.make("PurgeTests-483-\(UUID().uuidString)")
        return try TemporaryGitRepository(root: root)
    }

    private var home: String { FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path }

    /// A Trash that moves each item into a folder of the test's own, so the
    /// worktree is really gone from its path, as after a real move.
    private final class MovingTrash: @unchecked Sendable {
        let folder: URL
        private let lock = NSLock()
        private(set) var moved: [String] = []
        /// Runs after each move, to change the disk between two moves.
        var afterMove: ((URL) throws -> Void)?

        init(in root: URL) throws {
            folder = root.appendingPathComponent("Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        var trash: FileDeleter.Trasher {
            { [self] url in
                let target = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: target)
                lock.withLock { moved.append(url.standardizedFileURL.path) }
                try afterMove?(url)
            }
        }
    }

    @Test func evaluateAllowsAListedWorktreeAndNothingAroundIt() throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addDetachedWorktree("wt")
        let link = try folders.link(fixture.root.lastPathComponent + "/wt-link", to: worktree)

        #expect(DeletionSafetyPolicy.evaluate(worktree) == .allow)
        #expect(DeletionSafetyPolicy.evaluate(fixture.repo) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(link) != .allow)

        // Once git lets it go, this rule no longer applies.
        try fixture.git("worktree", "remove", "--force", worktree.path)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        #expect(!Policy.isWhitelistedPath(worktree.path, home: home))
    }

    @Test func theMoveCheckReadsEverythingAgain() throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addDetachedWorktree("wt")

        #expect(Policy.passesImmediateTrashBoundary(worktree, home: home, lister: { "" }))
        #expect(!Policy.passesImmediateTrashBoundary(worktree, home: home, lister: { nil }))

        try fixture.write("late.txt", "saved after the scan\n", in: worktree)
        #expect(!Policy.passesImmediateTrashBoundary(worktree, home: home, lister: { "" }))

        // Anything that isn't a listed worktree passes untouched.
        #expect(Policy.passesImmediateTrashBoundary(fixture.root, home: home, lister: { nil }))
    }

    /// Rows show before GitHub has answered, so a clean can start sooner. The
    /// check right before the move reads git and the open files again, and
    /// gives the same answer whatever is known about the pull request.
    @Test(arguments: [nil, .open, .closed, .merged] as [GitHubPullRequests.State?])
    func whatGitHubSaidNeverReachesTheMoveCheck(state: GitHubPullRequests.State?) throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "work\n", in: worktree)
        Policy.record(.init(
            name: "wt", branch: "feature", defaultBranch: "main", work: .notMerged,
            pullRequest: state.map { .init(number: 1, state: $0) }, pullRequestsKnown: state != nil
        ), ofWorktree: worktree.standardizedFileURL.path)

        #expect(Policy.passesImmediateTrashBoundary(worktree, home: home, lister: { "" }))
        #expect(!Policy.passesImmediateTrashBoundary(worktree, home: home, lister: { nil }))
        let inUse = "p123\ncvim\nn\(worktree.path)/file.txt\n"
        #expect(!Policy.passesImmediateTrashBoundary(worktree, home: home, lister: { inUse }))
        try fixture.write("late.txt", "saved after the scan\n", in: worktree)
        #expect(!Policy.passesImmediateTrashBoundary(worktree, home: home, lister: { "" }))
    }

    @Test(.enabled(if: GitWorktreeInspector.supportsMergeTree(GitWorktreeInspector.installedVersion)))
    func deletingMovesTheWorktreeThenItsEntryAndGitForgetsIt() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.squashMerge("feature")
        let admin = try #require(Policy.adminFolder(ofWorktree: worktree))
        let trash = try MovingTrash(in: fixture.root)
        let deleter = FileDeleter(
            trash: trash.trash,
            immediateMoveCheck: FileDeleter.defaultImmediateMoveCheck(openFiles: { "" })
        )

        let identity = try #require(FileIdentity(path: worktree.path))
        let listedPath = try #require(GitWorktreeInspector.worktrees(ofRepository: fixture.repo.path)?
            .first { FileIdentity(path: $0.path) == identity }?.path)

        let report = try await deleter.deleteItems(at: [worktree])

        #expect(trash.moved == [worktree.path, admin.folder.path])
        #expect(report.deletedItems.map(\.path) == [worktree.path, admin.folder.path])
        let listed = try #require(GitWorktreeInspector.worktrees(ofRepository: fixture.repo.path))
        #expect(!listed.map(\.path).contains(listedPath))
        // The branch is free again.
        try fixture.git("checkout", "-q", "feature")
    }

    @Test func aWorktreeThatChangedStays() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.write("late.txt", "saved after the scan\n", in: worktree)
        let trash = try MovingTrash(in: fixture.root)
        let deleter = FileDeleter(
            trash: trash.trash,
            immediateMoveCheck: FileDeleter.defaultImmediateMoveCheck(openFiles: { "" })
        )

        let report = try await deleter.deleteItems(at: [worktree])

        #expect(trash.moved.isEmpty)
        #expect(report.skippedItems.map(\.path) == [worktree.path])
    }

    /// #530: a worktree whose branch isn't merged goes too, and its branch
    /// keeps every commit. A detached commit outside the default branch has
    /// no branch to keep it, so that worktree stays.
    @Test func anUnmergedBranchGoesAndKeepsItsCommitsButADetachedCommitStays() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let unmerged = try fixture.addWorktree("unmerged", branch: "feature")
        try fixture.commit("file.txt", "unmerged work\n", in: unmerged)
        let tip = try fixture.git(in: unmerged, "rev-parse", "HEAD")
        let detached = try fixture.addDetachedWorktree("detached")
        try fixture.commit("other.txt", "detached work\n", in: detached)
        let trash = try MovingTrash(in: fixture.root)
        let deleter = FileDeleter(
            trash: trash.trash,
            immediateMoveCheck: FileDeleter.defaultImmediateMoveCheck(openFiles: { "" })
        )

        let report = try await deleter.deleteItems(at: [unmerged, detached])

        #expect(trash.moved.first == unmerged.path)
        #expect(!trash.moved.contains(detached.path))
        #expect(report.skippedItems.map(\.path) == [detached.path])
        #expect(try fixture.git("rev-parse", "refs/heads/feature") == tip)
    }

    /// A registered worktree in Claude Code's folder used to be refused
    /// outright (#61). A finished one now goes; an unfinished one still stays.
    @Test func anAgentWorktreeGoesOnlyWhenFinished() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let agentRoot = fixture.repo.appendingPathComponent(".claude/worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: agentRoot, withIntermediateDirectories: true)
        try fixture.commit(".gitignore", ".claude/\n")
        let done = agentRoot.appendingPathComponent("done", isDirectory: true)
        let busy = agentRoot.appendingPathComponent("busy", isDirectory: true)
        try fixture.git("worktree", "add", "-q", "--detach", done.path)
        try fixture.git("worktree", "add", "-q", "--detach", busy.path)
        try fixture.write("draft.txt", "not added\n", in: busy)
        let trash = try MovingTrash(in: fixture.root)
        let deleter = FileDeleter(
            trash: trash.trash,
            immediateMoveCheck: FileDeleter.defaultImmediateMoveCheck(openFiles: { "" })
        )

        let report = try await deleter.deleteItems(at: [done, busy])

        #expect(trash.moved.first == done.path)
        #expect(!trash.moved.contains(busy.path))
        #expect(report.skippedItems.map(\.path) == [busy.path])
    }

    /// The admin folder can be outside home, so it has its own gate: no link
    /// anywhere on its path.
    @Test func aWorktreeWhoseEntryIsReachedThroughALinkStays() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addDetachedWorktree("wt")
        let admin = try #require(Policy.adminFolder(ofWorktree: worktree))
        let link = fixture.root.appendingPathComponent("entries-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: admin.folder.deletingLastPathComponent())
        let viaLink = link.appendingPathComponent(admin.folder.lastPathComponent).path
        try Data("gitdir: \(viaLink)\n".utf8).write(to: worktree.appendingPathComponent(".git"))
        #expect(Policy.adminFolder(ofWorktree: worktree) == nil)

        let trash = try MovingTrash(in: fixture.root)
        let deleter = FileDeleter(
            trash: trash.trash,
            immediateMoveCheck: FileDeleter.defaultImmediateMoveCheck(openFiles: { "" })
        )
        let report = try await deleter.deleteItems(at: [worktree])

        #expect(trash.moved.isEmpty)
        #expect(report.skippedItems.map(\.path) == [worktree.path])
    }

    /// The entry is swapped for a copy with the same `gitdir` between the two
    /// moves. The copy is not the folder that was checked, so it stays.
    @Test func anEntrySwappedDuringTheCleanStays() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addDetachedWorktree("wt")
        let admin = try #require(Policy.adminFolder(ofWorktree: worktree))
        let trash = try MovingTrash(in: fixture.root)
        trash.afterMove = { url in
            guard url.standardizedFileURL.path == worktree.path else { return }
            let copy = fixture.root.appendingPathComponent("entry-copy")
            try FileManager.default.copyItem(at: admin.folder, to: copy)
            try FileManager.default.removeItem(at: admin.folder)
            try FileManager.default.moveItem(at: copy, to: admin.folder)
        }
        let deleter = FileDeleter(
            trash: trash.trash,
            immediateMoveCheck: FileDeleter.defaultImmediateMoveCheck(openFiles: { "" })
        )

        let report = try await deleter.deleteItems(at: [worktree])

        #expect(trash.moved == [worktree.path])
        #expect(report.skippedItems.map(\.path) == [admin.folder.path])
        #expect(report.skippedItems.first?.reason == FileDeleter.worktreeEntryKeptReason)
    }

    @Test func theEntryStaysWhenItNoLongerNamesTheWorktree() throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addDetachedWorktree("wt")
        let admin = try #require(Policy.adminFolder(ofWorktree: worktree))

        // The worktree is still there: the entry may not follow yet.
        #expect(!Policy.adminFolderStillFollows(admin))

        try FileManager.default.moveItem(at: worktree, to: fixture.root.appendingPathComponent("moved"))
        #expect(Policy.adminFolderStillFollows(admin))

        // Someone pointed the entry at another checkout meanwhile.
        try Data("/somewhere/else/.git\n".utf8).write(to: admin.folder.appendingPathComponent("gitdir"))
        #expect(!Policy.adminFolderStillFollows(admin))
    }

    // MARK: - One full check per move (#498)

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func add(_ url: URL) { lock.withLock { paths.append(url.standardizedFileURL.path) } }
        var all: [String] { lock.withLock { paths } }
    }

    /// The check reads lsof, ps and git, so it runs once, right before the move.
    @Test func aWorktreeIsCheckedOnceRightBeforeItsMove() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addDetachedWorktree("wt")
        let trash = try MovingTrash(in: fixture.root)
        let asked = Asked()
        let deleter = FileDeleter(trash: trash.trash, immediateMoveCheck: { asked.add($0); return true })

        _ = try await deleter.deleteItems(at: [worktree])

        #expect(asked.all == [worktree.standardizedFileURL.path])
        #expect(trash.moved.first == worktree.path)
    }

    /// Asked once, the check still has the last word.
    @Test func aWorktreeTheLastCheckRefusesStays() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addDetachedWorktree("wt")
        let trash = try MovingTrash(in: fixture.root)
        let asked = Asked()
        let deleter = FileDeleter(trash: trash.trash, immediateMoveCheck: { asked.add($0); return false })

        let report = try await deleter.deleteItems(at: [worktree])

        #expect(asked.all == [worktree.standardizedFileURL.path])
        #expect(trash.moved.isEmpty)
        #expect(report.skippedItems.map(\.path) == [worktree.path])
        #expect(FileManager.default.fileExists(atPath: worktree.path))
    }

    /// An Xcode build folder outside DerivedData is checked once too.
    @Test func aBuildFolderIsCheckedOnceRightBeforeItsMove() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let root = try folders.make("PurgeTests-498-\(UUID().uuidString)")
        let build = root.appendingPathComponent("dd", isDirectory: true)
        for sub in ["Build", "Logs"] {
            try FileManager.default.createDirectory(at: build.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        let plist: [String: Any] = ["WorkspacePath": root.appendingPathComponent("App.xcodeproj").path]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: build.appendingPathComponent("info.plist"))
        try #require(FileDeleter.isCheckedOnlyBeforeTheMove(build))
        try #require(DeletionSafetyPolicy.isOfferedForCleanup(build))
        let trash = try MovingTrash(in: root)
        let asked = Asked()
        let deleter = FileDeleter(trash: trash.trash, immediateMoveCheck: { asked.add($0); return false })

        let report = try await deleter.deleteItems(at: [build])

        #expect(asked.all == [build.standardizedFileURL.path])
        #expect(trash.moved.isEmpty)
        #expect(report.skippedItems.map(\.path) == [build.path])
    }

    /// A simulator device is removed with `simctl delete`, permanently, and
    /// never meets the check before the Trash. A worktree at a device path
    /// still gets the check first, and its refusal keeps simctl away.
    @Test func aWorktreeAtASimulatorDevicePathIsCheckedBeforeSimctl() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let fixture = try makeRepository(folders)
        let worktree = try fixture.addDetachedWorktree("CoreSimulator/Devices/\(UUID().uuidString)")
        try #require(!FileDeleter.reachesTheLastMoveCheck(worktree))
        let trash = try MovingTrash(in: fixture.root)
        let asked = Asked()
        let simctl = Asked()
        let deleter = FileDeleter(
            simulatorDeviceRemover: { _, folder in simctl.add(folder); return .removed },
            trash: trash.trash,
            immediateMoveCheck: { asked.add($0); return false }
        )

        let report = try await deleter.deleteItems(at: [worktree])

        #expect(asked.all == [worktree.standardizedFileURL.path])
        #expect(simctl.all.isEmpty)
        #expect(report.skippedItems.map(\.path) == [worktree.path])
        #expect(FileManager.default.fileExists(atPath: worktree.path))
    }

    /// Only a removal that reaches the check before the Trash may skip the
    /// early one: never a folder emptied entry by entry or a simulator device.
    @Test func onlyAMoveThatReachesTheLastCheckMayWaitForIt() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let caches = home.appendingPathComponent("Library/Caches", isDirectory: true)
        let device = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(UUID().uuidString)", isDirectory: true)
        let project = home.appendingPathComponent("Developer/some-worktree", isDirectory: true)
        #expect(!FileDeleter.reachesTheLastMoveCheck(caches))
        #expect(!FileDeleter.reachesTheLastMoveCheck(device))
        #expect(FileDeleter.reachesTheLastMoveCheck(project))
    }

    /// `ps` runs only when lsof names the worktree, and leaving git's own
    /// file watcher out is the only thing it can change.
    @Test func gitsFileWatcherIsAskedForOnlyWhenTheWorktreeIsOpen() throws {
        let worktree = URL(fileURLWithPath: home + "/PurgeTests-498-\(UUID().uuidString)", isDirectory: true)
        let elsewhere = "p10\ncvim\nn/tmp/other.txt\n"
        let watcher = "p20\ncgit\nn\(worktree.path)\n"
        let editor = "p30\ncvim\nn\(worktree.path)/file.txt\n"
        let calls = Asked()
        let watchers: @Sendable () -> Set<String>? = { calls.add(URL(fileURLWithPath: "/ps")); return ["20"] }

        #expect(Policy.isFreeOfOtherProcesses(worktree, lister: { elsewhere }, watchers: watchers))
        #expect(calls.all.isEmpty)

        #expect(Policy.isFreeOfOtherProcesses(worktree, lister: { elsewhere + watcher }, watchers: watchers))
        #expect(calls.all.count == 1)

        #expect(!Policy.isFreeOfOtherProcesses(worktree, lister: { watcher + editor }, watchers: watchers))
        #expect(!Policy.isFreeOfOtherProcesses(worktree, lister: { watcher }, watchers: { nil }))
        #expect(!Policy.isFreeOfOtherProcesses(worktree, lister: { nil }, watchers: watchers))
    }
}

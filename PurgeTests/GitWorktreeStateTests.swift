import Foundation
import os
import Testing
@testable import Purge

/// #530: every linked worktree is listed. One on a branch may go whether or
/// not its work is in the default branch, because the move leaves the branch
/// and its commits alone. Everything else stays, with why.
@Suite("Every worktree gets a verdict, and an unmerged branch keeps its commits")
struct GitWorktreeVerdictTests {
    private typealias Inspector = GitWorktreeInspector

    private func verdict(_ fixture: TemporaryGitRepository, _ worktree: URL) throws -> Inspector.Verdict? {
        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        let entries = try #require(Inspector.worktrees(ofRepository: fixture.repo.path))
        let identity = try #require(FileIdentity(path: worktree.path))
        let entry = try #require(entries.first { FileIdentity(path: $0.path) == identity })
        return Inspector.verdict(of: entry, in: repository)
    }

    @Test func aMergedBranchIsOfferedAsMerged() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.git("merge", "-q", "--ff-only", "feature")

        #expect(try verdict(fixture, worktree) == .offered(.merged(.contained)))
    }

    @Test func anUnmergedBranchIsOfferedAsNotMerged() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.commit("other.txt", "main moved on\n")

        #expect(try verdict(fixture, worktree) == .offered(.notMerged))
        // `finish` still says it isn't finished.
        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        let entry = try #require(Inspector.worktrees(ofRepository: fixture.repo.path)?.last)
        #expect(Inspector.finish(of: entry, in: repository) == nil)
    }

    /// No branch keeps a detached commit outside the default branch: its only
    /// record is the worktree's own HEAD, which goes to the Trash with it.
    @Test func aDetachedCommitOutsideTheHistoryStays() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        try fixture.commit("file.txt", "detached work\n", in: worktree)

        #expect(try verdict(fixture, worktree) == .kept(.detachedNotMerged))
    }

    @Test func uncommittedWorkStaysWhetherMergedOrNot() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let unmerged = try fixture.addWorktree("unmerged", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: unmerged)
        try fixture.write("draft.txt", "not added\n", in: unmerged)
        let merged = try fixture.addDetachedWorktree("merged")
        try fixture.write("file.txt", "edited\n", in: merged)

        #expect(try verdict(fixture, unmerged) == .kept(.uncommitted))
        #expect(try verdict(fixture, merged) == .kept(.uncommitted))
    }

    @Test func eachOtherReasonIsNamed() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let locked = try fixture.addDetachedWorktree("locked")
        try fixture.git("worktree", "lock", locked.path)
        let stashed = try fixture.addWorktree("stashed", branch: "stashed")
        try fixture.write("file.txt", "stashed\n", in: stashed)
        try fixture.git(in: stashed, "stash", "-q")
        try fixture.git("checkout", "-q", "-b", "elsewhere")
        let onMain = fixture.root.appendingPathComponent("main-checkout", isDirectory: true)
        try fixture.git("worktree", "add", "-q", onMain.path, "main")
        let bisecting = try fixture.addDetachedWorktree("bisecting")
        let gitDir = try fixture.git(in: bisecting, "rev-parse", "--absolute-git-dir")
        try Data().write(to: URL(fileURLWithPath: gitDir).appendingPathComponent("BISECT_LOG"))

        #expect(try verdict(fixture, locked) == .kept(.locked))
        #expect(try verdict(fixture, stashed) == .kept(.stash))
        #expect(try verdict(fixture, onMain) == .kept(.defaultBranch))
        #expect(try verdict(fixture, bisecting) == .kept(.operationInProgress))
    }

    @Test func theMainCheckoutGetsNoVerdict() throws {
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

        #expect(Inspector.verdict(of: main, in: asListed) == nil)
    }
}

@Suite("The scan sorts every worktree into offered and kept, and asks GitHub only about offered ones")
struct GitWorktreeListingTests {
    private typealias Policy = FinishedWorktreeScanPolicy

    @Test func offeredWorktreesCarryTheirPullRequests() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try TemporaryGitRepository(root: home.appendingPathComponent("Developer", isDirectory: true))
        let open = try fixture.addWorktree("open", branch: "feature-open")
        try fixture.commit("open.txt", "work\n", in: open)
        let closed = try fixture.addWorktree("closed", branch: "feature-closed")
        try fixture.commit("closed.txt", "work\n", in: closed)
        let none = try fixture.addWorktree("none", branch: "feature-none")
        try fixture.commit("none.txt", "work\n", in: none)
        let dirty = try fixture.addWorktree("dirty", branch: "feature-dirty")
        try fixture.write("draft.txt", "not added\n", in: dirty)
        let merged = try fixture.addDetachedWorktree("merged")

        let listed = Policy.worktrees(home: home, access: .full, lister: { "" }, pullRequests: { _, _ in
            .init(byBranch: [
                "feature-open": .init(number: 3, state: .open),
                "feature-closed": .init(number: 2, state: .closed),
                "feature-dirty": .init(number: 4, state: .open),
            ])
        })

        let offered = Dictionary(uniqueKeysWithValues: listed.offered.map { ($0.worktree.lastPathComponent, $0.facts) })
        #expect(offered.keys.sorted() == ["closed", "merged", "none", "open"].sorted())
        #expect(offered[open.lastPathComponent].map(Policy.state(of:)) == .open)
        #expect(offered[closed.lastPathComponent].map(Policy.state(of:)) == .closed)
        #expect(offered[none.lastPathComponent].map(Policy.state(of:)) == .noPullRequest)
        #expect(offered[none.lastPathComponent]?.work == .notMerged)
        #expect(offered[merged.lastPathComponent].map(Policy.state(of:)) == .merged)

        #expect(listed.kept.map(\.worktree.lastPathComponent) == [dirty.lastPathComponent])
        #expect(listed.kept.first?.reason == .uncommitted)
        // Nothing shows a kept worktree (#556), so its pull request isn't filled in.
        #expect(listed.kept.first?.facts.pullRequest == nil)
    }

    /// #556: a repository whose worktrees all stay is never named to GitHub.
    @Test func aRepositoryWithOnlyKeptWorktreesIsNotAsked() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try TemporaryGitRepository(root: home.appendingPathComponent("Developer", isDirectory: true))
        let dirty = try fixture.addWorktree("dirty", branch: "feature-dirty")
        try fixture.write("draft.txt", "not added\n", in: dirty)
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])

        let listed = Policy.worktrees(home: home, access: .full, lister: { "" }, pullRequests: { path, _ in
            asked.withLock { $0.append(path) }
            return nil
        })

        #expect(listed.offered.isEmpty)
        #expect(listed.kept.map(\.reason) == [.uncommitted])
        #expect(asked.withLock { $0 }.isEmpty)
    }

    @Test func aWorktreeInUseIsKeptAndNoneIsOfferedWhenFilesCantBeRead() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try TemporaryGitRepository(root: home.appendingPathComponent("Developer", isDirectory: true))
        let busy = try fixture.addDetachedWorktree("busy")
        let listing = "p123\ncvim\nn\(busy.path)/file.txt\n"

        let inUse = Policy.worktrees(home: home, access: .full, lister: { listing }, pullRequests: { _, _ in nil })
        #expect(inUse.offered.isEmpty)
        #expect(inUse.kept.map(\.reason) == [.inUse])

        let unreadable = Policy.worktrees(home: home, access: .full, lister: { nil }, pullRequests: { _, _ in nil })
        #expect(unreadable.offered.isEmpty)
        #expect(unreadable.kept.map(\.reason) == [.unknown])
    }

    /// GitHub is asked after git's checks, with its own budget, so a slow
    /// `gh` can never cost a worktree its checks. The open-files listing is
    /// the last of git's steps, so it must come first.
    @Test func gitHubIsAskedAfterGitsChecksWithItsOwnBudget() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try TemporaryGitRepository(root: home.appendingPathComponent("Developer", isDirectory: true))
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "work\n", in: worktree)
        final class Log: @unchecked Sendable {
            private let lock = NSLock()
            private var steps: [String] = []
            func add(_ step: String) { lock.withLock { steps.append(step) } }
            var all: [String] { lock.withLock { steps } }
        }
        let log = Log()

        let listed = Policy.worktrees(
            home: home, access: .full,
            lister: { log.add("lsof"); return "" },
            budget: 30,
            pullRequests: { _, deadline in
                log.add("github")
                // Its own budget, not what git left over.
                #expect(deadline.timeIntervalSinceNow > Policy.pullRequestBudget - 5)
                return .init(byBranch: ["feature": .init(number: 8, state: .open)])
            }
        )

        #expect(log.all == ["lsof", "github"])
        #expect(listed.offered.first.map { Policy.state(of: $0.facts) } == .open)
    }

    /// A listing cut off at `gh`'s limit names the pull requests it found
    /// but can't show that a branch has none.
    @Test func aCutOffListingNeverSaysABranchHasNoPullRequest() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try TemporaryGitRepository(root: home.appendingPathComponent("Developer", isDirectory: true))
        let found = try fixture.addWorktree("found", branch: "feature-found")
        try fixture.commit("found.txt", "work\n", in: found)
        let missing = try fixture.addWorktree("missing", branch: "feature-missing")
        try fixture.commit("missing.txt", "work\n", in: missing)

        let listed = Policy.worktrees(home: home, access: .full, lister: { "" }, pullRequests: { _, _ in
            .init(byBranch: ["feature-found": .init(number: 7, state: .closed)], isComplete: false)
        })

        let facts = Dictionary(uniqueKeysWithValues: listed.offered.map { ($0.worktree.lastPathComponent, $0.facts) })
        #expect(facts[found.lastPathComponent].map(Policy.state(of:)) == .closed)
        #expect(facts[missing.lastPathComponent].map(Policy.state(of:)) == .notMerged)
    }
}

@Suite("A worktree's pull request state and its row text")
struct GitWorktreeStateTextTests {
    private typealias Policy = FinishedWorktreeScanPolicy

    private func facts(
        _ work: GitWorktreeInspector.Work?,
        _ pullRequest: GitHubPullRequests.PullRequest? = nil,
        known: Bool = true
    ) -> Policy.Facts {
        Policy.Facts(name: "wt", branch: "feature", defaultBranch: "main", work: work, pullRequest: pullRequest, pullRequestsKnown: known)
    }

    @Test func anOpenPullRequestWinsThenGitsMergeThenGitHub() {
        #expect(Policy.state(of: facts(.merged(.contained), .init(number: 1, state: .open))) == .open)
        #expect(Policy.state(of: facts(.merged(.contained), .init(number: 1, state: .closed))) == .merged)
        #expect(Policy.state(of: facts(.merged(.contained))) == .merged)
        // Merged comes from git alone: GitHub's word isn't enough (#530).
        #expect(Policy.state(of: facts(.notMerged, .init(number: 1, state: .merged))) == .notMerged)
        #expect(Policy.state(of: facts(.notMerged, .init(number: 1, state: .closed))) == .closed)
        #expect(Policy.state(of: facts(.notMerged)) == .noPullRequest)
    }

    /// With Settings' switch off, GitHub isn't asked, and git alone says
    /// merged or not merged.
    @Test func withoutGitHubOnlyGitsAnswerCounts() {
        #expect(Policy.state(of: facts(.merged(.contained), known: false)) == .merged)
        #expect(Policy.state(of: facts(.notMerged, known: false)) == .notMerged)
        #expect(Policy.state(of: facts(nil, known: false)) == .notMerged)
    }

    @Test func theRowSaysWhatHappened() {
        let squash = GitWorktreeInspector.Finish.mergedIn(commit: String(repeating: "a", count: 40))
        #expect(Policy.outcome(of: facts(.merged(squash), .init(number: 12, state: .merged)), short: true) == "#12 merged in aaaaaaa")
        #expect(Policy.outcome(of: facts(.notMerged, .init(number: 12, state: .open)), short: true) == "pull request #12 open")
        #expect(Policy.outcome(of: facts(.notMerged, .init(number: 12, state: .closed)), short: true)
            == "pull request #12 closed without merging")
        #expect(Policy.outcome(of: facts(.notMerged, .init(number: 12, state: .merged)), short: true)
            == "pull request #12 merged on GitHub, not yet in main here")
        #expect(Policy.outcome(of: facts(.notMerged), short: true) == "no pull request")
        // When GitHub wasn't read, it says what git knows, not that there is none.
        #expect(Policy.outcome(of: facts(.notMerged, known: false), short: true) == "not in main, its branch stays")
        #expect(Policy.detail(of: facts(.merged(.contained))) == "Branch feature · already in main")
    }
}

@Suite("Pull requests read from gh")
struct GitHubPullRequestsTests {
    @Test func onlyGitHubRemotesGiveASlug() {
        #expect(GitHubPullRequests.gitHubSlug(fromRemoteURL: "https://github.com/me/repo.git") == "me/repo")
        #expect(GitHubPullRequests.gitHubSlug(fromRemoteURL: "https://github.com/me/repo") == "me/repo")
        #expect(GitHubPullRequests.gitHubSlug(fromRemoteURL: "git@github.com:me/my.repo.git") == "me/my.repo")
        #expect(GitHubPullRequests.gitHubSlug(fromRemoteURL: "ssh://git@github.com/me/repo/") == "me/repo")
        #expect(GitHubPullRequests.gitHubSlug(fromRemoteURL: "https://gitlab.com/me/repo.git") == nil)
        #expect(GitHubPullRequests.gitHubSlug(fromRemoteURL: "https://github.com.evil.com/me/repo") == nil)
        #expect(GitHubPullRequests.gitHubSlug(fromRemoteURL: "https://github.com/me/repo/extra") == nil)
        #expect(GitHubPullRequests.gitHubSlug(fromRemoteURL: "https://github.com/me/--repo;rm") == nil)
        #expect(GitHubPullRequests.gitHubSlug(fromRemoteURL: "https://github.com/../repo") == nil)
    }

    @Test func theNewestPullRequestPerBranchWinsAndForksAreLeftOut() throws {
        let listing = """
        [{"headRefName":"feature","isCrossRepository":false,"number":5,"state":"CLOSED"},
         {"headRefName":"feature","isCrossRepository":false,"number":9,"state":"OPEN"},
         {"headRefName":"main","isCrossRepository":true,"number":11,"state":"OPEN"},
         {"headRefName":"other","isCrossRepository":false,"number":2,"state":"MERGED"},
         {"headRefName":"odd","isCrossRepository":false,"number":3,"state":"DRAFTISH"}]
        """
        let found = try #require(GitHubPullRequests.latestByBranch(inListing: Data(listing.utf8)))
        #expect(found == [
            "feature": .init(number: 9, state: .open),
            "other": .init(number: 2, state: .merged),
        ])
        #expect(GitHubPullRequests.latestByBranch(inListing: Data("not json".utf8)) == nil)
        #expect(GitHubPullRequests.listing(from: Data(listing.utf8))?.isComplete == true)
        // As many entries as asked for, forks included: there may be more.
        #expect(GitHubPullRequests.listing(from: Data(listing.utf8), limit: 5)?.isComplete == false)
    }

    /// Turning the switch off part way through a scan stops the lookups that
    /// haven't started.
    @Test func aLookupChecksTheSwitchAgainBeforeEachRepository() {
        final class Reads: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func read() -> Int { lock.withLock { count += 1; return count } }
            var total: Int { lock.withLock { count } }
        }
        let reads = Reads()
        let lookup = GitHubPullRequests.lookup(enabled: true, stillEnabled: { reads.read() < 0 })
        #expect(lookup("/nonexistent", .distantFuture) == nil)
        #expect(lookup("/nonexistent", .distantFuture) == nil)
        #expect(reads.total == 2)
    }

    @Test func nothingIsReadWithoutGHOrAGitHubRemote() throws {
        #expect(GitHubPullRequests.installedGH(paths: ["/nonexistent/gh"]) == nil)
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        #expect(GitHubPullRequests.pullRequests(forRepository: fixture.repo.path, gh: "/usr/bin/true") == nil)
    }

    /// Asking GitHub sends it repository names, so it is off until the user
    /// turns it on, and off means nothing is asked at all.
    @Test func gitHubIsAskedOnlyAfterTheSwitchIsTurnedOn() {
        let throwaway = ThrowawayDefaults()
        #expect(!GitHubPullRequests.isEnabled(userDefaults: throwaway.defaults))
        throwaway.defaults.set(true, forKey: GitHubPullRequests.userDefaultsKey)
        #expect(GitHubPullRequests.isEnabled(userDefaults: throwaway.defaults))
        #expect(GitHubPullRequests.lookup(enabled: false)("/nonexistent", .distantFuture) == nil)
    }

    /// The scan's own default asks nothing either, so each row says only what
    /// git knows.
    @Test func theScanAsksNothingByDefault() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try TemporaryGitRepository(root: home.appendingPathComponent("Developer", isDirectory: true))
        try fixture.git("remote", "add", "origin", "https://github.com/example/repo.git")
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "work\n", in: worktree)

        let listed = FinishedWorktreeScanPolicy.worktrees(home: home, access: .full, lister: { "" })

        let facts = try #require(listed.offered.first?.facts)
        #expect(!facts.pullRequestsKnown)
        #expect(FinishedWorktreeScanPolicy.state(of: facts) == .notMerged)
    }

    /// The card's Ask GitHub… opens Settings with the switch picked out, and
    /// only then: Settings opened any other way has nothing to flash.
    @Test @MainActor func askingOpensSettingsAtTheSwitch() {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        #expect(store.settingsSpotlight == nil)

        store.openSettings(at: .pullRequestsFromGitHub)

        #expect(store.selectedTab == .settings)
        #expect(store.settingsSpotlight == .pullRequestsFromGitHub)
    }

    @Test func ghRunsWithoutTheAppsGitOrGitHubVariables() {
        let environment = GitHubPullRequests.environment()
        #expect(!environment.keys.contains { $0.hasPrefix("GIT_") || $0 == "GITHUB_TOKEN" })
        #expect(environment["GH_PROMPT_DISABLED"] == "1")
    }
}

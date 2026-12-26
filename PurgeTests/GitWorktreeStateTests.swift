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

@Suite("The scan sorts every worktree into offered and kept, and GitHub is asked only about offered ones")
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

        let listed = Policy.worktrees(home: home, access: .full, lister: { "" })
        let facts = Policy.pullRequestFacts(of: listed.offered) { _, _, _ in
            .init(byBranch: [
                "feature-open": .init(number: 3, state: .open),
                "feature-closed": .init(number: 2, state: .closed),
                "feature-dirty": .init(number: 4, state: .open),
            ])
        }

        #expect(facts.keys.sorted() == listed.offered.map(\.worktree.path))
        let offered = Dictionary(uniqueKeysWithValues: facts.map { (URL(fileURLWithPath: $0).lastPathComponent, $1) })
        #expect(offered.keys.sorted() == ["closed", "merged", "none", "open"].sorted())
        #expect(offered[open.lastPathComponent].map(Policy.state(of:)) == .open)
        #expect(offered[closed.lastPathComponent].map(Policy.state(of:)) == .closed)
        #expect(offered[none.lastPathComponent].map(Policy.state(of:)) == .noPullRequest)
        #expect(offered[none.lastPathComponent]?.work == .notMerged)
        #expect(offered[merged.lastPathComponent].map(Policy.state(of:)) == .merged)

        #expect(listed.kept.map(\.worktree.lastPathComponent) == [dirty.lastPathComponent])
        #expect(listed.kept.first?.reason == .uncommitted)
        // Nothing shows a kept worktree (#556), so its pull request isn't filled in.
        #expect(facts[dirty.path] == nil)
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

        let listed = Policy.worktrees(home: home, access: .full, lister: { "" })
        let facts = Policy.pullRequestFacts(of: listed.offered) { path, _, _ in
            asked.withLock { $0.append(path) }
            return nil
        }

        #expect(facts.isEmpty)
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

        let inUse = Policy.worktrees(home: home, access: .full, lister: { listing })
        #expect(inUse.offered.isEmpty)
        #expect(inUse.kept.map(\.reason) == [.inUse])

        let unreadable = Policy.worktrees(home: home, access: .full, lister: { nil })
        #expect(unreadable.offered.isEmpty)
        #expect(unreadable.kept.map(\.reason) == [.unknown])
    }

    /// The rows are complete before GitHub is asked anything: it only fills
    /// in their pull requests, and one it gave no answer for keeps what git
    /// said. Each repository is asked once, for the branches its rows need.
    @Test func gitHubIsAskedOncePerRepositoryAndNeverDecidesARow() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try TemporaryGitRepository(root: home.appendingPathComponent("Developer", isDirectory: true))
        for name in ["one", "two"] {
            let worktree = try fixture.addWorktree(name, branch: "feature-\(name)")
            try fixture.commit("\(name).txt", "work\n", in: worktree)
        }
        _ = try fixture.addDetachedWorktree("detached")

        let offered = Policy.worktrees(home: home, access: .full, lister: { "" }).offered
        #expect(offered.count == 3)
        #expect(offered.allSatisfy { !$0.facts.pullRequestsKnown })

        let asked = OSAllocatedUnfairLock<[Set<String>]>(initialState: [])
        let unanswered = Policy.pullRequestFacts(of: offered) { _, branches, deadline in
            asked.withLock { $0.append(branches) }
            #expect(deadline.timeIntervalSinceNow > Policy.pullRequestBudget - 5)
            return nil
        }
        #expect(asked.withLock { $0 } == [["feature-one", "feature-two"]])
        #expect(unanswered.isEmpty)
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

        let listed = Policy.worktrees(home: home, access: .full, lister: { "" })
        let facts = Policy.pullRequestFacts(of: listed.offered) { _, _, _ in
            .init(byBranch: ["feature-found": .init(number: 7, state: .closed)], isComplete: false)
        }

        let byName = Dictionary(uniqueKeysWithValues: facts.map { (URL(fileURLWithPath: $0).lastPathComponent, $1) })
        #expect(byName[found.lastPathComponent].map(Policy.state(of:)) == .closed)
        #expect(byName[missing.lastPathComponent].map(Policy.state(of:)) == .notMerged)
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
        let lookup = GitHubPullRequests.lookup(gh: "/usr/bin/true", stillEnabled: { reads.read() < 0 })
        #expect(lookup("/nonexistent", [], .distantFuture) == nil)
        #expect(lookup("/nonexistent", [], .distantFuture) == nil)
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
    @Test func gitHubIsAskedOnlyAfterTheSwitchIsTurnedOn() async throws {
        let throwaway = ThrowawayDefaults()
        #expect(!GitHubPullRequests.isEnabled(userDefaults: throwaway.defaults))
        throwaway.defaults.set(true, forKey: GitHubPullRequests.userDefaultsKey)
        #expect(GitHubPullRequests.isEnabled(userDefaults: throwaway.defaults))

        let gh = try FakeGH()
        defer { gh.remove() }
        let off = await FinishedWorktreeScanPolicy.pullRequestFacts(of: gh.found(branch: "feature"), gh: gh.path, stillEnabled: { false })
        #expect(off.isEmpty)
        #expect(gh.limits.isEmpty)
        let on = await FinishedWorktreeScanPolicy.pullRequestFacts(of: gh.found(branch: "feature"), gh: gh.path, stillEnabled: { true })
        #expect(on.count == 1)
        #expect(gh.limits == [100])
    }

    /// A newer scan cancels the lookups of the one before it.
    @Test @MainActor func aCancelledScanStartsNoMoreLookups() async throws {
        let gh = try FakeGH()
        defer { gh.remove() }
        let found = gh.found(branch: "feature")
        let path = gh.path
        // Cancelled before its first turn, which needs this actor.
        let task = Task { @MainActor in
            await FinishedWorktreeScanPolicy.pullRequestFacts(of: found, gh: path, stillEnabled: { true })
        }
        task.cancel()
        _ = await task.value
        #expect(gh.limits.isEmpty)
    }

    /// The newest hundred answer in half a second and nearly always hold the
    /// branches checked out here, so the slow full listing runs only when one
    /// is missing from a listing that was cut off.
    @Test(arguments: [
        (100, "branch-7", [100]),
        (100, "branch-500", [100, 1000]),
        (99, "branch-500", [100]),
    ])
    func theFullListingIsAskedForOnlyWhenABranchIsMissing(listed: Int, branch: String, limits: [Int]) throws {
        let gh = try FakeGH(first: listed, all: 600)
        defer { gh.remove() }
        let listing = try #require(GitHubPullRequests.lookup(gh: gh.path, stillEnabled: { true })(gh.repository, [branch], .distantFuture))
        #expect(gh.limits == limits)
        #expect((listing.byBranch[branch] != nil) == (listed == 100))
        #expect(listing.isComplete == (limits != [100] || listed < 100))
    }

    @Test func theNewestStandWhenTheFullListingFails() throws {
        let gh = try FakeGH(first: 100, all: nil)
        defer { gh.remove() }
        let lookup = GitHubPullRequests.lookup(gh: gh.path, stillEnabled: { true })
        let listing = try #require(lookup(gh.repository, ["branch-7", "branch-500"], .distantFuture))
        #expect(gh.limits == [100, 1000])
        #expect(listing.byBranch["branch-7"] != nil)
        #expect(!listing.isComplete)
    }

    /// The network can come back between two lookups, and an open pull request
    /// that goes unasked would leave its worktree under Merged. So a failed
    /// lookup never keeps the next repository from being asked.
    @Test(arguments: ["error connecting to api.github.com", "To get started with GitHub CLI, please run:  gh auth login"])
    func aFailedLookupStopsNoOther(failure: String) throws {
        let gh = try FakeGH(failure: failure)
        defer { gh.remove() }
        let lookup = GitHubPullRequests.lookup(gh: gh.path, stillEnabled: { true })
        for _ in 0..<8 { #expect(lookup(gh.repository, ["feature"], .distantFuture) == nil) }
        #expect(gh.limits.count == 8)
    }

    /// The lookups share one deadline, no later than when `gh` was given up on
    /// before the rows showed first. A run that hangs uses up what is left of
    /// it, the first listing or the full one, and then no other starts.
    @Test(arguments: [nil, 100])
    func noLookupStartsOnceOneHasUsedUpTheTime(first: Int?) throws {
        #expect(FinishedWorktreeScanPolicy.pullRequestBudget == GitHubPullRequests.timeout)
        let gh = try FakeGH(first: first, all: nil, hangs: true)
        defer { gh.remove() }
        let lookup = GitHubPullRequests.lookup(gh: gh.path, stillEnabled: { true })
        let deadline = Date().addingTimeInterval(3)
        let listing = lookup(gh.repository, ["branch-500"], deadline)
        #expect(listing?.isComplete != true)
        let asked = gh.limits
        #expect(asked.count <= (first == nil ? 1 : 2))
        #expect(Date() >= deadline)
        #expect(lookup(gh.repository, ["branch-500"], deadline) == nil)
        #expect(gh.limits == asked)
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

/// A `gh` that logs the limit of each run and prints what the test gives it,
/// with a repository that has a GitHub remote. It never uses the network.
private struct FakeGH {
    private let fixture: TemporaryGitRepository
    private let folder: URL
    var path: String { folder.appendingPathComponent("gh").path }
    var repository: String { fixture.repo.path }

    /// `first` pull requests for the first run, `all` for the one with the
    /// full limit, on branches `branch-0` and up. Nil makes that run fail, or
    /// with `hangs` never end.
    init(first: Int? = 1, all: Int? = 1, failure: String? = nil, hangs: Bool = false) throws {
        fixture = try TemporaryGitRepository.make()
        try fixture.git("remote", "add", "origin", "https://github.com/example/repo.git")
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("purge-gh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, count) in [("first", first), ("all", all)] {
            guard let count, failure == nil else { continue }
            let entries = (0..<count).map {
                #"{"headRefName":"branch-\#($0)","isCrossRepository":false,"number":\#(2000 - $0),"state":"OPEN"}"#
            }
            try Data("[\(entries.joined(separator: ","))]".utf8).write(to: folder.appendingPathComponent(name))
        }
        if let failure { try Data(failure.utf8).write(to: folder.appendingPathComponent("failure")) }
        // `gh pr list --repo R --state all --limit N …`: the eighth word is N.
        try Data("""
        #!/bin/sh
        cd '\(folder.path)' || exit 1
        echo "$8" >> limits
        if [ -f failure ]; then cat failure >&2; exit 1; fi
        name=all
        if [ "$8" = \(GitHubPullRequests.firstLimit) ]; then name=first; fi
        if [ ! -f "$name" ] && [ \(hangs) = true ]; then exec sleep 60; fi
        exec cat "$name"
        """.utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    /// The limit each run asked for, in order.
    var limits: [Int] {
        let text = (try? String(contentsOf: folder.appendingPathComponent("limits"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { Int($0) }
    }

    func found(branch: String) -> [FinishedWorktreeScanPolicy.Found] {
        [.init(
            worktree: URL(fileURLWithPath: repository + "-worktree"),
            facts: .init(name: "wt", branch: branch, defaultBranch: "main", work: .notMerged),
            repository: repository
        )]
    }

    func remove() {
        fixture.remove()
        try? FileManager.default.removeItem(at: folder)
    }
}

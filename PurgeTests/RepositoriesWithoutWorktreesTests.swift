import Foundation
import os
import Testing
@testable import Purge

/// The scan runs git only in a repository that may have a linked worktree.
/// Each kind of repository here is made by git itself, and skipping one is
/// right only when `git worktree list` names nothing but the main checkout.
@Suite("The scan skips only repositories that certainly have no linked worktree")
struct RepositoriesWithoutWorktreesTests {
    private typealias Policy = FinishedWorktreeScanPolicy

    private func mayHave(_ repository: URL, networkMounts: Set<String> = []) -> Bool {
        Policy.mayHaveLinkedWorktrees(repository.path, networkMounts: networkMounts)
    }

    /// How many linked worktrees git lists.
    private func linked(_ repository: URL) throws -> Int {
        try #require(GitWorktreeInspector.worktrees(ofRepository: repository.path)).count - 1
    }

    private func remake(_ folder: URL) throws {
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Skipped

    @Test func aRepositoryThatNeverHadOneIsSkipped() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        #expect(!mayHave(fixture.repo))
        #expect(try linked(fixture.repo) == 0)

        try fixture.git("checkout", "-q", "--detach")
        #expect(!mayHave(fixture.repo))
        #expect(try linked(fixture.repo) == 0)
    }

    @Test func aRepositoryWhoseLastOneIsGoneIsSkipped() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let first = try fixture.addDetachedWorktree("first")
        let second = try fixture.addDetachedWorktree("second")

        try fixture.git("worktree", "remove", first.path)
        #expect(mayHave(fixture.repo))

        // Deleted by hand it is still listed, until git prunes it.
        try FileManager.default.removeItem(at: second)
        #expect(mayHave(fixture.repo))
        #expect(try linked(fixture.repo) == 1)
        try fixture.git("worktree", "prune")
        #expect(!mayHave(fixture.repo))
        #expect(try linked(fixture.repo) == 0)

        // The clean moves an entry to the Trash and leaves the folder behind.
        try remake(fixture.repo.appendingPathComponent(".git/worktrees"))
        #expect(!mayHave(fixture.repo))
        #expect(try linked(fixture.repo) == 0)
    }

    // MARK: Asked

    @Test func everyKindOfLinkedWorktreeIsAskedAbout() throws {
        func check(_ kind: String, _ change: (TemporaryGitRepository) throws -> Void) throws {
            let fixture = try TemporaryGitRepository.make()
            defer { fixture.remove() }
            try change(fixture)
            #expect(mayHave(fixture.repo), "\(kind)")
            #expect(try linked(fixture.repo) == 1, "\(kind)")
        }
        try check("on a branch") { _ = try $0.addWorktree("wt", branch: "feature") }
        try check("detached") { _ = try $0.addDetachedWorktree("wt") }
        try check("locked") {
            let worktree = try $0.addDetachedWorktree("wt")
            try $0.git("worktree", "lock", worktree.path)
        }
        try check("moved by git") {
            let worktree = try $0.addDetachedWorktree("wt")
            try $0.git("worktree", "move", worktree.path, $0.root.path + "/moved")
        }
        try check("moved by hand") {
            let worktree = try $0.addDetachedWorktree("wt")
            try FileManager.default.moveItem(at: worktree, to: $0.root.appendingPathComponent("moved"))
        }
        // Git before 2.48 ignores the setting and writes full paths.
        try check("relative paths") {
            try $0.git("-c", "worktree.useRelativePaths=true", "worktree", "add", "-q", "--detach", $0.root.path + "/wt")
        }
        try check("inside the main checkout") {
            try $0.git("worktree", "add", "-q", "--detach", $0.repo.path + "/.claude/worktrees/wt")
        }
    }

    /// Any entry counts, even one that is not git's.
    @Test func aStrayFileInTheFolderIsAskedAbout() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try remake(fixture.repo.appendingPathComponent(".git/worktrees"))
        try fixture.write(".git/worktrees/.DS_Store", "")
        #expect(mayHave(fixture.repo))
    }

    @Test func aGitEntryThatIsNotAFolderIsAskedAbout() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addDetachedWorktree("wt")
        #expect(mayHave(worktree))

        let other = try TemporaryGitRepository(root: fixture.root.appendingPathComponent("other", isDirectory: true))
        try other.git("-c", "protocol.file.allow=always", "submodule", "add", "-q", fixture.repo.path, "module")
        #expect(mayHave(other.repo.appendingPathComponent("module")))

        let separate = fixture.root.appendingPathComponent("separate", isDirectory: true)
        try fixture.git("init", "-q", "--separate-git-dir", fixture.root.path + "/elsewhere", separate.path)
        #expect(mayHave(separate))

        let bare = fixture.root.appendingPathComponent("bare.git", isDirectory: true)
        try fixture.git("clone", "-q", "--bare", fixture.repo.path, bare.path)
        #expect(mayHave(bare))

        let link = fixture.root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: link, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: link.appendingPathComponent(".git"), withDestinationURL: other.repo.appendingPathComponent(".git")
        )
        #expect(mayHave(link))

        #expect(mayHave(fixture.root.appendingPathComponent("missing")))
    }

    /// `commondir` sends git to another repository's worktrees.
    @Test func aGitFolderThatNamesAnotherOneIsAskedAbout() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        _ = try fixture.addDetachedWorktree("wt")
        let other = try TemporaryGitRepository(root: fixture.root.appendingPathComponent("other", isDirectory: true))
        #expect(!mayHave(other.repo))

        try other.write(".git/commondir", fixture.repo.path + "/.git\n")
        #expect(mayHave(other.repo))
        #expect(try linked(other.repo) == 1)
    }

    /// Git passes over a `.git` it doesn't accept and uses the repository
    /// around it, which here has a worktree.
    @Test func aGitFolderGitPassesOverIsAskedAbout() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        _ = try fixture.addDetachedWorktree("wt")
        let inner = try TemporaryGitRepository(root: fixture.repo.appendingPathComponent("inner", isDirectory: true))
        #expect(!mayHave(inner.repo))
        #expect(try linked(inner.repo) == 0)

        let git = inner.repo.appendingPathComponent(".git")
        for name in ["HEAD", "objects", "refs"] {
            let item = git.appendingPathComponent(name)
            let aside = git.appendingPathComponent(name + "-aside")
            try FileManager.default.moveItem(at: item, to: aside)
            #expect(mayHave(inner.repo), "without \(name)")
            #expect(try linked(inner.repo) == 1, "without \(name)")
            try FileManager.default.moveItem(at: aside, to: item)
        }
        try inner.write(".git/HEAD", "")
        #expect(mayHave(inner.repo))
        #expect(try linked(inner.repo) == 1)

        // On a commit, not a branch: git takes it only at the very start.
        let commit = String(repeating: "a", count: 40)
        try inner.write(".git/HEAD", "\n\(commit)\n")
        #expect(mayHave(inner.repo))
        #expect(try linked(inner.repo) == 1)
        try inner.write(".git/HEAD", "\(commit)\n")
        #expect(!mayHave(inner.repo))
        #expect(try linked(inner.repo) == 0)
    }

    @Test func aFolderThatCantBeReadIsAskedAbout() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let fm = FileManager.default
        let git = fixture.repo.appendingPathComponent(".git")
        let worktrees = git.appendingPathComponent("worktrees")
        let empty = fixture.root.appendingPathComponent("empty", isDirectory: true)
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)

        try fm.createSymbolicLink(at: worktrees, withDestinationURL: empty)
        #expect(mayHave(fixture.repo))
        try fm.removeItem(at: worktrees)
        try Data().write(to: worktrees)
        #expect(mayHave(fixture.repo))
        try remake(worktrees)
        #expect(!mayHave(fixture.repo))

        for folder in [worktrees, git] {
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
            #expect(mayHave(fixture.repo), "\(folder.lastPathComponent)")
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }
        #expect(!mayHave(fixture.repo))
    }

    /// Git gives up on a drive that stops answering. A read from here can't.
    @Test func aRepositoryOnANetworkDriveIsAskedAbout() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        #expect(mayHave(fixture.repo, networkMounts: [fixture.root.path]))
        #expect(!mayHave(fixture.repo, networkMounts: [fixture.root.path + "/other"]))
        for folder in ["/.git", "/.git/worktrees", "/.git/objects"] {
            #expect(mayHave(fixture.repo, networkMounts: [fixture.repo.path + folder]), "\(folder)")
        }
        #expect(!mayHave(fixture.repo, networkMounts: [fixture.repo.path + "/assets"]))
    }

    // MARK: The scan

    /// Counts the repositories git is run in. Reading every one took 5 runs
    /// each, and a home full of them ran the scan out of time.
    @Test func gitRunsOnlyInRepositoriesWithAWorktree() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let developer = home.appendingPathComponent("Developer", isDirectory: true)
        for name in ["a", "c", "d"] {
            _ = try TemporaryGitRepository(root: developer.appendingPathComponent(name, isDirectory: true))
        }
        let fixture = try TemporaryGitRepository(root: developer.appendingPathComponent("b", isDirectory: true))

        func scan() -> (read: [String], rows: [String]) {
            let read = OSAllocatedUnfairLock<[String]>(initialState: [])
            let listed = Policy.worktrees(home: home, access: .full, repositoryFacts: { path, deadline in
                read.withLock { $0.append(path) }
                return GitWorktreeInspector.repository(at: path, deadline: deadline)
            }, lister: { "" })
            return (read.withLock { $0 }, listed.offered.map(\.worktree.lastPathComponent))
        }

        #expect(Policy.repositories(home: home, access: .full).count == 4)
        #expect(scan().read.isEmpty)

        // A worktree made since is found by the next scan.
        _ = try fixture.addDetachedWorktree("done")
        let after = scan()
        #expect(after.read.map { FileIdentity(path: $0) } == [FileIdentity(path: fixture.repo.path)])
        #expect(after.rows == ["done"])
    }
}

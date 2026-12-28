import Foundation
import Testing
@testable import Purge

/// Purge runs git by itself in repositories it finds, so nothing a repository's
/// own config names may ever run. Each fixture plants a program that leaves a
/// marker file, then runs the calls the scans make.
@Suite("git never runs a program that a repository's own files name")
struct HostileRepositoryTests {
    private typealias Inspector = GitWorktreeInspector

    /// A program that leaves `marker` behind and fails.
    private struct Plant {
        let program: URL
        let marker: URL
        var ran: Bool { FileManager.default.fileExists(atPath: marker.path) }

        init(in root: URL, name: String = "planted") throws {
            program = root.appendingPathComponent("\(name).sh")
            marker = root.appendingPathComponent("\(name)-ran")
            try Data("#!/bin/sh\n: > '\(marker.path)'\ncat 2>/dev/null\nexit 1\n".utf8).write(to: program)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        }
    }

    private func finish(_ fixture: TemporaryGitRepository, _ worktree: URL) throws -> Inspector.Finish? {
        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        return Inspector.finish(of: try entry(fixture, worktree), in: repository)
    }

    private func entry(_ fixture: TemporaryGitRepository, _ worktree: URL) throws -> Inspector.Entry {
        let entries = try #require(Inspector.worktrees(ofRepository: fixture.repo.path))
        let identity = try #require(FileIdentity(path: worktree.path))
        return try #require(entries.first { FileIdentity(path: $0.path) == identity })
    }

    /// Changes a file's date, so git has to read it again.
    private func makeStatDirty(_ file: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
    }

    // MARK: Filters

    /// The check read the config as strict text. One value that isn't UTF-8
    /// turned the listing into nothing, and nothing reads as no filters.
    @Test func aFilterBehindAValueThatIsNotUTF8IsStillSeen() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let plant = try Plant(in: fixture.root)
        try fixture.git("config", "filter.x.clean", plant.program.path)
        let config = fixture.repo.appendingPathComponent(".git/config")
        try (Data(contentsOf: config) + Data("[filter \"y\"]\n\tsmudge = ".utf8) + Data([0xFF, 0x0A])).write(to: config)
        try fixture.write(".git/info/attributes", "*.txt filter=x\n")
        try makeStatDirty(fixture.repo.appendingPathComponent("file.txt"))

        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .unknown)
        #expect(!Inspector.mayRunGit(in: fixture.repo.path))
        #expect(!plant.ran)
    }

    /// In a UTF-8 locale `git config` can't match a key that isn't UTF-8, and
    /// said there was no filter.
    @Test func aFilterWhoseNameIsNotUTF8IsStillSeen() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let plant = try Plant(in: fixture.root)
        let config = fixture.repo.appendingPathComponent(".git/config")
        try (Data(contentsOf: config) + Data("[filter \"".utf8) + Data([0xFF]) + Data("\"]\n\tclean = \(plant.program.path)\n".utf8))
            .write(to: config)
        let attributes = fixture.repo.appendingPathComponent(".git/info/attributes")
        try fixture.write(".git/info/attributes", "")
        try (Data("*.txt filter=".utf8) + Data([0xFF, 0x0A])).write(to: attributes)
        try makeStatDirty(fixture.repo.appendingPathComponent("file.txt"))

        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .unknown)
        #expect(!Inspector.mayRunGit(in: fixture.repo.path))
        #expect(!plant.ran)
    }

    /// The user's own Git LFS filter is allowed, and it runs these.
    @Test(arguments: ["lfs.extension.x.clean", "lfs.customtransfer.x.path"])
    func whatGitLFSWouldRunStopsEverything(key: String) throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        // An ordinary LFS repository has this one.
        try fixture.git("config", "lfs.repositoryformatversion", "0")
        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .clean)
        try fixture.git("config", key, "/bin/true")
        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .unknown)
        #expect(!Inspector.mayRunGit(in: fixture.repo.path))
    }

    /// A repository inside a worktree, added without a `.gitmodules` file, has
    /// config the outer check never reads. `git status` runs git in it.
    @Test func aFilterInAnEmbeddedRepositoryIsNotRun() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let plant = try Plant(in: fixture.root)
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        let inner = worktree.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try fixture.git(in: inner, "init", "-q")
        try fixture.commit("a.txt", "a\n", in: inner)
        try fixture.git(in: worktree, "add", "inner")
        try fixture.git(in: worktree, "commit", "-q", "-m", "embed")
        try fixture.git(in: inner, "config", "filter.x.clean", plant.program.path)
        try fixture.write(".git/info/attributes", "*.txt filter=x\n", in: inner)
        try makeStatDirty(inner.appendingPathComponent("a.txt"))

        #expect(Inspector.cleanliness(worktree.path) == .changed)
        #expect(!plant.ran)
        #expect(GitStatusChecker.invokeGit(repository: worktree) == .clean)
        #expect(!plant.ran)
    }

    /// A worktree made from a commit that holds another repository gets an empty
    /// folder for it. Git says nothing about files put there.
    @Test func filesInAnotherRepositorysEmptyFolderKeepTheWorktree() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let head = try fixture.git("rev-parse", "HEAD")
        try fixture.git("update-index", "--add", "--cacheinfo", "160000,\(head),inner")
        try fixture.git("commit", "-q", "-m", "embed")
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.write("inner/work.txt", "unsaved\n", in: worktree)
        #expect(try fixture.git(in: worktree, "status", "--porcelain") == "", "git says nothing")

        #expect(Inspector.cleanliness(worktree.path) == .changed)
        #expect(try finish(fixture, worktree) == nil)
        #expect(Inspector.holdsGitlink("HEAD", in: worktree.path) == true)
        #expect(Inspector.holdsGitlink(head, in: worktree.path) == false)
        #expect(Inspector.holdsGitlink(String(repeating: "1", count: 40), in: worktree.path) == nil)
    }

    /// The repository's config can point git at another folder that is clean, or
    /// have status leave untracked files out.
    @Test func configCannotHideWhatChanged() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        let clean = fixture.root.appendingPathComponent("clean", isDirectory: true)
        try FileManager.default.createDirectory(at: clean, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: worktree.appendingPathComponent("file.txt"), to: clean.appendingPathComponent("file.txt")
        )
        try fixture.git("config", "extensions.worktreeConfig", "true")
        try fixture.git(in: worktree, "config", "--worktree", "core.worktree", clean.path)
        #expect(Inspector.cleanliness(worktree.path) == .clean)
        try fixture.write("file.txt", "edited\n", in: worktree)
        #expect(Inspector.cleanliness(worktree.path) == .changed)

        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .clean)
        try fixture.git("config", "status.showUntrackedFiles", "no")
        try fixture.write("new.txt", "new\n")
        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .dirty)
        try FileManager.default.removeItem(at: fixture.repo.appendingPathComponent("new.txt"))
        try fixture.git("config", "--worktree", "core.worktree", clean.path)
        try fixture.write("file.txt", "edited\n")
        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .dirty)
    }

    /// `ls-files` lists only what is under the folder it runs in, as seen from the
    /// folder git was pointed at. From one above the worktree that is nothing, and
    /// nothing reads as no hidden edits.
    @Test(arguments: ["--assume-unchanged", "--skip-worktree"])
    func configCannotHideAFileMarkedToBeSkipped(flag: String) throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.git(in: worktree, "update-index", flag, "file.txt")
        try fixture.write("file.txt", "edited\n", in: worktree)
        try fixture.git("config", "extensions.worktreeConfig", "true")
        try fixture.git(in: worktree, "config", "--worktree", "core.worktree", worktree.deletingLastPathComponent().path)

        #expect(Inspector.cleanliness(worktree.path) == .changed)
        #expect(try finish(fixture, worktree) == nil)
    }

    // MARK: Signatures

    /// `log.showSignature` makes `git log`, and `git stash list` with it, start
    /// `gpg.program` for each signed commit.
    @Test(.enabled(if: GitWorktreeInspector.supportsMergeTree(GitWorktreeInspector.installedVersion)))
    func theSignatureProgramIsNotRun() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let plant = try Plant(in: fixture.root)
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.squashMerge("feature")

        // The squash commit again, with a signature nobody can check.
        let lines = try fixture.git("cat-file", "commit", "HEAD").components(separatedBy: "\n")
        let headerEnd = try #require(lines.firstIndex(of: ""))
        let signature = ["gpgsig -----BEGIN PGP SIGNATURE-----", " ", " iQ==", " -----END PGP SIGNATURE-----"]
        let signed = (lines[..<headerEnd] + signature + lines[headerEnd...]).joined(separator: "\n") + "\n"
        let commit = try fixture.git(input: Data(signed.utf8), "hash-object", "-t", "commit", "-w", "--stdin")
        try fixture.git("update-ref", "refs/heads/main", commit)
        for key in ["gpg.program", "gpg.openpgp.program", "gpg.ssh.program", "gpg.x509.program"] {
            try fixture.git("config", key, plant.program.path)
        }
        try fixture.git("config", "log.showSignature", "true")

        #expect(try finish(fixture, worktree) == .mergedIn(commit: commit))
        #expect(!plant.ran)
    }

    // MARK: Partial clones

    /// A partial clone fetches an object it lacks, and the fetch runs the
    /// repository's own `core.sshCommand`.
    @Test func aPartialCloneDoesNotFetch() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let plant = try Plant(in: fixture.root)
        try fixture.git("config", "core.repositoryFormatVersion", "1")
        try fixture.git("config", "extensions.partialClone", "origin")
        try fixture.git("config", "remote.origin.url", "ssh://nobody@localhost.invalid/x")
        try fixture.git("config", "remote.origin.promisor", "true")
        try fixture.git("config", "core.sshCommand", plant.program.path)

        // The default branch is a commit the repository doesn't have.
        let origin = fixture.repo.appendingPathComponent(".git/refs/remotes/origin", isDirectory: true)
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        try Data("ref: refs/remotes/origin/main\n".utf8).write(to: origin.appendingPathComponent("HEAD"))
        try Data((String(repeating: "1", count: 40) + "\n").utf8).write(to: origin.appendingPathComponent("main"))
        #expect(Inspector.repository(at: fixture.repo.path) == nil)
        #expect(!plant.ran)

        // The commit checked out has lost its tree, which `git status` reads.
        let tree = try fixture.git("rev-parse", "HEAD^{tree}")
        try FileManager.default.removeItem(
            at: fixture.repo.appendingPathComponent(".git/objects/\(tree.prefix(2))/\(tree.dropFirst(2))")
        )
        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .unknown)
        #expect(!plant.ran)
    }

    // MARK: Everything else

    /// The other keys and files that can name a program, each with one of its
    /// own. None may run, and the worktree still gets its answer.
    @Test(.enabled(if: GitWorktreeInspector.supportsMergeTree(GitWorktreeInspector.installedVersion)))
    func noOtherConfiguredProgramRuns() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.commit("file.txt", "one\nTWO\nthree\n", in: worktree)
        try fixture.squashMerge("feature")
        try fixture.write("file.txt", "stashed\n")
        try fixture.git("stash", "push", "-q", "-m", "on main")

        var plants: [String: Plant] = [:]
        let keys = [
            "core.pager", "core.editor", "core.sshCommand", "core.askPass", "core.gitProxy", "core.fsmonitor",
            "core.alternateRefsCommand", "sequence.editor", "credential.helper", "uploadpack.packObjectsHook",
            "diff.external", "diff.x.command", "diff.x.textconv", "pager.log", "pager.status", "pager.diff",
            "gpg.program", "trailer.x.command", "interactive.diffFilter", "web.browser",
        ]
        for key in keys {
            plants[key] = try Plant(in: fixture.root, name: key)
        }
        for command in ["status", "log", "diff", "config", "stash", "worktree", "merge-tree", "rev-parse"] {
            plants["alias.\(command)"] = try Plant(in: fixture.root, name: "alias.\(command)")
        }
        let hooks = fixture.root.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        for hook in ["post-index-change", "reference-transaction", "post-checkout", "fsmonitor-watchman"] {
            let plant = try Plant(in: fixture.root, name: hook)
            try FileManager.default.copyItem(at: plant.program, to: hooks.appendingPathComponent(hook))
            plants[hook] = plant
        }
        for (key, plant) in plants where key.contains(".") {
            try fixture.git("config", key, (key.hasPrefix("alias.") ? "!" : "") + plant.program.path)
        }
        try fixture.git("config", "core.hooksPath", hooks.path)
        // Since Git 2.54 config can name a hook by itself.
        let configHook = try Plant(in: fixture.root, name: "hook.x.command")
        plants["hook.x.command"] = configHook
        try fixture.git("config", "hook.x.command", configHook.program.path)
        for event in ["post-index-change", "reference-transaction"] {
            try fixture.git("config", "--add", "hook.x.event", event)
        }
        try fixture.write(".git/info/attributes", "*.txt diff=x\n")
        for folder in [fixture.repo, worktree] {
            try makeStatDirty(folder.appendingPathComponent("file.txt"))
        }
        // The fixture's own git calls above are not what is tested.
        for plant in plants.values { try? FileManager.default.removeItem(at: plant.marker) }

        #expect(try finish(fixture, worktree) != nil)
        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .clean)
        #expect(plants.filter(\.value.ran).keys.sorted() == [])
    }
}

/// A path or message in a repository need not be UTF-8. Decoded as strict text,
/// one that isn't turned git's whole answer into nothing, and nothing reads as
/// "no changes" and "no stash".
@Suite("git's answers are read whole when a name in them is not UTF-8")
struct GitAnswersThatAreNotUTF8Tests {
    private typealias Inspector = GitWorktreeInspector

    /// Puts a tracked file whose name isn't UTF-8 in the index of `folder`. The
    /// Mac's disk can't hold it, so git lists it as deleted.
    private func trackAFileTheDiskCannotHold(_ fixture: TemporaryGitRepository, in folder: URL) throws {
        try fixture.git("config", "core.quotePath", "false")
        let blob = try fixture.git("rev-parse", "HEAD:file.txt")
        let line = Data("100644 \(blob)\tcaf".utf8) + Data([0xE9, 0x0A])
        try fixture.git(in: folder, input: line, "update-index", "--index-info")
        try fixture.git(in: folder, "commit", "-q", "-m", "latin-1 name")
    }

    @Test func aChangedRepositoryIsDirty() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        try trackAFileTheDiskCannotHold(fixture, in: fixture.repo)
        try fixture.write("file.txt", "edited\n")
        #expect(GitStatusChecker.invokeGit(repository: fixture.repo) == .dirty)
    }

    @Test func aChangedWorktreeIsNotClean() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try trackAFileTheDiskCannotHold(fixture, in: worktree)
        try fixture.write("file.txt", "edited\n", in: worktree)
        #expect(Inspector.cleanliness(worktree.path) == .changed)
    }

    @Test func aStashStillKeepsItsWorktree() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.write("file.txt", "stashed\n", in: worktree)
        try fixture.git(in: worktree, "stash", "push", "-q", "-m", "note")
        let log = fixture.repo.appendingPathComponent(".git/logs/refs/stash")
        var bytes = try Data(contentsOf: log)
        let note = try #require(bytes.range(of: Data("note".utf8)))
        bytes.replaceSubrange(note, with: [0xFF])
        try bytes.write(to: log)

        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        #expect(repository.stashSubjects.count == 1)
        #expect(!Inspector.hasNoStash(onBranch: "feature", subjects: repository.stashSubjects))
    }

    /// Its config can have `log` write in another encoding, which hid every stash.
    @Test func aStashIsFoundWhateverEncodingTheRepositoryAsksFor() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        try fixture.write("file.txt", "stashed\n", in: worktree)
        try fixture.git(in: worktree, "stash", "push", "-q", "-m", "note")
        try fixture.git("config", "i18n.logOutputEncoding", "UTF-16")

        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        #expect(!Inspector.hasNoStash(onBranch: "feature", subjects: repository.stashSubjects))
    }

    /// Unreadable is not the same as "no upstream" or "another branch".
    @Test func anUpstreamThatIsNotUTF8KeepsTheWorktree() throws {
        let fixture = try TemporaryGitRepository.make()
        defer { fixture.remove() }
        let worktree = try fixture.addWorktree("wt", branch: "feature")
        let config = fixture.repo.appendingPathComponent(".git/config")
        let head = try fixture.git("rev-parse", "HEAD")
        try fixture.git("update-ref", "refs/remotes/origin/main", head)
        try (Data(contentsOf: config)
            + Data("[remote \"origin\"]\n\turl = /nowhere\n\tfetch = +refs/heads/".utf8) + Data([0xE9])
            + Data(":refs/remotes/origin/".utf8) + Data([0xE9])
            + Data("\n[branch \"feature\"]\n\tremote = origin\n\tmerge = refs/heads/".utf8) + Data([0xE9, 0x0A]))
            .write(to: config)

        let repository = try #require(Inspector.repository(at: fixture.repo.path))
        let entry = try #require(Inspector.worktrees(ofRepository: fixture.repo.path)?.last)
        #expect(entry.branch == "feature")
        #expect(!Inspector.hasNothingMissingFromUpstream(entry, repository: worktree.path))
        #expect(Inspector.checksOutDefaultBranch("feature", in: worktree.path, repository: repository))
    }
}

private extension TemporaryGitRepository {
    /// Runs git with `input` on its standard input.
    @discardableResult
    func git(in directory: URL? = nil, input: Data, _ arguments: String...) throws -> String {
        let file = root.appendingPathComponent("input-\(UUID().uuidString)")
        try input.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", (directory ?? repo).path] + arguments
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        let handle = try FileHandle(forReadingFrom: file)
        let output = Pipe()
        defer {
            try? handle.close()
            try? output.fileHandleForReading.close()
        }
        process.standardInput = handle
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "git \(arguments.joined(separator: " ")) failed")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

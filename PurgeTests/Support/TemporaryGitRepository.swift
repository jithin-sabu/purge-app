import Foundation
import Testing

/// A real repository made with real `git`, for tests that read what git
/// writes (#483). `root` holds the main checkout at `repo` and anything else
/// the test adds next to it. The caller removes `root`, or hands a
/// `RealHomeFolders` folder in as `root` and lets that remove it.
struct TemporaryGitRepository {
    let root: URL
    let repo: URL

    /// The repository every fixture starts from, made once per run. Making it
    /// takes five git processes, and each fixture then only copies it.
    private static let starter = Result { () throws -> URL in
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-git-starter-\(UUID().uuidString)", isDirectory: true)
        let fixture = TemporaryGitRepository(folder: root)
        starterRoot = root
        atexit { TemporaryGitRepository.removeStarter() }
        try fixture.makeFirstCommit()
        return fixture.repo
    }

    /// Set once, before `starter` is used, and read only as the process exits.
    nonisolated(unsafe) private static var starterRoot: URL?

    private static func removeStarter() {
        if let starterRoot { try? FileManager.default.removeItem(at: starterRoot) }
    }

    private init(folder: URL) {
        root = folder
        repo = folder.appendingPathComponent("repo", isDirectory: true)
    }

    /// A repository with one commit of `file.txt` on `main`.
    init(root: URL) throws {
        self.init(folder: root)
        let starter = try Self.starter.get()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: starter, to: repo)
    }

    private func makeFirstCommit() throws {
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git("init", "-q")
        // The developer's own global ignores would hide the test's files.
        try git("config", "core.excludesFile", "/dev/null")
        try write("file.txt", "one\ntwo\nthree\n")
        try git("add", "file.txt")
        try git("commit", "-q", "-m", "first")
    }

    /// A repository in a new temporary folder.
    static func make() throws -> TemporaryGitRepository {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-git-\(UUID().uuidString)", isDirectory: true)
        do {
            return try TemporaryGitRepository(root: root)
        } catch {
            // No fixture comes back, so no caller can remove it.
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Runs git in `directory` (the main checkout by default) and returns
    /// its output, trimmed. Fails the test when git does.
    @discardableResult
    func git(in directory: URL? = nil, _ arguments: String...) throws -> String {
        try gitArguments(in: directory, arguments)
    }

    @discardableResult
    func gitArguments(in directory: URL? = nil, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = [
            "-C", (directory ?? repo).path,
            "-c", "user.name=Purge Tests",
            "-c", "user.email=tests@purge.invalid",
            "-c", "commit.gpgsign=false",
            "-c", "init.defaultBranch=main",
        ] + arguments
        // Nothing from the environment points git elsewhere.
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Without this the pipe stays open until an autorelease pool drains, and
        // ProcessRunnerTests counts it as a leak when the two run at once.
        defer { try? output.fileHandleForReading.close() }
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "git \(arguments.joined(separator: " ")) failed")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Writes `text` to `name` in `directory` (the main checkout by default).
    func write(_ name: String, _ text: String, in directory: URL? = nil) throws {
        let url = (directory ?? repo).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Commits `text` as `name` in `directory`.
    func commit(_ name: String, _ text: String, in directory: URL? = nil, message: String = "change") throws {
        try write(name, text, in: directory)
        try git(in: directory, "add", name)
        try git(in: directory, "commit", "-q", "-m", message)
    }

    /// `git worktree add` of a new branch named `branch` at `root/<name>`.
    func addWorktree(_ name: String, branch: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try git("worktree", "add", "-q", "-b", branch, url.path)
        return url
    }

    /// The same, detached at `commit`.
    func addDetachedWorktree(_ name: String, at commit: String = "HEAD") throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try git("worktree", "add", "-q", "--detach", url.path, commit)
        return url
    }

    /// Squash-merges `branch` into `main` in the main checkout.
    func squashMerge(_ branch: String) throws {
        try git("merge", "-q", "--squash", branch)
        try git("commit", "-q", "-m", "Squash \(branch)")
    }

    /// The objects in the repository's object folder, loose and packed.
    func objectFileCount() -> Int {
        let objects = repo.appendingPathComponent(".git/objects")
        let files = FileManager.default.enumerator(at: objects, includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true } ?? []
        return files.count
    }
}

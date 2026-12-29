import Foundation
import os
import Testing
@testable import Purge

/// A throwaway home with Claude Code's folders in it (#597).
private enum CC: FakeToolHome {
    static let issue = 597
    typealias Policy = ClaudeCodeSessionScanPolicy

    static let fm = FileManager.default
    static let now = Date(timeIntervalSince1970: 1_798_000_000)

    static func id(_ number: Int) -> String {
        "00000000-0000-4000-8000-" + String(repeating: "0", count: 12 - "\(number)".count) + "\(number)"
    }

    static func age(_ url: URL, days: Double) throws {
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-days * day)], ofItemAtPath: url.path)
    }

    static func projects(_ home: URL) -> URL { home.appendingPathComponent(Policy.projectsRelative, isDirectory: true) }

    static func store(_ folder: URL, _ home: URL) -> URL {
        projects(home).appendingPathComponent(Policy.slug(of: folder.path), isDirectory: true)
    }

    /// One session of `folder`, last written `days` ago, with a folder of its own.
    @discardableResult
    static func session(
        _ number: Int, of folder: URL, in home: URL, days: Double, cwd: String? = nil, withFolder: Bool = true
    ) throws -> URL {
        let store = store(folder, home)
        try fm.createDirectory(at: store, withIntermediateDirectories: true)
        let transcript = store.appendingPathComponent("\(id(number)).jsonl")
        let line = String(decoding: try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": cwd ?? folder.path]), as: UTF8.self)
            .replacingOccurrences(of: "\\/", with: "/")
        try Data(("{\"type\":\"summary\"}\n" + line + "\n").utf8).write(to: transcript)
        try age(transcript, days: days)
        if withFolder {
            let own = store.appendingPathComponent(id(number), isDirectory: true)
            let subagents = own.appendingPathComponent("subagents", isDirectory: true)
            try fm.createDirectory(at: subagents, withIntermediateDirectories: true)
            let file = subagents.appendingPathComponent("agent-a.jsonl")
            try Data("agent".utf8).write(to: file)
            for url in [file, subagents, own] { try age(url, days: days) }
        }
        return store
    }

    /// A folder below `Developer`, next to another one, so it doesn't read as an
    /// absent drive when it goes. Made only when it is `here`.
    static func project(_ name: String, in home: URL, here: Bool, days: Double = 400) throws -> URL {
        try fm.createDirectory(at: home.appendingPathComponent("Developer/other", isDirectory: true), withIntermediateDirectories: true)
        let folder = home.appendingPathComponent("Developer/\(name)", isDirectory: true)
        if here {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("main.swift")
            try Data("code".utf8).write(to: file)
            for url in [file, folder] { try age(url, days: days) }
        }
        return folder
    }

    static let idle = Policy.Live(sessions: [], workingDirectories: [], openFiles: "p1\ncNotes\nfcwd\nn/")

    static func context(_ live: Policy.Live = idle, excluded: Set<String> = [], staleDays: Int = 180) -> Policy.Context {
        Policy.Context(
            live: { _ in live }, excludedPaths: { excluded }, staleDays: { staleDays }, now: { now }, shares: { [] }
        )
    }

    static func judge(
        _ store: URL, _ home: URL, _ context: Policy.Context = context(), access: ScanAccess = .full
    ) -> Result<Policy.Facts, Policy.Refusal> {
        Policy.judge(store.path, home: home.path, access: access, context: context, live: { context.live(home.path) }).map(\.facts)
    }

    static func part(
        _ store: URL, _ home: URL, _ context: Policy.Context = context(), access: ScanAccess = .full
    ) -> Policy.Part? {
        try? judge(store, home, context, access: access).get().part
    }

    static func refusal(_ store: URL, _ home: URL, _ context: Policy.Context) -> Policy.Refusal? {
        guard case .failure(let refusal) = judge(store, home, context) else { return nil }
        return refusal
    }
}

/// Claude Code's past sessions (#597). They are the user's own conversations, so
/// these check that only sessions move, only from a project that is gone or
/// unused, and that `memory` beside them never does. Every folder is made in a
/// temporary home.
@Suite("Claude Code sessions")
struct ClaudeCodeSessionScanPolicyTests {
    private typealias Policy = ClaudeCodeSessionScanPolicy

    // MARK: What counts as a session

    /// The engine's own answer, for the real home.
    @Test func theSafetyPolicyAllowsSessionsAndNothingBesideThem() {
        let home = DeletionSafetyPolicy.cachedHomePath
        let project = "\(home)/.claude/projects/-Users-someone-app"
        func decision(_ path: String) -> DeletionSafetyDecision { DeletionSafetyPolicy.evaluate(URL(fileURLWithPath: path)) }
        for path in [project, "\(project)/\(CC.id(1)).jsonl", "\(project)/\(CC.id(1))"] {
            #expect(decision(path) == .allow, "\(path)")
        }
        for path in [
            "\(project)/memory", "\(project)/memory/MEMORY.md", "\(project)/memory.jsonl", "\(project)/notes.jsonl",
            "\(project)/\(CC.id(1)).desktop-released.json", "\(project)/\(CC.id(1))/subagents", "\(project)/\(CC.id(1)).JSONL",
            "\(project)/\(CC.id(1)).jsonl/x", "\(project)/.DS_Store",
            "\(home)/.claude", "\(home)/.claude/projects", "\(home)/.claude/projects/app", "\(home)/.claude/projects/-",
            "\(home)/.claude/projects/-Users-a b", "\(home)/.claude/settings.json", "\(home)/.claude/.credentials.json",
            "\(home)/.claude/skills", "\(home)/.claude/plugins", "\(home)/.claude/sessions", "\(home)/.claude/plans",
            "\(home)/.claude/history.jsonl", "\(home)/.claude.json",
        ] {
            #expect(decision(path) != .allow, "\(path)")
        }
    }

    /// The key safety fact: the project's folder, `memory` in it, never moves whole.
    @Test func theProjectFolderIsOnlyEverEmptied() {
        let project = URL(fileURLWithPath: "\(DeletionSafetyPolicy.cachedHomePath)/.claude/projects/-Users-someone-app")
        #expect(DeletionSafetyPolicy.shouldDeleteContentsOnly(project))
        #expect(!DeletionSafetyPolicy.shouldDeleteContentsOnly(project.appendingPathComponent(CC.id(1))))
    }

    @Test func onlyTranscriptsAndTheirFoldersAreSessions() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let folder = try CC.project("app", in: home, here: false)
        let store = try CC.session(1, of: folder, in: home, days: 10)
        try CC.session(2, of: folder, in: home, days: 10, withFolder: false)
        try CC.fm.createDirectory(at: store.appendingPathComponent("memory"), withIntermediateDirectories: true)
        // A folder with no transcript, a linked transcript and a transcript that is a folder.
        try CC.fm.createDirectory(at: store.appendingPathComponent(CC.id(3)), withIntermediateDirectories: true)
        try CC.fm.createSymbolicLink(
            at: store.appendingPathComponent("\(CC.id(4)).jsonl"), withDestinationURL: store.appendingPathComponent("\(CC.id(1)).jsonl")
        )
        try CC.fm.createDirectory(at: store.appendingPathComponent("\(CC.id(5)).jsonl"), withIntermediateDirectories: true)
        // A linked folder beside a real transcript stays out of the session.
        try CC.fm.createSymbolicLink(at: store.appendingPathComponent(CC.id(2)), withDestinationURL: folder)

        let sessions = try #require(Policy.sessions(inProject: store.path))
        #expect(sessions.map(\.id) == [CC.id(1), CC.id(2)])
        #expect(sessions[0].items.map(\.lastPathComponent) == [CC.id(1), "\(CC.id(1)).jsonl"])
        #expect(sessions[1].folder == nil)
    }

    // MARK: Whose sessions they are

    @Test func theSlugIsClaudeCodesOwn() {
        #expect(Policy.slug(of: "/Users/a/Developer/purge/.claude/worktrees/x_1") == "-Users-a-Developer-purge--claude-worktrees-x-1")
        // UTF-16 units, as JavaScript counts them.
        #expect(Policy.slug(of: "/é/😀") == "-----")
    }

    /// A session that moved to a worktree starts with the repository's folder.
    @Test func everyFolderATranscriptNamesIsFound() throws {
        /// The folders found, or nil when the file wasn't read to the end.
        func folders(_ path: String, _ slug: String) -> [String]? {
            var found: [String] = []
            return Policy.visitFolders(inTranscript: path, slug: slug, visit: { found.append($0); return true }) ? found : nil
        }
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let file = home.appendingPathComponent("t.jsonl")
        let filler = Data((String(repeating: "x", count: 1023) + "\n").utf8)
        func write(before: Int, after: Int, _ cwd: String) throws {
            var data = Data("{\"cwd\":\"/Users/a/repo\"}\n".utf8)
            for _ in 0..<before { data += filler }
            data += Data("{\"cwd\":\"\(cwd)\"}\n".utf8)
            for _ in 0..<after { data += filler }
            try data.write(to: file)
        }
        for (before, after) in [(0, 0), (2_000, 10), (3_000, 3_000), (5_000, 5_000)] {
            try write(before: before, after: after, "/Users/a/tree")
            #expect(folders(file.path, "-Users-a-tree") == ["/Users/a/tree"], "\(before)")
            #expect(folders(file.path, "-Users-a-other") == [])
        }
        // Escapes are read, and a quoted copy in a message is not a cwd.
        try Data(#"{"text":"{\"cwd\":\"/Users/a/tree\"}"}"#.utf8).write(to: file)
        #expect(folders(file.path, "-Users-a-tree") == [])
        try Data(#"{"cwd":"\/Users\/a\/tr\u00e9"}"#.utf8).write(to: file)
        #expect(folders(file.path, "-Users-a-tr-") == ["/Users/a/tré"])
        try Data(#"{"cwd":"/Users/a/../b"}"#.utf8).write(to: file)
        #expect(folders(file.path, "-Users-a----b") == [])
        // Each folder once, the second one far from both ends.
        var data = Data("{\"cwd\":\"/Users/a/x-y\"}\n{\"cwd\":\"/Users/a/x-y\"}\n".utf8)
        for _ in 0..<5_000 { data += filler }
        data += Data("{\"cwd\":\"/Users/a/x/y\"}\n".utf8)
        for _ in 0..<5_000 { data += filler }
        try data.write(to: file)
        #expect(folders(file.path, "-Users-a-x-y") == ["/Users/a/x-y", "/Users/a/x/y"])
        // A file that can't be read proves nothing.
        #expect(folders(home.appendingPathComponent("missing").path, "-Users-a-x-y") == nil)
    }

    @Test func aTranscriptThatNamesNoMatchingFolderKeepsTheProject() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let folder = try CC.project("app", in: home, here: false)
        let store = try CC.session(1, of: folder, in: home, days: 10)
        #expect(CC.part(store, home) == .folderGone)
        try CC.session(2, of: folder, in: home, days: 10, cwd: "/Users/a/elsewhere")
        #expect(CC.part(store, home) == nil)
    }

    /// `a-b` and `a/b` share a slug, so one of them being gone proves nothing.
    @Test func twoFoldersWithOneSlugMustBothBeGone() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let gone = try CC.project("a-b", in: home, here: false)
        let here = try CC.project("a/b", in: home, here: true, days: 5)
        #expect(Policy.slug(of: gone.path) == Policy.slug(of: here.path))
        let store = try CC.session(1, of: gone, in: home, days: 10)
        #expect(CC.part(store, home) == .folderGone)
        try CC.session(2, of: here, in: home, days: 10)
        #expect(CC.part(store, home) == nil)
    }

    /// The same when one session worked in both. The first is gone and the second,
    /// named later in the file, was used today or has a program in it.
    @Test func oneSessionThatNamesTwoFoldersNeedsBoth() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let gone = try CC.project("a-b", in: home, here: false)
        let store = try CC.session(1, of: gone, in: home, days: 200)
        #expect(CC.part(store, home) == .folderGone)
        let transcript = store.appendingPathComponent("\(CC.id(1)).jsonl")
        let here = home.appendingPathComponent("Developer/a/b", isDirectory: true)
        try Data("{\"cwd\":\"\(gone.path)\"}\n{\"cwd\":\"\(here.path)\"}\n".utf8).write(to: transcript)
        try CC.age(transcript, days: 200)
        _ = try CC.project("a/b", in: home, here: true, days: 1)
        #expect(CC.part(store, home) == nil)
        _ = try CC.project("a/b", in: home, here: true, days: 300)
        #expect(CC.part(store, home) == .unused)
        var live = CC.idle
        live.workingDirectories = [here.path]
        #expect(CC.refusal(store, home, CC.context(live)) == .inUse)
    }

    // MARK: When a project is offered

    @Test func aGoneProjectIsOfferedOnceItsSessionsHaveRested() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let folder = try CC.project("app", in: home, here: false)
        let store = try CC.session(1, of: folder, in: home, days: 3)
        try CC.session(2, of: folder, in: home, days: 9)
        let facts = try CC.judge(store, home).get()
        #expect(facts == .init(folder: folder.path, sessionCount: 2, lastUsed: CC.now.addingTimeInterval(-3 * CC.day), part: .folderGone))
        // One written less than a day ago keeps them all, wherever in it the write was.
        try CC.age(store.appendingPathComponent("\(CC.id(2))/subagents/agent-a.jsonl"), days: 0.5)
        #expect(CC.part(store, home) == nil)
    }

    @Test(arguments: [(200.0, 200.0, 180, true), (170, 200, 180, false), (200, 170, 180, false), (40, 40, 0, true), (20, 40, 0, false), (40, 20, 0, false)])
    func aProjectThatIsHereMustBeUnusedItself(sessionDays: Double, projectDays: Double, staleDays: Int, offered: Bool) throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let folder = try CC.project("app", in: home, here: true, days: projectDays)
        let store = try CC.session(1, of: folder, in: home, days: sessionDays)
        #expect(CC.part(store, home, CC.context(staleDays: staleDays)) == (offered ? .unused : nil))
    }

    /// A folder Purge can't look in may hold today's work.
    @Test func aProjectThatCannotBeReadInFullIsNotUnused() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let folder = try CC.project("app", in: home, here: true)
        let store = try CC.session(1, of: folder, in: home, days: 400)
        let locked = folder.appendingPathComponent("private", isDirectory: true)
        try CC.fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: locked.appendingPathComponent("today.txt"))
        for url in [locked, folder] { try CC.age(url, days: 400) }
        try CC.fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        #expect(CC.part(store, home) == nil)
        try CC.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
        try CC.age(locked.appendingPathComponent("today.txt"), days: 400)
        for url in [locked, folder] { try CC.age(url, days: 400) }
        #expect(CC.part(store, home) == .unused)
    }

    /// Outside home too. In a linked worktree a commit can touch nothing but git's
    /// own files, which sit in the main checkout.
    @Test func gitCountsForAProjectOutsideHome() throws {
        let home = try CC.makeHome()
        let elsewhere = try CC.makeHome()
        defer { for url in [home, elsewhere] { try? CC.fm.removeItem(at: url) } }
        let folder = elsewhere.appendingPathComponent("tree", isDirectory: true)
        let admin = elsewhere.appendingPathComponent("main/.git/worktrees/tree", isDirectory: true)
        try CC.write("gitdir: \(admin.path)\n", elsewhere, "tree/.git")
        try CC.write("index", elsewhere, "main/.git/worktrees/tree/index")
        let index = admin.appendingPathComponent("index")
        for url in [folder.appendingPathComponent(".git"), folder, index] { try CC.age(url, days: 400) }
        let store = try CC.session(1, of: folder, in: home, days: 400)
        #expect(CC.part(store, home) == .unused)
        try CC.age(index, days: 1)
        #expect(CC.part(store, home) == nil)
        try CC.age(index, days: 400)
        try CC.write("", elsewhere, "main/.git/worktrees/tree/index.lock")
        #expect(CC.refusal(store, home, CC.context()) == .inUse)
        // A git folder that can't be found out about is no proof either.
        try CC.write("not a git file", elsewhere, "tree/.git")
        for url in [folder.appendingPathComponent(".git"), folder] { try CC.age(url, days: 400) }
        #expect(CC.part(store, home) == nil)
    }

    /// Opening a pipe would wait for a writer, and the scan with it.
    @Test(.timeLimit(.minutes(1))) func aPipeNamedGitIsNotOpened() throws {
        let home = try CC.makeHome()
        let elsewhere = try CC.makeHome()
        defer { for url in [home, elsewhere] { try? CC.fm.removeItem(at: url) } }
        let folder = elsewhere.appendingPathComponent("app", isDirectory: true)
        try CC.fm.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(mkfifo(folder.appendingPathComponent(".git").path, 0o600) == 0)
        for url in [folder.appendingPathComponent(".git"), folder] { try CC.age(url, days: 400) }
        #expect(GitRepositoryFinder.gitDirectory(forRepository: folder) == nil)
        #expect(try CC.part(CC.session(1, of: folder, in: home, days: 400), home) == nil)
    }

    /// Sessions started in the home folder belong to no project that can go unused.
    @Test func homeIsNeverAnUnusedProject() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let store = try CC.session(1, of: home, in: home, days: 400)
        try CC.age(home, days: 400)
        #expect(CC.part(store, home) == nil)
    }

    /// The last worktree leaves an empty folder, which alone reads like the mount
    /// point of a drive that is away.
    @Test func aRemovedWorktreeIsGoneWhileItsRepositoryIsHere() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let repository = try CC.project("app", in: home, here: true, days: 1)
        let worktrees = repository.appendingPathComponent(".claude/worktrees", isDirectory: true)
        try CC.fm.createDirectory(at: worktrees, withIntermediateDirectories: true)
        let tree = worktrees.appendingPathComponent("fix", isDirectory: true)
        let store = try CC.session(1, of: tree, in: home, days: 10)
        // Not a repository, so nothing vouches for the empty folder.
        #expect(CC.part(store, home) == nil)
        try CC.fm.createDirectory(at: repository.appendingPathComponent(".git"), withIntermediateDirectories: true)
        #expect(CC.part(store, home) == .folderGone)
        #expect(Policy.displayName(ofFolder: tree.path) == "fix (app)")
        // A linked worktrees folder can lead to a drive that is away.
        try CC.fm.removeItem(at: worktrees)
        try CC.fm.createSymbolicLink(atPath: worktrees.path, withDestinationPath: "/Volumes/Nowhere/worktrees")
        #expect(CC.part(store, home) == nil)
    }

    @Test func aProjectThatMayOnlyBeOutOfReachStays() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let drive = URL(fileURLWithPath: "/Volumes/purge-no-such-drive-\(UUID().uuidString)/app", isDirectory: true)
        #expect(try CC.part(CC.session(1, of: drive, in: home, days: 400), home) == nil)
        // A limited scan may not look in Documents.
        try CC.fm.createDirectory(at: home.appendingPathComponent("Documents/other"), withIntermediateDirectories: true)
        let documents = home.appendingPathComponent("Documents/app", isDirectory: true)
        let store = try CC.session(1, of: documents, in: home, days: 400)
        #expect(CC.part(store, home, access: .limited) == nil)
        #expect(CC.part(store, home) == .folderGone)
    }

    @Test(arguments: [".claude", ".claude/projects"])
    func aLinkedClaudeFolderIsLeftAlone(linked: String) throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let folder = try CC.project("app", in: home, here: false)
        let store = try CC.session(1, of: folder, in: home, days: 10)
        let link = home.appendingPathComponent(linked)
        let moved = home.appendingPathComponent("dotfiles")
        try CC.fm.moveItem(at: link, to: moved)
        try CC.fm.createSymbolicLink(at: link, withDestinationURL: moved)
        #expect(CC.fm.fileExists(atPath: store.path))
        #expect(CC.part(store, home) == nil)
        #expect(Policy.definitions(home: home, access: .full, context: CC.context()).isEmpty)
    }

    // MARK: In use

    @Test func aProjectInUseStays() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let folder = try CC.project("app", in: home, here: true)
        let store = try CC.session(1, of: folder, in: home, days: 400)
        #expect(CC.refusal(store, home, CC.context()) == nil)
        func refusal(_ change: (inout Policy.Live) -> Void) -> Policy.Refusal? {
            var live = CC.idle
            change(&live)
            return CC.refusal(store, home, CC.context(live))
        }
        // A session resumed from somewhere else, and one working in the folder.
        #expect(refusal { $0.sessions = [.init(id: CC.id(1), folder: "/tmp")] } == .inUse)
        #expect(refusal { $0.sessions = [.init(id: nil, folder: folder.path.uppercased() + "/sub")] } == .inUse)
        #expect(refusal { $0.sessions = [.init(id: CC.id(2), folder: folder.path + "2")] } == nil)
        #expect(refusal { $0.workingDirectories = [folder.path + "/src"] } == .inUse)
        #expect(refusal { $0.openFiles = "p9\ncless\nf3\nn\(store.path)/\(CC.id(1)).jsonl" } == .inUse)
        #expect(refusal { $0.sessions = nil } == .unavailable)
        #expect(refusal { $0.workingDirectories = nil } == .unavailable)
        #expect(refusal { $0.openFiles = nil } == .unavailable)
        // The user excluded a session, or the whole folder.
        #expect(CC.refusal(store, home, CC.context(excluded: [store.path + "/\(CC.id(1)).jsonl"])) == .notOffered)
    }

    @Test func runningSessionsComeFromClaudeCodesOwnList() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        func running(_ alive: Set<pid_t>) -> [Policy.RunningSession]? { Policy.runningSessions(home: home.path, isRunning: alive.contains) }
        #expect(running([10]) == [])
        try CC.write(#"{"pid":10,"sessionId":"\#(CC.id(1))","cwd":"/a"}"#, home, ".claude/sessions/10.json")
        try CC.write("key", home, ".claude/sessions/10.abc.key")
        #expect(running([10]) == [.init(id: CC.id(1), folder: "/a")])
        #expect(running([]) == [])
        // One that can't be read could be working anywhere.
        try CC.write("not json", home, ".claude/sessions/11.json")
        #expect(running([10]) == [.init(id: CC.id(1), folder: "/a")])
        #expect(running([10, 11]) == nil)
    }

    /// Opening a pipe would wait for a writer, and the scan with it.
    @Test(.timeLimit(.minutes(1))) func aPipeAmongTheRunningSessionsIsNotOpened() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let folder = home.appendingPathComponent(Policy.runningRelative, isDirectory: true)
        try CC.fm.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(mkfifo(folder.appendingPathComponent("10.json").path, 0o600) == 0)
        #expect(Policy.runningSessions(home: home.path, isRunning: { _ in true }) == nil)
    }

    // MARK: Rows

    @Test func theScanGivesEachProjectItsOwnRow() throws {
        let home = try CC.makeHome()
        defer { try? CC.fm.removeItem(at: home) }
        let gone = try CC.project("gone", in: home, here: false)
        let store = try CC.session(1, of: gone, in: home, days: 10)
        let other = try CC.session(1, of: try CC.project("old", in: home, here: true), in: home, days: 400)
        try CC.session(1, of: try CC.project("busy", in: home, here: true, days: 0), in: home, days: 0)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        var context = CC.context()
        context.live = { _ in reads.withLock { $0 += 1 }; return CC.idle }

        let rows = Policy.definitions(home: home, access: .full, context: context)
        #expect(rows.map(\.paths) == [[store], [other]])
        #expect(rows.compactMap { Policy.projectPath(inLabel: $0.label) } == [store.path, other.path])
        #expect(reads.withLock { $0 } == 1)
        #expect(Policy.facts(ofProject: other.path)?.part == .unused)
        // The size leaves `memory` out.
        let bytes = Policy.sizeBytes(ofProject: store.path)
        #expect(bytes > 0)
        try CC.fm.createDirectory(at: store.appendingPathComponent("memory"), withIntermediateDirectories: true)
        try Data(count: 500_000).write(to: store.appendingPathComponent("memory/MEMORY.md"))
        #expect(Policy.sizeBytes(ofProject: store.path) == bytes)
    }

    @Test func theRowIsCheckFirstWhateverItsEntrySays() throws {
        #expect(try #require(ExplanationDatabase.record(forKey: Policy.explanationKey)).safetyLevel == .medium)
        let path = "/Users/a/.claude/projects/-Users-a-app"
        Policy.record(.init(folder: "/Users/a/app", sessionCount: 3, lastUsed: CC.now, part: .unused), ofProject: path)
        let info = Policy.safetyInfo(forProject: path)
        #expect(info.level == .medium)
        #expect(info.headline == "Claude Code Sessions in app")
        let day = CC.now.formatted(date: .abbreviated, time: .omitted)
        let facts = try #require(Policy.facts(ofProject: path))
        #expect(Policy.detail(of: facts) == "3 sessions, last one \(day)")
        #expect(Policy.detail(of: .init(folder: "/a", sessionCount: 1, lastUsed: CC.now, part: .unused)) == "1 session, last one \(day)")
    }

    @Test func historyNamesTheProject() {
        let projects = "/Users/a/.claude/projects"
        func title(_ path: String) -> String? { Policy.historyTitle(path: path, home: "/Users/a") }
        #expect(title("\(projects)/-Users-a-Developer-app") == "Claude Code Sessions in Developer-app")
        #expect(title("\(projects)/-Users-a-app--claude-worktrees-fix/\(CC.id(1)).jsonl") == "Claude Code Sessions in fix")
        #expect(title("\(projects)/-Users-a-app/memory") == nil)
        #expect(title("/Users/a/Library/Caches/x") == nil)
    }
}

/// What `FileDeleter` does with a project's sessions, in a throwaway home and with
/// a Trash that is a folder in it.
@Suite("Moving Claude Code sessions")
struct ClaudeCodeSessionMoveTests {
    private typealias Policy = ClaudeCodeSessionScanPolicy

    /// Moves what it is given to a folder, and can refuse a name.
    private final class FolderTrash: @unchecked Sendable {
        let folder: URL
        private let lock = NSLock()
        private var refused: Set<String> = []
        private var onMove: ((URL) -> Void)?
        init(_ folder: URL) { self.folder = folder }
        func refuse(_ names: String...) { lock.withLock { refused = Set(names) } }
        func afterEach(_ action: @escaping (URL) -> Void) { lock.withLock { onMove = action } }
        var trash: FileDeleter.Trasher {
            { [self] url in
                let (refused, onMove) = lock.withLock { (self.refused, self.onMove) }
                if refused.contains(url.lastPathComponent) { throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError) }
                try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
                onMove?(url)
            }
        }
        var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    }

    private struct Setup {
        let home: URL
        let store: URL
        let trash: FolderTrash
        let deleter: FileDeleter
    }

    private static func setUp(live: Policy.Live = CC.idle) throws -> Setup {
        try setUp(context: CC.context(live))
    }

    private static func setUp(context: Policy.Context) throws -> Setup {
        let home = try CC.makeHome()
        let folder = try CC.project("app", in: home, here: false)
        let store = try CC.session(1, of: folder, in: home, days: 10)
        try CC.session(2, of: folder, in: home, days: 10)
        try CC.write("notes", home, ".claude/projects/\(store.lastPathComponent)/memory/MEMORY.md")
        try CC.write("{}", home, ".claude/projects/\(store.lastPathComponent)/\(CC.id(1)).desktop-released.json")
        let trashFolder = home.appendingPathComponent("Trash", isDirectory: true)
        try CC.fm.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        let trash = FolderTrash(trashFolder)
        let rules = FileDeleter.ClaudeSessionRules(
            home: home.path, context: context,
            // The text rule `evaluate` asks, for this home.
            isAllowed: { Policy.isWhitelistedPath($0.path, home: home.path) }
        )
        return Setup(
            home: home, store: store, trash: trash,
            deleter: FileDeleter(trash: trash.trash, fullDiskAccessGranted: { true }, claudeSessions: rules)
        )
    }

    private static func left(_ setup: Setup) throws -> [String] { try CC.fm.contentsOfDirectory(atPath: setup.store.path).sorted() }

    /// The key safety fact: everything but the sessions is still there.
    @Test func onlyTheSessionsGo() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        let expected = Policy.sizeBytes(ofProject: setup.store.path)
        let report = try await setup.deleter.deleteItems(at: [setup.store], movesClaudeSessions: true)
        #expect(try Self.left(setup) == ["\(CC.id(1)).desktop-released.json", "memory"])
        #expect(CC.fm.fileExists(atPath: setup.store.appendingPathComponent("memory/MEMORY.md").path))
        #expect(setup.trash.names == [CC.id(1), "\(CC.id(1)).jsonl", CC.id(2), "\(CC.id(2)).jsonl"])
        #expect(report.deletedItems.map(\.path) == [setup.store.path])
        #expect(report.bytesMovedToTrash == expected)
        #expect(report.failedItems.isEmpty && report.skippedItems.isEmpty)
    }

    /// Scheduled cleans and Clean Safe Items hand over paths and nothing else.
    @Test func aCleanThatDidNotPickThemMovesNone() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        let report = try await setup.deleter.deleteItems(at: [setup.store])
        #expect(setup.trash.names.isEmpty)
        #expect(report.skippedItems.map(\.reason) == [Policy.skippedReasonKey])
    }

    @Test func theSkippedRowSaysWhy() async throws {
        var live = CC.idle
        live.sessions = [.init(id: CC.id(2), folder: "/tmp")]
        let busy = try Self.setUp(live: live)
        defer { try? CC.fm.removeItem(at: busy.home) }
        #expect(try await busy.deleter.deleteItems(at: [busy.store], movesClaudeSessions: true).skippedItems.map(\.reason) == [BuildCacheInUseCheck.inUseReasonKey])
        live.sessions = nil
        let unread = try Self.setUp(live: live)
        defer { try? CC.fm.removeItem(at: unread.home) }
        #expect(try await unread.deleter.deleteItems(at: [unread.store], movesClaudeSessions: true).skippedItems.map(\.reason) == [BuildCacheInUseCheck.unavailableReasonKey])
        #expect(busy.trash.names.isEmpty && unread.trash.names.isEmpty)
    }

    /// Written to after the scan, so the user picked something older.
    @Test func aSessionResumedSinceTheScanKeepsTheProject() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        try CC.age(setup.store.appendingPathComponent("\(CC.id(2)).jsonl"), days: 0)
        let report = try await setup.deleter.deleteItems(at: [setup.store], movesClaudeSessions: true)
        #expect(setup.trash.names.isEmpty)
        #expect(report.skippedItems.count == 1)
    }

    @Test func aSessionResumedWhileTheOthersGoStays() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        let second = setup.store.appendingPathComponent("\(CC.id(2)).jsonl")
        setup.trash.afterEach { moved in
            if moved.lastPathComponent == "\(CC.id(1)).jsonl" { try? CC.age(second, days: 0) }
        }
        let report = try await setup.deleter.deleteItems(at: [setup.store], movesClaudeSessions: true)
        #expect(setup.trash.names == [CC.id(1), "\(CC.id(1)).jsonl"])
        #expect(report.skippedItems.map(\.path) == [second.path])
    }

    /// Reading a transcript changes no date, so only the lists of what is running
    /// show it. They are read again before each session.
    @Test(arguments: [0, 1, 2]) func aProjectThatComesIntoUseWhileItsSessionsGoKeepsTheRest(way: Int) async throws {
        let live = OSAllocatedUnfairLock(initialState: CC.idle)
        var context = CC.context()
        context.live = { _ in live.withLock { $0 } }
        let setup = try Self.setUp(context: context)
        defer { try? CC.fm.removeItem(at: setup.home) }
        let second = setup.store.appendingPathComponent("\(CC.id(2)).jsonl").path
        setup.trash.afterEach { moved in
            guard moved.lastPathComponent == "\(CC.id(1)).jsonl" else { return }
            live.withLock {
                switch way {
                case 0: $0.openFiles = "p9\ncless\nf3\nn\(second)"
                case 1: $0.sessions = [.init(id: CC.id(2), folder: "/tmp")]
                default: $0.openFiles = nil
                }
            }
        }
        let report = try await setup.deleter.deleteItems(at: [setup.store], movesClaudeSessions: true)
        #expect(setup.trash.names == [CC.id(1), "\(CC.id(1)).jsonl"])
        #expect(CC.fm.fileExists(atPath: second))
        #expect(report.skippedItems.map(\.reason) == [way == 2 ? BuildCacheInUseCheck.unavailableReasonKey : BuildCacheInUseCheck.inUseReasonKey])
    }

    /// A worktree made again under the same name while the others go.
    @Test func aProjectThatComesBackWhileItsSessionsGoKeepsTheRest() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        setup.trash.afterEach { moved in
            if moved.lastPathComponent == "\(CC.id(1)).jsonl" { _ = try? CC.project("app", in: setup.home, here: true, days: 0) }
        }
        let report = try await setup.deleter.deleteItems(at: [setup.store], movesClaudeSessions: true)
        #expect(setup.trash.names == [CC.id(1), "\(CC.id(1)).jsonl"])
        #expect(report.skippedItems.map(\.reason) == [Policy.skippedReasonKey])
    }

    /// The same when the project also names a folder that is here and unused.
    @Test func aGoneFolderThatComesBackCountsBesideAnUnusedOne() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        let unused = try CC.project("a/b", in: setup.home, here: true, days: 400)
        let gone = try CC.project("a-b", in: setup.home, here: false)
        let store = try CC.session(1, of: gone, in: setup.home, days: 300)
        try CC.session(2, of: unused, in: setup.home, days: 300)
        #expect(CC.part(store, setup.home) == .unused)
        setup.trash.afterEach { moved in
            if moved.lastPathComponent == "\(CC.id(1)).jsonl" { try? CC.fm.createDirectory(at: gone, withIntermediateDirectories: true) }
        }
        let report = try await setup.deleter.deleteItems(at: [store], movesClaudeSessions: true)
        #expect(setup.trash.names == [CC.id(1), "\(CC.id(1)).jsonl"])
        #expect(report.skippedItems.map(\.reason) == [Policy.skippedReasonKey])
    }

    /// The project itself is judged again before each session, not only what runs.
    @Test func aProjectWorkedOnWhileItsSessionsGoKeepsTheRest() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        let folder = try CC.project("old", in: setup.home, here: true, days: 400)
        let store = try CC.session(1, of: folder, in: setup.home, days: 300)
        try CC.session(2, of: folder, in: setup.home, days: 300)
        setup.trash.afterEach { moved in
            // Saved in place, so only the file's own date moves.
            if moved.lastPathComponent == "\(CC.id(1)).jsonl" { try? CC.age(folder.appendingPathComponent("main.swift"), days: 0) }
        }
        let report = try await setup.deleter.deleteItems(at: [store], movesClaudeSessions: true)
        #expect(setup.trash.names == [CC.id(1), "\(CC.id(1)).jsonl"])
        #expect(report.skippedItems.map(\.reason) == [Policy.skippedReasonKey])
    }

    /// A missing folder proves nothing once the drive or share it may be on is away.
    @Test func aFolderThatMayNowOnlyBeOutOfReachKeepsTheRest() async throws {
        let shares = OSAllocatedUnfairLock(initialState: Set<String>())
        var context = CC.context()
        context.shares = { shares.withLock { $0 } }
        let setup = try Self.setUp(context: context)
        defer { try? CC.fm.removeItem(at: setup.home) }
        let developer = try #require(XcodeBuildFolderScanPolicy.realPath(setup.home.appendingPathComponent("Developer").path))
        setup.trash.afterEach { moved in
            if moved.lastPathComponent == "\(CC.id(1)).jsonl" { shares.withLock { $0 = [developer + "/share"] } }
        }
        let report = try await setup.deleter.deleteItems(at: [setup.store], movesClaudeSessions: true)
        #expect(setup.trash.names == [CC.id(1), "\(CC.id(1)).jsonl"])
        #expect(report.skippedItems.map(\.reason) == [Policy.skippedReasonKey])
    }

    /// A folder that can't be read is not an empty one, or its row would go while
    /// sessions are still in it.
    @Test func whatIsLeftIsNeverGuessed() throws {
        let setup = try Self.setUp()
        let path = setup.store.path
        defer {
            try? CC.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
            try? CC.fm.removeItem(at: setup.home)
        }
        #expect(Policy.remaining(inProject: path) == .sessions(
            sizeBytes: Policy.sizeBytes(ofProject: path), count: 2, lastUsed: CC.now.addingTimeInterval(-10 * CC.day)
        ))
        // One session's own folder is closed, so its last day isn't known.
        let own = setup.store.appendingPathComponent(CC.id(1)).path
        try CC.fm.setAttributes([.posixPermissions: 0], ofItemAtPath: own)
        #expect(Policy.remaining(inProject: path) == .unreadable)
        try CC.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: own)
        // Closed, and then listed but with nothing in it to be looked at.
        for permissions in [0, 0o400] {
            try CC.fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
            #expect(Policy.remaining(inProject: path) == .unreadable, "\(permissions)")
        }
        try CC.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        for number in [1, 2] {
            try CC.fm.removeItem(at: setup.store.appendingPathComponent("\(CC.id(number)).jsonl"))
        }
        #expect(Policy.remaining(inProject: path) == Policy.Remaining.none)
        try CC.fm.removeItem(at: setup.store)
        #expect(Policy.remaining(inProject: path) == Policy.Remaining.none)
    }

    /// Two sessions share a file, whose bytes go to the first one. When a Retry takes
    /// that one while they are measured, the other has to be measured again.
    @Test func aSessionThatGoesWhileTheyAreMeasuredCountsForNothing() throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        let path = setup.store.path
        func own(_ number: Int) -> URL { setup.store.appendingPathComponent(CC.id(number), isDirectory: true) }
        let shared = own(1).appendingPathComponent("output.txt")
        try Data(count: 300_000).write(to: shared)
        try CC.fm.linkItem(at: shared, to: own(2).appendingPathComponent("output.txt"))
        for url in [shared, own(1), own(2)] { try CC.age(url, days: 10) }

        var tries = 0
        let left = Policy.remaining(inProject: path) { items, unreadable in
            let sizes = FileDeleter.contentsEntrySizes(items, unreadable: &unreadable)
            tries += 1
            if tries == 1 {
                for item in [own(1), setup.store.appendingPathComponent("\(CC.id(1)).jsonl")] { try? CC.fm.removeItem(at: item) }
            }
            return sizes
        }
        #expect(tries == 2)
        let size = Policy.sizeBytes(ofProject: path)
        #expect(size > 300_000)
        #expect(left == .sessions(sizeBytes: size, count: 1, lastUsed: CC.now.addingTimeInterval(-10 * CC.day)))
    }

    /// A folder closed only while it was measured has a size of 0, which is not one.
    @Test func aSessionThatCannotBeMeasuredLeavesTheRowAlone() throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        let own = setup.store.appendingPathComponent(CC.id(1)).path
        var closes = 3
        func left() -> Policy.Remaining {
            Policy.remaining(inProject: setup.store.path) { items, unreadable in
                if closes > 0 { try? CC.fm.setAttributes([.posixPermissions: 0], ofItemAtPath: own) }
                defer { try? CC.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: own) }
                closes -= 1
                return FileDeleter.contentsEntrySizes(items, unreadable: &unreadable)
            }
        }
        #expect(left() == .unreadable)
        // Closed for the first try only.
        closes = 1
        #expect(left() == .sessions(
            sizeBytes: Policy.sizeBytes(ofProject: setup.store.path), count: 2, lastUsed: CC.now.addingTimeInterval(-10 * CC.day)
        ))
    }

    /// A store with the project's row, cleaned with whatever the Trash refuses.
    @MainActor private static func cleaned(
        _ setup: Setup, _ scans: FakeScans
    ) async throws -> (store: PurgeStore, session: DeletionSession) {
        scans.hasAccess = true
        let store = scans.makeStore(fileDeleter: setup.deleter)
        let path = setup.store.path
        Policy.record(try CC.judge(setup.store, setup.home).get(), ofProject: path)
        let size = Policy.sizeBytes(ofProject: path)
        let row = DevTool(
            definitionKey: Policy.labelPrefix + path, toolName: Policy.labelPrefix + path, paths: [setup.store], sizeBytes: size,
            pathSizeBytesByPath: [path: size], isDetected: true, safetyInfo: Policy.safetyInfo(forProject: path)
        )
        store.devTools = [row]
        store.setDevToolSelected(id: row.id, isSelected: true)
        store.presentSelectedDeletionSheet()
        store.userConfirmedDeletionFromPrimarySheet()
        #expect(await eventually { store.lastDeletionReport != nil && !store.isDeleting })
        return (store, try #require(store.manualDeletionSession))
    }

    /// The row stays for the sessions a clean left, with their size and count, and
    /// goes once a Retry took the last one.
    @MainActor @Test func aPartlyCleanedProjectKeepsItsRow() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let path = setup.store.path
        let size = Policy.sizeBytes(ofProject: path)
        setup.trash.refuse(CC.id(1))
        let (store, session) = try await Self.cleaned(setup, scans)
        #expect(await eventually { store.devTools.first?.sizeBytes != size })
        let left = try #require(store.devTools.first)
        #expect(left.isDetected)
        #expect(left.sizeBytes == Policy.sizeBytes(ofProject: path) && left.sizeBytes > 0)
        #expect(Policy.facts(ofProject: path)?.sessionCount == 1)
        #expect(!store.scanSelection.devToolIDs.contains(left.id))

        setup.trash.refuse()
        let failure = try #require(session.failedItems.first)
        #expect(await store.retryCleanFailure(failure, session: session) != nil)
        #expect(await eventually { store.devTools.allSatisfy { !$0.isDetected } })
        #expect(try Self.left(setup) == ["\(CC.id(1)).desktop-released.json", "memory"])
    }

    /// Two Retries read what is left at the same time, and the first one's answer
    /// comes back last. It is out of date by then.
    @MainActor @Test func anOlderReadOfWhatIsLeftIsDropped() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        try CC.session(3, of: CC.project("app", in: setup.home, here: false), in: setup.home, days: 10)
        let scans = FakeScans()
        defer { scans.cleanUp() }
        setup.trash.refuse(CC.id(1), CC.id(2), CC.id(3))
        let (store, session) = try await Self.cleaned(setup, scans)
        #expect(session.failedItems.count == 3)

        let held = OSAllocatedUnfairLock(initialState: (reads: 0, waiting: CheckedContinuation<Void, Never>?.none, answered: 0))
        store.readRemainingClaudeSessions = { project in
            let answer = Policy.remaining(inProject: project)
            let isFirst = held.withLock { $0.reads += 1; return $0.reads == 1 }
            if isFirst { await withCheckedContinuation { waiting in held.withLock { $0.waiting = waiting } } }
            held.withLock { $0.answered += 1 }
            return answer
        }
        setup.trash.refuse()
        let failures = session.failedItems
        #expect(await store.retryCleanFailure(failures[0], session: session) != nil)
        #expect(await eventually { held.withLock { $0.waiting != nil } })
        #expect(await store.retryCleanFailure(failures[1], session: session) != nil)
        let path = setup.store.path
        #expect(await eventually { Policy.facts(ofProject: path)?.sessionCount == 1 })
        let size = store.devTools.first?.sizeBytes
        #expect(size == Policy.sizeBytes(ofProject: path))

        held.withLock { $0.waiting }?.resume()
        #expect(await eventually { held.withLock { $0.answered } == 2 })
        // Time for a wrong answer to land.
        try await Task.sleep(for: .milliseconds(100))
        #expect(Policy.facts(ofProject: path)?.sessionCount == 1)
        #expect(store.devTools.first?.sizeBytes == size)
    }

    /// A session goes whole or keeps its transcript, and its Retry takes both.
    @Test func aFolderThatCannotMoveKeepsItsTranscriptForARetry() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        setup.trash.refuse(CC.id(1))
        let report = try await setup.deleter.deleteItems(at: [setup.store], movesClaudeSessions: true)
        let transcript = setup.store.appendingPathComponent("\(CC.id(1)).jsonl")
        #expect(report.failedItems.map(\.path) == [transcript.path])
        #expect(setup.trash.names == [CC.id(2), "\(CC.id(2)).jsonl"])
        #expect(CC.fm.fileExists(atPath: transcript.path))

        setup.trash.refuse()
        let failed = try #require(report.failedItems.first)
        let outcome = await setup.deleter.retryDeleteItem(
            at: transcript, displayName: nil, expectedSizeBytes: failed.sizeBytes, route: failed.route
        )
        guard case .deleted(let bytes, true, let remaining, _, _, _) = outcome else { Issue.record("\(outcome)"); return }
        #expect(bytes == failed.sizeBytes)
        #expect(remaining.isEmpty)
        #expect(try Self.left(setup) == ["\(CC.id(1)).desktop-released.json", "memory"])
    }

    /// A Retry can come long after, and the project may be back by then.
    @Test func aRetryReadsEveryRuleAgain() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        _ = try CC.project("app", in: setup.home, here: true, days: 0)
        let outcome = await setup.deleter.retryDeleteItem(
            at: setup.store.appendingPathComponent("\(CC.id(1)).jsonl"), displayName: nil, expectedSizeBytes: 1, route: .cache
        )
        guard case .failed(let reason) = outcome else { Issue.record("\(outcome)"); return }
        #expect(reason == .safetySkipped)
        #expect(setup.trash.names.isEmpty)
    }

    @Test func aProjectThatIsNotThereIsSkipped() async throws {
        let setup = try Self.setUp()
        defer { try? CC.fm.removeItem(at: setup.home) }
        let absent = CC.projects(setup.home).appendingPathComponent("-purge-test-no-such-project", isDirectory: true)
        let report = try await setup.deleter.deleteItems(at: [absent], movesClaudeSessions: true)
        #expect(report.skippedItems.map(\.reason) == [Policy.skippedReasonKey])
        #expect(setup.trash.names.isEmpty)
    }

    /// What the app itself uses. Compared as text, so nothing in the real home is read.
    @Test func theLiveRulesAreForTheRealHome() {
        #expect(FileDeleter.ClaudeSessionRules.live.home == DeletionSafetyPolicy.cachedHomePath)
    }
}

/// A clean the user didn't pick them for never counts or takes them.
@MainActor
@Suite("Claude Code sessions are never Safe")
struct ClaudeCodeSessionNeverSafeTests {
    /// Two rows alike in everything but the label, on paths the on-screen filter
    /// lets through, so only the rule tells them apart.
    @Test func evenASafeRowIsNotCounted() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let home = DeletionSafetyPolicy.cachedHomePath
        func tool(_ label: String, _ path: String) -> DevTool {
            DevTool(
                definitionKey: label, toolName: label, paths: [URL(fileURLWithPath: path)], sizeBytes: 700,
                pathSizeBytesByPath: [path: 700], isDetected: true,
                safetyInfo: SafetyInfo(level: .safe, headline: "x", explanation: "x", recoverySteps: "", reinstallCommand: nil)
            )
        }
        let sessions = tool("\(ClaudeCodeSessionScanPolicy.labelPrefix)\(home)/.claude/projects/-a", "\(home)/.npm/purge-test-597-a")
        let cache = tool("npm Cache", "\(home)/.npm/purge-test-597-b")
        scans.developerEvents = [sessions, cache].flatMap { row -> [DeveloperScanEvent] in
            [
                .devToolFound(row),
                .devToolSizeResolved(id: row.id, pathSizeBytesByPath: row.pathSizeBytesByPath, sizeBytes: 700, lastModified: .distantPast),
            ]
        }
        let store = scans.makeStore()
        await store.scanDeveloper()
        #expect(await eventually {
            (sessions.standardizedPaths + cache.standardizedPaths).allSatisfy { store.devToolRepoStatusByPath[$0] == .clean }
        })
        #expect(store.devTools.count == 2)
        #expect(store.manualSafeCleanupCandidates().map(\.path.path) == cache.standardizedPaths)
        #expect(store.safeCleanupSummary.devToolBytes == 700)
    }
}

@MainActor
@Suite("Claude Code sessions on screen")
struct ClaudeCodeSessionViewTests {
    private func pick(_ path: String) -> PurgeStore.DeletionCandidate {
        PurgeStore.DeletionCandidate(
            title: "x", path: URL(fileURLWithPath: path), sizeBytes: 100,
            safetyInfo: SafetyInfo(level: .medium, headline: "x", explanation: "", recoverySteps: "", reinstallCommand: nil),
            reinstallCommand: nil, subtitle: "x", reinstallSafety: .notApplicable, gitStatus: .clean
        )
    }

    @Test func theSheetSaysNothingRebuildsThem() {
        let home = DeletionSafetyPolicy.cachedHomePath
        let sessions = pick("\(home)/.claude/projects/-Users-a-app")
        let cache = pick("\(home)/.npm/_cacache")
        #expect(DeletionConfirmSheet.rowNotes(for: sessions) == ["Past conversations. Nothing rebuilds them"])
        #expect(DeletionConfirmSheet.rowNotes(for: cache).isEmpty)
        // Select All ticks them too, so Return alone doesn't confirm.
        #expect(!DeletionConfirmSheet.returnConfirms(permanent: [], trash: [cache, sessions]))
    }

    /// The card's rows: closed, open, and with one part open.
    @Test func theCardOpensInParts() {
        typealias Row = PartedCardRow<ClaudeCodeSessionScanPolicy.Part>
        func tool(_ name: String, _ bytes: Int64) -> DevTool {
            DevTool(
                definitionKey: name, toolName: name, paths: [URL(fileURLWithPath: "/tmp/\(name)")], sizeBytes: bytes, isDetected: true,
                safetyInfo: SafetyInfo(level: .medium, headline: name, explanation: "", recoverySteps: "", reinstallCommand: nil)
            )
        }
        let tools = [tool("a", 5), tool("b", 3), tool("c", 1)]
        func rows(_ isExpanded: Bool, _ open: Set<ClaudeCodeSessionScanPolicy.Part> = []) -> [Row] {
            Row.rows(prefix: "cc", tools: tools, isExpanded: isExpanded, openParts: open) { $0.toolName == "b" ? .unused : .folderGone }
        }
        #expect(rows(false).map(\.id) == ["cc-header", "cc-footer"])
        #expect(rows(true).map(\.id) == ["cc-header", "cc-part-folderGone", "cc-part-unused"])
        let open = rows(true, [.folderGone])
        #expect(open.map(\.id) == ["cc-header", "cc-part-folderGone", "cc-folder-\(tools[0].id)", "cc-folder-\(tools[2].id)", "cc-part-unused"])
        #expect(open.map(\.isFirstChild) == [false, true, true, false, false])
        guard case .part(_, let count, let bytes) = open[1].kind else { Issue.record("not a part"); return }
        #expect(count == 2 && bytes == 6)
    }

    @Test(arguments: ["Claude Code Sessions /Users/a/.claude/projects/-Users-a-app", "claude-code-sessions"])
    func theRowsShowClaudesIcon(key: String) {
        #expect(BrandIconMapping.slug(forDefinitionKey: key) == "anthropic")
    }
}

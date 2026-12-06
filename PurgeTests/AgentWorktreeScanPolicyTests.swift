import Foundation
import Testing
@testable import Purge

/// Where each tool keeps its worktrees, what counts as in use, and what the
/// deletion gate lets through. Registration itself is `GitWorktreeRegistrationTests`.
@Suite("Orphaned worktrees are found for every agent tool, and only when idle")
struct AgentWorktreeScanPolicyTests {
    private let idle = AgentWorktreeScanPolicy.LiveContext(processWorkingDirectories: [], openWorkspacePaths: [])

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    /// A linked-worktree `.git` whose repository is gone, so it reads as orphaned.
    @discardableResult
    private func orphan(at url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try "gitdir: /nonexistent-\(UUID().uuidString)/.git/worktrees/x\n"
            .write(to: url.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        return url
    }

    private func found(_ home: URL, projects: [URL] = [], live: AgentWorktreeScanPolicy.LiveContext? = nil) -> [String] {
        AgentWorktreeScanPolicy.orphanedWorktrees(home: home, claudeProjects: projects, live: live ?? idle)
            .map { String($0.path.dropFirst(home.path.count + 1)) }
    }

    // MARK: - Each tool's layout

    @Test
    func orphansAreFoundInEveryToolsFolder() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try orphan(at: home.appendingPathComponent(".cursor/worktrees/app/abc"))
        try orphan(at: home.appendingPathComponent(".codex/worktrees/1f2e/app"))
        try orphan(at: home.appendingPathComponent("conductor/workspaces/app/lisbon"))
        try orphan(at: home.appendingPathComponent(".t3/worktrees/app/feature"))
        try orphan(at: home.appendingPathComponent(".grok/worktrees/app/feat"))
        let project = home.appendingPathComponent("Documents/app", isDirectory: true)
        try orphan(at: project.appendingPathComponent(".claude/worktrees/brave-turing"))

        #expect(found(home, projects: [project]).sorted() == [
            ".codex/worktrees/1f2e/app",
            ".cursor/worktrees/app/abc",
            ".grok/worktrees/app/feat",
            ".t3/worktrees/app/feature",
            "Documents/app/.claude/worktrees/brave-turing",
            "conductor/workspaces/app/lisbon"
        ])
    }

    /// On a real Mac `.claude` and everything in it carry the hidden flag, and a
    /// listing that skips hidden files found no Claude Code worktrees at all.
    @Test
    func hiddenFlagDoesNotHideClaudeCodeWorktrees() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent("Documents/app", isDirectory: true)
        var leaf = try orphan(at: project.appendingPathComponent(".claude/worktrees/brave-turing"))
        var worktrees = leaf.deletingLastPathComponent()
        var hidden = URLResourceValues()
        hidden.isHidden = true
        try worktrees.setResourceValues(hidden)
        try leaf.setResourceValues(hidden)
        #expect(try leaf.resourceValues(forKeys: [.isHiddenKey]).isHidden == true)

        #expect(found(home, projects: [project]) == ["Documents/app/.claude/worktrees/brave-turing"])
    }

    @Test
    func claudeCodeWorktreesNeedTheProjectToBeKnown() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent("Documents/app", isDirectory: true)
        try orphan(at: project.appendingPathComponent(".claude/worktrees/brave-turing"))

        #expect(found(home).isEmpty)
    }

    /// Grok keeps its worktree list in `~/.grok/worktrees.db`, next to the root, and
    /// real Git checkouts in its plugin cache. Only `~/.grok/worktrees` is walked.
    @Test
    func groksOwnFilesBesideItsWorktreesAreNeverFound() throws {
        let fm = FileManager.default
        let home = try makeHome()
        defer { try? fm.removeItem(at: home) }
        let grok = home.appendingPathComponent(".grok", isDirectory: true)
        try fm.createDirectory(at: grok, withIntermediateDirectories: true)
        try Data().write(to: grok.appendingPathComponent("worktrees.db"))
        try orphan(at: grok.appendingPathComponent("marketplace-cache/c6b314fa"))
        try orphan(at: grok.appendingPathComponent("sessions/app/abc"))
        try orphan(at: grok.appendingPathComponent("worktrees/app/feat"))

        #expect(found(home) == [".grok/worktrees/app/feat"])
    }

    @Test
    func groupingFoldersAreNeverLeaves() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try orphan(at: home.appendingPathComponent(".codex/worktrees/1f2e/app"))

        #expect(found(home) == [".codex/worktrees/1f2e/app"])
    }

    @Test
    func ageIsNotAGate() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let leaf = try orphan(at: home.appendingPathComponent(".t3/worktrees/app/new"))
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: leaf.path)

        #expect(found(home) == [".t3/worktrees/app/new"])
    }

    // MARK: - In use

    @Test
    func aProcessWorkingInsideKeepsItHidden() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let leaf = try orphan(at: home.appendingPathComponent(".codex/worktrees/1f2e/app"))
        var live = idle
        live.processWorkingDirectories = [leaf.appendingPathComponent("src").path]

        #expect(found(home, live: live).isEmpty)
    }

    @Test
    func anUnreadableProcessListHidesEverything() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try orphan(at: home.appendingPathComponent(".cursor/worktrees/app/abc"))
        var live = idle
        live.processWorkingDirectories = nil

        #expect(found(home, live: live).isEmpty)
    }

    @Test
    func anOpenCursorWindowKeepsItHidden() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let leaf = try orphan(at: home.appendingPathComponent(".cursor/worktrees/app/abc"))
        var live = idle
        live.openWorkspacePaths = [leaf.standardizedFileURL.path]

        #expect(found(home, live: live).isEmpty)
    }

    @Test
    func aGitLockKeepsItHidden() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let leaf = home.appendingPathComponent(".cursor/worktrees/app/abc", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        // Registered to another checkout, so the leaf is an orphan and only the lock keeps it off.
        let adminDir = home.appendingPathComponent("repo/.git/worktrees/abc", isDirectory: true)
        let other = home.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: adminDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data().write(to: other.appendingPathComponent(".git"))
        try "\(other.path)/.git\n".write(to: adminDir.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
        try "gitdir: \(adminDir.path)\n".write(to: leaf.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        #expect(found(home) == [".cursor/worktrees/app/abc"])

        try Data().write(to: adminDir.appendingPathComponent("index.lock"))
        #expect(found(home).isEmpty)
    }

    /// The scan's in-use check runs again right before the move (#528): a process,
    /// a Cursor window or an unreadable process list arriving after the scan keeps
    /// the worktree out of the Trash. The home is resolved because the temp folder
    /// sits behind the `/var` link.
    @Test
    func theMoveCheckReadsTheInUseStateAgain() throws {
        let home = try makeHome().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: home) }
        let leaf = try orphan(at: home.appendingPathComponent(".grok/worktrees/app/feat"))
        let passes = { (live: AgentWorktreeScanPolicy.LiveContext) in
            AgentWorktreeScanPolicy.passesImmediateTrashBoundary(leaf, home: home, live: live)
        }
        #expect(passes(idle))

        var working = idle
        working.processWorkingDirectories = [leaf.appendingPathComponent("src").path]
        #expect(!passes(working))

        var unreadable = idle
        unreadable.processWorkingDirectories = nil
        #expect(!passes(unreadable))

        var openInCursor = idle
        openInCursor.openWorkspacePaths = [leaf.path]
        #expect(!passes(openInCursor))
    }

    /// A Git lock that appears after the scan keeps the worktree out of the Trash.
    /// The leaf's admin folder names another checkout, so it reads as orphaned and
    /// the lock is the only thing in the way.
    @Test
    func aGitLockAfterTheScanFailsTheMoveCheck() throws {
        let fm = FileManager.default
        let home = try makeHome().resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        let leaf = home.appendingPathComponent(".grok/worktrees/app/feat", isDirectory: true)
        let adminDir = home.appendingPathComponent("repo/.git/worktrees/feat", isDirectory: true)
        let other = home.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: leaf, withIntermediateDirectories: true)
        try fm.createDirectory(at: adminDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try Data().write(to: other.appendingPathComponent(".git"))
        try "\(other.path)/.git\n".write(to: adminDir.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
        try "gitdir: \(adminDir.path)\n".write(to: leaf.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        #expect(AgentWorktreeScanPolicy.passesImmediateTrashBoundary(leaf, home: home, live: idle))

        try Data().write(to: adminDir.appendingPathComponent("index.lock"))
        #expect(!AgentWorktreeScanPolicy.passesImmediateTrashBoundary(leaf, home: home, live: idle))
    }

    /// `FileDeleter` asks the agent worktree check once before sizing and again in
    /// its last move check, after sizing (#528). The last check must refuse an
    /// orphan that a process entered in between, and leave other paths alone.
    @Test
    func theDeletersLastMoveCheckRefusesAnOrphanThatBecameBusy() throws {
        let fm = FileManager.default
        let home = try makeHome().resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        let leaf = try orphan(at: home.appendingPathComponent(".grok/worktrees/app/feat"))
        let check = { (live: AgentWorktreeScanPolicy.LiveContext) in
            FileDeleter.defaultImmediateMoveCheck(home: home.path, openFiles: { "" }, agentWorktreeLive: live)
        }
        #expect(check(idle)(leaf))

        var working = idle
        working.processWorkingDirectories = [leaf.path]
        #expect(!check(working)(leaf))

        // A path that is not an agent worktree is not this check's to refuse.
        let other = home.appendingPathComponent("Documents/notes", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(AgentWorktreeScanPolicy.passesMoveCheck(other, home: home.path, live: working))
    }

    // MARK: - Claude Code project list

    @Test
    func claudeCodeProjectsComeFromItsConfigInsideHomeOnly() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let config: [String: Any] = [
            "projects": [
                "\(home.path)/Documents/app": [:],
                "/": [:],
                "/opt/elsewhere": [:]
            ],
            "githubRepoPaths": [
                "me/app": ["\(home.path)/Documents/app", "\(home.path)/Developer/app-copy"]
            ]
        ]
        try JSONSerialization.data(withJSONObject: config)
            .write(to: home.appendingPathComponent(".claude.json"))

        #expect(AgentWorktreeScanPolicy.claudeCodeProjects(home: home).map(\.path) == [
            "\(home.path)/Developer/app-copy",
            "\(home.path)/Documents/app"
        ])
    }

    @Test
    func missingClaudeCodeConfigMeansNoProjects() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(AgentWorktreeScanPolicy.claudeCodeProjects(home: home).isEmpty)
    }

    // MARK: - Deletion gate

    @Test
    func toolFolderLeavesPassTheGateButTheirSettingsDoNot() throws {
        let fm = FileManager.default
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let home = folders.home
        let token = "purge-test-\(UUID().uuidString.prefix(8))"
        // `evaluate` reads the real home, so these leaves are made there. Grok is
        // left out: `~/.grok` holds a real user's sessions and settings, and
        // `linkedToolFolderRootOrGroupIsRefusedForEveryTool` proves its leaf passes
        // the same path rule in a throwaway home (#528).
        for root in [".cursor/worktrees", ".codex/worktrees", ".t3/worktrees"] {
            let group = try folders.make("\(root)/\(token)")
            let leaf = group.appendingPathComponent("leaf", isDirectory: true)
            try fm.createDirectory(at: leaf, withIntermediateDirectories: false)
            try Data().write(to: leaf.appendingPathComponent(".git"))
            #expect(DeletionSafetyPolicy.evaluate(leaf) == .allow)
            #expect(DeletionSafetyPolicy.evaluate(leaf.appendingPathComponent("src")) != .allow)
        }

        #expect(DeletionSafetyPolicy.evaluate(home.appendingPathComponent(".codex/worktrees")) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(home.appendingPathComponent(".codex/auth.json")) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(home.appendingPathComponent(".codex")) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(home.appendingPathComponent(".t3")) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(home.appendingPathComponent("conductor")) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(home.appendingPathComponent(".grok")) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(home.appendingPathComponent(".grok/worktrees")) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(home.appendingPathComponent(".grok/worktrees.db")) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(home.appendingPathComponent(".grok/config.toml")) != .allow)
    }

    @Test
    func claudeCodeWorktreePassesTheGateOnlyAsALinkedWorktree() throws {
        let fm = FileManager.default
        let folders = RealHomeFolders()
        defer { folders.remove() }
        // A top folder of its own. Other suites remove the shared
        // `~/.purge-test-fixtures` when it is empty, which could pull it away
        // while this test is making folders in it (#171).
        let root = try folders.make(".purge-test-worktree-\(UUID().uuidString)")
        let worktrees = root.appendingPathComponent("app/.claude/worktrees", isDirectory: true)
        let linked = worktrees.appendingPathComponent("brave-turing", isDirectory: true)
        let clone = worktrees.appendingPathComponent("full-clone", isDirectory: true)
        try fm.createDirectory(at: linked, withIntermediateDirectories: true)
        try fm.createDirectory(at: clone.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "gitdir: /nowhere\n".write(to: linked.appendingPathComponent(".git"), atomically: true, encoding: .utf8)

        #expect(DeletionSafetyPolicy.evaluate(linked) == .allow)
        #expect(DeletionSafetyPolicy.evaluate(clone) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(worktrees) != .allow)
        #expect(DeletionSafetyPolicy.evaluate(root.appendingPathComponent("app/.claude")) != .allow)
    }

    @Test
    func buildFoldersInsideAWorktreeKeepTheirOwnRules() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let inside = home.appendingPathComponent("Documents/app/.claude/worktrees/x/node_modules")
        #expect(!AgentWorktreeScanPolicy.looksLikeAgentWorktreePath(inside, home: home))
        #expect(AgentWorktreeScanPolicy.looksLikeAgentWorktreePath(inside.deletingLastPathComponent(), home: home))
        #expect(!AgentWorktreeScanPolicy.looksLikeAgentWorktreePath(
            home.appendingPathComponent(".codex/worktrees/1f2e/app/node_modules"), home: home
        ))
    }

    @Test
    func worktreeReachedThroughSymlinkIsRefused() throws {
        let fm = FileManager.default
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let token = UUID().uuidString.prefix(8)
        let group = try folders.make(".cursor/worktrees/purge-real-\(token)")
        let real = group.appendingPathComponent("abc", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: false)
        try Data().write(to: real.appendingPathComponent(".git"))
        let link = try folders.link(".cursor/worktrees/purge-link-\(token)", to: group)

        let viaLink = link.appendingPathComponent("abc")
        #expect(DeletionSafetyPolicy.evaluate(viaLink) != .allow)
        #expect(!AgentWorktreeScanPolicy.passesImmediateTrashBoundary(viaLink))
    }

    /// A dotfiles setup can make the tool folder (`~/.grok`) or its worktree root a
    /// link. The scan walk follows such a link, so the gate must refuse every leaf
    /// reached through it, for every tool. A throwaway home keeps the real
    /// `~/.grok` and the others untouched; it is resolved first because the temp
    /// folder sits behind the `/var` link.
    @Test
    func linkedToolFolderRootOrGroupIsRefusedForEveryTool() throws {
        let fm = FileManager.default
        let base = try makeHome().resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: base) }

        for (index, root) in AgentWorktreeScanPolicy.homeRoots.enumerated() {
            let parts = root.split(separator: "/").map(String.init)
            #expect(parts.count == 2, "\(root)")
            let toolFolder = parts[0]
            let elsewhere = base.appendingPathComponent("elsewhere-\(index)", isDirectory: true)

            // Each case gets its own home, so one case's links can't shape another's.
            func home(_ name: String) throws -> URL {
                let home = base.appendingPathComponent("\(name)-\(index)", isDirectory: true)
                try fm.createDirectory(at: home, withIntermediateDirectories: true)
                return home
            }
            func leaf(in home: URL) -> URL {
                home.appendingPathComponent("\(root)/app/feat", isDirectory: true)
            }
            func refused(_ leaf: URL, home: URL) -> Bool {
                !AgentWorktreeScanPolicy.isWhitelistedHomeRootPath(leaf.path, home: home.path)
                    && !AgentWorktreeScanPolicy.passesImmediateTrashBoundary(leaf, home: home)
            }

            // Control: with no link the same orphan passes the path rule.
            let plain = try home("plain")
            try orphan(at: leaf(in: plain))
            #expect(AgentWorktreeScanPolicy.isWhitelistedHomeRootPath(leaf(in: plain).path, home: plain.path), "\(root)")

            // The tool folder is a link: `~/.grok -> elsewhere/tool`.
            let linkedTool = try home("tool")
            let toolTarget = elsewhere.appendingPathComponent("tool", isDirectory: true)
            try orphan(at: toolTarget.appendingPathComponent("\(parts[1])/app/feat"))
            try fm.createSymbolicLink(at: linkedTool.appendingPathComponent(toolFolder), withDestinationURL: toolTarget)
            #expect(refused(leaf(in: linkedTool), home: linkedTool), "\(root): linked tool folder")

            // The root is a link: `~/.grok/worktrees -> elsewhere/root`.
            let linkedRoot = try home("root")
            let rootTarget = elsewhere.appendingPathComponent("root", isDirectory: true)
            try orphan(at: rootTarget.appendingPathComponent("app/feat"))
            try fm.createDirectory(at: linkedRoot.appendingPathComponent(toolFolder), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: linkedRoot.appendingPathComponent(root), withDestinationURL: rootTarget)
            #expect(refused(leaf(in: linkedRoot), home: linkedRoot), "\(root): linked root")

            // A group is a link: `~/.grok/worktrees/app -> elsewhere/group`.
            let linkedGroup = try home("group")
            let groupTarget = elsewhere.appendingPathComponent("group", isDirectory: true)
            try orphan(at: groupTarget.appendingPathComponent("feat"))
            try fm.createDirectory(at: linkedGroup.appendingPathComponent(root), withIntermediateDirectories: true)
            try fm.createSymbolicLink(
                at: linkedGroup.appendingPathComponent("\(root)/app"), withDestinationURL: groupTarget
            )
            #expect(refused(leaf(in: linkedGroup), home: linkedGroup), "\(root): linked group")
        }
    }

    // MARK: - Row

    @Test
    func oneCheckFirstRowCoversEveryTool() {
        let info = DevScanner.automaticSafetyInfo(forDevToolLabel: AgentWorktreeScanPolicy.toolLabel, primaryPath: nil)
        #expect(info.level == .medium)
        #expect(info.headline == "Orphaned Git Worktrees")
    }
}

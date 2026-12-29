import Foundation

/// Which entries in VS Code's and Cursor's `User/workspaceStorage` belong to a
/// project that no longer exists.
///
/// Each entry is one folder per project the editor has opened. It is not a cache:
/// it holds that project's editor state, and for AI editors the chat history
/// (Cursor keeps its chats in `state.vscdb`, Copilot Chat in `chatSessions`). So
/// the folder as a whole is never offered. An entry is offered only when its
/// `workspace.json` names a project folder that is gone, and even then as Check
/// First: a project that was moved or renamed also looks gone, and its chats would
/// go with it.
nonisolated enum EditorWorkspaceStoragePolicy {
    /// Home-relative `workspaceStorage` roots, one per editor.
    static let relativeRoots: [(editor: String, relative: String)] = [
        ("VS Code", "Library/Application Support/Code/User/workspaceStorage"),
        ("Cursor", "Library/Application Support/Cursor/User/workspaceStorage")
    ]

    static func roots(home: String) -> [String] {
        relativeRoots.map { "\(home)/\($0.relative)" }
    }

    /// A folder directly inside one of the roots. Pure string check.
    static func isEntryPath(_ path: String, home: String) -> Bool {
        for root in roots(home: home) {
            guard PathContainment.isInside(path, root) else { continue }
            let rest = path.dropFirst(root.count + 1)
            return !rest.isEmpty && !rest.contains("/")
        }
        return false
    }

    /// The project folder an entry was created for, read from its
    /// `workspace.json`. Nil when the entry has no such file (an empty window),
    /// or the project is not a local `file:` URL (a remote or WSL workspace), since
    /// Purge cannot tell whether those still exist.
    static func projectURL(forEntry entry: URL, fileManager: FileManager = .default) -> URL? {
        let manifest = entry.appendingPathComponent("workspace.json", isDirectory: false)
        guard let data = fileManager.contents(atPath: manifest.path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let raw = (json["folder"] as? String) ?? (json["workspace"] as? String)
        guard let raw, let url = URL(string: raw), url.isFileURL else { return nil }
        return url
    }

    /// True only when Purge can prove the project is gone. Anything it cannot
    /// check counts as still there: a project on a drive that is not plugged in,
    /// or one inside a folder a limited scan must not touch.
    static func isOrphaned(
        entry: URL,
        access: ScanAccess,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        shares: () -> Set<String> = AppFolders.nonLocalMountPaths
    ) -> Bool {
        guard let project = projectURL(forEntry: entry, fileManager: fileManager) else { return false }
        return presence(of: project, access: access, home: home, fileManager: fileManager, shares: shares) == .gone
    }

    /// Whether a project folder is still on this Mac. `ClaudeCodeSessionScanPolicy`
    /// asks it too (#597).
    enum Presence: Equatable {
        case here
        /// Proven: the lookup says so, and no drive, share or cloud folder that
        /// is away could hold it.
        case gone
        /// Purge can't tell, or may not look.
        case unknown
    }

    static func presence(
        of project: URL,
        access: ScanAccess,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        shares: () -> Set<String> = AppFolders.nonLocalMountPaths
    ) -> Presence {
        let projectPath = project.path
        if access == .limited {
            // Looking at a removable or network volume can ask for permission to
            // reach it, and a limited scan must not ask for anything (#183). A
            // link in home can lead to one too, so each is read before it is
            // followed. A share can also be mounted in home.
            guard ProtectedLocations.readablePath(
                of: project, home: home, fileManager: fileManager, alsoStoppingAt: otherVolumes + shares()
            ).path != nil else { return .unknown }
        }
        if projectPath.hasPrefix("/Volumes/") {
            let parts = projectPath.split(separator: "/")
            guard parts.count >= 2 else { return .unknown }
            let volume = "/Volumes/\(parts[1])"
            guard fileManager.fileExists(atPath: volume) else { return .unknown }
        }
        // Checked before the lookup below, which is the access that prompts.
        guard ProtectedLocations.isReadable(project, access: access, home: home, fileManager: fileManager) else {
            return .unknown
        }
        var info = stat()
        if lstat(projectPath, &info) == 0 { return .here }
        return isConfirmedMissing(projectPath) && !mayBeOnAnAbsentDrive(projectPath, home: home.path, shares: shares)
            ? .gone : .unknown
    }

    /// True only when the lookup itself says the path does not exist. `fileExists`
    /// also returns false when a parent folder cannot be searched, which would
    /// count a project Purge merely cannot reach as deleted. `lstat` does not
    /// follow a final symlink, so a project that is a link counts as present.
    static func isConfirmedMissing(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) != 0 else { return false }
        return errno == ENOENT || errno == ENOTDIR
    }

    /// Where macOS puts drives and shares, however the path is spelled.
    private static let otherVolumes = PlaywrightBuildScanPolicy.otherVolumeRoots + ["/System/Volumes/Data/Volumes"]

    /// Where cloud providers put their folders. One is gone once its account is
    /// signed out, and its files still exist.
    private static let cloudFolders = ["Library/CloudStorage", "Library/Mobile Documents"]

    /// `FileDeleter`'s last check. The project may have come back since the scan:
    /// put back from the Trash, renamed back, or its drive plugged in. Any path
    /// that is not an editor's entry passes. `access` is asked for an entry only.
    /// Without Full Disk Access this looks no further than a limited scan does.
    static func passesImmediateTrashBoundary(_ url: URL, home: String, access: () -> ScanAccess) -> Bool {
        guard isEntryPath(url.standardizedFileURL.path, home: home) else { return true }
        return isOrphaned(entry: url, access: access(), home: URL(fileURLWithPath: home, isDirectory: true))
    }

    /// Whether a missing path may only be out of reach: a link on the way leads
    /// nowhere, as one to an unplugged drive does; nothing of it is left below
    /// `/`, below the top of a drive, or below a folder that drives, shares or
    /// cloud providers come and go in; or the deepest folder that is left is
    /// empty, as a folder in home is once the disk or share mounted on it is
    /// gone. True as well when Purge can't tell.
    static func mayBeOnAnAbsentDrive(
        _ path: String, home: String, shares: () -> Set<String> = AppFolders.nonLocalMountPaths
    ) -> Bool {
        let clouds = cloudFolders.map { "\(home)/\($0)" }
        var folder = (path as NSString).deletingLastPathComponent
        while folder.count > 1 {
            var info = stat()
            if lstat(folder, &info) == 0 {
                // `stat` follows the link, and fails when nothing is behind it.
                guard stat(folder, &info) == 0 else { return true }
                if clouds.contains(where: { PathContainment.isInside(path, $0) && !PathContainment.isInside(folder, $0) }) { return true }
                guard folder != home, info.st_mode & S_IFMT == S_IFDIR else { return false }
                // The top of a drive: another one may be mounted under its name.
                var parent = stat()
                if stat(folder + "/..", &parent) == 0, parent.st_dev != info.st_dev { return true }
                // Also through a link, in another case, or by the Data volume's path.
                let identity = FileIdentity(path: folder)
                if (otherVolumes + clouds).contains(where: { FileIdentity(path: $0).map { $0 == identity } ?? false }) { return true }
                // A tool that mounts shares side by side may remove the folder of
                // one that is off. The mount table names the others.
                let real = XcodeBuildFolderScanPolicy.realPath(folder)
                if shares().contains(where: { ($0 as NSString).deletingLastPathComponent == real }) { return true }
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return true }
                return names.allSatisfy { $0.hasPrefix(".") }
            }
            guard errno == ENOENT || errno == ENOTDIR else { return true }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return true
    }

    /// The orphaned entries under one editor's root.
    static func orphanedEntries(
        inRoot root: URL,
        access: ScanAccess,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> [URL] {
        guard ProtectedLocations.isReadable(root, access: access, home: home, fileManager: fileManager),
              let entries = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else { return [] }
        return entries.filter { entry in
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                return false
            }
            return isOrphaned(entry: entry, access: access, home: home, fileManager: fileManager)
        }
        .map(\.standardizedFileURL)
    }
}

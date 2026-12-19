import AppKit
import Darwin

/// Who is using a build cache, as the confirm sheet names it (#567).
nonisolated enum InUseOwner: Hashable, Sendable {
    /// A normal app. The sheet offers to quit it.
    case app(name: String, pid: pid_t, bundlePath: String)
    /// A compiler or build driver with no app of its own open.
    case build
    /// Anything else. It is named and left alone.
    case tool(name: String)
}

/// Turns the processes `BuildCacheInUseCheck` found into what the confirm sheet
/// shows (#567).
///
/// "node is using this" means nothing to someone who never started node, so a
/// process is shown as the app it belongs to where that is certain: it is the
/// app's own process, or its program sits inside the app's bundle, as Xcode's
/// build service does. A tool an app started from somewhere else, such as an
/// `npx` server, is still named as itself.
///
/// A compiler or build driver inside the bundle is the app's only when the app
/// started it. `xcodebuild` and `swift build` in a terminal run from inside
/// Xcode.app too, and quitting Xcode would not stop them, so they are a build.
///
/// Only a normal app gets a Quit button. Purge, anything in `/System`, and an
/// app with no Dock icon are named like a tool, so nothing here can quit a
/// system process.
nonisolated enum BuildCacheInUseOwners {
    struct RunningApp: Equatable, Sendable {
        let pid: pid_t
        let name: String
        let bundlePath: String
        /// A normal app that is neither Purge nor part of macOS.
        let canBeAskedToQuit: Bool
    }

    /// The path a process was started from, or nil when it has ended.
    typealias ExecutablePath = @Sendable (pid_t) -> String?
    /// The process that started one, or nil when it has ended.
    typealias ParentProcess = @Sendable (pid_t) -> pid_t?

    /// Compilers and build drivers. Their work ends by itself, so the sheet says
    /// to try again, where a package runner such as `npx` can serve all day.
    static let builders: Set<String> = [
        "xcodebuild", "swbbuildservice", "xcbbuildservice", "xctest",
        "swift", "swiftc", "swift-build", "swift-test", "swift-run", "swift-package", "swift-frontend", "clang",
        "cargo", "rustc", "go", "compile", "link", "mvn", "mvnw", "maven", "sbt",
        "bazel", "bazelisk", "dotnet", "msbuild", "ghc", "cabal", "stack", "pod",
    ]

    /// Each owner once: apps by name, then a build, then tools by name.
    static func owners(
        of users: [BuildCacheInUseCheck.User],
        apps: [RunningApp],
        executablePath: ExecutablePath = liveExecutablePath,
        parent: ParentProcess = liveParent
    ) -> [InUseOwner] {
        var found = Set<InUseOwner>()
        for user in users {
            // Only the kernel's path may tie a process to an app's bundle. The
            // program a process reports is its first argument, which it sets
            // itself, so it can name the process but never earn a Quit button.
            let resolved = executablePath(user.pid)
            let path = resolved ?? user.program
            // By its program's name too: a compiler seen only in the open files
            // has no tool, and would pass for a helper of the app it sits in.
            let isBuilder = (user.tool.map(builders.contains) ?? false)
                || builders.contains((path as NSString).lastPathComponent.lowercased())
            if let app = app(owning: user.pid, at: resolved, isBuilder: isBuilder, among: apps, parent: parent) {
                found.insert(app.canBeAskedToQuit
                    ? .app(name: app.name, pid: app.pid, bundlePath: app.bundlePath)
                    : .tool(name: app.name))
            } else if isBuilder {
                found.insert(.build)
            } else {
                found.insert(.tool(name: user.tool ?? (path as NSString).lastPathComponent))
            }
        }
        return found.sorted { rank($0) < rank($1) }
    }

    /// The running app a process is, or whose bundle holds its program. The
    /// deepest bundle wins, so a process in Simulator, which sits inside Xcode,
    /// is Simulator's while Simulator is open.
    ///
    /// A builder in the bundle counts only when the app is above it in the
    /// process tree. A helper that is no builder needs no such proof: macOS
    /// starts an app's XPC services itself, so their parent is launchd.
    private static func app(
        owning pid: pid_t,
        at path: String?,
        isBuilder: Bool,
        among apps: [RunningApp],
        parent: ParentProcess
    ) -> RunningApp? {
        if let own = apps.first(where: { $0.pid == pid }) { return own }
        guard let path else { return nil }
        let holder = apps
            .filter { !$0.bundlePath.isEmpty && PathContainment.isInside(path, $0.bundlePath) }
            .max { $0.bundlePath.count < $1.bundlePath.count }
        guard let holder else { return nil }
        // Two copies of one app can be open at once (`open -n`). The bundle
        // then says which app but not which copy. The copy above the process
        // in the tree is the one; with none there, the app is only named,
        // so Quit never goes to a copy that isn't using the cache.
        let copies = apps.filter { $0.bundlePath == holder.bundlePath }
        if copies.count > 1 {
            if let above = copies.first(where: { isStarted(pid, by: $0.pid, parent: parent) }) { return above }
            return isBuilder ? nil : RunningApp(pid: holder.pid, name: holder.name, bundlePath: holder.bundlePath, canBeAskedToQuit: false)
        }
        guard isBuilder else { return holder }
        return isStarted(pid, by: holder.pid, parent: parent) ? holder : nil
    }

    /// Whether `ancestor` is above `pid` in the process tree. The walk is
    /// capped, so a tree read while it changes can't loop.
    private static func isStarted(_ pid: pid_t, by ancestor: pid_t, parent: ParentProcess) -> Bool {
        var current = pid
        for _ in 0..<64 {
            guard let above = parent(current), above > 1, above != current else { return false }
            if above == ancestor { return true }
            current = above
        }
        return false
    }

    private static func rank(_ owner: InUseOwner) -> String {
        switch owner {
        case .app(let name, _, let bundlePath): "0\(name.lowercased())\(bundlePath)"
        case .build: "1"
        case .tool(let name): "2\(name.lowercased())"
        }
    }

    static let liveExecutablePath: ExecutablePath = { pid in
        guard pid > 0 else { return nil }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return String(cString: path)
    }

    static let liveParent: ParentProcess = { pid in
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// Every app the workspace lists as running.
    @MainActor static func runningApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bundle = app.bundleURL else { return nil }
            let path = bundle.standardizedFileURL.path
            return RunningApp(
                pid: app.processIdentifier,
                name: app.localizedName ?? bundle.deletingPathExtension().lastPathComponent,
                bundlePath: path,
                canBeAskedToQuit: canBeAskedToQuit(app)
            )
        }
    }

    @MainActor static func canBeAskedToQuit(_ app: NSRunningApplication) -> Bool {
        guard let bundle = app.bundleURL, app.activationPolicy == .regular, !app.isTerminated else { return false }
        if app.processIdentifier == getpid() || app.bundleIdentifier == Bundle.main.bundleIdentifier { return false }
        return !PathContainment.isInside(bundle.standardizedFileURL.path, "/System")
    }

    /// What is using each folder, by its standardized path. Folders nothing is
    /// using, and folders that could not be checked, have no entry: the sheet
    /// has nothing to name for them. Both lists are read once for all folders.
    ///
    /// The running apps are read after the two lists, not before. A second copy
    /// of an app that started while the lists were read is then in the answer,
    /// so a helper is never tied to the one copy an older answer happened to hold.
    static func owners(
        ofFolders folders: [URL],
        apps: @Sendable () async -> [RunningApp],
        home: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        openFiles: OpenFileCheck.Lister = OpenFileCheck.liveListing,
        commands: BuildCacheInUseCheck.CommandLister = BuildCacheInUseCheck.liveCommands,
        executablePath: ExecutablePath = liveExecutablePath,
        parent: ParentProcess = liveParent
    ) async -> [String: [InUseOwner]] {
        let checked = folders.filter {
            !BuildCacheInUseCheck.toolsKeepingACache(at: $0.standardizedFileURL.path, home: home).isEmpty
        }
        guard !checked.isEmpty else { return [:] }
        let running = commands()
        let listing = openFiles()
        var users: [String: [BuildCacheInUseCheck.User]] = [:]
        for folder in checked {
            let usage = BuildCacheInUseCheck.usage(
                of: folder, home: home, openFiles: { listing }, commands: { running }
            )
            if case .inUse(let found) = usage { users[folder.standardizedFileURL.path] = found }
        }
        guard !users.isEmpty else { return [:] }
        let apps = await apps()
        return users.mapValues { owners(of: $0, apps: apps, executablePath: executablePath, parent: parent) }
    }
}

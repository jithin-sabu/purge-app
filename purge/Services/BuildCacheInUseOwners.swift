import AppKit
import Darwin

/// Who is using a build cache, as the confirm sheet names it (#567).
nonisolated enum InUseOwner: Hashable, Sendable {
    /// A normal app. The sheet offers to quit it.
    case app(name: String, pid: pid_t, bundlePath: String)
    /// A compiler or build driver with no app of its own open.
    case build
    /// Any other process. With `stops` the sheet offers to stop it (#567 step
    /// 2); with none it is named and left alone.
    case tool(name: String, stops: [ToolProcess] = [])
}

extension InUseOwner {
    /// What the sheet tracks a Quit or Stop under while it waits: the app's
    /// bundle path, or the tool's name. Nil when the owner has no button.
    var actionKey: String? {
        switch self {
        case .app(_, _, let bundlePath): bundlePath
        case .build: nil
        case .tool(let name, let stops): stops.isEmpty ? nil : "tool:\(name)"
        }
    }
}

/// One process a Stop button ends. The path and start time are read again at
/// the click, so a process id that was handed to another process in the
/// meantime is never signalled.
nonisolated struct ToolProcess: Hashable, Sendable {
    let pid: pid_t
    let path: String
    let startedAt: UInt64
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
/// A tool outside any bundle is shown as the normal app above it in the process
/// tree (step 2): an `npx` server Claude started reads "Claude is using this",
/// with Quit Claude, because stopping node directly would break Claude's tools
/// with no explanation. The tree is public (`proc_pidinfo`); macOS's own record
/// of the responsible app is a private call and is not used. On 2026-12-19 the
/// tree found the app for every tool tried, and named Claude where the private
/// call named only Claude's command-line helper.
///
/// A tool with no app above it gets a Stop button, and so does one started in a
/// terminal app, where quitting the app would close every tab. A tool whose
/// parent has exited belongs to launchd and counts as having no app. A build
/// never gets a button: it ends by itself.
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
    /// When a process started, in seconds since 1970, or nil when it has ended.
    typealias StartTime = @Sendable (pid_t) -> UInt64?

    /// Terminal apps, by the name of their bundle. A tool started in one is the
    /// user's own doing, so it is named and offered Stop, not Quit Terminal.
    static let terminalBundles: Set<String> = [
        "terminal.app", "iterm.app", "iterm2.app", "ghostty.app", "warp.app", "kitty.app", "alacritty.app",
        "wezterm.app", "hyper.app", "tabby.app", "rio.app", "wave.app", "cmux.app",
    ]

    /// Where macOS keeps its own background programs. Nothing there gets Stop.
    private static let systemFolders = ["/System", "/usr/libexec", "/usr/sbin", "/sbin", "/Library/Apple"]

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
        parent: ParentProcess = liveParent,
        startTime: StartTime = liveStartTime
    ) -> [InUseOwner] {
        var found = Set<InUseOwner>()
        var stops: [String: Set<ToolProcess>] = [:]
        let userPids = Set(users.map(\.pid).filter { $0 > 0 })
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
                continue
            }
            if isBuilder {
                found.insert(.build)
                continue
            }
            let above = ancestors(of: user.pid, parent: parent)
            let starter = above.lazy.compactMap { pid in apps.first { $0.pid == pid && $0.canBeAskedToQuit } }.first
            if let starter, !isTerminal(starter) {
                found.insert(.app(name: starter.name, pid: starter.pid, bundlePath: starter.bundlePath))
                continue
            }
            // A tool another found tool started is that tool's: `npm exec`
            // starts node, and stopping npm is what ends both.
            if above.contains(where: userPids.contains) { continue }
            let name = user.tool ?? (path as NSString).lastPathComponent
            var set = stops[name] ?? []
            // Stop needs the kernel's path too: it is what the click checks.
            if let resolved, let started = startTime(user.pid), canBeStopped(user.pid, at: resolved) {
                set.insert(ToolProcess(pid: user.pid, path: resolved, startedAt: started))
            }
            stops[name] = set
        }
        for (name, set) in stops {
            found.insert(.tool(name: name, stops: set.sorted { $0.pid < $1.pid }))
        }
        return found.sorted { rank($0) < rank($1) }
    }

    /// What to call the processes holding files open, for a message that has
    /// no buttons: the app that started each, or the tool's own name.
    static func names(
        ofHolders holders: [OpenFileCheck.Holder],
        apps: [RunningApp],
        executablePath: ExecutablePath = liveExecutablePath,
        parent: ParentProcess = liveParent
    ) -> [String] {
        let users = holders.map { BuildCacheInUseCheck.User(pid: $0.pid, program: $0.command, tool: nil) }
        return owners(of: users, apps: apps, executablePath: executablePath, parent: parent, startTime: { _ in nil })
            .compactMap { owner in
                switch owner {
                case .app(let name, _, _): name
                case .tool(let name, _): name
                case .build: nil
                }
            }
    }

    /// The processes above one in the tree, nearest first, up to but not
    /// including launchd. The walk is capped, so a tree read while it changes
    /// can't loop.
    static func ancestors(of pid: pid_t, parent: ParentProcess) -> [pid_t] {
        var result: [pid_t] = []
        var current = pid
        for _ in 0..<64 {
            guard let above = parent(current), above > 1, above != current, !result.contains(above) else { break }
            result.append(above)
            current = above
        }
        return result
    }

    static func isTerminal(_ app: RunningApp) -> Bool {
        terminalBundles.contains((app.bundlePath as NSString).lastPathComponent.lowercased())
    }

    /// Whether the process a Stop button was made for is still that process:
    /// same program, same start time, and still one Purge may stop.
    static func isStillRunning(
        _ process: ToolProcess,
        executablePath: ExecutablePath = liveExecutablePath,
        startTime: StartTime = liveStartTime
    ) -> Bool {
        executablePath(process.pid) == process.path && startTime(process.pid) == process.startedAt
            && canBeStopped(process.pid, at: process.path)
    }

    /// Never Purge, launchd or one of macOS's own background programs.
    static func canBeStopped(_ pid: pid_t, at path: String) -> Bool {
        guard pid > 1, pid != getpid(), path.hasPrefix("/") else { return false }
        // The kernel gives the real path, `/private/var/…` where the bundle's
        // own URL can say `/var/…`, so every spelling of the bundle is tried.
        if OpenFileCheck.spellings(of: Bundle.main.bundleURL).contains(where: { PathContainment.isInside(path, $0) }) {
            return false
        }
        return !systemFolders.contains { PathContainment.isInside(path, $0) }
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

    /// Whether `ancestor` is above `pid` in the process tree.
    private static func isStarted(_ pid: pid_t, by ancestor: pid_t, parent: ParentProcess) -> Bool {
        ancestors(of: pid, parent: parent).contains(ancestor)
    }

    private static func rank(_ owner: InUseOwner) -> String {
        switch owner {
        case .app(let name, _, let bundlePath): "0\(name.lowercased())\(bundlePath)"
        case .build: "1"
        case .tool(let name, _): "2\(name.lowercased())"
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

    static let liveStartTime: StartTime = { pid in
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec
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
        parent: ParentProcess = liveParent,
        startTime: StartTime = liveStartTime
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
        return users.mapValues {
            owners(of: $0, apps: apps, executablePath: executablePath, parent: parent, startTime: startTime)
        }
    }
}

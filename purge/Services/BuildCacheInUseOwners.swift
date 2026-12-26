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
    /// bundle path and process id, or one key for each process a tool's Stop
    /// ends. Empty when the owner has no button.
    ///
    /// A tool's state is kept per process, not per button. When one of two
    /// node servers ends, the button's list changes, and the one still running
    /// must keep its "still running" line and not be asked twice.
    var actionKeys: [String] {
        switch self {
        // With the process id: two copies of one app can both be on the
        // sheet, and asking one to quit must not mark the other.
        case .app(_, let pid, let bundlePath): ["\(bundlePath)#\(pid)"]
        case .build: []
        case .tool(_, let stops): stops.map(\.actionKey)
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

    /// With the start time, so a later process with the same id is another key.
    var actionKey: String { "pid:\(pid):\(startedAt)" }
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
        var bundleID: String? = nil
    }

    /// The path a process was started from, or nil when it has ended.
    typealias ExecutablePath = @Sendable (pid_t) -> String?
    /// The process that started one, or nil when it has ended.
    typealias ParentProcess = @Sendable (pid_t) -> pid_t?
    /// When a process started, in microseconds since 1970, or nil when it has ended.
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
        // First what each process is by itself, then which tools another
        // answer already covers.
        owners(from: resolve(users, apps: apps, executablePath: executablePath, parent: parent, startTime: startTime))
    }

    /// One process that is using a file, and what it is.
    private struct ResolvedUser {
        let pid: pid_t
        let above: [pid_t]
        var what: Resolution
    }

    private static func resolve(
        _ users: [BuildCacheInUseCheck.User],
        apps: [RunningApp],
        executablePath: ExecutablePath,
        parent: ParentProcess,
        startTime: StartTime
    ) -> [ResolvedUser] {
        var resolved: [ResolvedUser] = []
        for user in users {
            // A start time read with the list that no longer matches means the
            // id now belongs to another process. The one that used the cache
            // has ended, so nothing is said about it, and nothing below is
            // read from the process that took its id.
            let startedNow = startTime(user.pid)
            if let seen = user.startedAt, startedNow != seen { continue }
            // Only the kernel's path may tie a process to an app's bundle. The
            // program a process reports is its first argument, which it sets
            // itself, so it can name the process but never earn a Quit button.
            let kernelPath = executablePath(user.pid)
            let path = kernelPath ?? user.program
            // By its program's name too: a compiler seen only in the open files
            // has no tool, and would pass for a helper of the app it sits in.
            let isBuilder = (user.tool.map(builders.contains) ?? false)
                || builders.contains((path as NSString).lastPathComponent.lowercased())
            let above = ancestors(of: user.pid, parent: parent)
            let what: Resolution
            if let app = app(owning: user.pid, at: kernelPath, isBuilder: isBuilder, among: apps, parent: parent) {
                what = app.canBeAskedToQuit ? .app(app) : .named(app.name)
            } else if isBuilder {
                what = .build
            } else if let starter = starter(above: above, apps: apps, executablePath: executablePath) {
                what = .app(starter)
            } else {
                let name = user.tool ?? (path as NSString).lastPathComponent
                // Stop needs the kernel's path too: it is what the click checks.
                // An interactive shell ignores the request, so it is only named.
                // The shell is told by its real program, not only by the label:
                // `bash -c 'npm exec serve'` is labelled npm and is still bash.
                //
                // The start time must be the one read with the process list.
                // One read now could be another process's, if the id changed
                // hands since, so a process with none is only named.
                if !shells.contains(name.lowercased()), let kernelPath,
                   !shells.contains((kernelPath as NSString).lastPathComponent.lowercased()),
                   let started = user.startedAt, canBeStopped(user.pid, at: kernelPath) {
                    what = .tool(name, ToolProcess(pid: user.pid, path: kernelPath, startedAt: started))
                } else {
                    what = .tool(name, nil)
                }
            }
            resolved.append(ResolvedUser(pid: user.pid, above: above, what: what))
        }
        return resolved
    }

    /// The processes a button on the sheet ends. A tool under one of them is
    /// left out, because the sheet already offers something that ends it: Stop
    /// on a tool above it (`npm exec` starts node, and stopping npm ends both)
    /// or Quit on an app above it. Under a build, a shell or anything else with
    /// no button it keeps its own line, or a server started by `cargo run`
    /// would never get Stop.
    private static func actionable(_ resolved: [ResolvedUser]) -> Set<pid_t> {
        Set(resolved.compactMap { entry -> pid_t? in
            switch entry.what {
            case .app: entry.pid
            case .tool(_, let stop): stop == nil ? nil : entry.pid
            case .named, .build: nil
            }
        }.filter { $0 > 0 })
    }

    private static func owners(from resolved: [ResolvedUser]) -> [InUseOwner] {
        let actionable = actionable(resolved)
        var found = Set<InUseOwner>()
        var stops: [String: Set<ToolProcess>] = [:]
        for entry in resolved {
            switch entry.what {
            case .app(let app):
                found.insert(.app(name: app.name, pid: app.pid, bundlePath: app.bundlePath))
            case .named(let name):
                found.insert(.tool(name: name))
            case .build:
                found.insert(.build)
            case .tool(let name, let stop):
                if entry.above.contains(where: actionable.contains) { continue }
                var set = stops[name] ?? []
                if let stop { set.insert(stop) }
                stops[name] = set
            }
        }
        for (name, set) in stops {
            found.insert(.tool(name: name, stops: set.sorted { $0.pid < $1.pid }))
        }
        return found.sorted { rank($0) < rank($1) }
    }

    /// What one process is, before tools are folded into what started them.
    private enum Resolution {
        /// A normal app the sheet can ask to quit.
        case app(RunningApp)
        /// Named only: an app that can't be asked to quit.
        case named(String)
        case build
        /// A tool, with the process Stop would end when it may be stopped.
        case tool(String, ToolProcess?)
    }

    /// Interactive shells and the programs that hold them. They ignore SIGTERM
    /// or exist to outlive it, so Stop would only ever report "still running".
    static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "login", "tmux", "screen"]

    /// The processes an open-file listing found, with the start time of each
    /// one that was already running when the listing began. That process had
    /// the id for the whole listing, so it is the one that was listed. One that
    /// started later may have taken over the id of a process that ended, so it
    /// gets no start time, and `holding` offers no button for it.
    static func users(
        for holders: [OpenFileCheck.Holder],
        listedFrom began: Date,
        startTime: StartTime = liveStartTime
    ) -> [BuildCacheInUseCheck.User] {
        let limit = UInt64(max(0, began.timeIntervalSince1970) * 1_000_000)
        return holders.map { holder in
            let started = startTime(holder.pid).flatMap { $0 < limit ? $0 : nil }
            return BuildCacheInUseCheck.User(pid: holder.pid, program: holder.command, tool: nil, startedAt: started)
        }
    }

    /// What the command-line tool removal sheet says about the processes
    /// holding a tool's files: the names for its message, and the owners its
    /// buttons act on. Both come from one reading of the processes, so the
    /// message never names something another way than its button does.
    ///
    /// An app is known by its name, and so is a tool with a Stop button. A tool
    /// or a build with no button keeps its process id, which is what the user
    /// needs to end it by hand. A tool that ends with another one on the sheet
    /// is left out, as in `owners`.
    ///
    /// Stricter than the clean sheet, where the pick can be cleaned anyway:
    ///
    /// - A process with no start time may not be the one that was listed. It
    ///   goes by the name `lsof` gave, and earns neither Quit nor Stop.
    /// - An app that opened after the process did not start it, so quitting it
    ///   may not end it. It is a new copy of an app whose helper lived on, and
    ///   it is only named.
    static func holding(
        _ users: [BuildCacheInUseCheck.User],
        apps: [RunningApp],
        executablePath: ExecutablePath = liveExecutablePath,
        parent: ParentProcess = liveParent,
        startTime: StartTime = liveStartTime
    ) -> (names: [String], owners: [InUseOwner]) {
        let programs = Dictionary(users.map { ($0.pid, ($0.program as NSString).lastPathComponent) }, uniquingKeysWith: { first, _ in first })
        let resolved = users.flatMap { user -> [ResolvedUser] in
            guard let started = user.startedAt else {
                let name = (user.program as NSString).lastPathComponent
                return [ResolvedUser(pid: user.pid, above: ancestors(of: user.pid, parent: parent), what: .tool(name, nil))]
            }
            return resolve([user], apps: apps, executablePath: executablePath, parent: parent, startTime: startTime).map { entry in
                guard case .app(let app) = entry.what else { return entry }
                guard let opened = startTime(app.pid), opened <= started else {
                    var named = entry
                    named.what = .named(app.name)
                    return named
                }
                return entry
            }
        }
        let actionable = actionable(resolved)
        var names: [String] = []
        for entry in resolved {
            let name: String
            switch entry.what {
            case .app(let app):
                name = app.name
            case .named(let app):
                name = app
            case .build:
                name = "\(programs[entry.pid] ?? "") (\(entry.pid))"
            case .tool(let tool, let stop):
                if entry.above.contains(where: actionable.contains) { continue }
                name = stop == nil ? "\(tool) (\(entry.pid))" : tool
            }
            if !names.contains(name) { names.append(name) }
        }
        // Every process ended between the listing and this reading. The
        // removal is still refused, so the message still says what it was.
        if names.isEmpty { names = users.map { "\(programs[$0.pid] ?? "") (\($0.pid))" } }
        return (names, owners(from: resolved))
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

    /// The normal app that started a tool, walking up from the tool, or nil
    /// when the tool should be named and offered Stop instead.
    ///
    /// The walk ends at a terminal, whichever comes first: an app on the
    /// terminal list, even one that can't be asked to quit, or `login`, which
    /// Terminal and iTerm start each tab's shell with. A terminal that is not
    /// on the list and does the same is caught too, so its tabs are not all
    /// closed to stop one tool. One that starts its shell directly still
    /// reads as an ordinary app.
    private static func starter(above: [pid_t], apps: [RunningApp], executablePath: ExecutablePath) -> RunningApp? {
        for pid in above {
            if let app = apps.first(where: { $0.pid == pid }) {
                if isTerminal(app) { return nil }
                if app.canBeAskedToQuit { return app }
                continue
            }
            // The system's own login only, by its full path. A helper that
            // happens to be called login is no sign of a terminal.
            if executablePath(pid) == "/usr/bin/login" { return nil }
        }
        return nil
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

    static let liveStartTime: StartTime = { BuildCacheInUseCheck.startTime(of: $0) }

    /// Every app the workspace lists as running.
    @MainActor static func runningApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bundle = app.bundleURL else { return nil }
            let path = bundle.standardizedFileURL.path
            return RunningApp(
                pid: app.processIdentifier,
                name: app.localizedName ?? bundle.deletingPathExtension().lastPathComponent,
                bundlePath: path,
                canBeAskedToQuit: canBeAskedToQuit(app),
                bundleID: app.bundleIdentifier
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
    ///
    /// A VN project (#591) is not a build cache. It is in use while VN is open,
    /// whatever VN has open in it, because the move refuses it until VN has quit.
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
        let projects = folders.filter { VNProjectScanPolicy.isProjectPath($0.standardizedFileURL.path, home: home) }
        var projectOwners: [String: [InUseOwner]] = [:]
        if !projects.isEmpty {
            let found = vnOwners(among: await apps())
            if !found.isEmpty {
                for project in projects { projectOwners[project.standardizedFileURL.path] = found }
            }
        }
        guard !checked.isEmpty else { return projectOwners }
        let running = commands()
        let listing = openFiles()
        var users: [String: [BuildCacheInUseCheck.User]] = [:]
        for folder in checked {
            let usage = BuildCacheInUseCheck.usage(
                of: folder, home: home, openFiles: { listing }, commands: { running }
            )
            if case .inUse(let found) = usage { users[folder.standardizedFileURL.path] = found }
        }
        guard !users.isEmpty else { return projectOwners }
        let apps = await apps()
        return users.mapValues {
            owners(of: $0, apps: apps, executablePath: executablePath, parent: parent, startTime: startTime)
        }.merging(projectOwners) { cache, _ in cache }
    }

    /// VN, once for each open copy, as the owner of every VN project (#591).
    static func vnOwners(among apps: [RunningApp]) -> [InUseOwner] {
        apps.filter { $0.bundleID == VNProjectScanPolicy.bundleID }.map { app in
            app.canBeAskedToQuit
                ? .app(name: app.name, pid: app.pid, bundlePath: app.bundlePath)
                : .tool(name: app.name)
        }
    }
}

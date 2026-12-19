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
        executablePath: ExecutablePath = liveExecutablePath
    ) -> [InUseOwner] {
        var found = Set<InUseOwner>()
        for user in users {
            let path = executablePath(user.pid) ?? user.program
            if let app = app(owning: user.pid, at: path, among: apps) {
                found.insert(app.canBeAskedToQuit
                    ? .app(name: app.name, pid: app.pid, bundlePath: app.bundlePath)
                    : .tool(name: app.name))
            } else if let tool = user.tool, builders.contains(tool) {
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
    private static func app(owning pid: pid_t, at path: String, among apps: [RunningApp]) -> RunningApp? {
        if let own = apps.first(where: { $0.pid == pid }) { return own }
        return apps
            .filter { !$0.bundlePath.isEmpty && PathContainment.isInside(path, $0.bundlePath) }
            .max { $0.bundlePath.count < $1.bundlePath.count }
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
    static func owners(
        ofFolders folders: [URL],
        apps: [RunningApp],
        home: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        openFiles: OpenFileCheck.Lister = OpenFileCheck.liveListing,
        commands: BuildCacheInUseCheck.CommandLister = BuildCacheInUseCheck.liveCommands,
        executablePath: ExecutablePath = liveExecutablePath
    ) -> [String: [InUseOwner]] {
        let checked = folders.filter {
            !BuildCacheInUseCheck.toolsKeepingACache(at: $0.standardizedFileURL.path, home: home).isEmpty
        }
        guard !checked.isEmpty else { return [:] }
        let running = commands()
        let listing = openFiles()
        var result: [String: [InUseOwner]] = [:]
        for folder in checked {
            let usage = BuildCacheInUseCheck.usage(
                of: folder, home: home, openFiles: { listing }, commands: { running }
            )
            guard case .inUse(let users) = usage else { continue }
            result[folder.standardizedFileURL.path] = owners(of: users, apps: apps, executablePath: executablePath)
        }
        return result
    }
}

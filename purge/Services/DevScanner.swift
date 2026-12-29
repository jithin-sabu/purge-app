import Foundation
import os

enum DeveloperScanEvent {
    case devToolFound(DevTool)
    case devToolSizeResolved(id: String, pathSizeBytesByPath: [String: Int64], sizeBytes: Int64, lastModified: Date)
    case projectGroupFound(ProjectGroup)
    case projectScanIssue(ProjectScanIssue)
    case simulatorFound(SimulatorDevice)
    case simulatorSizeResolved(id: UUID, sizeBytes: Int64)
    /// Booted simulators, already sized. Shown so their space is accounted for, never
    /// offered: `simctl delete` is not run on a device something may be using.
    case runningSimulatorsFound([SimulatorDevice])
    /// Sized on arrival: `simctl` reports the image size, so there is no sizing pass.
    case simulatorRuntimeFound(SimulatorRuntime)
    /// An optional Xcode component such as the Metal Toolchain, already sized (#132).
    case xcodeComponentFound(XcodeComponent)
    /// Claude's Cowork VM disk while it can't be removed, such as while Claude is
    /// open. Shown with its checkbox off, never offered (#545).
    case coworkVMImageHeld(CoworkVMImageScanPolicy.Hold)
    /// Sent after the git worktree rows, while Settings' Show pull requests from
    /// GitHub is on (#530): asks GitHub about them and returns their facts by
    /// worktree path. The scan ends without it, since GitHub can take many
    /// seconds and only decides the rows' icons.
    case pullRequestsAwaited(@Sendable () async -> [String: FinishedWorktreeScanPolicy.Facts])
}

/// `nonisolated` for the same reason as `CacheScanner` — a probe confirmed
/// `runDeveloperScan` was executing on the main thread despite `Task.detached`.
nonisolated final class DevScanner {
    private struct DevToolSizeJob {
        let toolID: String
        let toolLabel: String
        let paths: [URL]
    }

    /// Maps scanner labels to keys in `explanations.json`.
    static let toolExplanationKeys: [String: String] = [
        "Xcode Derived Data": "DerivedData",
        "Xcode Device Support": "xcode-device-support",
        "Xcode Device Logs": "xcode-device-logs",
        "Xcode Archives": "xcode-archives",
        "Xcode Caches": "xcode-app",
        "Homebrew Cache": "homebrew-cache",
        "Gradle Cache": "gradle-global-cache",
        "Docker Desktop": "docker",
        "npm Cache": "npm-cache",
        "pnpm Store": "pnpm-store",
        "Yarn Cache": "yarn-cache",
        "CocoaPods": "cocoapods-spec-repos",
        "Android Build Cache": "android-sdk",
        "VS Code Cache": "vscode",
        "Cursor Cache": "cursor",
        "JetBrains Cache": "jetbrains",
        "Zed Cache": "zed",
        GoModuleCacheScanPolicy.label: GoModuleCacheScanPolicy.explanationKey,
        "Go Build Cache": "go-build-cache",
        "Maven Cache": "maven",
        "SBT Cache": "sbt",
        "Ruby Gems": "rubygems",
        "Bundler Cache": "bundler",
        "Composer Cache": "composer",
        "Cargo Registry": "cargo",
        CargoTargetDirScanPolicy.label: CargoTargetDirScanPolicy.explanationKey,
        "sccache Compiler Cache": "sccache-cache",
        "Terraform Cache": "terraform",
        "GitHub Actions Cache": "githubactions",
        "Vagrant Cache": "vagrant",
        "Zsh Cache": "zsh",
        "Electron App Caches": "electron",
        PlaywrightBuildScanPolicy.label: PlaywrightBuildScanPolicy.explanationKey,
        "npm npx Cache": "npm-npx-cache",
        "npm Logs": "npm-logs",
        "Xcode Documentation Cache": "xcode-docs-cache",
        "Corepack Cache": "corepack-cache",
        "Cursor Agent Leftovers": "cursor-agent-leftover",
        "Orphaned Git Worktrees": "orphaned-git-worktree",
        "Deno Cache": "deno-cache",
        "Simulator Caches": "coresimulator-caches",
        "Xcode Test Devices": "xctest-devices",
        "Old Claude Code Versions": "old-cli-versions",
        "Old Cursor Agent Versions": "old-cli-versions",
        "Old Grok Versions": "old-cli-versions",
        "Cursor Agent Install Leftovers": "cursor-agent-install-leftovers",
        "Old Claude Code Downloads": "claude-code-downloads",
        "Unused Android System Images": "android-system-images",
        "Old Figma Profiles": "old-figma-profiles",
        "Unfinished Vite+ Node Downloads": "vite-plus-node-install-leftovers",
        "Dart Pub Cache": "pub-cache",
        "pre-commit Environments": "pre-commit-cache",
        "prek Cache": "prek-cache",
        "uv Package Cache": "uv-cache",
        "Prisma Engines": "prisma-nodejs",
        "Expo Cache": "expo-cache",
        "pyenv and rbenv Downloads": "version-manager-downloads",
        "Oh My Zsh Cache": "oh-my-zsh-cache",
        "opam Download Cache": "opam-download-cache",
        "Puppeteer Browsers": "puppeteer-browsers",
        "Conda Package Cache": "conda-packages",
        "Dart Analysis Cache": "dart-analysis-cache",
        "Hermes Agent Cache": "hermes-agent-cache",
        "opencode Cache": "opencode-cache",
        CoworkVMImageScanPolicy.label: CoworkVMImageScanPolicy.explanationKey,
        "Antigravity Browser Cache": "antigravity-browser-cache",
        "Bun Cache": "bun-cache",
        "nvm Download Cache": "nvm-download-cache",
        "giget Template Cache": "giget-cache",
        "Firebase Emulators": "firebase-emulators",
        "Unity Package Cache": "unity-package-cache",
        "Unity Asset Store Downloads": "unity-asset-store",
        "Gradle Logs and Temp Files": "gradle-leftovers",
        "Clang Module Cache": "clang-module-cache",
        "VS Code Old Workspace Data": "orphaned-editor-workspace-storage",
        "Cursor Old Workspace Data": "orphaned-editor-workspace-storage"
    ]

    private func safetyInfo(forToolLabel toolLabel: String, primaryPath: URL?) -> SafetyInfo {
        Self.automaticSafetyInfo(forDevToolLabel: toolLabel, primaryPath: primaryPath)
    }

    /// Shared automatic safety resolution for global dev tool rows.
    nonisolated static func automaticSafetyInfo(forDevToolLabel toolLabel: String, primaryPath: URL?) -> SafetyInfo {
        // One row per NDK version. Each label is its own definition key, so the
        // rows stay apart, and the headline names the version (#324).
        if let version = OldToolVersionScanPolicy.ndkVersion(inLabel: toolLabel) {
            let base = SafetyInfo.fromExplanationDatabase(
                key: OldToolVersionScanPolicy.ndkExplanationKey,
                friendlyFallback: toolLabel
            )
            return SafetyInfo(
                level: base.level,
                headline: String(localized: "Android NDK \(version)"),
                explanation: base.explanation,
                recoverySteps: base.recoverySteps,
                reinstallCommand: base.reinstallCommand
            )
        }
        // One row per build-tools and platform version, named like the NDK rows (#467).
        if let version = AndroidSDKVersionPolicy.buildToolsVersion(inLabel: toolLabel) {
            let base = SafetyInfo.fromExplanationDatabase(
                key: AndroidSDKVersionPolicy.buildToolsExplanationKey,
                friendlyFallback: toolLabel
            )
            return SafetyInfo(
                level: base.level,
                headline: String(localized: "Android SDK Build-Tools \(version)"),
                explanation: base.explanation,
                recoverySteps: base.recoverySteps,
                reinstallCommand: base.reinstallCommand
            )
        }
        if let level = AndroidSDKVersionPolicy.platformLevel(inLabel: toolLabel) {
            let base = SafetyInfo.fromExplanationDatabase(
                key: AndroidSDKVersionPolicy.platformExplanationKey,
                friendlyFallback: toolLabel
            )
            return SafetyInfo(
                level: base.level,
                headline: String(localized: "Android SDK Platform \(level)"),
                explanation: base.explanation,
                recoverySteps: base.recoverySteps,
                reinstallCommand: base.reinstallCommand
            )
        }
        // One row per nvm Node version, named like the NDK rows (#400).
        if let version = NvmNodeVersionPolicy.version(inLabel: toolLabel) {
            let base = SafetyInfo.fromExplanationDatabase(
                key: NvmNodeVersionPolicy.explanationKey,
                friendlyFallback: toolLabel
            )
            return SafetyInfo(
                level: base.level,
                headline: String(localized: "Node.js \(version) (nvm)"),
                explanation: base.explanation,
                recoverySteps: base.recoverySteps,
                reinstallCommand: "nvm install \(version)"
            )
        }
        // One row per Vite+ Node version, named like the nvm rows (#398).
        if let version = VitePlusNodeVersionPolicy.version(inLabel: toolLabel) {
            let base = SafetyInfo.fromExplanationDatabase(
                key: VitePlusNodeVersionPolicy.explanationKey,
                friendlyFallback: toolLabel
            )
            return SafetyInfo(
                level: base.level,
                headline: String(localized: "Node.js \(version) (Vite+)"),
                explanation: base.explanation,
                recoverySteps: base.recoverySteps,
                reinstallCommand: "vp env install \(version)"
            )
        }
        // One row per rustup toolchain, named by its whole folder name (#406).
        if let toolchain = RustupToolchainPolicy.toolchain(inLabel: toolLabel) {
            let base = SafetyInfo.fromExplanationDatabase(
                key: RustupToolchainPolicy.explanationKey,
                friendlyFallback: toolLabel
            )
            return SafetyInfo(
                level: base.level,
                headline: String(localized: "Rust \(toolchain) (rustup)"),
                explanation: base.explanation,
                recoverySteps: base.recoverySteps,
                reinstallCommand: RustupToolchainPolicy.reinstallCommand(
                    forFolderName: toolchain, at: primaryPath?.standardizedFileURL.path
                )
            )
        }
        // One row per uv Python version, named by its version (#405).
        if let folder = UvPythonVersionPolicy.folder(inLabel: toolLabel) {
            let base = SafetyInfo.fromExplanationDatabase(
                key: UvPythonVersionPolicy.explanationKey,
                friendlyFallback: toolLabel
            )
            let version = UvPythonVersionPolicy.displayVersion(ofFolderName: folder)
            return SafetyInfo(
                level: base.level,
                headline: String(localized: "Python \(version) (uv)"),
                explanation: base.explanation,
                recoverySteps: base.recoverySteps,
                reinstallCommand: UvPythonVersionPolicy.reinstallCommand(forFolderName: folder)
            )
        }
        // One row per pyenv version, named like the nvm rows (#404).
        if let version = PyenvPythonVersionPolicy.version(inLabel: toolLabel) {
            let base = SafetyInfo.fromExplanationDatabase(
                key: PyenvPythonVersionPolicy.explanationKey,
                friendlyFallback: toolLabel
            )
            return SafetyInfo(
                level: base.level,
                headline: String(localized: "Python \(version) (pyenv)"),
                explanation: base.explanation,
                recoverySteps: base.recoverySteps,
                reinstallCommand: PyenvPythonVersionPolicy.reinstallCommand(forVersion: version)
            )
        }
        let key = toolExplanationKeys[toolLabel] ?? toolLabel
        return SafetyInfo.fromExplanationDatabase(
            key: key,
            friendlyFallback: toolLabel
        )
    }

    func scanDevToolsStream(access: ScanAccess) -> AsyncStream<DeveloperScanEvent> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                await self.runDeveloperScan(access: access, continuation: continuation)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func discoverProjectsStream(access: ScanAccess) -> AsyncStream<DeveloperScanEvent> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                _ = await self.discoverProjects(access: access, continuation: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runDeveloperScan(
        access: ScanAccess,
        continuation: AsyncStream<DeveloperScanEvent>.Continuation
    ) async {
        let globalDiscoveryStart = Date()
        let (tools, toolSizeJobs, coworkHold) = scanGlobalCachePlaceholders(access: access)
        ScanPhaseTiming.finish(
            "global dev tool discovery",
            since: globalDiscoveryStart,
            detail: "\(tools.count) tools, \(toolSizeJobs.count) size jobs"
        )
        for tool in tools {
            if Task.isCancelled {
                continuation.finish()
                return
            }
            continuation.yield(.devToolFound(tool))
        }
        if let coworkHold {
            continuation.yield(.coworkVMImageHeld(coworkHold))
        }

        // The device rows and the runtime rows' counts read the same device list,
        // so `simctl` lists devices once per scan (#178).
        let deviceListing = DeviceListingOnce.live()

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                if Task.isCancelled { return }
                let start = Date()
                // The worktree checks run on threads of their own, which can't
                // see this task's cancellation, so a flag carries it to them.
                let cancelled = OSAllocatedUnfairLock(initialState: false)
                let (tools, jobs, worktrees) = await withTaskCancellationHandler {
                    self.scanWorktreesAndBuildFolders(access: access, isCancelled: { cancelled.withLock { $0 } })
                } onCancel: {
                    cancelled.withLock { $0 = true }
                }
                ScanPhaseTiming.finish(
                    "worktree and build folder discovery",
                    since: start,
                    detail: "\(tools.count) tools"
                )
                for tool in tools {
                    if Task.isCancelled { return }
                    continuation.yield(.devToolFound(tool))
                }
                if !worktrees.isEmpty, GitHubPullRequests.isEnabled() {
                    continuation.yield(.pullRequestsAwaited { await FinishedWorktreeScanPolicy.pullRequestFacts(of: worktrees) })
                }
                await self.runDevToolSizeJobs(jobs, continuation: continuation)
            }

            group.addTask { [toolSizeJobs] in
                let sizingStart = Date()
                await self.runDevToolSizeJobs(toolSizeJobs, continuation: continuation)
                let pathCount = toolSizeJobs.reduce(0) { $0 + $1.paths.count }
                ScanPhaseTiming.finish(
                    "global dev tool sizing",
                    since: sizingStart,
                    detail: "\(toolSizeJobs.count) tools, \(pathCount) paths"
                )
            }

            group.addTask {
                if Task.isCancelled { return }
                let simDiscoveryStart = Date()
                let listing = await self.discoverSimulatorsWithoutSizes(access: access, deviceListing: deviceListing)
                let simulators = listing.shutdown
                ScanPhaseTiming.finish(
                    "simulator discovery",
                    since: simDiscoveryStart,
                    detail: "\(simulators.count) shutdown simulators, \(listing.running.count) running"
                )
                for simulator in simulators {
                    if Task.isCancelled { return }
                    continuation.yield(.simulatorFound(simulator))
                }
                let simSizingStart = Date()
                await self.runSimulatorSizeJobs(simulators, continuation: continuation)
                if !listing.running.isEmpty, !Task.isCancelled {
                    continuation.yield(.runningSimulatorsFound(Self.sized(listing.running)))
                }
                ScanPhaseTiming.finish(
                    "simulator sizing",
                    since: simSizingStart,
                    detail: "\(simulators.count) device folders"
                )
            }

            group.addTask {
                if Task.isCancelled { return }
                let runtimeStart = Date()
                let runtimes = await self.discoverSimulatorRuntimes(deviceListing: deviceListing)
                ScanPhaseTiming.finish(
                    "simulator runtime discovery",
                    since: runtimeStart,
                    detail: "\(runtimes.count) runtimes"
                )
                for runtime in runtimes {
                    if Task.isCancelled { return }
                    continuation.yield(.simulatorRuntimeFound(runtime))
                }
            }

            group.addTask {
                if Task.isCancelled { return }
                let componentStart = Date()
                let components = await self.discoverXcodeComponents()
                ScanPhaseTiming.finish(
                    "xcode component discovery",
                    since: componentStart,
                    detail: "\(components.count) components"
                )
                for component in components {
                    if Task.isCancelled { return }
                    continuation.yield(.xcodeComponentFound(component))
                }
            }
        }

        continuation.finish()
    }

    // MARK: - Simulator runtimes

    /// Every deletable runtime image `simctl` knows about, sized by `simctl` itself.
    /// Needs no Full Disk Access: the images live outside the home folder and the
    /// listing comes from CoreSimulator, not a directory walk. Works without Xcode
    /// too, through the framework's own `simctl` (see `Simctl`). On a Mac with no
    /// trace of CoreSimulator it launches nothing: the launch scan runs this on
    /// every Mac, and a `/usr/bin` shim run there asks to install the developer
    /// tools (#298).
    func discoverSimulatorRuntimes(
        now: Date = Date(),
        coreSimulatorPresent: Bool = Simctl.coreSimulatorPresent(),
        deviceListing: DeviceListingOnce = .live()
    ) async -> [SimulatorRuntime] {
        guard coreSimulatorPresent else { return [] }
        guard let listing = await Simctl.runAsync(["runtime", "list", "-j"], timeout: Self.simctlListTimeout),
              listing.succeeded else { return [] }

        // Device counts decide Safe versus Check First, so a failed device listing
        // is passed on as "unknown" rather than "none".
        var deviceCounts: [String: Int]?
        if let devices = await deviceListing.output(), devices.succeeded {
            deviceCounts = SimulatorRuntime.deviceCounts(fromDevicesList: devices.stdout)
        }

        // Same for the runtime Xcode builds new simulators on: a failed or empty
        // lookup is "unknown", not "none". The one exception is a Mac without Xcode,
        // reached through the framework's own simctl: there is no SDK to match, so
        // nothing can be a default, and the lookup comes back empty for that reason
        // alone. A refused xcrun leaves the launcher at `.xcrun`, so a Mac whose
        // Xcode license is pending stays "unknown".
        var xcodeBuilds: Set<String>?
        if let match = await Simctl.runAsync(["runtime", "match", "list", "-j"], timeout: Self.simctlListTimeout),
           match.succeeded {
            xcodeBuilds = SimulatorRuntime.xcodeRuntimeBuilds(fromMatchList: match.stdout)
        }
        if xcodeBuilds == nil, Simctl.launcher() == .framework {
            xcodeBuilds = []
        }

        // Only adds a warning, so a failed lookup just leaves it out.
        var deviceReach: [String: SimulatorRuntime.DeviceReach] = [:]
        if let runtimes = await Simctl.runAsync(["list", "runtimes", "-j"], timeout: Self.simctlListTimeout),
           runtimes.succeeded {
            deviceReach = SimulatorRuntime.deviceReachByBuild(fromRuntimesList: runtimes.stdout)
        }

        // An older-format runtime that lives in Apple's download is left out, so a
        // failed read is "unknown" and leaves every older-format one out (#165).
        let downloadBuilds = SimulatorRuntime.downloads().map { Set($0.map(\.build)) }

        let runtimes = SimulatorRuntime.parseRuntimeList(
            listing.stdout,
            deviceCountsByRuntimeIdentifier: deviceCounts,
            xcodeRuntimeBuilds: xcodeBuilds,
            downloadBuilds: downloadBuilds,
            deviceReachByBuild: deviceReach,
            now: now
        )
        .filter { $0.safetyInfo.level.canSurfaceInScanResults }
        .filter { !ExcludedSimulatorRuntimesStore.isExcluded($0) }

        // Each runtime's dyld cache, which `simctl` leaves out of its size (#473).
        // Shown beside the size only, never counted in it, and never a delete
        // candidate. Whether `simctl runtime delete` removes the folder is not
        // yet confirmed by a live delete.
        let dyldCaches = SimulatorRuntime.dyldCacheSizes(for: runtimes)
        return runtimes.map { $0.withDyldCache(dyldCaches[$0.id]) }
    }

    // MARK: - Xcode components

    /// Optional Xcode components that `xcodebuild` lists as installed, sized from
    /// their asset folder (#132). Launches nothing unless the component's AssetsV2
    /// folder holds a download: `-showComponent` can mount the toolchain as a side
    /// effect, and most Macs have nothing to find. `XcodeBuildTool` then runs only
    /// a full Xcode's own `xcodebuild`, never the `/usr/bin` shim (#298).
    func discoverXcodeComponents(
        assetsRoot: URL = SimulatorRuntime.mobileAssetRoot,
        run: @escaping XcodeBuildTool.Runner = XcodeBuildTool.run,
        measure: @escaping @Sendable (URL) -> Int64? = { FolderSizing.measuredSize(at: $0) }
    ) async -> [XcodeComponent] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.xcodeComponents(assetsRoot: assetsRoot, run: run, measure: measure))
            }
        }
    }

    /// The blocking part of `discoverXcodeComponents`, run off the main thread.
    private static func xcodeComponents(
        assetsRoot: URL,
        run: XcodeBuildTool.Runner,
        measure: (URL) -> Int64?
    ) -> [XcodeComponent] {
        var found: [XcodeComponent] = []
        for kind in XcodeComponent.Kind.allCases {
            guard XcodeComponent.mayBeInstalled(kind, in: assetsRoot),
                  let status = XcodeBuildTool.status(of: kind, run: run, assetsRoot: assetsRoot),
                  let asset = status.installedAsset,
                  XcodeComponent.isOnlyDownload(asset, kind: kind, in: assetsRoot),
                  let size = measure(asset), size > 0
            else { continue }
            found.append(XcodeComponent(kind: kind, build: status.build ?? "", assetURL: asset, sizeBytes: size))
        }
        return found
    }

    // MARK: - iOS Simulators

    /// Shut-down simulators, which can be deleted, and every other one, which is
    /// only shown. A booted device is skipped rather than offered, because something
    /// (a test run, the Simulator app) may be using it; one booting, shutting down
    /// or being created is skipped too, and so is a state Purge doesn't know (#178).
    struct SimulatorListing: Equatable {
        var shutdown: [SimulatorDevice] = []
        var running: [SimulatorDevice] = []
    }

    func discoverSimulatorsWithoutSizes(
        access: ScanAccess = .full,
        deviceListing: DeviceListingOnce = .live()
    ) async -> SimulatorListing {
        let devicesRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/CoreSimulator/Devices", isDirectory: true)
        guard ProtectedLocations.isReadable(devicesRoot, access: access),
              FileManager.default.fileExists(atPath: devicesRoot.path) else { return SimulatorListing() }

        // `nil` here also covers `Simctl.launcher()` finding no simctl at all.
        let listing = await deviceListing.output()
        var result = simulatorListing(fromListing: listing, devicesRoot: devicesRoot)
        result.shutdown.removeAll { ExcludedPathsStore.isExcluded($0.folderURL) }
        result.running.removeAll { ExcludedPathsStore.isExcluded($0.folderURL) }
        return result
    }

    private static func sized(_ devices: [SimulatorDevice]) -> [SimulatorDevice] {
        let sizesByPath = FolderSizing.directorySizes(at: devices.map(\.folderURL), split: .spread)
        return devices.map { device in
            var sized = device
            sized.sizeOnDisk = sizesByPath[device.folderURL.standardizedFileURL.path] ?? 0
            return sized
        }
    }

    /// CoreSimulator can take a while to answer on a cold first call; past this the plist
    /// fallback is a better answer than a stalled scan.
    fileprivate static let simctlListTimeout: TimeInterval = 30

    /// Runs `simctl list devices -j` the first time it is asked and hands every
    /// later asker the same answer. Nothing runs until someone asks, so a part of
    /// the scan that stops early (no CoreSimulator, no devices folder) launches
    /// nothing (#298).
    actor DeviceListingOnce {
        private let run: @Sendable () async -> ProcessRunner.Output?
        private var listing: Task<ProcessRunner.Output?, Never>?

        init(run: @escaping @Sendable () async -> ProcessRunner.Output?) {
            self.run = run
        }

        static func live() -> DeviceListingOnce {
            DeviceListingOnce { await Simctl.runAsync(["list", "devices", "-j"], timeout: DevScanner.simctlListTimeout) }
        }

        func output() async -> ProcessRunner.Output? {
            if let listing { return await listing.value }
            let run = self.run
            let started = Task { await run() }
            listing = started
            return await started.value
        }
    }

    /// Devices come only from a `simctl` that can also delete them, because the
    /// delete goes through the same `simctl`. The `device.plist` files stand in
    /// only when simctl ran but was slow to list. When it could not be launched,
    /// or failed (Xcode license, out-of-date CoreSimulator), every row offered
    /// would fail to delete (#161), so none are.
    func simulatorDevices(fromListing listing: ProcessRunner.Output?, devicesRoot: URL) -> [SimulatorDevice] {
        simulatorListing(fromListing: listing, devicesRoot: devicesRoot).shutdown
    }

    func simulatorListing(fromListing listing: ProcessRunner.Output?, devicesRoot: URL) -> SimulatorListing {
        guard let listing else { return SimulatorListing() }
        if listing.timedOut { return loadSimulatorsFromPlistFiles(devicesRoot: devicesRoot) }
        guard listing.succeeded else { return SimulatorListing() }
        return parseSimulatorList(listing.stdout, devicesRoot: devicesRoot) ?? SimulatorListing()
    }

    private func parseSimulatorList(_ data: Data, devicesRoot: URL) -> SimulatorListing? {
        guard let list = SimulatorDeviceList.parse(data) else { return nil }

        var built: [SimulatorDevice] = []
        var running: [SimulatorDevice] = []
        // Like before #178, a runtime whose list Purge can't read whole offers none
        // of its devices.
        for (runtimeKey, devices) in list.devicesByRuntime where !list.unreadableRuntimes.contains(runtimeKey) {
            let runtimeVersion = Self.runtimeVersionLabel(from: runtimeKey)

            for entry in devices {
                guard let udidString = entry.udid,
                      let id = UUID(uuidString: udidString) else { continue }

                let isShutDown = entry.state == "Shutdown"
                let name = entry.name ?? String(localized: "Simulator")

                let folderURL: URL
                if let dataPathStr = entry.dataPath {
                    let dataURL = URL(fileURLWithPath: dataPathStr, isDirectory: true)
                    folderURL = dataURL.deletingLastPathComponent()
                } else {
                    folderURL = devicesRoot.appendingPathComponent(udidString, isDirectory: true)
                }

                guard PathContainment.isInside(folderURL.standardizedFileURL.path, devicesRoot.standardizedFileURL.path) else { continue }
                guard FileManager.default.fileExists(atPath: folderURL.path) else { continue }

                let safety = !isShutDown
                    ? SimulatorDevice.runningSafetyInfo(
                        deviceName: name,
                        runtimeVersion: runtimeVersion,
                        isBooted: entry.state == "Booted"
                    )
                    : SimulatorDevice.safetyInfo(
                        isAvailable: entry.isAvailable,
                        lastBootedAt: entry.lastBootedAt,
                        deviceName: name,
                        runtimeVersion: runtimeVersion
                    )

                let device = SimulatorDevice(
                    id: id,
                    deviceName: name,
                    runtimeVersion: runtimeVersion,
                    isAvailable: entry.isAvailable,
                    lastBootedAt: entry.lastBootedAt,
                    sizeOnDisk: nil,
                    folderURL: folderURL,
                    isSelected: false,
                    safetyInfo: safety
                )
                if isShutDown {
                    built.append(device)
                } else {
                    running.append(device)
                }
            }
        }

        return SimulatorListing(shutdown: dedupeSimulators(built), running: dedupeSimulators(running))
    }

    private func loadSimulatorsFromPlistFiles(devicesRoot: URL) -> SimulatorListing {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let top = try? fm.contentsOfDirectory(
            at: devicesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for u in top {
                guard (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let name = u.lastPathComponent
                if name == "unavailable" {
                    if let inner = try? fm.contentsOfDirectory(
                        at: u,
                        includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        for innerURL in inner where (try? innerURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                            candidates.append(innerURL)
                        }
                    }
                } else if UUID(uuidString: name) != nil {
                    candidates.append(u)
                }
            }
        }

        var built: [SimulatorDevice] = []
        var running: [SimulatorDevice] = []
        for folder in candidates {
            guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
            let plistURL = folder.appendingPathComponent("device.plist")
            guard let plist = NSDictionary(contentsOf: plistURL) as? [String: Any] else { continue }

            // CoreSimulator's numbers: 0 creating, 1 shut down, 2 booting, 3 booted,
            // 4 shutting down. Only a shut-down device is offered, and a missing
            // state is not taken for one (#178).
            let isShutDown = (plist["state"] as? Int) == 1 || (plist["state"] as? String) == "Shutdown"
            let isBooted = (plist["state"] as? Int) == 3 || (plist["state"] as? String) == "Booted"

            let name = plist["name"] as? String ?? String(localized: "Simulator")
            let runtimeKey = plist["runtime"] as? String ?? ""
            let runtimeVersion = Self.runtimeVersionLabel(from: runtimeKey)

            let lastBootedAt = plist["lastBootedAt"] as? Date
                ?? (plist["lastBootedAt"] as? TimeInterval).map { Date(timeIntervalSinceReferenceDate: $0) }

            let isAvailable = !folder.path.contains("/Devices/unavailable/")

            let shownVersion = runtimeVersion.isEmpty ? String(localized: "Unknown runtime") : runtimeVersion
            let safety = !isShutDown
                ? SimulatorDevice.runningSafetyInfo(deviceName: name, runtimeVersion: shownVersion, isBooted: isBooted)
                : SimulatorDevice.safetyInfo(
                    isAvailable: isAvailable,
                    lastBootedAt: lastBootedAt,
                    deviceName: name,
                    runtimeVersion: shownVersion
                )

            let device = SimulatorDevice(
                id: id,
                deviceName: name,
                runtimeVersion: shownVersion,
                isAvailable: isAvailable,
                lastBootedAt: lastBootedAt,
                sizeOnDisk: nil,
                folderURL: folder,
                isSelected: false,
                safetyInfo: safety
            )
            if isShutDown {
                built.append(device)
            } else {
                running.append(device)
            }
        }

        return SimulatorListing(shutdown: dedupeSimulators(built), running: dedupeSimulators(running))
    }

    private func dedupeSimulators(_ items: [SimulatorDevice]) -> [SimulatorDevice] {
        var seen = Set<UUID>()
        var out: [SimulatorDevice] = []
        for d in items where !seen.contains(d.id) {
            seen.insert(d.id)
            out.append(d)
        }
        return out
    }

    private nonisolated static func runtimeVersionLabel(from runtimeKey: String) -> String {
        guard !runtimeKey.isEmpty else { return String(localized: "Unknown runtime") }
        guard let range = runtimeKey.range(of: "SimRuntime.") else {
            return runtimeKey.replacingOccurrences(of: "-", with: " ")
        }
        let tail = String(runtimeKey[range.upperBound...])
        let parts = tail.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else {
            return tail.replacingOccurrences(of: "-", with: ".")
        }
        let platform = String(parts[0])
        let version = String(parts[1]).replacingOccurrences(of: "-", with: ".")
        return "\(platform) \(version)"
    }

    // MARK: - Global dev tool caches

    /// Standardized paths owned by the Dev Tools scan. The general cache scan skips
    /// these up front so they don't surface under App Caches and then get removed
    /// once the dev scan claims them.
    nonisolated static func claimedGlobalCachePaths(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Set<String> {
        return Set((globalCacheDefinitions(home: home).flatMap(\.paths) + claimedRoots(home: home)).map { $0.standardizedFileURL.path })
    }

    /// Folders claimed by name although no row lists them whole. The JetBrains and
    /// Playwright rows list entries inside their folders, so each folder is
    /// claimed here to keep App Caches off it. Reads nothing.
    ///
    /// `~/Library/Caches/Unity` holds Unity 6's package cache, which the Unity
    /// Package Cache row lists as `upm` (#474). Claimed so App Caches never lists
    /// the folder around it, should it ever get an entry of its own.
    nonisolated static func claimedRoots(home: URL) -> [URL] {
        [
            home.appendingPathComponent("Library/Caches/JetBrains", isDirectory: true),
            home.appendingPathComponent("Library/Caches/Unity", isDirectory: true),
        ]
            + PlaywrightBuildScanPolicy.roots.map { home.appendingPathComponent($0, isDirectory: true) }
    }

    /// `~/.gem/specs` plus each `~/.gem/ruby/<version>/cache`. Installed gems in
    /// `~/.gem/ruby/<version>/gems` are left alone.
    nonisolated static func gemDownloadCachePaths(home: URL) -> [URL] {
        let fm = FileManager.default
        var paths = [home.appendingPathComponent(".gem/specs", isDirectory: true)]
        let rubyRoot = home.appendingPathComponent(".gem/ruby", isDirectory: true)
        // Listing follows a link, so a `~/.gem` linked into Documents is skipped.
        guard ProtectedLocations.isReadable(rubyRoot, access: .limited) else { return paths }
        let versions = (try? fm.contentsOfDirectory(
            at: rubyRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for version in versions.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            paths.append(version.appendingPathComponent("cache", isDirectory: true))
        }
        return paths
    }

    /// Each Asset Store download folder in `~/Library/Unity`, such as
    /// `Asset Store-5.x` (#474). The policy allows the same names, and nothing
    /// else in the folder. Only a real folder: a file or a link with one of
    /// these names is not Unity's and is left alone.
    nonisolated static func unityAssetStorePaths(home: URL) -> [URL] {
        let unity = home.appendingPathComponent(DeletionSafetyPolicy.unityFolderRelative, isDirectory: true)
        // Listing follows a link, so a `~/Library/Unity` linked into Documents is skipped.
        guard ProtectedLocations.isReadable(unity, access: .limited, home: home) else { return [] }
        // Built from the names, so each path keeps the spelling of `home`.
        return ((try? FileManager.default.contentsOfDirectory(atPath: unity.path)) ?? [])
            .filter(DeletionSafetyPolicy.isUnityAssetStoreFolderName)
            .sorted()
            .map { unity.appendingPathComponent($0, isDirectory: true) }
            // `isDirectoryKey` reads the entry itself and does not follow a link.
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    /// Each `~/.gradle/daemon/<version>` folder and `~/.gradle/.tmp`. Which of them
    /// may go is the policy's call, made again at delete time.
    nonisolated static func gradleLeftoverPaths(home: URL) -> [URL] {
        let gradle = home.appendingPathComponent(".gradle", isDirectory: true)
        // Listing follows a link, so a `~/.gradle` linked into Documents is skipped.
        guard ProtectedLocations.isReadable(gradle, access: .limited, home: home) else { return [] }
        let daemonFolder = gradle.appendingPathComponent("daemon", isDirectory: true)
        // The same for `daemon` itself, which is listed below.
        let readable = ProtectedLocations.isReadable(daemonFolder, access: .limited, home: home)
        // Built from the names, so each path keeps the spelling of `home`.
        let versions = ((readable ? try? FileManager.default.contentsOfDirectory(atPath: daemonFolder.path) : nil) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted()
            .map { daemonFolder.appendingPathComponent($0, isDirectory: true) }
        return (versions + [gradle.appendingPathComponent(".tmp", isDirectory: true)])
            .filter { DeletionSafetyPolicy.gradleLeftover(at: $0.path, home: home.path) != nil }
    }

    /// Every child of each `~/Library/Caches/JetBrains/<IDE><version>` folder except
    /// `LocalHistory`, which is the IDE's record of your file edits.
    nonisolated static func jetBrainsCachePaths(home: URL) -> [URL] {
        let fm = FileManager.default
        let root = home.appendingPathComponent("Library/Caches/JetBrains", isDirectory: true)
        guard ProtectedLocations.isReadable(root, access: .limited) else { return [] }
        let ideFolders = (try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var paths: [URL] = []
        for ide in ideFolders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where (try? ide.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let children = (try? fm.contentsOfDirectory(
                at: ide,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            paths += children
                .filter { $0.lastPathComponent != DeletionSafetyPolicy.jetBrainsLocalHistoryFolderName }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        return paths
    }

    /// Internal so `BuildCacheInUseCheckTests` can check each Safe row against the in-use table.
    nonisolated static func globalCacheDefinitions(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [(label: String, paths: [URL])] {
        return [
            ("Xcode Derived Data", [home.appendingPathComponent("Library/Developer/Xcode/DerivedData", isDirectory: true)]),
            ("Xcode Archives", [home.appendingPathComponent("Library/Developer/Xcode/Archives", isDirectory: true)]),
            ("Xcode Device Support", [
                home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport", isDirectory: true),
                home.appendingPathComponent("Library/Developer/Xcode/watchOS DeviceSupport", isDirectory: true),
                home.appendingPathComponent("Library/Developer/Xcode/tvOS DeviceSupport", isDirectory: true),
                home.appendingPathComponent("Library/Developer/Xcode/visionOS DeviceSupport", isDirectory: true),
                home.appendingPathComponent("Library/Developer/Xcode/xrOS DeviceSupport", isDirectory: true)
            ]),
            // Check First: a device keeps its crash reports only for a while, so
            // a copy here may be the only one left (#478). `iOS Device Logs` is
            // where older Xcode versions put them.
            ("Xcode Device Logs", [
                home.appendingPathComponent("Library/Developer/Xcode/DeviceLogs", isDirectory: true),
                home.appendingPathComponent("Library/Developer/Xcode/iOS Device Logs", isDirectory: true)
            ]),
            ("Simulator Caches", [
                home.appendingPathComponent("Library/Developer/CoreSimulator/Caches", isDirectory: true)
            ]),
            ("Xcode Test Devices", [
                home.appendingPathComponent("Library/Developer/XCTestDevices", isDirectory: true)
            ]),
            ("Xcode Caches", [home.appendingPathComponent("Library/Caches/com.apple.dt.Xcode", isDirectory: true)]),
            ("Xcode Documentation Cache", [
                home.appendingPathComponent("Library/Developer/Xcode/DocumentationCache", isDirectory: true)
            ]),
            ("CocoaPods", [home.appendingPathComponent(".cocoapods/repos", isDirectory: true)]),
            ("Homebrew Cache", [home.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)]),
            ("npm Cache", [home.appendingPathComponent(".npm/_cacache", isDirectory: true)]),
            ("npm npx Cache", [home.appendingPathComponent(".npm/_npx", isDirectory: true)]),
            ("npm Logs", [home.appendingPathComponent(".npm/_logs", isDirectory: true)]),
            ("Corepack Cache", [home.appendingPathComponent(".cache/node/corepack", isDirectory: true)]),
            // pnpm's default store on macOS is ~/Library/pnpm/store; ~/.pnpm-store is
            // the older location and what some setups still use.
            ("pnpm Store", [
                home.appendingPathComponent(".pnpm-store", isDirectory: true),
                home.appendingPathComponent("Library/pnpm/store", isDirectory: true)
            ]),
            ("Yarn Cache", [
                home.appendingPathComponent("Library/Caches/Yarn", isDirectory: true),
                home.appendingPathComponent(".yarn/berry/cache", isDirectory: true)
            ]),
            ("Dart Pub Cache", [
                home.appendingPathComponent(".pub-cache/hosted", isDirectory: true),
                home.appendingPathComponent(".pub-cache/git", isDirectory: true)
            ]),
            ("pre-commit Environments", [home.appendingPathComponent(".cache/pre-commit", isDirectory: true)]),
            ("prek Cache", ["repos", "hooks", "tools", "cache"].map {
                home.appendingPathComponent(".cache/prek/\($0)", isDirectory: true)
            }),
            ("Prisma Engines", [home.appendingPathComponent(".cache/prisma", isDirectory: true)]),
            // Check First: tools started with `uvx` run from environments in here, and
            // an environment installed in symlink mode has its packages here (#345).
            // Tools from `uv tool install` and uv's Python versions are in
            // `~/.local/share/uv`, which is never listed. Old Python versions
            // there get a row each from `OldToolVersionScanPolicy` (#405).
            ("uv Package Cache", [home.appendingPathComponent(".cache/uv", isDirectory: true)]),
            ("Expo Cache", [
                "android-apk-cache", "ios-simulator-app-cache", "native-modules-cache",
                "schema-cache", "template-cache", "versions-cache", "expo-go"
            ].map { home.appendingPathComponent(".expo/\($0)", isDirectory: true) }),
            ("pyenv and rbenv Downloads", [
                home.appendingPathComponent(".pyenv/cache", isDirectory: true),
                home.appendingPathComponent(".rbenv/cache", isDirectory: true)
            ]),
            ("Oh My Zsh Cache", [home.appendingPathComponent(".oh-my-zsh/cache", isDirectory: true)]),
            ("opam Download Cache", [home.appendingPathComponent(".opam/download-cache", isDirectory: true)]),
            ("Puppeteer Browsers", [home.appendingPathComponent(".cache/puppeteer", isDirectory: true)]),
            // The analysis server's byte store only. `.prompts`, `.instrumentation` and
            // the pub package details next to it are not caches of any size.
            ("Dart Analysis Cache", [home.appendingPathComponent(".dartServer/.analysis-driver", isDirectory: true)]),
            // Check First: Hermes runs tasks unattended and keeps their scratch space
            // here. Config, API keys, sessions and memories elsewhere in ~/.hermes are
            // never listed.
            ("Hermes Agent Cache", [home.appendingPathComponent(".hermes/cache", isDirectory: true)]),
            // Check First: a running opencode session loads its provider and plugin
            // packages from here, and `bin` holds the tools it downloaded (#399).
            // Sessions, snapshots and logins are in `~/.local/share/opencode`, which
            // is never listed.
            ("opencode Cache", [home.appendingPathComponent(".cache/opencode", isDirectory: true)]),
            ("Conda Package Cache", [
                ".conda/pkgs", "anaconda3/pkgs", "miniconda3/pkgs", "miniforge3/pkgs",
                "mambaforge/pkgs", "opt/anaconda3/pkgs", "opt/miniconda3/pkgs"
            ].map { home.appendingPathComponent($0, isDirectory: true) }),
            ("Gradle Cache", [
                home.appendingPathComponent(".gradle/caches", isDirectory: true),
                home.appendingPathComponent(".gradle/wrapper/dists", isDirectory: true)
            ]),
            // Stopped daemons' folders and a week-old temp folder; the policy keeps the rest.
            ("Gradle Logs and Temp Files", gradleLeftoverPaths(home: home)),
            ("nvm Download Cache", [home.appendingPathComponent(".nvm/.cache", isDirectory: true)]),
            ("giget Template Cache", [home.appendingPathComponent(".cache/giget", isDirectory: true)]),
            ("Firebase Emulators", [home.appendingPathComponent(".cache/firebase/emulators", isDirectory: true)]),
            // Check First (#474): a project whose `Library` folder is gone fetches its
            // packages again, which needs a connection. Editors up to 2023.2 keep the
            // cache in `~/Library/Unity/cache`, Unity 6 in `~/Library/Caches/Unity/upm`.
            // A cache moved with `UPM_CACHE_ROOT` or Preferences is not listed.
            ("Unity Package Cache", [
                home.appendingPathComponent("Library/Unity/cache", isDirectory: true),
                home.appendingPathComponent("Library/Caches/Unity/upm", isDirectory: true)
            ]),
            // Check First: these download again only from My Assets, with the Unity
            // account. Nothing else in `~/Library/Unity` is listed.
            ("Unity Asset Store Downloads", unityAssetStorePaths(home: home)),
            // In the per-user cache folder under /var/folders, not the home folder.
            ("Clang Module Cache", DeletionSafetyPolicy.clangModuleCachePaths.prefix(1).map {
                URL(fileURLWithPath: $0, isDirectory: true)
            }),
            ("Hex Package Cache", [home.appendingPathComponent(".hex/packages", isDirectory: true)]),
            ("Rebar3 Cache", [home.appendingPathComponent(".cache/rebar3", isDirectory: true)]),
            ("NuGet Packages", [home.appendingPathComponent(".nuget/packages", isDirectory: true)]),
            // `~/.deno` deliberately not listed: `deno upgrade` and `deno install` put the
            // deno binary and script shims in `~/.deno/bin`, so offering it would offer
            // the toolchain itself. DENO_DIR (the real cache) lives under Library/Caches.
            ("Deno Cache", [home.appendingPathComponent("Library/Caches/deno", isDirectory: true)]),
            ("Bun Cache", [home.appendingPathComponent(".bun/install/cache", isDirectory: true)]),
            ("Cabal Packages", [home.appendingPathComponent(".cabal/packages", isDirectory: true)]),
            ("Stack Cache", [
                home.appendingPathComponent(".stack/pantry", isDirectory: true),
                home.appendingPathComponent(".stack/snapshots", isDirectory: true)
            ]),
            ("Bazel Cache", [home.appendingPathComponent(".cache/bazel", isDirectory: true)]),
            ("Swift Package Cache", [
                home.appendingPathComponent("Library/Caches/org.swift.swiftpm", isDirectory: true),
                home.appendingPathComponent(".swiftpm/cache", isDirectory: true)
            ]),
            ("Android Build Cache", [
                home.appendingPathComponent(".android/cache", isDirectory: true),
                home.appendingPathComponent(".android/build-cache", isDirectory: true)
            ]),
            ("Docker Desktop", [home.appendingPathComponent("Library/Containers/com.docker.docker", isDirectory: true)]),

            ("VS Code Cache", [
                home.appendingPathComponent("Library/Application Support/Code/Cache", isDirectory: true),
                home.appendingPathComponent("Library/Application Support/Code/CachedData", isDirectory: true),
                home.appendingPathComponent("Library/Application Support/Code/CachedExtensionVSIXs", isDirectory: true)
            ]),
            ("Cursor Cache", [
                home.appendingPathComponent("Library/Application Support/Cursor/Cache", isDirectory: true),
                home.appendingPathComponent("Library/Application Support/Cursor/CachedData", isDirectory: true)
            ]),
            // Only ~/Library/Caches/JetBrains is a real cache (indexes, compiler
            // output), rebuilt on next launch. ~/Library/Application Support/JetBrains
            // holds installed plugins and all settings, so it must never be cleaned.
            // Each IDE folder's LocalHistory is left out; see `jetBrainsCachePaths`.
            ("JetBrains Cache", jetBrainsCachePaths(home: home)),
            // `Zed/db` is Zed's workspace state, not a cache, so only the real cache is listed.
            ("Zed Cache", [
                home.appendingPathComponent("Library/Caches/Zed", isDirectory: true)
            ]),

            // The whole module cache when it holds nothing but modules, else
            // its download folder. Check First, unlike the build cache below,
            // so the two are separate rows (#397).
            (GoModuleCacheScanPolicy.label, GoModuleCacheScanPolicy.rowPaths(home: home)),
            // Go keeps its build cache in `~/Library/Caches/go-build` on macOS.
            // `~/.cache/go-build` is only used when `GOCACHE` points there.
            ("Go Build Cache", [
                home.appendingPathComponent("Library/Caches/go-build", isDirectory: true),
                home.appendingPathComponent(".cache/go-build", isDirectory: true)
            ]),

            ("Maven Cache", [
                home.appendingPathComponent(".m2/repository", isDirectory: true)
            ]),
            // `~/.sbt` is not listed: it holds the user's own sbt settings.
            ("SBT Cache", [
                home.appendingPathComponent(".ivy2/cache", isDirectory: true)
            ]),

            ("Ruby Gems", gemDownloadCachePaths(home: home)),
            ("Bundler Cache", [
                home.appendingPathComponent(".bundle/cache", isDirectory: true)
            ]),

            ("Composer Cache", [
                home.appendingPathComponent(".composer/cache", isDirectory: true)
            ]),

            ("Cargo Registry", [
                home.appendingPathComponent(".cargo/registry", isDirectory: true),
                home.appendingPathComponent(".cargo/git", isDirectory: true)
            ]),
            // The build folder Cargo shares across projects, when one is set.
            // Check First: every project that uses it rebuilds from scratch.
            (CargoTargetDirScanPolicy.label, CargoTargetDirScanPolicy.rowPaths()),
            // Check First: every C, C++ and Rust project that uses it compiles from
            // scratch (#600). A cache moved with `SCCACHE_DIR` is not listed.
            ("sccache Compiler Cache", [home.appendingPathComponent("Library/Caches/Mozilla.sccache", isDirectory: true)]),

            ("Terraform Cache", [
                home.appendingPathComponent(".terraform.d/plugin-cache", isDirectory: true)
            ]),

            ("GitHub Actions Cache", [
                home.appendingPathComponent(".cache/act", isDirectory: true)
            ]),

            ("Vagrant Cache", [
                home.appendingPathComponent(".vagrant.d/boxes", isDirectory: true),
                home.appendingPathComponent(".vagrant.d/tmp", isDirectory: true)
            ]),

            ("Zsh Cache", [
                home.appendingPathComponent(".zsh_sessions", isDirectory: true),
                home.appendingPathComponent(".zcompdump", isDirectory: false)
            ]),

            ("Electron App Caches", [
                home.appendingPathComponent("Library/Application Support/Slack/Cache", isDirectory: true),
                home.appendingPathComponent("Library/Application Support/Slack/Code Cache", isDirectory: true),
                home.appendingPathComponent("Library/Application Support/discord/Cache", isDirectory: true),
                home.appendingPathComponent("Library/Application Support/discord/Code Cache", isDirectory: true),
                home.appendingPathComponent("Library/Application Support/Notion/Cache", isDirectory: true),
                home.appendingPathComponent("Library/Application Support/Figma/Cache", isDirectory: true)
            ])
            // Playwright's browser folders are not a row as a whole: a project still
            // runs some of the builds. `PlaywrightBuildScanPolicy` offers the rest (#328).
        ] + chromiumUserDataCacheDefinitions(home: home)
    }

    /// One row per Chromium profile folder outside Application Support, listing
    /// only its cache folders. The profile itself (cookies, saved passwords,
    /// history, extensions) is never a path here, and the policy refuses it too.
    /// Listed with limited access: a hidden home folder needs no permission, and a
    /// store linked into Documents is skipped rather than followed.
    private nonisolated static func chromiumUserDataCacheDefinitions(home: URL) -> [(label: String, paths: [URL])] {
        DeletionSafetyPolicy.chromiumUserDataStores.map { store in
            (store.label, CacheDiscoveryPaths.chromiumUserDataCacheURLs(
                userData: home.appendingPathComponent(store.relative, isDirectory: true),
                access: .limited
            ))
        }
    }

    private func scanGlobalCachePlaceholders(
        access: ScanAccess
    ) -> ([DevTool], [DevToolSizeJob], CoworkVMImageScanPolicy.Hold?) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // Read once: the disk is either an offered row or a held one, never both.
        let coworkHome = home.standardizedFileURL.path
        let coworkStatus = CoworkVMImageScanPolicy.status(home: coworkHome, context: .current())
        // Read before the row list, which takes the Go module cache from it.
        GoModuleCacheScanPolicy.refreshSnapshot(insideHomeOnly: access == .limited)
        // Cargo's shared target folder too. Go's refresh just read launchd.
        CargoTargetDirScanPolicy.refreshSnapshot(insideHomeOnly: access == .limited, readingLaunchd: false)
        var staticDefinitions = Self.globalCacheDefinitions()
            + discoverOrphanedEditorWorkspaceDefinitions(home: home, access: access)
            + Self.oldCLIVersionDefinitions(home: home)
            + OldToolVersionScanPolicy.definitions(home: home)
            + PlaywrightBuildScanPolicy.definitions(home: home, access: access)
            + CoworkVMImageScanPolicy.definitions(for: coworkStatus, home: coworkHome)
        // Agent worktrees are judged by reading the git dir their `.git` file points
        // at, which is usually a repo in Documents or Desktop, and Claude Code's live
        // inside those projects. A limited scan cannot look there without a prompt,
        // so it skips them rather than guess.
        if access == .full {
            staticDefinitions += discoverAgentLeftoverDefinitions(home: home)
        }
        let (tools, jobs) = devTools(from: staticDefinitions, home: home, access: access)
        let coworkHold = CoworkVMImageScanPolicy.hold(
            for: coworkStatus,
            home: coworkHome,
            offered: Self.automaticSafetyInfo(forDevToolLabel: CoworkVMImageScanPolicy.label, primaryPath: nil)
        )
        return (tools, jobs, coworkHold)
    }

    /// The Xcode build folders outside DerivedData (#480) and the finished
    /// worktrees (#483), which take the build folders built from them. Found
    /// in a task of their own: a Mac with a hundred worktrees runs git a few
    /// hundred times, and the other rows don't wait for that.
    private func scanWorktreesAndBuildFolders(
        access: ScanAccess,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> ([DevTool], [DevToolSizeJob], [FinishedWorktreeScanPolicy.Found]) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let worktrees = FinishedWorktreeScanPolicy.definitions(
            home: home,
            access: access,
            buildFolders: XcodeBuildFolderScanPolicy.offeredFolders(home: home, access: access),
            isCancelled: isCancelled
        )
        let (tools, jobs) = devTools(
            from: XcodeBuildFolderScanPolicy.rows(for: worktrees.otherBuildFolders)
                + worktrees.worktrees
                // Here and not with the global rows: this reads transcripts and
                // `lsof`, and those rows don't wait for it (#597).
                + ClaudeCodeSessionScanPolicy.definitions(home: home, access: access, isCancelled: isCancelled),
            home: home,
            access: access
        )
        return (tools, jobs, worktrees.found)
    }

    private func devTools(
        from definitions: [(label: String, paths: [URL])],
        home: URL,
        access: ScanAccess
    ) -> ([DevTool], [DevToolSizeJob]) {
        let built = definitions.compactMap { entry -> DevTool? in
            let label = entry.label
            let paths = entry.paths
            let existing = paths.filter {
                // Checked before `fileExists`: the check itself is what would prompt.
                ProtectedLocations.isReadable($0, access: access)
                    && FileManager.default.fileExists(atPath: $0.path)
                    && DeletionSafetyPolicy.isOfferedForCleanup($0)
                    && !ExcludedPathsStore.isExcluded($0)
            }
            guard !existing.isEmpty else { return nil }

            let definitionKey = Self.toolExplanationKeys[label] ?? label
            let reinstall = reinstallRollup(for: existing)
            return DevTool(
                definitionKey: definitionKey,
                toolName: label,
                paths: existing.map(\.standardizedFileURL),
                sizeBytes: 0,
                pathSizeBytesByPath: [:],
                lastModified: .distantPast,
                isSelected: false,
                isDetected: true,
                // An Xcode build folder's row names its project and when it was
                // last built, read here because it needs the scan's access (#480).
                safetyInfo: XcodeBuildFolderScanPolicy.folderPath(inLabel: label).map {
                    XcodeBuildFolderScanPolicy.safetyInfo(forFolder: $0, home: home, access: access)
                } ?? FinishedWorktreeScanPolicy.worktreePath(inLabel: label).map {
                    FinishedWorktreeScanPolicy.safetyInfo(forWorktree: $0)
                } ?? ClaudeCodeSessionScanPolicy.projectPath(inLabel: label).map {
                    ClaudeCodeSessionScanPolicy.safetyInfo(forProject: $0)
                } ?? safetyInfo(
                    forToolLabel: label,
                    primaryPath: existing.first
                ),
                reinstallSafety: reinstall
            )
        }

        let tools = groupDevToolsByDefinitionKey(built)
        let jobs = tools.map {
            DevToolSizeJob(toolID: $0.id, toolLabel: $0.toolName, paths: $0.paths)
        }
        return (tools, jobs)
    }

    private func discoverAgentLeftoverDefinitions(home: URL) -> [(label: String, paths: [URL])] {
        typealias Worktrees = AgentWorktreeScanPolicy
        typealias Cursor = CursorAgentLeftoverScanPolicy
        // One row for every tool's orphaned worktrees, so the label says why they are listed.
        let entries: [(label: String, paths: [URL])] = [
            (Worktrees.toolLabel, Worktrees.orphanedWorktrees(
                home: home,
                claudeProjects: Worktrees.claudeCodeProjects(home: home),
                live: Worktrees.LiveContext.current(home: home)
            )),
            (Cursor.toolLabel, Cursor.unusedJunkProjectNamespaces(
                home: home,
                live: Cursor.LiveContext.current(home: home)
            ))
        ]
        return entries.filter { !$0.paths.isEmpty }
    }

    /// Old Claude Code, Cursor Agent and Grok versions, keeping the one each command
    /// runs and the newest. The policy re-checks this before anything is deleted.
    nonisolated static func oldCLIVersionDefinitions(home: URL) -> [(label: String, paths: [URL])] {
        let homePath = home.standardizedFileURL.path
        return DeletionSafetyPolicy.cliVersionStores.compactMap { store in
            let label = store.label
            let root = "\(homePath)/\(store.versions)"
            guard ProtectedLocations.isReadable(URL(fileURLWithPath: root), access: .limited),
                  let kept = DeletionSafetyPolicy.keptCLIVersions(
                    versionsRoot: root,
                    command: "\(homePath)/\(store.command)",
                    entry: store.entry
                  ),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return nil }
            let old = names
                .filter { !$0.hasPrefix(".") && !kept.contains($0) && store.entry.accepts(name: $0, in: root) }
                .sorted { $0.compare($1, options: .numeric) == .orderedAscending }
                .map { URL(fileURLWithPath: "\(root)/\($0)") }
            return old.isEmpty ? nil : (label, old)
        }
    }

    /// One row per editor listing the `workspaceStorage` entries whose project
    /// folder is gone. See `EditorWorkspaceStoragePolicy` for why the folder as a
    /// whole is never offered.
    private func discoverOrphanedEditorWorkspaceDefinitions(
        home: URL,
        access: ScanAccess
    ) -> [(label: String, paths: [URL])] {
        EditorWorkspaceStoragePolicy.relativeRoots.compactMap { root in
            let entries = EditorWorkspaceStoragePolicy.orphanedEntries(
                inRoot: home.appendingPathComponent(root.relative, isDirectory: true),
                access: access,
                home: home
            )
            return entries.isEmpty ? nil : ("\(root.editor) Old Workspace Data", entries)
        }
    }

    private func groupDevToolsByDefinitionKey(_ tools: [DevTool]) -> [DevTool] {
        var byKey: [String: [DevTool]] = [:]
        for tool in tools {
            byKey[tool.definitionKey, default: []].append(tool)
        }

        return byKey.map { key, members in
            mergeDevTools(definitionKey: key, members: members)
        }
        .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func mergeDevTools(definitionKey: String, members: [DevTool]) -> DevTool {
        guard members.count > 1 else { return members[0] }

        let anchor = members.max(by: { $0.paths.count < $1.paths.count }) ?? members[0]
        var seenPaths = Set<String>()
        var mergedPaths: [URL] = []
        for member in members {
            for path in member.paths {
                let pathKey = path.standardizedFileURL.path
                guard !seenPaths.contains(pathKey) else { continue }
                seenPaths.insert(pathKey)
                mergedPaths.append(path)
            }
        }

        let existing = mergedPaths.filter { FileManager.default.fileExists(atPath: $0.path) }
        var pathSizes: [String: Int64] = [:]
        for path in existing {
            let key = path.standardizedFileURL.path
            pathSizes[key] = members.compactMap { $0.pathSizeBytesByPath[key] }.first ?? 0
        }
        let size = pathSizes.values.reduce(Int64(0), +)
        let modified = members.map(\.lastModified).max() ?? .distantPast

        return DevTool(
            definitionKey: definitionKey,
            toolName: anchor.toolName,
            paths: existing.map(\.standardizedFileURL),
            sizeBytes: size,
            pathSizeBytesByPath: pathSizes,
            lastModified: modified,
            isSelected: members.contains(where: \.isSelected),
            isDetected: !existing.isEmpty,
            safetyInfo: anchor.safetyInfo,
            reinstallSafety: reinstallRollup(for: existing)
        )
    }

    private func runDevToolSizeJobs(
        _ jobs: [DevToolSizeJob],
        continuation: AsyncStream<DeveloperScanEvent>.Continuation
    ) async {
        guard !jobs.isEmpty else { return }

        // A project's Claude Code sessions are sized without the `memory` folder
        // beside them, which never moves (#597).
        let allPaths = jobs.filter { ClaudeCodeSessionScanPolicy.projectPath(inLabel: $0.toolLabel) == nil }.flatMap(\.paths)
        let sizesByPath = FolderSizing.directorySizes(at: allPaths, split: .spread)

        for job in jobs {
            if Task.isCancelled { return }

            if let project = ClaudeCodeSessionScanPolicy.projectPath(inLabel: job.toolLabel) {
                let bytes = ClaudeCodeSessionScanPolicy.sizeBytes(ofProject: project)
                continuation.yield(.devToolSizeResolved(
                    id: job.toolID,
                    pathSizeBytesByPath: [project: bytes],
                    sizeBytes: bytes,
                    lastModified: ClaudeCodeSessionScanPolicy.facts(ofProject: project)?.lastUsed ?? .distantPast
                ))
                continue
            }

            var pathSizes: [String: Int64] = [:]
            var modified = Date.distantPast
            for path in job.paths {
                let standardized = path.standardizedFileURL
                let pathKey = standardized.path
                pathSizes[pathKey] = sizesByPath[pathKey] ?? 0
                modified = max(modified, FolderSizing.contentModificationDate(at: standardized))
            }

            let total = pathSizes.values.reduce(Int64(0), +)
            continuation.yield(.devToolSizeResolved(
                id: job.toolID,
                pathSizeBytesByPath: pathSizes,
                sizeBytes: total,
                lastModified: modified
            ))
        }
    }

    private func runSimulatorSizeJobs(
        _ devices: [SimulatorDevice],
        continuation: AsyncStream<DeveloperScanEvent>.Continuation
    ) async {
        guard !devices.isEmpty else { return }

        let folderURLs = devices.map(\.folderURL)
        let sizesByPath = FolderSizing.directorySizes(at: folderURLs, split: .spread)

        for device in devices {
            if Task.isCancelled { return }
            let pathKey = device.folderURL.standardizedFileURL.path
            let size = sizesByPath[pathKey] ?? 0
            continuation.yield(.simulatorSizeResolved(id: device.id, sizeBytes: size))
        }
    }

    private func reinstallRollup(for paths: [URL]) -> ReinstallSafetyStatus {
        guard !paths.isEmpty else { return .notApplicable }
        let values = paths.map { ReinstallSafetyEvaluator.evaluateByFolderNameDeleting(path: $0) }
        if values.contains(.missingLockfile) { return .missingLockfile }
        if values.allSatisfy({ $0 == .notApplicable }) { return .notApplicable }
        return .reinstallable
    }

    // MARK: - Project-aware scan

    private static let maxDirectoryEntriesBeforeSkip = 2000
    private static let addedProjectDepth = 12

    /// Whether a root still needs walking to `depth`. `~/Developer` and `~/developer`
    /// are one folder on the default case-insensitive volume, and a root can be a
    /// link to another, so a folder already walked as deep is skipped, and the first
    /// spelling listed is the one walked (#175). A root that links to home still gets
    /// the deeper walk home itself never has. A root whose identity can't be read is
    /// walked, as before.
    nonisolated static func shouldWalk(
        _ root: URL,
        toDepth depth: Int,
        walkedDepths: inout [FileIdentity: Int]
    ) -> Bool {
        guard let identity = FileIdentity(path: root.path) else { return true }
        if let walked = walkedDepths[identity], walked >= depth { return false }
        walkedDepths[identity] = depth
        return true
    }

    /// Keeps the first of each project found more than once: by path, then by file
    /// identity, since two spellings can name one folder. The home walk and a root
    /// can reach a project as `~/developer/app` and `~/Developer/app`, and a root
    /// that links into another reaches its projects twice (#175). A project whose
    /// identity can't be read is kept, as before.
    nonisolated static func firstOfEachProject(_ roots: [(URL, [ProjectType])]) -> [(URL, [ProjectType])] {
        var seenPaths = Set<String>()
        var seenFolders = Set<FileIdentity>()
        return roots.filter { root in
            guard seenPaths.insert(root.0.path).inserted else { return false }
            guard let identity = FileIdentity(path: root.0.path) else { return true }
            return seenFolders.insert(identity).inserted
        }
    }

    /// Walks `roots` (the usual search roots under `home` when nil) for projects,
    /// then sizes their artifacts. Tests pass a temporary tree, and `onDirectory`
    /// is called with each folder as the walk enters it, so a test can cancel at
    /// a known point of the walk.
    func discoverProjects(
        access: ScanAccess,
        maxDepth: Int = 4,
        roots: [URL]? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        continuation: AsyncStream<DeveloperScanEvent>.Continuation? = nil,
        onDirectory: (@Sendable (URL) -> Void)? = nil
    ) async -> [ProjectGroup] {
        let walkStart = Date()
        let report: @Sendable (ProjectScanIssue) -> Void = { issue in
            continuation?.yield(.projectScanIssue(issue))
        }
        let added = roots == nil ? Self.addedSearchRoots(home: home, access: access, onIssue: report) : []
        let (discoveredRoots, directoriesWalked) = Self.findProjectRoots(
            in: roots ?? (added + Self.projectSearchRoots(home: home)),
            home: home,
            access: access,
            maxDepth: maxDepth,
            onDirectory: onDirectory,
            onIssue: report
        )
        // A cancelled walk stopped part way. Its list is incomplete, so nothing is sized.
        guard !Task.isCancelled else { return [] }

        // The `.nvmrc` paths nvm reads for the projects this walk found, in each
        // one and every folder above it, keep their Node versions (#400). Only a
        // walk of the usual roots counts, never one a caller narrowed.
        if roots == nil {
            NvmrcLedger.shared.record(
                NvmNodeVersionPolicy.nvmrcFiles(inProjectRoots: discoveredRoots.map(\.0)),
                home: home.standardizedFileURL.path,
                fullAccess: access == .full,
                mayRead: { ProtectedLocations.isReadable(URL(fileURLWithPath: $0), access: access, home: home) }
            )
            // Vite+ reads `.node-version`, `package.json` and `.nvmrc` the same
            // way, and keeps the Node versions they pin (#398).
            VitePlusNodeVersionPolicy.ledger.record(
                VitePlusNodeVersionPolicy.pinFiles(inProjectRoots: discoveredRoots.map(\.0)),
                home: home.standardizedFileURL.path,
                fullAccess: access == .full,
                mayRead: { ProtectedLocations.isReadable(URL(fileURLWithPath: $0), access: access, home: home) }
            )
            // rustup reads `rust-toolchain` and `rust-toolchain.toml` the same
            // way, and they keep the toolchains they name (#406).
            RustupToolchainPolicy.ledger.record(
                RustupToolchainPolicy.pinFiles(inProjectRoots: discoveredRoots.map(\.0)),
                home: home.standardizedFileURL.path,
                fullAccess: access == .full,
                mayRead: { ProtectedLocations.isReadable(URL(fileURLWithPath: $0), access: access, home: home) }
            )
            // uv reads `.python-version` the same way, and a project's `.venv`
            // or `venv` may run from an old patch version (#405).
            UvPythonVersionPolicy.ledger.record(
                UvPythonVersionPolicy.recordedFiles(inProjectRoots: discoveredRoots.map(\.0)),
                home: home.standardizedFileURL.path,
                fullAccess: access == .full,
                mayRead: { ProtectedLocations.isReadable(URL(fileURLWithPath: $0), access: access, home: home) }
            )
            // pyenv reads `.python-version` the same way, and a project's
            // virtual environments name the Python they run from (#404).
            let mayRead: (String) -> Bool = {
                ProtectedLocations.isReadable(URL(fileURLWithPath: $0), access: access, home: home)
            }
            PyenvPythonVersionPolicy.ledger.record(
                PyenvPythonVersionPolicy.recordedFiles(inProjectRoots: discoveredRoots.map(\.0), mayRead: mayRead),
                home: home.standardizedFileURL.path,
                fullAccess: access == .full,
                mayRead: mayRead
            )
            // The Gradle build files of the Android projects this walk found keep
            // the build-tools and platform versions they name (#467).
            AndroidSDKVersionPolicy.ledger.record(
                AndroidSDKVersionPolicy.gradleFiles(inProjectRoots: discoveredRoots, mayRead: mayRead),
                home: home.standardizedFileURL.path,
                fullAccess: access == .full,
                mayRead: mayRead
            )
        }

        ScanPhaseTiming.finish(
            "discoverProjects walk",
            since: walkStart,
            detail: "walked \(directoriesWalked) directories, found \(discoveredRoots.count) project roots"
        )

        /// Build artifact list per root (expensive sizing runs concurrently).
        let sizingStart = Date()
        let filter = ProjectListingFilter(
            staleDays: DevToolsStalenessOption.currentThresholdDays(),
            now: Date(),
            live: .current()
        )
        let (groups, artifactsSized) = await buildProjectGroups(
            for: discoveredRoots,
            home: home,
            access: access,
            filter: filter,
            continuation: continuation
        )
        ScanPhaseTiming.finish(
            "project artifact sizing",
            since: sizingStart,
            detail: "\(artifactsSized) artifacts sized, \(groups.count) project groups"
        )
        return groups
    }

    /// The folders the user added in Settings (#318), read again from disk, which
    /// also refreshes the list `DeletionSafetyPolicy.evaluate` reads for this
    /// scan's rows. Without Full Disk Access only those inside the home folder
    /// are walked: a folder on another drive raises macOS's removable volume
    /// prompt, which a limited scan never does. Decided on the path alone, so
    /// nothing on the drive is read first.
    nonisolated static func addedSearchRoots(
        home: URL,
        access: ScanAccess,
        onIssue: (@Sendable (ProjectScanIssue) -> Void)? = nil
    ) -> [URL] {
        ScanFolders.refreshSnapshot(home: home, insideHomeOnly: access == .limited) { entry in
            guard let refusal = entry.refusal else { return }
            onIssue?(ProjectScanIssue(path: entry.path, reason: .unavailable(refusal)))
        }
    }

    /// The folders project discovery starts from. Home itself is walked one level
    /// deep; the rest to `maxDepth`.
    nonisolated static func projectSearchRoots(home: URL) -> [URL] {
        [
            home,
            home.appendingPathComponent("Developer", isDirectory: true),
            home.appendingPathComponent("developer", isDirectory: true),
            home.appendingPathComponent("Development", isDirectory: true),
            home.appendingPathComponent("development", isDirectory: true),
            home.appendingPathComponent("Documents", isDirectory: true),
            home.appendingPathComponent("Desktop", isDirectory: true),
            home.appendingPathComponent("Downloads", isDirectory: true),
            home.appendingPathComponent("Projects", isDirectory: true),
            home.appendingPathComponent("projects", isDirectory: true),
            home.appendingPathComponent("Code", isDirectory: true),
            home.appendingPathComponent("code", isDirectory: true),
            home.appendingPathComponent("Work", isDirectory: true),
            home.appendingPathComponent("work", isDirectory: true),
            home.appendingPathComponent("dev", isDirectory: true),
            home.appendingPathComponent("Dev", isDirectory: true),
            home.appendingPathComponent("src", isDirectory: true),
            home.appendingPathComponent("Src", isDirectory: true),
            home.appendingPathComponent("repos", isDirectory: true),
            home.appendingPathComponent("Repos", isDirectory: true),
            home.appendingPathComponent("GitHub", isDirectory: true),
            home.appendingPathComponent("github", isDirectory: true),
            home.appendingPathComponent("GitLab", isDirectory: true),
            home.appendingPathComponent("gitlab", isDirectory: true),
            home.appendingPathComponent("Sites", isDirectory: true),
            home.appendingPathComponent("sites", isDirectory: true),
            home.appendingPathComponent("workspace", isDirectory: true),
            home.appendingPathComponent("Workspace", isDirectory: true),
            home.appendingPathComponent("coding", isDirectory: true),
            home.appendingPathComponent("Coding", isDirectory: true),
            home.appendingPathComponent("apps", isDirectory: true),
            home.appendingPathComponent("Apps", isDirectory: true),
        ]
    }

    /// Walks `roots` for project markers and returns each project root once,
    /// shallowest first, with how many directories the walk visited.
    /// `onDirectory` is called with each folder as the walk enters it.
    ///
    /// `nonLocalMounts` are the mount points the walk never enters below a
    /// folder the user added (#318); they default to the mount table's.
    nonisolated static func findProjectRoots(
        in roots: [URL],
        home: URL,
        access: ScanAccess,
        maxDepth: Int = 4,
        nonLocalMounts: Set<String>? = nil,
        onDirectory: (@Sendable (URL) -> Void)? = nil,
        onIssue: (@Sendable (ProjectScanIssue) -> Void)? = nil
    ) -> (roots: [(URL, [ProjectType])], directoriesWalked: Int) {
        let fm = FileManager.default
        var discoveredRoots: [(URL, [ProjectType])] = []
        var directoriesWalked = 0

        func shouldSkipDescending(into name: String) -> Bool {
            // Never walk *into* a folder that is itself a removable artifact, or into
            // heavy vendor/VCS folders. Derived from the catalog so a new ecosystem
            // cannot accidentally leave the walker descending into its own build output.
            if ProjectArtifactCatalog.artifactFolderNames.contains(name) { return true }
            switch name {
            case ".git", "DerivedData":
                return true
            case "android", "ios":
                return true
            default:
                return false
            }
        }

        let protectedRoots = ProtectedLocations.resolvedRootPaths(home: home)
        // Read once here: the folders are read on other threads (#318). Both
        // spellings, since a listing spells `/var/…` as `/private/var/…`.
        let addedRoots = ScanFolders.snapshot.flatMap { [$0, "/private" + $0] }
        // Below an added folder, a network share or macFUSE mount is never
        // listed: only local disks count there. Taken from the mount table,
        // so no share is asked anything.
        // Skipped below every root, not only added ones: a move to the Trash on
        // a share is a delete. A linked root is never listed at all (listing a
        // link fails with "Not a directory"), so a folder's path here is where
        // it really is.
        let foreignMounts = Set((nonLocalMounts ?? AppFolders.nonLocalMountPaths()).flatMap { [$0, "/private" + $0] })

        /// One folder the walk enters. `realPath` is the folder with its root's
        /// symlinks resolved, in a limited scan only; nil with full access, where
        /// nothing needs checking.
        struct Folder {
            let url: URL
            let realPath: String?
            let depth: Int
            let maxDepth: Int
            let isAdded: Bool
            var types: [ProjectType] = []
            var children: [Int] = []
        }

        /// Reads one folder: its project markers, and the folders to walk next.
        func read(_ folder: Folder) -> (types: [ProjectType], next: [(URL, String?)]) {
            if folder.isAdded, ExcludedPathsStore.isExcluded(folder.url) {
                if folder.depth == 0 { onIssue?(ProjectScanIssue(path: folder.url.path, reason: .excluded)) }
                return ([], [])
            }
            // One listing serves the project markers and the walk below (#190).
            let listing = try? fm.contentsOfDirectory(
                at: folder.url,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .nameKey],
                options: [.skipsPackageDescendants]
            )
            // Below a folder the user added (#318), a copy of a Mac, a home folder
            // or a backup, or another sync service's folder, is neither a project
            // nor walked into. Judged from the listing just read.
            if folder.depth > 0, let listing,
               addedRoots.contains(where: { PathContainment.isInside(folder.url.path, $0) }),
               ScanFolders.isOffLimits(name: folder.url.lastPathComponent, childNames: Set(listing.map(\.lastPathComponent))) {
                return ([], [])
            }
            guard let entries = listing else {
                if folder.isAdded {
                    onIssue?(ProjectScanIssue(path: folder.url.path, reason: .unreadable))
                    return ([], [])
                }
                return (Self.projectTypes(at: folder.url, listing: nil), [])
            }
            let types = Self.projectTypes(at: folder.url, listing: entries)
            let reachedDepth = folder.depth >= folder.maxDepth
            if reachedDepth, !folder.isAdded || onIssue == nil { return (types, []) }
            guard entries.count <= Self.maxDirectoryEntriesBeforeSkip else {
                if folder.isAdded {
                    onIssue?(ProjectScanIssue(path: folder.url.path, reason: .entryLimit(Self.maxDirectoryEntriesBeforeSkip)))
                }
                return (types, [])
            }

            var next: [(URL, String?)] = []
            for entry in entries {
                let name = entry.lastPathComponent
                /// Skip invisible dot folders (noise and huge caches handled elsewhere).
                if name.hasPrefix(".") { continue }

                if shouldSkipDescending(into: name) { continue }
                // Never into an app or another bundle: an Electron app carries a
                // `package.json` and `node_modules` that are part of the app.
                // `contentsOfDirectory` ignores `.skipsPackageDescendants`.
                if AppBundleReach.isBundleFolderName(name) { continue }
                // Decided on the path alone, before anything reads the entry. The
                // home root walks one level down, which would open Desktop,
                // Documents and Downloads. `realPath` is the folder's resolved path,
                // so a root that links back into home is judged by where it lands.
                let entryRealPath = folder.realPath.map { $0 + "/" + name }
                if let entryRealPath, ProtectedLocations.isPath(entryRealPath, inAnyOf: protectedRoots) { continue }

                // Never through a link: `~/Projects/client` pointing into Documents
                // would be walked, and its artifacts cleaned, as if it were readable.
                // Both keys describe the entry itself, not its target, so listing
                // with them prefetched stats nothing through a link. That is also
                // why a linked folder was never walked, with or without access:
                // `isDirectory` is false for it.
                if foreignMounts.contains(entry.path) { continue }
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }

                if folder.isAdded, ExcludedPathsStore.isExcluded(entry) { continue }
                if reachedDepth {
                    onIssue?(ProjectScanIssue(path: folder.url.path, reason: .depthLimit(folder.maxDepth)))
                    break
                }
                next.append((entry, entryRealPath))
            }
            return (types, next)
        }

        var folders: [Folder] = []
        var rootIndices: [Int] = []
        var walkedDepths: [FileIdentity: Int] = [:]
        for root in roots where !Task.isCancelled {
            // A limited scan resolves the root with `readlink` alone first, so a
            // root that is a link into a protected folder is never opened.
            let realRoot: String?
            if access == .limited {
                guard let resolved = ProtectedLocations.readablePath(of: root, home: home) else {
                    if addedRoots.contains(root.path) { onIssue?(ProjectScanIssue(path: root.path, reason: .unreadable)) }
                    continue
                }
                realRoot = resolved
            } else {
                realRoot = nil
            }
            let isAdded = addedRoots.contains(root.path)
            guard fm.fileExists(atPath: root.path) else {
                if isAdded { onIssue?(ProjectScanIssue(path: root.path, reason: .unavailable(.notAFolder))) }
                continue
            }
            // When the root is the home directory itself, limit to depth 1
            // to avoid scanning deep into personal folders like Documents recursively
            // since those are already covered by their own dedicated root entries above
            let effectiveMaxDepth = root.path == home.path ? 1 : (isAdded ? max(maxDepth, Self.addedProjectDepth) : maxDepth)
            // After the checks above, since `stat` follows a link.
            guard Self.shouldWalk(root, toDepth: effectiveMaxDepth, walkedDepths: &walkedDepths) else { continue }
            rootIndices.append(folders.count)
            folders.append(Folder(url: root, realPath: realRoot, depth: 0, maxDepth: effectiveMaxDepth, isAdded: isAdded))
        }

        // The folders at one depth are read side by side, then the next depth.
        // Reading them one at a time took about 2.5 s for 4,700 folders.
        var level = rootIndices
        while !level.isEmpty, !Task.isCancelled {
            // Entered one by one on this thread, so a scan cancelled as it
            // enters a folder reads nothing past it.
            var entered: [Int] = []
            for index in level {
                guard !Task.isCancelled else { break }
                onDirectory?(folders[index].url)
                entered.append(index)
            }
            guard !Task.isCancelled else { break }
            level = entered
            let reads = ConcurrentMap.values(level.map { folders[$0] }, read)
            directoriesWalked += level.count
            var nextLevel: [Int] = []
            for (index, result) in zip(level, reads) {
                folders[index].types = result.types
                let parent = folders[index]
                for (url, realPath) in result.next {
                    folders[index].children.append(folders.count)
                    nextLevel.append(folders.count)
                    folders.append(Folder(url: url, realPath: realPath, depth: parent.depth + 1, maxDepth: parent.maxDepth, isAdded: parent.isAdded))
                }
            }
            level = nextLevel
        }

        // Project roots in the order a depth-first walk meets them, root by root.
        func collect(_ index: Int) {
            let folder = folders[index]
            if !folder.types.isEmpty {
                discoveredRoots.append((folder.url, folder.types))
            }
            folder.children.forEach(collect)
        }
        rootIndices.forEach(collect)

        discoveredRoots = Self.firstOfEachProject(discoveredRoots)
        discoveredRoots.sort { $0.0.path.count < $1.0.path.count }
        return (discoveredRoots, directoriesWalked)
    }

    /// The project types a folder's markers name. `listing` is the folder's
    /// entries, read once by the walk, or nil when it could not be listed.
    ///
    /// A marker is only checked on disk when the listing has an entry of that name,
    /// compared without case as the volume compares it. `fileExists` then confirms
    /// it, following a link, as it did when every marker was checked. A folder that
    /// could not be listed is checked marker by marker, as before.
    nonisolated static func projectTypes(at directory: URL, listing: [URL]?) -> [ProjectType] {
        let fm = FileManager.default
        let names = listing.map { Set($0.map { $0.lastPathComponent.lowercased() }) }

        func exists(_ relative: String) -> Bool {
            if let names {
                let first = relative.prefix { $0 != "/" }.lowercased()
                guard names.contains(first) else { return false }
            }
            return fm.fileExists(atPath: directory.appendingPathComponent(relative).path)
        }

        func anyExists(_ relatives: [String]) -> Bool {
            relatives.contains(where: exists)
        }

        var result: Set<ProjectType> = []

        // Markers that identify a project type by plain file existence.
        let simpleMarkers: [(ProjectType, [String])] = [
            (.node, ["package.json"]),
            (.rust, ["Cargo.toml"]),
            (.flutter, ["pubspec.yaml"]),
            (.python, ["requirements.txt", "pyproject.toml", "tox.ini"]),
            (.elixir, ["mix.exs"]),
            (.swiftPackage, ["Package.swift"]),
            (.maven, ["pom.xml"]),
            (.sbt, ["build.sbt"]),
            (.composer, ["composer.json"]),
            (.bundler, ["Gemfile"]),
            (.haskellStack, ["stack.yaml"]),
            (.zig, ["build.zig"]),
            (.ocamlDune, ["dune-project"]),
            (.cmake, ["CMakeLists.txt"]),
            (.godot, ["project.godot"]),
            (.unity, ["ProjectSettings/ProjectVersion.txt"]),
        ]
        for (type, markers) in simpleMarkers where anyExists(markers) {
            result.insert(type)
        }

        // React Native and Flutter keep their CocoaPods setup in `ios/`, which the
        // walk never enters, so `ios/Podfile` is what unlocks the `ios/Pods` rule.
        if anyExists(["ios/Podfile"]) {
            result.insert(.xcode)
        }

        let hasGradleMarker = anyExists([
            "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts",
            "android/build.gradle", "android/build.gradle.kts",
        ])
        if hasGradleMarker {
            // Every Gradle project has a `.gradle` folder, which this type owns.
            result.insert(.androidGradle)
            // `.gradleJVM` additionally offers the root `build/` folder and suggests
            // `./gradlew build`. Android projects are excluded: their build output is
            // per-module rather than at the root, and the row would duplicate the
            // Gradle entry above under a label and command that do not fit.
            let isAndroid = anyExists([
                "android/build.gradle", "android/build.gradle.kts", "app/src/main/AndroidManifest.xml",
            ])
            if !isAndroid, anyExists(["build.gradle", "build.gradle.kts"]) {
                result.insert(.gradleJVM)
            }
        }

        // Xcode bundles and the types named by a file extension. These read names
        // from the listing, leaving out hidden entries as the listings they
        // replaced did.
        if let listing {
            for child in listing where (try? child.resourceValues(forKeys: [.isHiddenKey]).isHidden) != true {
                let name = child.lastPathComponent
                if name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace") {
                    result.insert(.xcode)
                }
                switch child.pathExtension.lowercased() {
                case "csproj", "fsproj", "vbproj", "sln":
                    result.insert(.dotnet)
                case "cabal":
                    result.insert(.haskellCabal)
                case "tf":
                    result.insert(.terraform)
                case "uproject":
                    result.insert(.unreal)
                default:
                    continue
                }
            }
        }

        return Array(result).sorted { String(describing: $0) < String(describing: $1) }
    }

    private func buildProjectGroups(
        for discovered: [(URL, [ProjectType])],
        home: URL,
        access: ScanAccess,
        filter: ProjectListingFilter,
        continuation: AsyncStream<DeveloperScanEvent>.Continuation? = nil
    ) async -> (groups: [ProjectGroup], artifactsSized: Int) {
        guard !discovered.isEmpty else { return ([], 0) }

        // Bounded rather than one task per discovered root. `sizeProjectGroup` blocks its
        // thread inside `FolderSizing.directorySizes` (a `DispatchGroup.wait`), so an
        // unbounded group parks one cooperative-pool thread per project — and the pool is
        // core-count sized and already shared with the cache scan's fan-out. The `du`
        // subprocess count is capped separately and process-wide by `FolderSizing`.
        return await withTaskGroup(of: (ProjectGroup?, Int).self) { group in
            var pending = discovered.makeIterator()
            var inFlight = 0

            while inFlight < Self.maxConcurrentProjectSizings, let next = pending.next() {
                group.addTask { [next] in
                    DevScanner.sizeProjectGroup(rootURL: next.0, types: next.1, access: access, filter: filter, home: home)
                }
                inFlight += 1
            }

            var groups: [ProjectGroup] = []
            var artifactsSized = 0
            while let result = await group.next() {
                artifactsSized += result.1
                if let g = result.0 {
                    groups.append(g)
                    continuation?.yield(.projectGroupFound(g))
                }
                if Task.isCancelled { continue }
                if let next = pending.next() {
                    group.addTask { [next] in
                        DevScanner.sizeProjectGroup(rootURL: next.0, types: next.1, access: access, filter: filter, home: home)
                    }
                }
            }
            return (groups, artifactsSized)
        }
    }

    /// How many project roots may be sized at once. See `buildProjectGroups`.
    private static let maxConcurrentProjectSizings = 4

    /// What decides whether a discovered project is listed. Read once per scan.
    struct ProjectListingFilter: Sendable {
        /// `DevToolsStalenessOption` days, or `showAll`'s 0.
        let staleDays: Int
        let now: Date
        let live: ProjectActivityPolicy.LiveContext
        var activityEntryLimit = ProjectActivityPolicy.walkEntryLimit
        /// Smallest build folder listed for a project worked on recently. Smaller
        /// ones would fill the list with projects in daily use for little space.
        var recentBuildOutputMinimumBytes: Int64 = Self.recentBuildOutputMinimumBytes

        static let recentBuildOutputMinimumBytes: Int64 = 100 * 1_000_000
    }

    /// The Check First reason a project's rows carry. In a folder added outside
    /// home it is `.addedFolder`, except for a recent project's narrowed list,
    /// which keeps its own reason so the card says why the other folders are
    /// missing. Both stay out of Clean Safe Items.
    nonisolated static func listedReason(
        _ reason: ProjectCheckFirstReason?,
        inAddedFolder: Bool
    ) -> ProjectCheckFirstReason? {
        guard inAddedFolder, reason != .recentBuildOutput else { return reason }
        return .addedFolder
    }

    nonisolated static func sizeProjectGroup(
        rootURL: URL,
        types: [ProjectType],
        access: ScanAccess,
        filter: ProjectListingFilter,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> (ProjectGroup?, Int) {
        var rows = DevScanner.collectArtifacts(projectRoot: rootURL, types: types, access: access)
        guard !rows.isEmpty else { return (nil, 0) }

        // Decided per project and before sizing: a project someone is using keeps
        // all of its folders, and there is no point running `du` on them.
        if ProjectActivityPolicy.isInUse(projectRoot: rootURL, live: filter.live, access: access) {
            return (nil, 0)
        }
        // Show all still lists a project worked on lately, but measured against the
        // default window it is not stale, so its folders become Check First below.
        // A project too big to check is listed the same way in every mode.
        let showAll = filter.staleDays == DevToolsStalenessOption.showAll.rawValue
        let windowDays = showAll ? DevToolsStalenessOption.defaultOption.rawValue : filter.staleDays
        let cutoff = Calendar.current.date(byAdding: .day, value: -windowDays, to: filter.now)
            ?? filter.now
        let checkFirstReason: ProjectCheckFirstReason?
        var minimumBytes: Int64 = 0
        switch ProjectActivityPolicy.activity(
            since: cutoff,
            projectRoot: rootURL,
            artifactPaths: rows.map(\.path),
            access: access,
            entryLimit: filter.activityEntryLimit
        ) {
        case .recent:
            if showAll {
                checkFirstReason = .usedRecently
            } else {
                // Worked on lately: only its large build output, which grows by
                // gigabytes while the project is in use. Collected again with just
                // those kinds, so `node_modules/.cache/turbo` is not dropped for
                // sitting in a `node_modules` that is not offered.
                rows = DevScanner.collectArtifacts(
                    projectRoot: rootURL,
                    types: types,
                    access: access,
                    onlyKinds: ProjectArtifactCatalog.offeredWhenRecentlyUsed
                )
                guard !rows.isEmpty else { return (nil, 0) }
                checkFirstReason = .recentBuildOutput
                minimumBytes = filter.recentBuildOutputMinimumBytes
            }
        case .tooBigToCheck:
            checkFirstReason = .tooBigToCheck
        case .none:
            checkFirstReason = nil
        }
        // A project in a folder the user added outside the home folder is the
        // user's to pick, folder by folder, whatever its activity says (#318).
        // By where it really is too: a home folder linked onto an added drive
        // spells it under home. One added inside home keeps the home rules.
        let spelled = rootURL.standardizedFileURL.path
        let real = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let inAddedFolder = ScanFolders.addedRootOutsideHome(holding: spelled) != nil
            || ScanFolders.addedRootOutsideHome(holding: real) != nil
        let reason = Self.listedReason(checkFirstReason, inAddedFolder: inAddedFolder)

        let artifactPaths = rows.map(\.path)
        let sizesByPath = FolderSizing.directorySizes(at: artifactPaths, split: .spread)

        var sized: [ProjectCacheArtifact] = []
        for row in rows {
            let pathKey = row.path.standardizedFileURL.path
            let bytes = sizesByPath[pathKey] ?? 0
            guard bytes >= minimumBytes else { continue }
            let modified = FolderSizing.contentModificationDate(at: row.path)
            sized.append(
                ProjectCacheArtifact(
                    kind: row.kind,
                    path: row.path,
                    projectRoot: row.projectRoot,
                    sizeBytes: bytes,
                    lastModified: modified,
                    isSelected: false,
                    safetyInfo: reason == nil
                        ? row.safetyInfo
                        : row.safetyInfo.heldAtCheckFirst(),
                    reinstallSafety: row.reinstallSafety,
                    gitStatus: .unknown,
                    checkFirstReason: reason
                )
            )
        }
        sized.sort { $0.sizeBytes > $1.sizeBytes }
        guard !sized.isEmpty else { return (nil, 0) }

        return (
            ProjectGroup(
                displayName: rootURL.lastPathComponent,
                rootPath: rootURL,
                inferredTypes: types,
                artifacts: sized,
                repositoryRoot: Self.projectRepositoryRoot(for: rootURL, home: home)
            ),
            rows.count
        )
    }

    nonisolated static func projectRepositoryRoot(for project: URL, home: URL) -> URL? {
        // The chosen folder can itself be a repository. For the normal home
        // scan, stop below home so a dotfiles repository can't own every card.
        let addedRoot = ScanFolders.snapshotRoot(holding: project.standardizedFileURL.path)
        let homePath = home.standardizedFileURL.path
        return GitRepositoryFinder.enclosingRepository(for: project) { candidate in
            if let addedRoot { return PathContainment.isSameOrInside(candidate, addedRoot) }
            return PathContainment.isInside(candidate, homePath)
        }
    }

    struct SizedArtifactIntermediate {
        let kind: DeletableArtifactKind
        let path: URL
        let projectRoot: URL
        let safetyInfo: SafetyInfo
        let reinstallSafety: ReinstallSafetyStatus
    }

    nonisolated static func collectArtifacts(
        projectRoot root: URL,
        types: [ProjectType],
        access: ScanAccess = .full,
        onlyKinds: Set<DeletableArtifactKind>? = nil
    ) -> [SizedArtifactIntermediate] {
        let fm = FileManager.default
        var artifacts: [SizedArtifactIntermediate] = []
        let detected = Set(types)

        func addIfDir(rule: ProjectArtifactRule, url: URL) {
            guard fm.fileExists(atPath: url.path) else { return }
            guard DeletionSafetyPolicy.isOfferedForCleanup(url) else { return }
            // Also drops every artifact under an excluded project root, since the store
            // matches ancestors — that is how a whole-project exclusion takes effect.
            guard !ExcludedPathsStore.isExcluded(url) else { return }
            var isDir = false
            if let rv = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory {
                isDir = rv
            }
            guard isDir else { return }

            let reinstall = Self.reinstallCommand(rule: rule, root: root)
            let safety = SafetyInfo.forStaleProjectArtifact(
                kind: rule.kind,
                reinstallCommand: reinstall,
                level: rule.level
            )
            let reinstallStatus = ReinstallSafetyEvaluator.evaluate(artifactKind: rule.kind, artifactURL: url)
            artifacts.append(
                SizedArtifactIntermediate(
                    kind: rule.kind,
                    path: url,
                    projectRoot: root,
                    safetyInfo: safety,
                    reinstallSafety: reinstallStatus
                )
            )
        }

        for rule in ProjectArtifactCatalog.rules where detected.contains(rule.projectType)
            && onlyKinds.map({ $0.contains(rule.kind) }) != false {
            // The rule's own anchor is re-checked even though `listTypes` already matched
            // the project type, because one type can cover several markers: a Python
            // project with `requirements.txt` but no `tox.ini` must not offer `.tox`.
            guard rule.matchesRoot(root) else { continue }
            let artifact = root.appendingPathComponent(rule.folder, isDirectory: true)
            // Before anything reads the artifact: a `node_modules` linked into
            // Documents would be followed by `fileExists` and prompt.
            guard ProtectedLocations.isReadable(artifact, access: access) else { continue }
            guard !rule.refusesArtifact(at: artifact) else { continue }
            addIfDir(rule: rule, url: artifact)
        }

        var unique: [String: SizedArtifactIntermediate] = [:]
        for a in artifacts {
            unique[a.path.path] = a
        }
        // One rule's folder can sit inside another's (`node_modules/.vite` in
        // `node_modules`, `vendor/bundle` in `vendor`). Both rows would size the
        // inner folder, so it would be counted twice. The outer folder covers it.
        let paths = Array(unique.keys)
        return unique.values.filter { artifact in
            !paths.contains { PathContainment.isInside(artifact.path.path, $0) }
        }
    }

    private nonisolated static func reinstallCommand(rule: ProjectArtifactRule, root: URL) -> String? {
        switch rule.reinstall {
        case .command(let template):
            return template.replacingOccurrences(of: "{root}", with: root.path)
        case .guidance(let text):
            // Fixed English sentences from the catalog; looked up for display only.
            return Bundle.main.localizedString(forKey: text, value: text, table: nil)
        case .nodePackageManager:
            let pm = NodePackageManager.detect(in: root)
            return "cd \"\(root.path)\" && \(pm.installCommand)"
        case .cocoaPods:
            let ios = root.appendingPathComponent("ios", isDirectory: true)
            if FileManager.default.fileExists(atPath: ios.appendingPathComponent("Podfile").path) {
                return "cd \"\(ios.path)\" && pod install"
            }
            return "cd \"\(root.path)\" && pod install"
        case .none:
            return nil
        }
    }
}

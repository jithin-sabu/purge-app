import AppKit
import CoreServices
import Foundation

/// Discovers installed apps and, for a chosen app, every file it left behind.
///
/// `nonisolated` is load-bearing for the same reason as the other scanners (see
/// the note on `CacheScanner`): under `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
/// this type would be implicitly main-actor isolated and the `Task.detached`
/// below would hop straight back to the UI thread, running the directory walks
/// and `du` sizing there.
nonisolated final class AppUninstallScanner {

    /// Where the leftover scan looks for the user's Library. Tests hand in a
    /// temporary home so they never write to the user's own (#171).
    private let home: URL
    /// The hidden home folders an app is known to write (#228). The shipped
    /// catalog in the app; tests hand in a small one.
    private let catalog: AppDotFolderCatalog

    /// Where Homebrew's Caskrooms are looked for (#254). Tests hand in a
    /// temporary prefix so the scan never reads this Mac's.
    private let homebrewPrefixes: [URL]

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        catalog: AppDotFolderCatalog = .shared,
        homebrewPrefixes: [URL] = HomebrewCaskCatalog.defaultPrefixes
    ) {
        self.home = home
        self.catalog = catalog
        self.homebrewPrefixes = homebrewPrefixes
    }

    // MARK: Installed apps

    /// Streams the apps the uninstaller can act on. Bundles under `/System` and
    /// Purge itself are never emitted.
    func installedAppsStream() -> AsyncStream<InstalledApp> {
        AsyncStream { [homebrewPrefixes] continuation in
            let task = Task.detached(priority: .userInitiated) {
                Self.runInstalledAppsScan(homebrewPrefixes: homebrewPrefixes, continuation: continuation)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func runInstalledAppsScan(
        homebrewPrefixes: [URL],
        continuation: AsyncStream<InstalledApp>.Continuation
    ) {
        let apps = discoverInstalledApps()
        let runningIDs = runningBundleIDs()
        let casks = HomebrewCaskCatalog.installedCasks(prefixes: homebrewPrefixes)

        // Yield as soon as the bundle is identified. Spotlight's indexed size is
        // a cheap first figure so the list can paint without waiting on `du`;
        // `PurgeStore` walks each bundle afterwards and replaces the number.
        for app in apps {
            if Task.isCancelled { break }
            let size = InstalledAppBundleSizing.spotlightLogicalSize(at: app.bundleURL) ?? 0
            let isRunning = app.bundleID.map { runningIDs.contains($0) } ?? false
            continuation.yield(
                InstalledApp(
                    name: app.name,
                    bundleURL: app.bundleURL,
                    bundleID: app.bundleID,
                    bundleSizeBytes: size,
                    isRunning: isRunning,
                    lastOpened: InstalledAppBundleSizing.spotlightLastOpened(at: app.bundleURL),
                    homebrewCask: casks[app.bundleURL.standardizedFileURL.path],
                    volumeName: driveName(of: app.bundleURL)
                )
            )
        }
        continuation.finish()
    }

    /// The name of the drive `bundleURL` is on, or nil on the home folder's volume.
    static func driveName(of bundleURL: URL) -> String? {
        guard !AppFolders.isOnHomeVolume(bundleURL) else { return nil }
        return (try? bundleURL.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
    }

    /// An app the uninstaller can act on, found but not yet measured.
    struct DiscoveredApp: Sendable {
        let name: String
        let bundleURL: URL
        let bundleID: String?
    }

    /// The uninstaller's app index: every app it can act on, with no sizing.
    /// Shared with the App Intents app picker, so Spotlight offers exactly the
    /// apps the uninstaller lists. Reading the app folders needs no Full Disk
    /// Access.
    static func discoverInstalledApps() -> [DiscoveredApp] {
        discoverAppBundleURLs().compactMap { bundleURL in
            let bundleID = AppBundleReach.bundleID(at: bundleURL)
            guard !AppUninstallScanPolicy.isProtectedApp(bundleURL: bundleURL, bundleID: bundleID) else {
                return nil
            }
            return DiscoveredApp(
                name: displayName(for: bundleURL, bundle: Bundle(url: bundleURL)),
                bundleURL: bundleURL,
                bundleID: bundleID
            )
        }
    }

    /// Where Apple's own apps live. Safari sits in the system cryptex, and
    /// `/Applications/Safari.app` only links to it.
    static let systemAppRoots = [
        URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true)
    ]

    /// The apps the uninstaller never lists but that still use their files:
    /// Apple's apps, and any app-root entry `isProtectedApp` holds back (#176).
    /// A removal counts them with the installed apps when it holds back a
    /// leftover another app still uses, so taking out a second copy that carries
    /// an Apple bundle id never takes the system app's settings with it.
    static func protectedApps(systemRoots: [URL] = systemAppRoots) -> [InstalledApp] {
        readAppsOnDisk(systemRoots: systemRoots).protected
    }

    /// Every app on this Mac as the disk has it now, for the check that holds
    /// back a leftover another app still uses.
    struct AppsOnDisk: Sendable {
        /// The apps the uninstaller lists, with no size.
        var listed: [InstalledApp] = []
        /// What `protectedApps` returns.
        var protected: [InstalledApp] = []
        /// Apps on drives and in added folders that may still be installed
        /// (`DriveAppMemory`), whether or not they can be seen now.
        var remembered: [InstalledApp] = []
        /// The app folders, and the folders and apps inside them, that are there and
        /// can't be read. With any, an app may be missing here, or its bundle id.
        var unreadableFolders: [URL] = []
    }

    /// `AppsOnDisk`, read off the main actor. It reads the app folders and each
    /// app's Info.plist and measures nothing, so it doesn't wait for a scan.
    @concurrent static func appsOnDisk() async -> AppsOnDisk {
        var apps = readAppsOnDisk(
            systemRoots: systemAppRoots,
            roots: appsOnDiskRoots ?? AppUninstallScanPolicy.installedAppRoots()
        )
        apps.remembered = DriveAppMemory.apps()
        // `AppFolders.roots` leaves out a folder the user added once Purge can't reach
        // it, so ask about each one.
        for folder in AppFolders.pickedFolders() {
            let url = URL(fileURLWithPath: folder.path, isDirectory: true)
            if AppBundleReach.isReadDenied(at: url), !apps.unreadableFolders.contains(where: { $0.path == url.path }) {
                apps.unreadableFolders.append(url)
            }
        }
        return apps
    }

    /// The folders `appsOnDisk` reads instead of the real ones. Tests bind their own,
    /// and the test host reads none by default, so what is on the Mac that runs the
    /// tests never decides one.
    @TaskLocal static var appsOnDiskRoots: [URL]? = RemovedAppHandoff.runsInTestHost ? [] : nil

    private static func readAppsOnDisk(
        systemRoots: [URL],
        roots: [URL] = AppUninstallScanPolicy.installedAppRoots()
    ) -> AppsOnDisk {
        func app(at url: URL, bundleID: String?) -> InstalledApp {
            InstalledApp(
                name: displayName(for: url, bundle: Bundle(url: url)),
                bundleURL: url,
                bundleID: bundleID,
                bundleSizeBytes: 0,
                isRunning: false
            )
        }
        let folders = readAppFolders(roots)
        var result = AppsOnDisk(unreadableFolders: folders.unreadable)
        for url in systemRoots.flatMap({ AppBundleReach.appBundleURLs(in: $0) ?? [] }) {
            result.protected.append(app(at: url, bundleID: AppBundleReach.bundleID(at: url)))
        }
        for url in folders.bundles {
            let bundleID = AppBundleReach.bundleID(at: url)
            if bundleID == nil, AppBundleReach.isInfoUnreadable(at: url) { result.unreadableFolders.append(url) }
            if AppUninstallScanPolicy.isProtectedApp(bundleURL: url, bundleID: bundleID) {
                result.protected.append(app(at: url, bundleID: bundleID))
            } else {
                result.listed.append(app(at: url, bundleID: bundleID))
            }
        }
        return result
    }

    /// `.app` bundles in each app root at any depth (vendors that group their
    /// apps, e.g. `/Applications/Utilities/…` or
    /// `/Applications/Autodesk/AutoCAD 2026/…`). `AppBundleReach` owns the
    /// reach, so the delete gate accepts exactly what is listed here.
    private static func discoverAppBundleURLs() -> [URL] {
        readAppFolders(AppUninstallScanPolicy.installedAppRoots()).bundles
    }

    /// `unreadable` holds each root, or folder inside one, that is there and could
    /// not be listed. A root that is not there, such as `~/Applications` on most
    /// Macs, holds no apps.
    private static func readAppFolders(_ roots: [URL]) -> (bundles: [URL], unreadable: [URL]) {
        var seen = Set<String>()
        var result: [URL] = []
        var unreadable: [URL] = []

        for root in roots {
            guard let bundles = AppFolders.appBundleURLs(in: root, onUnreadableFolder: { unreadable.append($0) }) else {
                if FileManager.default.fileExists(atPath: root.path) { unreadable.append(root) }
                continue
            }
            for url in bundles {
                let key = url.standardizedFileURL.path
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                result.append(url)
            }
        }
        return (result, unreadable)
    }

    /// Also read by `OrphanLeftoverScanPolicy.makeInstalledAppIndex`, so the
    /// Leftovers scan knows installed apps by the same names the uninstaller
    /// matches with.
    /// Names come through `Bundle`, which localizes them the way Finder shows
    /// them. Bundle ids, which the gates read, come from `AppBundleReach` fresh
    /// from disk, since `Bundle` caches per path for the life of the process.
    static func displayName(for bundleURL: URL, bundle: Bundle?) -> String {
        if let display = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !display.isEmpty {
            return display
        }
        if let name = bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String,
           !name.isEmpty {
            return name
        }
        // `.deletingPathExtension().lastPathComponent` rather than
        // `FileManager.displayName`, which localizes and can append " (Deutsch)".
        return bundleURL.deletingPathExtension().lastPathComponent
    }

    private static func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
    }

    // MARK: Leftovers for a chosen app

    /// Streams the chosen app's bundle plus every leftover matched to it. Sizes
    /// are resolved in one pass before emitting, so the review list is complete
    /// and sortable when it appears. `knownBundleBytes` is the bundle's size when
    /// the caller has just measured it with `du`: the bundle is then not walked
    /// again, which for a big app is most of the scan.
    ///
    /// `rootListings` is the leftover roots listed once for many apps' scans
    /// (`listLeftoverRoots()`); without it each scan lists them itself.
    func leftoverStream(
        for app: InstalledApp,
        knownBundleBytes: Int64? = nil,
        rootListings: LeftoverRootListings? = nil
    ) -> AsyncStream<UninstallItem> {
        AsyncStream { [home, catalog] continuation in
            let task = Task.detached(priority: .userInitiated) {
                Self.runLeftoverScan(
                    for: app,
                    home: home,
                    catalog: catalog,
                    knownBundleBytes: knownBundleBytes,
                    rootListings: rootListings,
                    continuation: continuation
                )
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The entries of every leftover root, hidden ones included (#352), listed
    /// once so a pass over many apps does not list the same Library folders for
    /// each one. A root that could
    /// not be listed is kept as nil, which a scan treats as it would its own
    /// failed listing.
    struct LeftoverRootListings: Sendable {
        fileprivate let entriesByRoot: [String: [URL]?]
    }

    /// Lists the leftover roots now, off the main actor.
    @concurrent func listLeftoverRoots() async -> LeftoverRootListings {
        let fm = FileManager.default
        var entries: [String: [URL]?] = [:]
        for root in AppUninstallScanPolicy.leftoverSearchRoots(home: home) {
            entries[root.url.path] = try? fm.contentsOfDirectory(
                at: root.url,
                includingPropertiesForKeys: nil,
                options: []
            )
        }
        return LeftoverRootListings(entriesByRoot: entries)
    }

    private struct Match {
        let url: URL
        let category: UninstallCategory
        let reason: MatchReason
        /// An Application Scripts folder with files in it (#352).
        var holdsAddedScripts = false
    }

    private static func runLeftoverScan(
        for app: InstalledApp,
        home: URL,
        catalog: AppDotFolderCatalog,
        knownBundleBytes: Int64?,
        rootListings: LeftoverRootListings?,
        continuation: AsyncStream<UninstallItem>.Continuation
    ) {
        let fm = FileManager.default
        var matches: [Match] = []
        var seen = Set<String>()

        // The bundle itself, first.
        let bundleKey = app.bundleURL.standardizedFileURL.path
        seen.insert(bundleKey)
        matches.append(Match(url: app.bundleURL, category: .bundle, reason: .appBundle))

        for root in AppUninstallScanPolicy.leftoverSearchRoots(home: home) {
            if Task.isCancelled {
                continuation.finish()
                return
            }
            let listed: [URL]?
            if let shared = rootListings?.entriesByRoot[root.url.path] {
                listed = shared
            } else {
                listed = try? fm.contentsOfDirectory(
                    at: root.url,
                    includingPropertiesForKeys: nil,
                    options: []
                )
            }
            guard let entries = listed else { continue }

            for entry in entries {
                let name = entry.lastPathComponent
                // By name first, then a launch plist by what it says inside (#462).
                guard let reason = AppUninstallScanPolicy.matchReason(
                    forLeftoverName: name,
                    category: root.category,
                    app: app
                ) ?? AppUninstallScanPolicy.launchJobMatch(at: entry, category: root.category, app: app)
                else { continue }
                guard AppUninstallScanPolicy.offers(reason, in: root) else { continue }
                let key = entry.standardizedFileURL.path
                guard !seen.contains(key) else { continue }
                // Defend in depth: only offer what the delete gate would accept.
                guard AppUninstallScanPolicy.isEligibleForUninstallDeletion(entry, home: home) else { continue }
                seen.insert(key)
                let holdsAddedScripts = root.category == .applicationScripts
                    && AppUninstallScanPolicy.scriptsFolderHoldsFiles(entry)
                matches.append(Match(
                    url: entry, category: root.category, reason: reason, holdsAddedScripts: holdsAddedScripts
                ))
            }
        }

        // The helper tools the app's startup items start (#462), when they sit
        // in `/Library/PrivilegedHelperTools` under a name the gate accepts.
        // One named after the app's bundle id was already matched by name.
        for match in matches where AppUninstallScanPolicy.isLaunchCategory(match.category) {
            guard let tool = AppUninstallScanPolicy.helperTool(startedBy: match.url) else { continue }
            let key = tool.standardizedFileURL.path
            guard !seen.contains(key), FileManager.default.fileExists(atPath: key) else { continue }
            guard AppUninstallScanPolicy.isEligibleForUninstallDeletion(tool, home: home) else { continue }
            seen.insert(key)
            matches.append(Match(url: tool, category: .helperTools, reason: .helperTool))
        }

        // The hidden home folders the catalog names for this app (#228): a real
        // directory at exactly the listed path, never a parent such as
        // `~/.gemini`, never anything inside. The gate accepts only what the
        // catalog names, so this is checked the same way as the Library rows.
        for url in catalogFolders(for: app, home: home, catalog: catalog) {
            let key = url.standardizedFileURL.path
            guard !seen.contains(key) else { continue }
            guard AppUninstallScanPolicy.isEligibleForUninstallDeletion(
                url, home: home, dotFolderCatalog: catalog
            ) else { continue }
            seen.insert(key)
            matches.append(Match(url: url, category: .homeFolderData, reason: .dotFolderCatalog))
        }

        let measured = knownBundleBytes == nil ? matches : matches.filter { $0.category != .bundle }
        let sizes = FolderSizing.directorySizes(at: measured.map(\.url), split: .spread)

        for match in matches {
            if Task.isCancelled { break }
            let size = match.category == .bundle
                ? knownBundleBytes ?? sizes[match.url.standardizedFileURL.path] ?? 0
                : sizes[match.url.standardizedFileURL.path] ?? 0
            let safety = AppUninstallScanPolicy.safetyInfo(
                for: match.reason,
                category: match.category,
                url: match.url,
                appName: app.name,
                holdsAddedScripts: match.holdsAddedScripts
            )
            continuation.yield(
                UninstallItem(
                    path: match.url,
                    sizeBytes: size,
                    category: match.category,
                    safetyInfo: safety,
                    matchReason: match.reason,
                    // Uninstalling an app means taking its files with it, so every
                    // matched item starts checked. The user unticks anything they
                    // want to keep. A catalog dot folder is the exception: it holds
                    // settings and extensions, not a cache, so it starts unticked
                    // and the user opts in (#228). So does an Application Scripts
                    // folder with scripts in it, which the user may have written
                    // (#352). So do a root helper tool and a startup item that
                    // only names the app as its owner, which another app of
                    // the same developer can use (#462).
                    isSelected: match.category != .homeFolderData && !match.holdsAddedScripts
                        && match.reason != .helperTool && match.reason != .launchJobListing,
                    holdsAddedScripts: match.holdsAddedScripts
                )
            )
        }
        continuation.finish()
    }

    /// The catalog folders of `app` that exist as directories. A missing folder,
    /// a file, or a symbolic link in its place is left out, as in the Leftovers
    /// scan (`OrphanLeftoverScanPolicy.dotFolderCandidates`).
    static func catalogFolders(
        for app: InstalledApp,
        home: URL,
        catalog: AppDotFolderCatalog
    ) -> [URL] {
        guard let bundleID = app.bundleID?.lowercased(), !bundleID.isEmpty else { return [] }
        var result: [URL] = []
        for entry in catalog.entries where entry.bundleID.lowercased() == bundleID {
            for folder in entry.folders {
                guard let url = catalog.url(for: folder, home: home) else { continue }
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                result.append(url)
            }
        }
        return result
    }
}

/// Fast first-pass bundle size from Spotlight's index (`kMDItemLogicalSize`).
/// Missing, unindexed, or zero values are treated as unknown so the store can
/// follow up with `du`.
enum InstalledAppBundleSizing {
    nonisolated static func spotlightLogicalSize(at url: URL) -> Int64? {
        let path = url.standardizedFileURL.path as CFString
        guard let item = MDItemCreate(nil, path) else { return nil }
        guard let raw = MDItemCopyAttribute(item, "kMDItemLogicalSize" as CFString) else {
            return nil
        }
        let bytes: Int64
        if let value = raw as? Int64 {
            bytes = value
        } else if let number = raw as? NSNumber {
            bytes = number.int64Value
        } else {
            return nil
        }
        return bytes > 0 ? bytes : nil
    }

    /// When the user last opened this app, according to Spotlight. Nil when the
    /// index has no last-used date — common for apps that were never launched,
    /// or when Spotlight has not indexed the volume. Callers still sort those
    /// apps; they just cannot show a day.
    nonisolated static func spotlightLastOpened(at url: URL) -> Date? {
        let path = url.standardizedFileURL.path as CFString
        guard let item = MDItemCreate(nil, path) else { return nil }
        guard let raw = MDItemCopyAttribute(item, kMDItemLastUsedDate) else { return nil }
        return raw as? Date
    }
}

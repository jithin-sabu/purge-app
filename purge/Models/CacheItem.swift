import Foundation

nonisolated struct CacheLocation: Hashable {
    let path: URL
    let sizeBytes: Int64
    let lastModified: Date
    /// Bundle ID or folder name used when matching explanations.
    let folderName: String
    /// The folder a VN project's row stands for, read by the scan (#591). VN can
    /// give a new project the number of a deleted one, so the path alone doesn't
    /// say which project the user picked. Nil for every other row, and for a
    /// row from the last scan's file, which can't be picked.
    var vnProject: TrashedCopy.Identity? = nil
}

nonisolated struct CacheItem: Identifiable, Hashable {
    /// Canonical `explanations.json` key, or `CacheDiscoveryPaths.applicationSupportGroupKey`
    /// for an app with no entry; `nil` means this row is not merged with others.
    let definitionKey: String?
    let locations: [CacheLocation]
    var appName: String
    var isSelected: Bool
    var safetyInfo: SafetyInfo
    /// Filled asynchronously after scans (Dev Tools use tighter rules elsewhere).
    var reinstallSafety: ReinstallSafetyStatus
    /// Filled asynchronously; `.clean` means no Git repo touched or repo is tidy.
    var gitStatus: GitWorktreeStatus

    /// Resolved once at init rather than on every access.
    ///
    /// `standardizedFileURL` is not a string operation — it stats the filesystem, and
    /// profiling caught it as `faccessat`/`__mac_syscall` samples *inside SwiftUI body
    /// evaluation*: `id` is read once per row by the `ForEach` and again for every item
    /// by each selection/count/total helper, so one render issued thousands of syscalls
    /// on the main thread. `locations` and `definitionKey` are both `let`, so this
    /// cannot go stale.
    let id: String

    /// Standardized `locations` paths, in order. Same reasoning as `id`.
    let standardizedPaths: [String]

    var paths: [URL] {
        locations.map(\.path)
    }

    /// Primary path for overrides and legacy call sites.
    var path: URL {
        locations[0].path
    }

    var bundleID: String {
        locations[0].folderName
    }

    var sizeBytes: Int64 {
        locations.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    var lastModified: Date {
        locations.map(\.lastModified).max() ?? .distantPast
    }

    var formattedSize: String {
        formatBytes(sizeBytes)
    }

    func sizeBytes(at path: URL) -> Int64 {
        let key = path.standardizedFileURL.path
        guard let index = standardizedPaths.firstIndex(of: key) else { return 0 }
        return locations[index].sizeBytes
    }

    func withLocations(_ locations: [CacheLocation]) -> CacheItem {
        if let definitionKey {
            return CacheItem(
                definitionKey: definitionKey,
                locations: locations,
                appName: appName,
                isSelected: isSelected,
                safetyInfo: safetyInfo,
                reinstallSafety: reinstallSafety,
                gitStatus: gitStatus
            )
        }
        return CacheItem(
            definitionKey: nil,
            location: locations[0],
            appName: appName,
            isSelected: isSelected,
            safetyInfo: safetyInfo,
            reinstallSafety: reinstallSafety,
            gitStatus: gitStatus
        )
    }

    /// Single-location row (ungrouped or provisional before grouping).
    init(
        definitionKey: String?,
        location: CacheLocation,
        appName: String,
        isSelected: Bool = false,
        safetyInfo: SafetyInfo,
        reinstallSafety: ReinstallSafetyStatus = .notApplicable,
        gitStatus: GitWorktreeStatus = .unknown
    ) {
        self.definitionKey = definitionKey
        self.locations = [location]
        self.appName = appName
        self.isSelected = isSelected
        self.safetyInfo = safetyInfo
        self.reinstallSafety = reinstallSafety
        self.gitStatus = gitStatus
        self.standardizedPaths = [location.path.standardizedFileURL.path]
        self.id = definitionKey.map { "def:\($0)" } ?? "path:\(self.standardizedPaths[0])"
    }

    /// Grouped row with one or more locations.
    init(
        definitionKey: String,
        locations: [CacheLocation],
        appName: String,
        isSelected: Bool = false,
        safetyInfo: SafetyInfo,
        reinstallSafety: ReinstallSafetyStatus = .notApplicable,
        gitStatus: GitWorktreeStatus = .unknown
    ) {
        self.definitionKey = definitionKey
        self.locations = locations
        self.appName = appName
        self.isSelected = isSelected
        self.safetyInfo = safetyInfo
        self.reinstallSafety = reinstallSafety
        self.gitStatus = gitStatus
        self.standardizedPaths = locations.map { $0.path.standardizedFileURL.path }
        self.id = "def:\(definitionKey)"
    }

    /// A row from the last scan's saved file (#283). Takes the standardized paths
    /// saved with it instead of working them out, since that stats the disk, and
    /// builds the same id the scan would, so the live row replaces it in place.
    init(
        restoringDefinitionKey definitionKey: String?,
        locations: [CacheLocation],
        standardizedPaths: [String],
        appName: String,
        safetyInfo: SafetyInfo,
        reinstallSafety: ReinstallSafetyStatus,
        gitStatus: GitWorktreeStatus
    ) {
        self.definitionKey = definitionKey
        self.locations = locations
        self.appName = appName
        self.isSelected = false
        self.safetyInfo = safetyInfo
        self.reinstallSafety = reinstallSafety
        self.gitStatus = gitStatus
        self.standardizedPaths = standardizedPaths
        self.id = definitionKey.map { "def:\($0)" } ?? "path:\(standardizedPaths[0])"
    }
}

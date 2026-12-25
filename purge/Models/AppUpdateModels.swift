import Foundation

/// Sub-sections inside the App Updates tab.
nonisolated enum AppUpdateSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case updates
    case migrate
    case homebrew
    case mise

    var id: Self { self }

    var label: String {
        switch self {
        case .updates: return String(localized: "Updates")
        case .migrate: return String(localized: "Migrate to Brew")
        case .homebrew: return "Homebrew"
        case .mise: return "mise"
        }
    }

    var symbolName: String {
        switch self {
        case .updates: return "arrow.down.circle"
        case .migrate: return "shippingbox"
        case .homebrew: return "mug"
        case .mise: return "wrench.and.screwdriver"
        }
    }
}

nonisolated enum AppUpdateToolchainKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case brew
    case mise
    case mas

    var id: Self { self }

    var displayName: String {
        switch self {
        case .brew: return "Homebrew"
        case .mise: return "mise"
        case .mas: return "mas"
        }
    }

    var symbolName: String {
        switch self {
        case .brew: return "mug"
        case .mise: return "wrench.and.screwdriver"
        case .mas: return "bag"
        }
    }
}

nonisolated enum ToolChainAvailability: Equatable, Sendable {
    case available(path: String, version: String)
    case notFound

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    var executablePath: String? {
        if case .available(let path, _) = self { return path }
        return nil
    }

    var versionText: String? {
        if case .available(_, let version) = self { return version }
        return nil
    }
}

nonisolated enum BrewPackageKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case cask
    case formula

    var id: Self { self }

    var badgeText: String {
        switch self {
        case .cask: return "Cask"
        case .formula: return "Formula"
        }
    }
}

nonisolated struct BrewOutdatedItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let displayName: String
    let kind: BrewPackageKind
    let installedVersions: [String]
    let currentVersion: String
    let pinned: Bool
    let pinnedVersion: String?
    let autoUpdates: Bool
    let desc: String?
    let homepage: String?
    let appPath: String?

    init(
        name: String,
        displayName: String? = nil,
        kind: BrewPackageKind,
        installedVersions: [String],
        currentVersion: String,
        pinned: Bool = false,
        pinnedVersion: String? = nil,
        autoUpdates: Bool = false,
        desc: String? = nil,
        homepage: String? = nil,
        appPath: String? = nil
    ) {
        self.id = "\(kind.rawValue):\(name)"
        self.name = name
        self.displayName = (displayName?.isEmpty == false) ? displayName! : name
        self.kind = kind
        self.installedVersions = installedVersions
        self.currentVersion = currentVersion
        self.pinned = pinned
        self.pinnedVersion = pinnedVersion
        self.autoUpdates = autoUpdates
        self.desc = desc
        self.homepage = homepage
        self.appPath = appPath
    }

    var installedVersionSummary: String {
        installedVersions.isEmpty ? "—" : installedVersions.joined(separator: ", ")
    }
}

nonisolated struct BrewInstalledPackage: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let displayName: String
    let kind: BrewPackageKind
    let installedVersion: String
    let latestVersion: String
    let outdated: Bool
    let pinned: Bool
    let autoUpdates: Bool
    let tap: String
    let desc: String?
    let homepage: String?
    let appBundleNames: [String]
    let appPaths: [String]
    let uninstallBundleIDs: [String]

    init(
        name: String,
        displayName: String? = nil,
        kind: BrewPackageKind,
        installedVersion: String,
        latestVersion: String,
        outdated: Bool,
        pinned: Bool = false,
        autoUpdates: Bool = false,
        tap: String = "",
        desc: String? = nil,
        homepage: String? = nil,
        appBundleNames: [String] = [],
        appPaths: [String] = [],
        uninstallBundleIDs: [String] = []
    ) {
        self.id = "\(kind.rawValue):\(name)"
        self.name = name
        self.displayName = (displayName?.isEmpty == false) ? displayName! : name
        self.kind = kind
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion
        self.outdated = outdated
        self.pinned = pinned
        self.autoUpdates = autoUpdates
        self.tap = tap
        self.desc = desc
        self.homepage = homepage
        self.appBundleNames = appBundleNames
        self.appPaths = appPaths
        self.uninstallBundleIDs = uninstallBundleIDs
    }

    /// True when a desktop cask declares `.app` artifacts that are no longer on disk.
    var isAppMissing: Bool {
        kind == .cask && !appBundleNames.isEmpty && appPaths.isEmpty
    }
}

nonisolated enum BrewInstalledFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case cask
    case formula
    case missingApp

    var id: Self { self }

    var label: String {
        switch self {
        case .all: return String(localized: "All")
        case .cask: return "Cask"
        case .formula: return "Formula"
        case .missingApp: return String(localized: "Missing App")
        }
    }
}

nonisolated struct MiseToolItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let version: String
    let requestedVersion: String?
    let installPath: String?
    let sourceType: String?
    let sourcePath: String?
    let installed: Bool
    let active: Bool
    let broken: Bool
    let latestVersion: String?
    let bumpVersion: String?
    let isOutdated: Bool

    init(
        name: String,
        version: String,
        requestedVersion: String? = nil,
        installPath: String? = nil,
        sourceType: String? = nil,
        sourcePath: String? = nil,
        installed: Bool = true,
        active: Bool = true,
        broken: Bool = false,
        latestVersion: String? = nil,
        bumpVersion: String? = nil,
        isOutdated: Bool = false
    ) {
        self.id = "\(name)@\(version)#\(installPath ?? sourcePath ?? "default")"
        self.name = name
        self.version = version
        self.requestedVersion = requestedVersion
        self.installPath = installPath
        self.sourceType = sourceType
        self.sourcePath = sourcePath
        self.installed = installed
        self.active = active
        self.broken = broken
        self.latestVersion = latestVersion
        self.bumpVersion = bumpVersion
        self.isOutdated = isOutdated
    }

    var sourceDisplay: String {
        if let sourcePath, !sourcePath.isEmpty {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if sourcePath.hasPrefix(home) {
                return "~" + sourcePath.dropFirst(home.count)
            }
            return sourcePath
        }
        if let sourceType, !sourceType.isEmpty {
            return sourceType
        }
        return String(localized: "Global")
    }
}

nonisolated struct MasOutdatedItem: Identifiable, Equatable, Sendable {
    let id: String
    let appID: String
    let name: String
    let installedVersion: String
    let latestVersion: String

    init(appID: String, name: String, installedVersion: String, latestVersion: String) {
        self.id = "mas:\(appID)"
        self.appID = appID
        self.name = name
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion
    }
}

nonisolated enum AppUpgradeItemState: Equatable, Sendable {
    case queued
    case fetching
    case waitingAppQuit
    case installing(stage: String?)
    case failed(message: String, commandToCopy: String?)

    var isActive: Bool {
        switch self {
        case .queued, .fetching, .waitingAppQuit, .installing:
            return true
        case .failed:
            return false
        }
    }
}

nonisolated enum AppVersionComparator {
    static func normalizedCoreVersion(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text = String(text.dropFirst())
        }
        if let comma = text.firstIndex(of: ",") {
            text = String(text[..<comma])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        guard let leftParts = numericComponents(lhs),
              let rightParts = numericComponents(rhs) else {
            return .orderedSame
        }
        let maxCount = max(leftParts.count, rightParts.count)
        for idx in 0..<maxCount {
            let l = idx < leftParts.count ? leftParts[idx] : 0
            let r = idx < rightParts.count ? rightParts[idx] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    static func isDowngrade(localVersion: String, targetVersion: String) -> Bool {
        guard numericComponents(localVersion) != nil,
              numericComponents(targetVersion) != nil else {
            return false
        }
        return compare(localVersion, targetVersion) == .orderedDescending
    }

    private static func numericComponents(_ raw: String) -> [Int]? {
        let core = normalizedCoreVersion(raw)
        guard !core.isEmpty, core.lowercased() != "latest" else { return nil }
        let rawSegments = core.split(separator: ".", omittingEmptySubsequences: true)
        guard !rawSegments.isEmpty else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(rawSegments.count)
        for seg in rawSegments {
            let digits = seg.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, let value = Int(digits) else { return nil }
            nums.append(value)
        }
        return nums
    }
}

nonisolated enum AppUpdateSourceFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case brewCask
    case brewFormula
    case mise
    case mas

    var id: Self { self }

    var label: String {
        switch self {
        case .all: return String(localized: "All")
        case .brewCask: return String(localized: "Brew Cask")
        case .brewFormula: return String(localized: "Brew Formula")
        case .mise: return "mise"
        case .mas: return "App Store"
        }
    }
}

nonisolated enum UnifiedUpdateSource: Equatable, Hashable, Sendable {
    case brewCask(name: String)
    case brewFormula(name: String)
    case mise(name: String, useBump: Bool)
    case mas(appID: String, name: String)
}

nonisolated struct UnifiedUpdateItem: Identifiable, Equatable, Sendable {
    let id: String
    let source: UnifiedUpdateSource
    let title: String
    let identifier: String
    let currentVersion: String
    let latestVersion: String
    let detail: String?
    let badgeText: String
    let pinned: Bool
    let autoUpdates: Bool
    let appPath: String?
    let homepage: String?
}

nonisolated enum BrewMatchConfidence: Int, Comparable, Equatable, Sendable {
    case exactBundleID = 3
    case exactAppName = 2
    case nameMatch = 1
    case manual = 0

    static func < (lhs: BrewMatchConfidence, rhs: BrewMatchConfidence) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .exactBundleID: return String(localized: "Exact Match")
        case .exactAppName: return String(localized: "Bundle Name")
        case .nameMatch: return String(localized: "Name Match")
        case .manual: return String(localized: "Manual")
        }
    }
}

nonisolated struct BrewCaskCatalogEntry: Identifiable, Equatable, Hashable, Sendable {
    var id: String { token }
    let token: String
    let names: [String]
    let desc: String?
    let homepage: String?
    let version: String
    let autoUpdates: Bool
    let tap: String
    let appBundleNames: [String]
    let bundleIDs: [String]

    var primaryName: String {
        names.first ?? token
    }

    var isVariantToken: Bool {
        token.contains("@") || token.hasSuffix("-beta") || token.hasSuffix("-nightly") || token.hasSuffix("-dev")
    }
}

nonisolated struct BrewCaskMatch: Equatable, Hashable, Sendable {
    let entry: BrewCaskCatalogEntry
    let confidence: BrewMatchConfidence
}

nonisolated enum AppInstallOrigin: Equatable, Sendable {
    case brewCask(token: String, autoUpdates: Bool, version: String)
    case appStore
    case convertible(BrewCaskMatch)
    case unmatched

    var sortOrder: Int {
        switch self {
        case .convertible: return 0
        case .unmatched: return 1
        case .appStore: return 2
        case .brewCask: return 3
        }
    }
}

nonisolated struct DiscoveredLocalApp: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let bundleFilename: String
    let bundleID: String
    let version: String
    let buildVersion: String
    let path: String
    let sizeBytes: Int64
    let hasMASReceipt: Bool
    let origin: AppInstallOrigin

    var displayVersion: String {
        if !version.isEmpty { return version }
        if !buildVersion.isEmpty { return buildVersion }
        return "—"
    }
}

nonisolated enum AppMigrateFilter: String, CaseIterable, Identifiable, Sendable {
    case convertible
    case brewManaged
    case appStore
    case unmatched
    case all

    var id: Self { self }

    var label: String {
        switch self {
        case .convertible: return String(localized: "Convertible")
        case .brewManaged: return String(localized: "Brew Managed")
        case .appStore: return "App Store"
        case .unmatched: return String(localized: "Unmatched")
        case .all: return String(localized: "All Apps")
        }
    }
}

nonisolated struct PendingMigrationConfirmation: Identifiable, Equatable, Sendable {
    var id: String { "\(app.id)->\(match.entry.token)" }
    let app: DiscoveredLocalApp
    let match: BrewCaskMatch
    let isRunning: Bool
    let isDowngrade: Bool
}

nonisolated struct PendingRunningAppUpgradeConfirmation: Identifiable, Equatable, Sendable {
    let id = UUID()
    let items: [UnifiedUpdateItem]
    let runningItems: [UnifiedUpdateItem]
    let runningAppNames: [String]
}

nonisolated struct PendingBrewUninstallConfirmation: Identifiable, Equatable, Sendable {
    var id: String { package.id }
    let package: BrewInstalledPackage
    let reverseDependents: [String]
    let reverseDepsCheckFailed: Bool
}

nonisolated struct AppUpdateRunSummary: Identifiable, Equatable, Sendable {
    let id = UUID()
    let finishedAt: Date
    let title: String
    let succeededCount: Int
    let failedItems: [String]
    let wasCancelled: Bool
}

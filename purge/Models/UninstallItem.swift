import Foundation

/// Where a leftover lives, which groups the review list and picks the row icon.
/// `.bundle` is the `.app` itself; the rest are the support-file locations from
/// issue #45.
nonisolated enum UninstallCategory: String, CaseIterable, Identifiable, Hashable {
    case bundle
    case applicationSupport
    case caches
    case preferences
    case containers
    case groupContainers
    /// `~/Library/Application Scripts`, the scripts folder macOS makes for each
    /// sandboxed app and each app group (#352).
    case applicationScripts
    /// Cookies and site storage an app's web views keep: `~/Library/Cookies` and
    /// `~/Library/WebKit` (#352).
    case webData
    case savedState
    case logs
    case launchAgents
    case launchDaemons
    /// `/Library/PrivilegedHelperTools`, where a helper installed with
    /// `SMJobBless` keeps the program its launch daemon starts (#462).
    case helperTools
    /// A hidden folder an app keeps in the home folder, named by the catalog in
    /// `app-dot-folders.json` (#224). Only the Leftovers scan produces it.
    case homeFolderData
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bundle: return String(localized: "Application")
        case .applicationSupport: return String(localized: "Application Support")
        case .caches: return String(localized: "Caches")
        case .preferences: return String(localized: "Preferences")
        case .containers: return String(localized: "Containers")
        case .groupContainers: return String(localized: "Group Containers")
        case .applicationScripts: return String(localized: "Application Scripts")
        case .webData: return String(localized: "Website Data")
        case .savedState: return String(localized: "Saved State")
        case .logs: return String(localized: "Logs")
        case .launchAgents: return String(localized: "Launch Agents")
        case .launchDaemons: return String(localized: "Launch Daemons")
        case .helperTools: return String(localized: "Helper Tools")
        case .homeFolderData: return String(localized: "Home Folder Data")
        case .other: return String(localized: "Other")
        }
    }

    var symbolName: String {
        switch self {
        case .bundle: return "app.dashed"
        case .applicationSupport: return "folder"
        case .caches: return "internaldrive"
        case .preferences: return "slider.horizontal.3"
        case .containers: return "shippingbox"
        case .groupContainers: return "square.stack.3d.up"
        case .applicationScripts: return "applescript"
        case .webData: return "globe"
        case .savedState: return "clock.arrow.circlepath"
        case .logs: return "doc.text"
        case .launchAgents: return "bolt.badge.clock"
        case .launchDaemons: return "bolt.horizontal"
        case .helperTools: return "wrench.and.screwdriver"
        case .homeFolderData: return "house"
        case .other: return "doc"
        }
    }

    /// Ordering in the review list: the bundle first, then the heavy data
    /// locations, then the small config and startup entries.
    var sortOrder: Int {
        switch self {
        case .bundle: return 0
        case .applicationSupport: return 1
        case .homeFolderData: return 2
        case .containers: return 3
        case .groupContainers: return 4
        case .applicationScripts: return 5
        case .caches: return 6
        case .webData: return 7
        case .savedState: return 8
        case .logs: return 9
        case .preferences: return 10
        case .launchAgents: return 11
        case .launchDaemons: return 12
        case .helperTools: return 13
        case .other: return 14
        }
    }
}

/// Why a path was linked to the chosen app. This is shown on the row so the
/// user can see the strength of the link, and it drives the safety level:
/// bundle-id anchored matches are `.safe`, name-only matches are `.medium`.
nonisolated enum MatchReason: Hashable {
    /// The `.app` bundle the user picked.
    case appBundle
    /// Path is anchored to the app's bundle identifier, e.g.
    /// `Preferences/com.vendor.App.plist` or `Containers/com.vendor.App`.
    case bundleID
    /// Path is anchored to a group-container identifier that clearly contains the
    /// app's bundle-id stem.
    case groupID
    /// Folder or file name equals the app's display name, e.g.
    /// `Application Support/Rectangle`. Weaker, because vendors reuse names.
    case appName
    /// A human-named folder the installed-apps scan saw this app match by name
    /// while the app was installed, recorded in the owner ledger (#224). Only
    /// the Leftovers scan produces it, once the app is gone.
    case ownerLedger
    /// A human-named `Application Support` folder whose name is the last part of
    /// a bundle id found in Preferences or Caches, where no installed code owns
    /// that id: `Antigravity` and `com.google.antigravity.plist` (#224).
    case libraryCrossEvidence
    /// A hidden home folder the catalog in `app-dot-folders.json` names for an
    /// app that is no longer installed (#224).
    case dotFolderCatalog
    /// A launchd job paired with the app by what its plist says rather than
    /// its file name: the program it starts is inside the app's bundle (#462).
    case launchJob
    /// A launchd job that names the app in `AssociatedBundleIdentifiers` but
    /// starts a program outside it (#462). That key says where System
    /// Settings lists the job, not that only this app uses it, so the row is
    /// Check First and starts unticked.
    case launchJobListing
    /// A helper tool in `/Library/PrivilegedHelperTools`, named after the app
    /// or started by one of its startup items (#462). It runs as root and
    /// another app from the same developer can use it, so the row is Check
    /// First and starts unticked.
    case helperTool
    /// A launchd job whose program is no longer on this Mac, which no
    /// installed app claims (#462). Only the Leftovers scan produces it.
    case missingProgram
    /// A launchd job that names only apps that are no longer on this Mac in
    /// `AssociatedBundleIdentifiers`, which no installed app claims, and the
    /// helper tool such a daemon starts (#462). Only the Leftovers scan
    /// produces it.
    case ownerAppsGone

    /// Bundle-id and group-id anchoring are strong enough to preselect; a name
    /// match is offered but left for the user to confirm. Leftovers of removed
    /// apps are never preselected, whatever attributed them.
    var isHighConfidence: Bool {
        switch self {
        case .appBundle, .bundleID, .groupID, .launchJob: return true
        case .appName, .ownerLedger, .libraryCrossEvidence, .dotFolderCatalog, .launchJobListing, .helperTool,
             .missingProgram, .ownerAppsGone:
            return false
        }
    }

    /// Leftovers list one section per reason, strongest link first, so the
    /// reason is said once in the header instead of on every row.
    var leftoverSectionRank: Int {
        switch self {
        case .appBundle: return 0
        case .bundleID: return 1
        case .groupID: return 2
        case .ownerLedger: return 3
        case .dotFolderCatalog: return 4
        case .libraryCrossEvidence: return 5
        case .appName: return 6
        case .launchJob: return 7
        case .launchJobListing: return 8
        case .helperTool: return 9
        case .missingProgram: return 10
        case .ownerAppsGone: return 11
        }
    }

    var leftoverSectionTitle: String {
        switch self {
        case .appBundle: return String(localized: "Applications")
        case .bundleID: return String(localized: "Matched by bundle identifier")
        case .groupID: return String(localized: "Matched by app group")
        case .ownerLedger: return String(localized: "Seen in use while the app was installed")
        case .dotFolderCatalog: return String(localized: "Hidden folders the app is known to keep")
        case .libraryCrossEvidence: return String(localized: "Named like a Preferences or Caches identifier")
        case .appName: return String(localized: "Matched by name, check each one belongs to the app")
        case .launchJob: return String(localized: "Startup items that run the app")
        case .launchJobListing: return String(localized: "Startup items listed under the app, check each one")
        case .helperTool: return String(localized: "Helper tools that run as root, check each one")
        case .missingProgram: return String(localized: "Startup items whose program is gone")
        case .ownerAppsGone: return String(localized: "Startup items whose apps are gone")
        }
    }

    var rowNote: String {
        switch self {
        case .appBundle: return String(localized: "The application itself")
        case .bundleID: return String(localized: "Matched by bundle identifier")
        case .groupID: return String(localized: "Matched by app group")
        case .appName: return String(localized: "Matched by name, check this belongs to the app")
        case .ownerLedger: return String(localized: "Seen in use by this app while it was installed")
        case .libraryCrossEvidence: return String(localized: "Named like this app's Preferences or Caches identifier")
        case .dotFolderCatalog: return String(localized: "A hidden folder this app is known to keep")
        case .launchJob: return String(localized: "Starts a program inside this app")
        case .launchJobListing: return String(localized: "Listed under this app, but runs a program outside it")
        case .helperTool: return String(localized: "Runs as root for a startup item of this app")
        case .missingProgram: return String(localized: "Starts a program that is no longer on this Mac")
        case .ownerAppsGone: return String(localized: "Names only apps that are no longer on this Mac")
        }
    }
}

/// One removable path in the uninstall review list. Carries the same fields the
/// existing scan rows and deletion path expect, so `ScanResultRow` and the Trash
/// engine accept it with no special casing.
nonisolated struct UninstallItem: Identifiable, Hashable {
    /// The standardized path, worked out once in `init` because
    /// `standardizedFileURL` checks the disk and views read ids per row (#457).
    let id: String
    let path: URL
    var sizeBytes: Int64
    let category: UninstallCategory
    let safetyInfo: SafetyInfo
    let matchReason: MatchReason
    var isSelected: Bool
    /// The name of another still-installed app that also claims this path, set
    /// when the plan is built. Non-nil means the item is shared with an app the
    /// user is keeping, so it starts unticked and the deletion pass holds it back
    /// rather than stripping a file the surviving app still reads. `nil` for the
    /// common case of a path only this app owns.
    var keptForApp: String? = nil
    /// Last-modified date of the path, used to sort the leftovers list by age.
    /// The app-uninstaller flow does not sort by date, so it leaves this at the
    /// default.
    var lastModified: Date = .distantPast
    /// The bundle ids of the removed apps a leftover belonged to, the row's owner
    /// first, when the evidence names any (#224). The ledger can name more than
    /// one gone app for a folder. The confirm step checks that none of them is
    /// running or back on this Mac before anything moves. Empty for the
    /// uninstaller's own items, whose app is the one being removed, and for app
    /// groups.
    var ownerBundleIDs: [String] = []
    /// An Application Scripts folder that held files when it was scanned (#352).
    /// The user may have written them, so the row starts unticked and only a
    /// click on the row itself ticks it.
    var holdsAddedScripts = false
    /// Set when an app folder could not be read as the plan was built, so an app
    /// Purge can't see may use this. The deletion pass keeps it.
    var isUnchecked = false

    /// Shared with an app that is staying installed, so it must not be trashed.
    var isKeptForOtherApp: Bool { keptForApp != nil }
    /// The review sheet locks these off: the deletion pass holds them back, so a
    /// tick must not say otherwise.
    var isLockedInReview: Bool { isKeptForOtherApp || isUnchecked }

    /// Whether the per-app header checkbox in the review sheet ticks this row.
    /// A row kept for a surviving app is locked off. A catalog dot folder (#228)
    /// holds settings, extensions and history, so only a click on its own row
    /// ticks it; the header never sweeps it in. A scripts folder with files in
    /// it (#352) is the same. The header can still clear either, see
    /// `UninstallAppPlan.toggleAllFromHeader`.
    var isTickedByHeader: Bool {
        !isLockedInReview && category != .homeFolderData && !holdsAddedScripts
    }

    var formattedSize: String { formatBytes(sizeBytes) }

    init(
        path: URL,
        sizeBytes: Int64,
        category: UninstallCategory,
        safetyInfo: SafetyInfo,
        matchReason: MatchReason,
        isSelected: Bool,
        keptForApp: String? = nil,
        lastModified: Date = .distantPast,
        ownerBundleIDs: [String] = [],
        holdsAddedScripts: Bool = false
    ) {
        self.id = path.standardizedFileURL.path
        self.path = path
        self.sizeBytes = sizeBytes
        self.category = category
        self.safetyInfo = safetyInfo
        self.matchReason = matchReason
        self.isSelected = isSelected
        self.keptForApp = keptForApp
        self.lastModified = lastModified
        self.ownerBundleIDs = ownerBundleIDs
        self.holdsAddedScripts = holdsAddedScripts
    }
}

/// The views inside the App Uninstaller tab. `leftovers` and `commandLineTools`
/// only exist as switchable segments once a scan finds any (issues #26, #225). Lives here rather than
/// in the view so `PurgeStore` can own the current selection and the tab's
/// header can swap its action button to match.
nonisolated enum UninstallSection: String, CaseIterable, Identifiable {
    case installedApps
    case leftovers
    case commandLineTools

    var id: String { rawValue }

    var label: String {
        switch self {
        case .installedApps: return String(localized: "Installed Apps")
        case .leftovers: return String(localized: "Leftovers")
        case .commandLineTools: return String(localized: "Command-Line Tools")
        }
    }

    var symbolName: String {
        switch self {
        case .installedApps: return "square.grid.2x2"
        case .leftovers: return "clock.badge.xmark"
        case .commandLineTools: return "terminal"
        }
    }
}

/// An app the Uninstall an App intent opened the uninstaller on. The id is
/// `InstalledApp.id`; the name goes in the search box.
nonisolated struct UninstallerFocus: Equatable {
    let appID: String
    let name: String
}

/// The reviewed orphan-leftover removal awaiting confirmation (issue #26). Unlike
/// `UninstallPlan`, there is no app: every item is a leftover whose owner is gone,
/// so it is a flat list. Each item keeps its own `isSelected` so the review sheet
/// can tick and untick within it.
nonisolated struct OrphanCleanupPlan: Identifiable, Hashable {
    var items: [UninstallItem]

    /// Stable across reopenings of the same set, so `.sheet(item:)` presents one
    /// sheet per distinct selection.
    var id: String { items.map(\.id).sorted().joined(separator: "|") }

    var selectedItems: [UninstallItem] { items.filter(\.isSelected) }
    var totalSelectedItems: Int { selectedItems.count }
    var totalSelectedBytes: Int64 { selectedItems.reduce(Int64(0)) { $0 + $1.sizeBytes } }
}

/// The leftovers of an app that left the Applications folders outside Purge,
/// awaiting review (issue #65). The app is already gone, so there is no bundle
/// row: every item is a support file it left behind.
nonisolated struct RemovedAppLeftoverPlan: Identifiable, Hashable {
    let app: InstalledApp
    var items: [UninstallItem]
    /// The bundle's copy in the Trash, when there is one to take an icon from.
    var trashedBundleURL: URL?

    var id: String { app.id }

    var selectedItems: [UninstallItem] { items.filter(\.isSelected) }
    var totalSelectedItems: Int { selectedItems.count }
    var totalSelectedBytes: Int64 { selectedItems.reduce(Int64(0)) { $0 + $1.sizeBytes } }
}

/// One app in a multi-app removal: the app and its bundle-plus-leftover items,
/// each item carrying its own `isSelected` so the review sheet can tick and
/// untick within an app.
nonisolated struct UninstallAppPlan: Identifiable, Hashable {
    let app: InstalledApp
    var items: [UninstallItem]
    /// Whether Homebrew removes the bundle instead of Purge trashing it (#254).
    /// Starts on for an app Homebrew installed as a cask, and the sheet's toggle
    /// turns it off so the app moves to the Trash. Meaningless for any other app.
    var removesThroughHomebrew: Bool

    init(app: InstalledApp, items: [UninstallItem], removesThroughHomebrew: Bool? = nil) {
        self.app = app
        self.items = items
        self.removesThroughHomebrew = removesThroughHomebrew ?? (app.homebrewCask != nil)
    }

    var id: String { app.id }

    var selectedItems: [UninstallItem] { items.filter(\.isSelected) }
    var selectedBytes: Int64 { selectedItems.reduce(Int64(0)) { $0 + $1.sizeBytes } }

    var bundleItem: UninstallItem? { items.first { $0.category == .bundle } }

    /// Whether the app is quit before anything moves: only when it is running
    /// and its bundle is ticked. Leftovers alone never quit it (#176).
    var quitsAppFirst: Bool {
        app.isRunning && bundleItem?.isSelected == true
    }

    /// The cask Homebrew removes when this plan runs: the app's cask, with the
    /// toggle on and the bundle ticked. Nil means the bundle goes to the Trash,
    /// or stays.
    var homebrewCask: HomebrewCask? {
        guard removesThroughHomebrew, let cask = app.homebrewCask,
              bundleItem?.isSelected == true else { return nil }
        return cask
    }

    /// The bundle, when Homebrew deletes it permanently in this plan.
    var permanentlyDeletedItem: UninstallItem? {
        homebrewCask == nil ? nil : bundleItem
    }

    /// What the per-app header checkbox shows.
    enum HeaderSelection {
        case none
        case mixed
        case all
    }

    /// The header state, over the rows the header ticks (`isTickedByHeader`).
    /// A catalog dot folder is left out of the count, so a plan whose only
    /// unticked row is that folder reads as `.all`, and one click clears the
    /// list as it did before #228 instead of ticking the folder.
    var headerSelection: HeaderSelection {
        let counted = items.filter(\.isTickedByHeader)
        guard !counted.isEmpty else { return .none }
        let selected = counted.filter(\.isSelected).count
        if selected == 0 { return .none }
        if selected == counted.count { return .all }
        return .mixed
    }

    /// A click on the header checkbox. When every header row is ticked, it
    /// clears every row that is not locked, a ticked dot folder included, since
    /// clearing is the safer direction. Otherwise it ticks the header rows only,
    /// and a dot folder keeps whatever the user set on its own row.
    mutating func toggleAllFromHeader() {
        let allOn = headerSelection == .all
        for index in items.indices where !items[index].isLockedInReview {
            if allOn {
                items[index].isSelected = false
            } else if items[index].isTickedByHeader {
                items[index].isSelected = true
            }
        }
    }
}

/// The reviewed removal across every selected app. `id` is derived from the app
/// ids so `.sheet(item:)` presents one sheet per distinct selection.
nonisolated struct UninstallPlan: Identifiable, Hashable {
    let id: String
    var apps: [UninstallAppPlan]
    /// The vendor groups the plan's apps belong to (#155), and every app in
    /// them, so the sheet can warn as the user ticks and unticks bundles.
    var suiteGroups: [AppSuiteGroup] = []
    var suiteApps: [InstalledApp] = []
    /// The app folders Purge could not read when it built the plan. An app in one
    /// may use the leftovers, so they stay, and the sheet names the folders.
    var unreadableAppFolders: [URL] = []

    /// What the sheet warns about, from the bundles ticked right now: an
    /// unticked bundle stays on disk, so its app is not being removed.
    var partialSuites: [PartialSuite] {
        guard !suiteGroups.isEmpty else { return [] }
        let removing = Set(apps.filter { $0.bundleItem?.isSelected == true }.map(\.app.id))
        return AppSuiteGrouping.partialSuites(removingIDs: removing, groups: suiteGroups, apps: suiteApps)
    }

    var totalSelectedItems: Int { uniqueSelectedItems.count }
    var totalSelectedBytes: Int64 { uniqueSelectedItems.reduce(Int64(0)) { $0 + $1.sizeBytes } }

    /// The bundles Homebrew deletes permanently when this plan runs (#254).
    /// Everything else ticked moves to the Trash.
    var permanentlyDeletedItems: [UninstallItem] { apps.compactMap(\.permanentlyDeletedItem) }
    var trashedItemCount: Int { totalSelectedItems - permanentlyDeletedItems.count }

    /// The checked items across every app, with any path selected under more than
    /// one app counted once. Two installs that share a bundle id (Xcode and
    /// Xcode-beta) resolve to the same bundle-id-keyed leftovers, so a naive
    /// per-app sum would double the figure the sheet shows and the bytes trashed.
    private var uniqueSelectedItems: [UninstallItem] {
        var seen = Set<String>()
        var result: [UninstallItem] = []
        for app in apps {
            for item in app.selectedItems where seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }
}

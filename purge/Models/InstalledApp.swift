import Foundation

/// One application the uninstaller can act on. Built by `AppUninstallScanner`
/// from the app roots, never from `/System`, so a row here is always something
/// the user installed and is allowed to remove.
nonisolated struct InstalledApp: Identifiable, Hashable {
    /// The bundle path, which is always unique. Deliberately not the bundle id:
    /// two installs can share one (Xcode and Xcode-beta are both
    /// `com.apple.dt.Xcode`), and keying identity on that collapses them into a
    /// single grid cell. The bundle id is still the leftover match anchor below.
    /// Worked out once in `init`: `standardizedFileURL` checks the disk, and the
    /// Uninstaller reads every app's id several times per render (#457).
    let id: String

    /// Display name, e.g. "Rectangle".
    let name: String
    /// Location of the `.app` bundle, e.g. `/Applications/Rectangle.app`.
    let bundleURL: URL
    /// Reverse-DNS identifier, e.g. `com.knollsoft.Rectangle`. Absent on a few
    /// older or malformed bundles, which fall back to name-only matching.
    let bundleID: String?
    /// Size of the `.app` bundle on disk. Zero until the sizing pass resolves it.
    var bundleSizeBytes: Int64
    /// True when the app is running now, so the uninstall flow can offer to quit
    /// it before trashing the bundle.
    let isRunning: Bool
    /// When the user last opened the app, from Spotlight (`kMDItemLastUsedDate`).
    /// Nil when macOS has no record. That is not the same as the bundle's
    /// modification date, which moves on every update.
    var lastOpened: Date? = nil
    /// Set when Homebrew installed this app as a cask (#254), read from the
    /// Caskroom link that points at the bundle. The review sheet then offers to
    /// remove the app through Homebrew, which deletes it permanently.
    var homebrewCask: HomebrewCask? = nil
    /// The drive's name, such as "SSD", when the app is on a drive and not on the
    /// startup disk (#99). Read once by the scan, so no view asks the disk.
    var volumeName: String? = nil

    /// Whether `other` is this app and not another one at the same path: one that
    /// replaced it, or one on another drive mounted there (#99).
    func isSameInstall(as other: InstalledApp) -> Bool {
        id == other.id && bundleID == other.bundleID
    }

    /// The stem used for name-based leftover matching, e.g. "Rectangle". Kept
    /// separate from `name` so a future display tweak cannot loosen matching.
    var matchName: String { name }

    var formattedSize: String { formatBytes(bundleSizeBytes) }

    init(
        name: String,
        bundleURL: URL,
        bundleID: String?,
        bundleSizeBytes: Int64,
        isRunning: Bool,
        lastOpened: Date? = nil,
        homebrewCask: HomebrewCask? = nil,
        volumeName: String? = nil
    ) {
        self.id = bundleURL.standardizedFileURL.path
        self.name = name
        self.bundleURL = bundleURL
        self.bundleID = bundleID
        self.bundleSizeBytes = bundleSizeBytes
        self.isRunning = isRunning
        self.lastOpened = lastOpened
        self.homebrewCask = homebrewCask
        self.volumeName = volumeName
    }
}

/// An app Homebrew installed as a cask (#254). `token` is the Caskroom folder
/// name, which is also the name `brew uninstall --cask` takes.
nonisolated struct HomebrewCask: Hashable, Sendable {
    let token: String
    /// The Homebrew prefix whose Caskroom lists it: `/opt/homebrew` on Apple
    /// silicon, `/usr/local` on Intel.
    let prefix: URL

    var brewExecutable: URL { prefix.appendingPathComponent("bin/brew") }

    /// The command as people type it, for the review sheet. Spelled out here
    /// because the watch agent compiles this file without `PackageManager`;
    /// `HomebrewCaskCatalogTests` keeps it equal to the manager's prefix.
    var command: String { "brew uninstall --cask \(token)" }
}

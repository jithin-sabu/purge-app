import Foundation

/// Settings' switch for the scan that runs when Purge opens (#366). Missing means
/// on. With it off, the window and the menu bar icon start no scan at launch: each
/// category scans when its tab is opened, and the menu bar when its menu is.
nonisolated enum ScanOnOpenPreference {
    static let userDefaultsKey = "startup.scanOnOpen"

    static func isEnabled(userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.object(forKey: userDefaultsKey) as? Bool ?? true
    }
}

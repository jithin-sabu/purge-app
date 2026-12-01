import Foundation

/// Read-only summary of what Purge can clean, for the About window. Each row is
/// a title and one short line, so the list stays easy to scan.
/// Presentation only: no changes to deletion behavior.
enum SafetyAllowlistSummary {

    struct Category: Identifiable {
        let id: String
        let icon: String
        let title: String
        let description: String
    }

    static var allowedCategories: [Category] {
        [
            Category(
                id: "app-caches",
                icon: "app.badge",
                title: String(localized: "App caches"),
                description: String(localized: "Caches in ~/Library/Caches, app containers, and Application Support")
            ),
            Category(
                id: "browser-caches",
                icon: "globe",
                title: String(localized: "Browser caches"),
                description: String(localized: "Safari, Firefox, and each Chrome, Edge, Brave, Arc, or Vivaldi profile")
            ),
            Category(
                id: "dev-caches",
                icon: "hammer",
                title: String(localized: "Developer caches"),
                description: String(localized: "Package caches, Xcode data, node_modules, and build folders")
            ),
            Category(
                id: "system-junk",
                icon: "doc.text",
                title: String(localized: "Logs and update leftovers"),
                description: String(localized: "App logs, crash reports, and files a finished macOS update left behind")
            ),
            // These skip the Trash, so the row says so (#136).
            Category(
                id: "deleted-permanently",
                icon: "trash.slash",
                title: String(localized: "Permanent deletion"),
                description: String(localized: "Time Machine snapshots, Apple Intelligence models, simulators, and Xcode components")
            ),
            // Removed only after the user picks and confirms them, through their
            // own gates in FileDeleter.deleteUserSelectedFiles and the package
            // manager runner. Never part of Clean Safe Items or scheduled cleans.
            // A package manager's uninstall, Homebrew casks included, skips the
            // Trash, so the line says so.
            Category(
                id: "user-picked",
                icon: "hand.tap",
                title: String(localized: "Files and apps you pick"),
                description: String(localized: "Large files, apps, and command-line tools. Package manager removals are permanent")
            )
        ]
    }

    /// What cleaning never takes, then what it doesn't speak for: Large Files and
    /// the uninstaller have their own gate and remove whatever the user confirms,
    /// apps that need an admin password included (#191).
    static var boundaryLine: String {
        var parts = neverCleanedFolderLabels

        let protectedContainerCount =
            DeletionSafetyPolicy.protectedContainerBundleIDs.count
            + DeletionSafetyPolicy.protectedSystemCacheFolderNames.count
            + DeletionSafetyPolicy.protectedLogFolderNames.count
        if protectedContainerCount > 0 {
            parts.append(String(localized: "protected containers"))
        }

        if !DeletionSafetyPolicy.systemCacheDeletionPrefixes.isEmpty {
            // Leftover macOS update files are the one exception, moved by the helper
            // only after the user turns secure removal on (#127).
            parts.append(String(localized: "system folders that need an admin password, except leftover macOS update files"))
        }

        let userPicked = String(localized: "What you pick yourself can include your own files and apps that need an admin password.")
        guard !parts.isEmpty else { return userPicked }
        let list = ListFormatter.localizedString(byJoining: parts)
        return String(localized: "Cleaning never touches \(list).") + " " + userPicked
    }

    /// Folders `evaluate` refuses along with everything inside them. Documents,
    /// Desktop, Downloads and Application Support are refused as folders only,
    /// because the caches and build folders inside them are cleaned, so they are
    /// never named here. Nor is a never-delete folder with an allowlisted path
    /// inside it: the allowlist is checked first, so `~/Movies/CacheClip` is
    /// cleaned although `~/Movies` is protected.
    static var neverCleanedFolderLabels: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let allowlisted = DeletionSafetyPolicy.whitelistedAbsolutePrefixes(home: home)

        func label(for path: String) -> String? {
            guard PathContainment.isInside(path, home) else { return nil }
            switch String(path.dropFirst(home.count + 1)) {
            case "Library/Keychains": return String(localized: "keychains")
            case "Library/Preferences": return String(localized: "preferences")
            // Only the mailboxes. Mail's attachment copies in its container are
            // allowlisted.
            case "Library/Mail": return String(localized: "Mail mailboxes")
            case "Pictures": return String(localized: "pictures")
            case "Music": return String(localized: "music")
            case "Movies": return String(localized: "movies")
            default: return nil
            }
        }

        var seen = Set<String>()
        return DeletionSafetyPolicy.neverDeletePrefixes(home: home).compactMap { path in
            guard !allowlisted.contains(where: { PathContainment.isSameOrInside($0, path) }) else { return nil }
            guard let label = label(for: path), seen.insert(label).inserted else { return nil }
            return label
        }
    }
}

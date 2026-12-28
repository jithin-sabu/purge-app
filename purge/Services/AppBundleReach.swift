import Foundation

/// Where the App Uninstaller looks for apps inside each app folder
/// (`AppFolders`): at any depth, but never inside another app or package,
/// never through a symlink, and never through a hidden folder.
///
/// Vendors nest their apps, like
/// `/Applications/Autodesk/AutoCAD 2026/AutoCAD 2026.app` (#143), and people
/// sort their own apps into folders. Every app found is listed, including a
/// suite's background parts, so the checks that hold back a leftover another
/// installed app still uses can see them all. The list folds a vendor's apps
/// that share a folder into one entry for display only (`AppSuiteGrouping`,
/// #155); every bundle stays in the list those checks read.
///
/// The picker, the delete gate, the Finder service check, the removal watcher,
/// the orphan index, and the root helper all read this one rule, so an app the
/// picker lists can always be trashed and is always watched, and nothing it
/// does not list passes the gate. The watch agent and the root helper compile
/// this file too, so it uses Foundation only.
nonisolated enum AppBundleReach {
    /// A guard against a runaway walk, not a product limit: no real app sits
    /// anywhere near this many folders down.
    static let maxFolderDepth = 32

    /// Folder extensions that mark a bundle or package. Paths are refused by
    /// name with these even when nothing is on disk to ask, as in a removal
    /// record or the tests. On disk, `isPackage` catches every other package
    /// type too.
    static let bundleFolderExtensions: Set<String> = [
        "app", "appex", "bundle", "framework", "plugin", "xpc", "kext", "pkg", "mpkg",
        "prefpane", "saver", "qlgenerator", "mdimporter", "component", "wdgt", "systemextension"
    ]

    /// True when a path component names a bundle or package folder.
    static func isBundleFolderName(_ name: some StringProtocol) -> Bool {
        bundleFolderExtensions.contains((String(name) as NSString).pathExtension.lowercased())
    }

    /// How many folders sit between an app root and the `.app` at `path`: 0
    /// directly in a root, 1 for `/Applications/Utilities/X.app`, and so on.
    /// Nil when the path is not an `.app` or is outside every root, and nil when
    /// a folder on the way is a bundle or package, a symlink, or hidden: those
    /// are the folders the walk never enters, so the gate refuses exactly what
    /// the picker never lists. `skipsFolder` is the same extra rule the walk
    /// was given, if any (`AppFolders.walkSkips` for drives and added folders).
    static func folderDepth(
        ofAppAtPath path: String,
        roots: [String],
        skipsFolder: ((URL) -> Bool)? = nil
    ) -> Int? {
        guard (path as NSString).pathExtension == "app" else { return nil }
        for root in roots {
            guard path.hasPrefix(root + "/") else { continue }
            let folders = path.dropFirst(root.count + 1).split(separator: "/").dropLast()
            guard folders.count <= maxFolderDepth else { return nil }
            var folderPath = root
            for folder in folders {
                guard !folder.hasPrefix("."), !isBundleFolderName(folder) else { return nil }
                folderPath += "/" + folder
                let values = try? URL(fileURLWithPath: folderPath)
                    .resourceValues(forKeys: [.isPackageKey, .isSymbolicLinkKey, .isHiddenKey])
                if values?.isPackage == true || values?.isSymbolicLink == true || values?.isHidden == true {
                    return nil
                }
                if let skipsFolder, skipsFolder(URL(fileURLWithPath: folderPath, isDirectory: true)) { return nil }
            }
            return folders.count
        }
        return nil
    }

    /// Every `.app` bundle in `root`, at any depth up to `maxFolderDepth`. Never
    /// looks inside a bundle or package and never follows a symlink, so an
    /// app's own internals are never listed.
    ///
    /// Returns nil when `root` cannot be listed, including when it is absent, so
    /// each caller decides what a missing or unreadable root means. A subfolder
    /// that cannot be listed is skipped: it only hides the apps inside it, and
    /// so is one `skipsFolder` names. `onUnreadableFolder` is given each of the
    /// first kind, for a caller that must know when an app may be missing.
    static func appBundleURLs(
        in root: URL,
        skipsFolder: ((URL) -> Bool)? = nil,
        onUnreadableFolder: ((URL) -> Void)? = nil
    ) -> [URL]? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var result: [URL] = []
        func walk(_ entries: [URL], depth: Int) {
            for entry in entries {
                if entry.pathExtension == "app" {
                    result.append(entry)
                    continue
                }
                guard depth < maxFolderDepth, !isBundleFolderName(entry.lastPathComponent) else { continue }
                // `isDirectory` is false for a symlink, so a link to a folder is
                // never followed.
                let values = try? entry.resourceValues(forKeys: Set(keys))
                guard values?.isDirectory == true,
                      values?.isPackage != true,
                      values?.isSymbolicLink != true else { continue }
                if let skipsFolder, skipsFolder(entry) { continue }
                guard let children = try? fm.contentsOfDirectory(
                    at: entry,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles]
                ) else {
                    // One that has gone since its parent was listed hides nothing.
                    if fm.fileExists(atPath: entry.path) { onUnreadableFolder?(entry) }
                    continue
                }
                walk(children, depth: depth + 1)
            }
        }
        walk(entries, depth: 0)
        return result
    }

    /// Reads `Info.plist` directly rather than through `Bundle(url:)`, which
    /// caches per path for the life of the process.
    static func readInfoPlist(at bundleURL: URL) -> [String: Any] {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        return NSDictionary(contentsOf: plistURL) as? [String: Any] ?? [:]
    }

    /// The bundle's `CFBundleIdentifier`, or nil when it has none. Reads the three
    /// layouts `Bundle(url:)` reads: a Mac app's `Contents/Info.plist`, an iPhone
    /// or iPad app wrapped for the Mac (`WrappedBundle/Info.plist`), and a flat
    /// bundle's `Info.plist`. A wrapped app with no id would stop claiming the
    /// container it shares with a Mac app of the same id (#185).
    static func bundleID(at bundleURL: URL) -> String? {
        for relative in infoPlistPaths {
            let info = NSDictionary(contentsOf: bundleURL.appendingPathComponent(relative)) as? [String: Any] ?? [:]
            if let id = bundleID(in: info) { return id }
        }
        return nil
    }

    private static let infoPlistPaths = ["Contents/Info.plist", "WrappedBundle/Info.plist", "Info.plist"]

    /// Whether the bundle has an Info.plist, or a folder on the way to one, that
    /// Purge may not read. `bundleID(at:)` is nil then too, but the app has an id.
    static func isInfoUnreadable(at bundleURL: URL) -> Bool {
        infoPlistPaths.contains { isReadDenied(at: bundleURL.appendingPathComponent($0)) }
    }

    /// Whether macOS refuses to open the file or folder at `url`, or to reach it.
    /// Something that is not there is not refused.
    static func isReadDenied(at url: URL) -> Bool {
        let file = open(url.path, O_RDONLY | O_NONBLOCK)
        guard file < 0 else {
            close(file)
            return false
        }
        return errno == EACCES || errno == EPERM
    }

    static func bundleID(in info: [String: Any]) -> String? {
        (info["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

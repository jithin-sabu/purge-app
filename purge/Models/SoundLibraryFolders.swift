import Foundation

/// The sound libraries Logic Pro and GarageBand download into `/Library`,
/// outside the home folder (#476). The two apps share them, and Logic keeps its
/// own record of which packs are installed, which a folder deleted from outside
/// the app would leave wrong. So Purge only measures them, on the Everything
/// else page, and never offers them: the uninstaller's gate and the root
/// helper refuse them too, where uninstalling GarageBand would otherwise match
/// its folder by name.
nonisolated enum SoundLibraryFolders {
    /// Each folder's full path. The list lives with the root helper's
    /// constants, which it compiles alone, so both gates refuse the same paths.
    static let paths = PurgeHelperConstants.soundLibraryPaths

    /// Each folder, relative to `/Library`.
    static let relativePaths = paths.map { String($0.dropFirst("/Library/".count)) }

    /// Whether `path` is one of the folders or anything inside one. Compared
    /// without case, as the startup disk compares names.
    static func holds(_ path: String) -> Bool {
        PurgeHelperConstants.isSoundLibraryPath(path)
    }

    /// The name a folder's row shows, or nil for any other path. On disk two
    /// are called `Apple` and `Logic`, and the third would read as a second
    /// GarageBand row beside the projects folder. Only the folders in
    /// `/Library` itself: a `GarageBand` folder in the home folder's Library
    /// keeps its own name.
    static func name(forPath path: String) -> String? {
        switch path {
        case "/Library/Audio/Apple Loops/Apple": return String(localized: "Apple Loops")
        case "/Library/Application Support/Logic": return String(localized: "Logic Pro Sounds")
        case "/Library/Application Support/GarageBand": return String(localized: "GarageBand Sounds")
        default: return nil
        }
    }
}

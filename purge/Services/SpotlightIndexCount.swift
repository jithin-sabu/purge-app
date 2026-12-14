import AppKit
import Foundation

/// How much of each Dev Projects folder Spotlight has indexed (#560).
///
/// Purge can't keep a folder out of Spotlight itself: the Search Privacy list
/// is a file only root can write, and macOS gives apps no way to edit it. So
/// Settings shows the count for each project folder and opens Spotlight's
/// settings with the folder shown in Finder, for the user to drag in.
nonisolated enum SpotlightIndexCount {
    /// A project folder Settings lists.
    struct Folder: Equatable, Sendable, Identifiable {
        var id: String { path }
        let path: String
        let isAdded: Bool
        var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
        var name: String { (path as NSString).lastPathComponent }
    }

    /// Dev Projects' own roots that are on disk, then the folders the user
    /// added that are walked now. Home itself is left out, and so are
    /// Documents, Desktop and Downloads: they hold the user's own files, which
    /// Spotlight should keep finding. A folder that is another one by identity
    /// (`~/developer` beside `~/Developer`, or a link to it) is listed once.
    static func projectFolders(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        added: [ScanFolders.Entry]
    ) -> [Folder] {
        let personal: Set<String> = ["Documents", "Desktop", "Downloads"]
        let homePath = home.standardizedFileURL.path
        var seen = Set<FileIdentity>()
        var folders: [Folder] = []
        for root in DevScanner.projectSearchRoots(home: home) {
            let path = root.standardizedFileURL.path
            guard path != homePath, !personal.contains(root.lastPathComponent) else { continue }
            guard let identity = FileIdentity(path: path), isFolder(path), seen.insert(identity).inserted else { continue }
            folders.append(Folder(path: path, isAdded: false))
        }
        for entry in added where entry.isAvailable {
            guard let identity = FileIdentity(path: entry.path), seen.insert(identity).inserted else { continue }
            folders.append(Folder(path: entry.path, isAdded: true))
        }
        return folders
    }

    /// The query `mdfind` counts with: every file and folder Spotlight has an
    /// entry for.
    static let query = "kMDItemContentTypeTree == \"public.item\""

    /// How many items Spotlight has indexed under `folder`. Nil when `mdfind`
    /// didn't answer.
    static func count(in folder: URL) async -> Int? {
        let output = await ProcessRunner.runAsync(
            executablePath: "/usr/bin/mdfind",
            arguments: ["-count", "-onlyin", folder.path, query],
            timeout: 20
        )
        guard let output, output.succeeded else { return nil }
        return parseCount(output.stdoutText)
    }

    /// `mdfind -count` prints one number.
    static func parseCount(_ text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Spotlight's pane in System Settings, then the older name for it.
    static let settingsURLs = [
        "x-apple.systempreferences:com.apple.Spotlight-Settings.extension",
        "x-apple.systempreferences:com.apple.preference.spotlight",
    ]

    /// Shows `folder` in Finder and opens Spotlight's settings, where Search
    /// Privacy takes a folder dragged in.
    @MainActor
    static func openSearchPrivacy(showing folder: URL) {
        FinderReveal.show(folder)
        for string in settingsURLs {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    private static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

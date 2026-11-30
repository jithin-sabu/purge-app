import Foundation

/// The last finished Everything else walk, as `last-scan.json` keeps it, so the
/// page can show it the moment it opens while a new walk runs behind it.
///
/// Read only, like the walk: these are sizes for a map, and nothing here is ever
/// offered for cleaning. A folder in a protected place (by name or through a
/// link, `LastScanSnapshot.isWritable`) keeps its bytes but loses its name: it
/// is saved inside its root's `unlistedBytes`, so the file never names anything
/// in Documents, Mail or another app's container. The protected folders
/// themselves (`~/Library/Safari`, `~/Documents`) keep their names, which are
/// the same on every Mac, so the breakdown can still claim what other tabs
/// found inside them. A root in a protected place, such as a Steam library in
/// Documents, is left out with everything in it (`applyPrivacy`).
nonisolated struct SavedEverythingElse: Codable, Equatable, Sendable {
    struct Root: Codable, Equatable, Sendable {
        var group: EverythingElseGroup
        var path: String
        var kind: Kind
        /// The names a `childrenExcept` root leaves to other roots.
        var exceptNames: [String]?
        var isLockedWithoutAccess: Bool

        enum Kind: String, Codable, Sendable {
            case children
            case whole
            case hiddenChildren
            case childrenExcept
        }
    }

    struct Folder: Codable, Equatable, Sendable {
        var path: String
        var bytes: Int64
    }

    struct Game: Codable, Equatable, Sendable {
        var appID: String
        var name: String
        var installPath: String
    }

    struct MeasuredRoot: Codable, Equatable, Sendable {
        var root: Root
        var folders: [Folder]
        var looseFileBytes: Int64
        var unlistedBytes: Int64
    }

    var completedAt: Date
    /// Whether the walk had Full Disk Access. A launch with other access walks
    /// again rather than show what it may not read, or a map missing groups
    /// it now can.
    var hadFullAccess: Bool
    var plannedRoots: [Root]
    var measuredRoots: [MeasuredRoot]
    var lockedRoots: [Root]
    var skippedRoots: [Root]
    var macOSBytes: Int64?
    /// What the folder hints read: Steam's games and the command-line tool
    /// folders. Optional, so a file written without them still reads.
    var steamGames: [Game]?
    var commandLineTools: [String: String]?

    /// Nil for a walk that did not finish.
    init?(_ measurement: EverythingElseMeasurement) {
        guard measurement.isComplete, let completedAt = measurement.completedAt else { return nil }
        self.completedAt = completedAt
        hadFullAccess = measurement.access == .full
        plannedRoots = measurement.plannedRoots.map(Root.init)
        measuredRoots = measurement.measuredRoots.map { measured in
            MeasuredRoot(
                root: Root(measured.root),
                folders: measured.folders.map { Folder(path: $0.path, bytes: $0.bytes) },
                looseFileBytes: measured.looseFileBytes,
                unlistedBytes: measured.unlistedBytes
            )
        }
        lockedRoots = measurement.lockedRoots.map(Root.init)
        skippedRoots = measurement.skippedRoots.map(Root.init)
        macOSBytes = measurement.macOSBytes
        steamGames = measurement.steamGames.values
            .sorted { $0.installPath < $1.installPath }
            .map { Game(appID: $0.appID, name: $0.name, installPath: $0.installPath) }
        commandLineTools = measurement.commandLineTools
    }

    /// The walk as the page shows it, marked as saved so the page still walks
    /// again when it opens.
    var measurement: EverythingElseMeasurement {
        var measurement = EverythingElseMeasurement(access: hadFullAccess ? .full : .limited)
        measurement.plannedRoots = plannedRoots.map(\.measureRoot)
        measurement.measuredRoots = measuredRoots.map { measured in
            EverythingElseMeasuredRoot(
                root: measured.root.measureRoot,
                folders: measured.folders.map { OverviewSizedItem(path: $0.path, bytes: $0.bytes) },
                looseFileBytes: measured.looseFileBytes,
                unlistedBytes: measured.unlistedBytes
            )
        }
        measurement.lockedRoots = lockedRoots.map(\.measureRoot)
        measurement.skippedRoots = skippedRoots.map(\.measureRoot)
        measurement.macOSBytes = macOSBytes
        for game in steamGames ?? [] {
            measurement.steamGames[game.installPath] = SteamGame(appID: game.appID, name: game.name, installPath: game.installPath)
        }
        measurement.commandLineTools = commandLineTools ?? [:]
        measurement.isComplete = true
        measurement.completedAt = completedAt
        measurement.isSaved = true
        return measurement
    }

    /// Whether the file may name `url`: it is outside every protected place,
    /// or it is one of the protected folders themselves, a real folder and not
    /// a link. Reads the disk: call it off the main thread.
    static func mayName(_ url: URL, home: URL) -> Bool {
        LastScanSnapshot.isWritable(url, home: home) || isProtectedFolderItself(url, home: home)
    }

    private static func isProtectedFolderItself(_ url: URL, home: URL) -> Bool {
        let homePath = home.standardizedFileURL.path
        let path = OverviewSizedItem.normalized(url.standardizedFileURL.path)
        guard ProtectedLocations.homeRelativeRoots.contains(where: { OverviewSizedItem.normalized(homePath + "/" + $0) == path }) else {
            return false
        }
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// What the file may hold: a root it may not name goes, with everything in
    /// it, and a folder it may not name keeps only its bytes. Hints for unnamed
    /// folders go too. Reads the disk: call it off the main thread.
    mutating func applyPrivacy(home: URL) {
        let roots = Set((plannedRoots + measuredRoots.map(\.root) + lockedRoots + skippedRoots).map(\.path))
        let refused = Set(roots.filter { !Self.mayName(URL(fileURLWithPath: $0, isDirectory: true), home: home) })
        if !refused.isEmpty {
            plannedRoots.removeAll { refused.contains($0.path) }
            measuredRoots.removeAll { refused.contains($0.root.path) }
            lockedRoots.removeAll { refused.contains($0.path) }
            skippedRoots.removeAll { refused.contains($0.path) }
        }
        unnameFolders { !Self.mayName($0, home: home) }
    }

    /// Moves every folder `isUnnamed` matches into its root's unnamed bytes:
    /// its size stays in the map, its name leaves the file. A hint for a folder
    /// whose name leaves goes with it.
    mutating func unnameFolders(where isUnnamed: (URL) -> Bool) {
        measuredRoots = measuredRoots.map { measured in
            var measured = measured
            var kept: [Folder] = []
            for folder in measured.folders {
                if isUnnamed(URL(fileURLWithPath: folder.path, isDirectory: true)) {
                    measured.unlistedBytes += folder.bytes
                } else {
                    kept.append(folder)
                }
            }
            measured.folders = kept
            return measured
        }
        dropHints(where: isUnnamed)
    }

    /// Takes out every folder `isRemoved` matches, bytes and all: a folder a
    /// clean moved to the Trash, or one the user excluded, is no longer here.
    mutating func dropFolders(where isRemoved: (URL) -> Bool) {
        measuredRoots = measuredRoots.map { measured in
            var measured = measured
            measured.folders.removeAll { isRemoved(URL(fileURLWithPath: $0.path, isDirectory: true)) }
            return measured
        }
        dropHints(where: isRemoved)
    }

    private mutating func dropHints(where isGone: (URL) -> Bool) {
        steamGames?.removeAll { isGone(URL(fileURLWithPath: $0.installPath, isDirectory: true)) }
        commandLineTools = commandLineTools?.filter { !isGone(URL(fileURLWithPath: $0.key, isDirectory: true)) }
    }
}

private extension SavedEverythingElse.Root {
    init(_ root: EverythingElseMeasureRoot) {
        group = root.group
        path = root.url.path
        isLockedWithoutAccess = root.isLockedWithoutAccess
        switch root.kind {
        case .children:
            kind = .children
        case .whole:
            kind = .whole
        case .hiddenChildren:
            kind = .hiddenChildren
        case .childrenExcept(let names):
            kind = .childrenExcept
            exceptNames = names.sorted()
        }
    }

    var measureRoot: EverythingElseMeasureRoot {
        let measureKind: EverythingElseMeasureRoot.Kind
        switch kind {
        case .children: measureKind = .children
        case .whole: measureKind = .whole
        case .hiddenChildren: measureKind = .hiddenChildren
        case .childrenExcept: measureKind = .childrenExcept(Set(exceptNames ?? []))
        }
        return EverythingElseMeasureRoot(
            group: group,
            url: URL(fileURLWithPath: path, isDirectory: true),
            kind: measureKind,
            isLockedWithoutAccess: isLockedWithoutAccess
        )
    }
}

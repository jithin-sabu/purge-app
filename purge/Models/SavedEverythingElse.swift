import Foundation

/// The last finished Everything else walk, as `last-scan.json` keeps it, so the
/// page can show it the moment it opens while a new walk runs behind it.
///
/// Read only, like the walk: these are sizes for a map, and nothing here is ever
/// offered for cleaning. A folder in a protected place (by name or through a
/// link, `LastScanSnapshot.isWritable`) keeps its bytes but loses its name: it
/// is saved inside its root's `unlistedBytes`, so the file never names anything
/// in Documents, Mail or another app's container. The roots themselves are the
/// fixed folders `EverythingElseRootPlan` walks.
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
        measurement.isComplete = true
        measurement.completedAt = completedAt
        measurement.isSaved = true
        return measurement
    }

    /// Moves every folder `isUnnamed` matches into its root's unnamed bytes:
    /// its size stays in the map, its name leaves the file.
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

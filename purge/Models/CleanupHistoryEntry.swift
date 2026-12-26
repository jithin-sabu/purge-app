import Foundation

nonisolated enum CleanupTrigger: String, Codable, Hashable {
    case manual
    case scheduled
}

struct CleanupHistoryDeletedItemDTO: Codable, Hashable, Identifiable {
    var id: String { path }

    let path: String
    /// Bytes recorded before deletion.
    let sizeBytes: Int64
    /// `false` for an item deleted permanently instead of moved to the Trash, as
    /// simulators and runtimes are through `simctl`. Absent before #170.
    let movedToTrash: Bool?
    /// Where Move to… put the file's copy (#434). Its name differs from the
    /// original's when the folder already had one. Nil for every other item.
    let copyPath: String?
    /// True when it went to the Trash first and the user then deleted it from the
    /// finished screen (#368). `movedToTrash` is false for it. Nil otherwise.
    let deletedFromTrash: Bool?
    /// The part of `sizeBytes` a retry moved to the Trash, not the clean. The
    /// yearly ledger has that retry on a line of its own. Nil otherwise.
    let retriedBytes: Int64?

    init(
        path: String, sizeBytes: Int64, movedToTrash: Bool? = nil, copyPath: String? = nil,
        deletedFromTrash: Bool? = nil, retriedBytes: Int64? = nil
    ) {
        self.path = path
        self.sizeBytes = sizeBytes
        self.movedToTrash = movedToTrash
        self.copyPath = copyPath
        self.deletedFromTrash = deletedFromTrash
        self.retriedBytes = retriedBytes
    }

    /// Entries written before #170 don't say, so a path the engine only ever deletes
    /// permanently counts as deleted: a simulator device folder, or anything under
    /// the system's `/Library/Developer/CoreSimulator`, where only runtimes live and
    /// nothing is offered for the Trash.
    var wentToTrash: Bool {
        if let movedToTrash { return movedToTrash }
        if path.hasPrefix("/Library/Developer/CoreSimulator/") { return false }
        return !FileDeleter.removesDirectly(URL(fileURLWithPath: path), simulatorRuntimePaths: [])
    }
}

struct CleanupHistorySkippedItemDTO: Codable, Hashable, Identifiable {
    var id: String { path }

    let path: String
    let reason: String
    let isUserVisible: Bool
    /// A Move to… copy left on the drive although the original stayed
    /// (#434). Nil for every other item, and on entries written before.
    var copyPath: String? = nil
}

/// An item the clean tried and could not remove (#303). A record of that clean:
/// a later Retry is not written to History, so the item may be gone since. Only
/// one whose retried copy was then deleted from the Trash is taken off (#368).
struct CleanupHistoryFailedItemDTO: Codable, Hashable, Identifiable {
    var id: String { path }

    let path: String
    /// Bytes recorded before the attempt.
    let sizeBytes: Int64
    /// A `CleanFailureReason` raw value.
    let reason: String

    init(path: String, sizeBytes: Int64, reason: CleanFailureReason) {
        self.path = path
        self.sizeBytes = sizeBytes
        self.reason = reason.rawValue
    }

    /// A reason a newer version saved reads as unknown.
    var failureReason: CleanFailureReason {
        CleanFailureReason(rawValue: reason) ?? .unknown
    }
}

/// What a history entry removed, when it was not an ordinary clean. Absent on
/// every entry written before this existed, and on ordinary cleans since.
nonisolated enum CleanupHistoryKind: String, Codable, Hashable {
    /// The Apple Intelligence models, released through Apple's asset service.
    /// `deletedItems` holds one item per set with Apple's figure for it;
    /// `bytesReclaimedOnVolume` is what the volume gave back (#133).
    case appleIntelligenceModels
    /// Downloads of iCloud files removed from this Mac (#106). Nothing went to
    /// the Trash and every file is still in iCloud. `deletedItems` holds each
    /// file with the space it freed here, measured.
    case iCloudDownloadsRemoved
    /// Files Move to… copied to a folder on another drive (#434). Each copy was
    /// checked, then its original went to the Trash. `deletedItems` holds the
    /// originals, `destination` the folder, and `skippedItems` any file whose
    /// copy is on the drive although its original stayed.
    case movedToAnotherDrive
}

/// One persisted cleanup session (manual or scheduled).
struct CleanupHistoryEntry: Codable, Identifiable, Hashable {
    var id: UUID
    let date: Date
    let trigger: CleanupTrigger
    let kind: CleanupHistoryKind?
    /// Sum of the sizes of items moved to the trash. Pending, not reclaimed.
    let bytesMovedToTrash: Int64
    /// Measured volume delta, present only when it was actually measured and cleared
    /// measurement noise. `nil` means unmeasured and must render as unknown: never
    /// substitute `bytesMovedToTrash` here.
    let bytesReclaimedOnVolume: Int64?
    let deletedItems: [CleanupHistoryDeletedItemDTO]
    let skippedItems: [CleanupHistorySkippedItemDTO]
    /// Empty on entries written before #303, which did not keep them.
    let failedItems: [CleanupHistoryFailedItemDTO]
    /// The folder a Move to… copied into (#434). Nil for every other entry.
    let destination: String?
    /// Something was deleted permanently, the disk gave back less than half, and a
    /// Time Machine snapshot from before was still there (#608). Nil otherwise, and
    /// on every entry from before this was checked.
    var snapshotsHeldSpace: Bool?

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        trigger: CleanupTrigger,
        bytesMovedToTrash: Int64,
        bytesReclaimedOnVolume: Int64? = nil,
        deletedItems: [CleanupHistoryDeletedItemDTO],
        skippedItems: [CleanupHistorySkippedItemDTO] = [],
        failedItems: [CleanupHistoryFailedItemDTO] = [],
        kind: CleanupHistoryKind? = nil,
        destination: String? = nil,
        snapshotsHeldSpace: Bool? = nil
    ) {
        self.id = id
        self.date = date
        self.trigger = trigger
        self.kind = kind
        self.bytesMovedToTrash = bytesMovedToTrash
        self.bytesReclaimedOnVolume = bytesReclaimedOnVolume
        self.deletedItems = deletedItems
        self.skippedItems = skippedItems
        self.failedItems = failedItems
        self.destination = destination
        self.snapshotsHeldSpace = snapshotsHeldSpace
    }

    /// The same entry after the finished screen deleted items from the Trash
    /// (#368). An item that went only in part is listed under both, each with the
    /// bytes that belong there. An item only a retry moved was listed as failed,
    /// and is now listed as deleted, unless part of it is in `stillFailing`.
    func markingDeletedFromTrash(
        _ result: TrashedCopyRemover.Result, stillFailing: [String] = []
    ) -> CleanupHistoryEntry {
        func bytesByItem(_ copies: [TrashedCopy]) -> [String: Int64] {
            copies.reduce(into: [:]) { $0[$1.itemPath, default: 0] += $1.sizeBytes }
        }
        let deletedBytes = bytesByItem(result.deleted.filter { !$0.movedByRetry })
        let retriedBytes = bytesByItem(result.deleted.filter(\.movedByRetry))
        let left = result.remaining + result.noLongerThere
        let incomplete = Set(left.filter { !$0.movedByRetry }.map(\.itemPath))
        let incompleteRetries = Set(left.filter(\.movedByRetry).map(\.itemPath))
        var movedOff: Int64 = 0
        var items: [CleanupHistoryDeletedItemDTO] = []
        for item in deletedItems {
            guard item.wentToTrash, let bytes = deletedBytes[item.path] else {
                items.append(item)
                continue
            }
            let gone = min(bytes, item.sizeBytes)
            movedOff += gone
            if gone < item.sizeBytes || incomplete.contains(item.path) {
                items.append(CleanupHistoryDeletedItemDTO(
                    path: item.path, sizeBytes: item.sizeBytes - gone, movedToTrash: true, copyPath: item.copyPath
                ))
            }
            items.append(CleanupHistoryDeletedItemDTO(
                path: item.path, sizeBytes: gone, movedToTrash: false, copyPath: item.copyPath, deletedFromTrash: true
            ))
        }
        // A second try on the finished screen deletes the rest of an item the
        // first one deleted in part. It stays one row, with both parts' bytes.
        var merged: [CleanupHistoryDeletedItemDTO] = []
        for item in items {
            guard item.deletedFromTrash == true,
                  let index = merged.firstIndex(where: { $0.path == item.path && $0.deletedFromTrash == true })
            else {
                merged.append(item)
                continue
            }
            let first = merged[index]
            let retried = (first.retriedBytes ?? 0) + (item.retriedBytes ?? 0)
            merged[index] = CleanupHistoryDeletedItemDTO(
                path: first.path, sizeBytes: first.sizeBytes + item.sizeBytes, movedToTrash: false,
                copyPath: first.copyPath ?? item.copyPath, deletedFromTrash: true,
                retriedBytes: retried > 0 ? retried : nil
            )
        }
        items = merged
        for (path, bytes) in retriedBytes.sorted(by: { $0.key < $1.key }) {
            let index = items.firstIndex { $0.path == path && $0.deletedFromTrash == true }
            let listed = index.map { items.remove(at: $0) }
            items.insert(CleanupHistoryDeletedItemDTO(
                path: path, sizeBytes: (listed?.sizeBytes ?? 0) + bytes, movedToTrash: false,
                copyPath: listed?.copyPath, deletedFromTrash: true, retriedBytes: (listed?.retriedBytes ?? 0) + bytes
            ), at: index ?? items.endIndex)
        }
        return CleanupHistoryEntry(
            id: id,
            date: date,
            trigger: trigger,
            bytesMovedToTrash: max(0, bytesMovedToTrash - movedOff),
            bytesReclaimedOnVolume: bytesReclaimedOnVolume,
            deletedItems: items,
            skippedItems: skippedItems,
            failedItems: failedItems.filter { failed in
                retriedBytes[failed.path] == nil || incompleteRetries.contains(failed.path)
                    || stillFailing.contains { PathContainment.isSameOrInside($0, failed.path) }
            },
            kind: kind,
            destination: destination,
            snapshotsHeldSpace: snapshotsHeldSpace
        )
    }

    /// What the clean moved to the Trash, with what the finished screen has
    /// deleted from there since, and without what its retries moved. The yearly
    /// ledger counts the clean this way.
    var bytesMovedToTrashByClean: Int64 {
        deletedItems.reduce(bytesMovedToTrash) {
            $1.deletedFromTrash == true ? $0 + $1.sizeBytes - ($1.retriedBytes ?? 0) : $0
        }
    }

    /// An ordinary clean's items, split by where they went (#170).
    /// Empty for removed iCloud downloads, which neither went to the Trash nor
    /// were deleted.
    var trashedItems: [CleanupHistoryDeletedItemDTO] {
        guard kind != .iCloudDownloadsRemoved else { return [] }
        return deletedItems.filter(\.wentToTrash)
    }

    var permanentlyDeletedItems: [CleanupHistoryDeletedItemDTO] {
        guard kind != .iCloudDownloadsRemoved else { return [] }
        return deletedItems.filter { !$0.wentToTrash }
    }

    /// Space the removed iCloud downloads freed on this Mac, measured per file.
    /// Zero for every other kind of entry.
    var bytesFreedByRemovedDownloads: Int64 {
        guard kind == .iCloudDownloadsRemoved else { return 0 }
        return deletedItems.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    /// The sizes the scan recorded for the items deleted permanently. Not in
    /// `bytesMovedToTrash`, which only counts what went to the Trash.
    var bytesDeletedPermanently: Int64 {
        permanentlyDeletedItems.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    enum CodingKeys: String, CodingKey {
        case id, date, trigger, bytesMovedToTrash, bytesReclaimedOnVolume, deletedItems, skippedItems, failedItems, kind
        case destination, snapshotsHeldSpace
        /// Pre-measurement field. Held a sum of moved sizes that was labelled as freed
        /// space, so it decodes into `bytesMovedToTrash` and never into reclaimed.
        case totalFreedBytes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.date = try container.decode(Date.self, forKey: .date)
        self.trigger = try container.decode(CleanupTrigger.self, forKey: .trigger)
        // An unknown kind from a newer version decodes as nil rather than failing the entry.
        self.kind = try? container.decodeIfPresent(CleanupHistoryKind.self, forKey: .kind)
        if let moved = try container.decodeIfPresent(Int64.self, forKey: .bytesMovedToTrash) {
            self.bytesMovedToTrash = moved
        } else {
            self.bytesMovedToTrash = try container.decode(Int64.self, forKey: .totalFreedBytes)
        }
        self.bytesReclaimedOnVolume = try container.decodeIfPresent(Int64.self, forKey: .bytesReclaimedOnVolume)
        self.deletedItems = try container.decode([CleanupHistoryDeletedItemDTO].self, forKey: .deletedItems)
        self.skippedItems = try container.decodeIfPresent([CleanupHistorySkippedItemDTO].self, forKey: .skippedItems) ?? []
        self.failedItems = try container.decodeIfPresent([CleanupHistoryFailedItemDTO].self, forKey: .failedItems) ?? []
        self.destination = try container.decodeIfPresent(String.self, forKey: .destination)
        self.snapshotsHeldSpace = try container.decodeIfPresent(Bool.self, forKey: .snapshotsHeldSpace)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(date, forKey: .date)
        try container.encode(trigger, forKey: .trigger)
        try container.encodeIfPresent(kind, forKey: .kind)
        try container.encode(bytesMovedToTrash, forKey: .bytesMovedToTrash)
        try container.encodeIfPresent(bytesReclaimedOnVolume, forKey: .bytesReclaimedOnVolume)
        try container.encode(deletedItems, forKey: .deletedItems)
        try container.encode(skippedItems, forKey: .skippedItems)
        try container.encode(failedItems, forKey: .failedItems)
        try container.encodeIfPresent(destination, forKey: .destination)
        try container.encodeIfPresent(snapshotsHeldSpace, forKey: .snapshotsHeldSpace)
    }
}

struct CleanupHistoryFile: Codable {
    /// Newest-first list; capped at entry limit.
    var entries: [CleanupHistoryEntry]

    init(entries: [CleanupHistoryEntry] = []) {
        self.entries = entries
    }

    enum CodingKeys: String, CodingKey {
        case entries
    }

    /// Skips an entry it cannot read instead of failing the whole file. A failed
    /// file loads as empty and the next clean overwrites it, which would lose every
    /// clean an older version recorded, and those feed the yearly ledger.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var list = try container.nestedUnkeyedContainer(forKey: .entries)
        var entries: [CleanupHistoryEntry] = []
        while !list.isAtEnd {
            if let entry = try? list.decode(CleanupHistoryEntry.self) {
                entries.append(entry)
            } else if (try? list.decode(SkippedEntry.self)) == nil {
                break
            }
        }
        self.entries = entries
    }

    /// Decodes nothing, which moves the list past an unreadable entry.
    private struct SkippedEntry: Decodable {
        init(from decoder: Decoder) throws {}
    }

    mutating func append(_ entry: CleanupHistoryEntry, maxEntries: Int) {
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
    }

    mutating func clear() {
        entries.removeAll()
    }
}

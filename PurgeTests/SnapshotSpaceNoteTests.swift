import Foundation
import os
import Testing
@testable import Purge

private let gigabyte: Int64 = 1_000_000_000

/// Two hourly snapshots, so the older one is removable and the newest is kept.
private let hourly = SnapshotFixtures.reading(endings: ["2026-12-26-090000.local", "2026-12-26-100000.local"])
/// Only the newest, which Remove always keeps.
private let onlyNewest = SnapshotFixtures.reading(endings: ["2026-12-26-100000.local"])

/// The finished screen's line about Time Machine snapshots (#608).
@Suite("The finished screen says when snapshots may hold the space")
struct SnapshotSpaceNoteTests {
    @Test func aBigCleanWithARemovableSnapshotGetsTheLine() {
        #expect(SnapshotSpaceNote.whileInTrash(trashedBytes: gigabyte, snapshots: hourly) == .mayHoldTrashedFiles)
    }

    @Test func aSmallCleanGetsNone() {
        #expect(SnapshotSpaceNote.whileInTrash(trashedBytes: gigabyte - 1, snapshots: hourly) == nil)
    }

    @Test func nothingRemovableGetsNone() {
        #expect(SnapshotSpaceNote.whileInTrash(trashedBytes: gigabyte, snapshots: onlyNewest) == nil)
        #expect(SnapshotSpaceNote.whileInTrash(trashedBytes: gigabyte, snapshots: LocalSnapshots(all: [])) == nil)
        #expect(SnapshotSpaceNote.whileInTrash(trashedBytes: gigabyte, snapshots: nil) == nil)
    }

    /// Another drive has its own Trash, and its snapshots are never read. A
    /// simulator never reaches the Trash.
    @Test func onlyTheStartupDisksTrashCounts() {
        let report = DeletionReport(
            bytesMovedToTrash: 9, bytesRemovedDirectly: 4,
            deletedItems: [
                DeletedItem(path: "/Users/me/Library/Caches/a", sizeBytes: 2, displayName: nil),
                DeletedItem(path: "/Volumes/Work/film.mov", sizeBytes: 7, displayName: nil),
                DeletedItem(path: "/Users/me/sim", sizeBytes: 4, displayName: nil, movedToTrash: false),
            ],
            failedItems: [], skippedItems: [], capacityBefore: nil, capacityAfter: nil, timestamp: Date())
        #expect(report.bytesTrashedOnStartupDisk == 2)
    }

    @MainActor private func finishedSession(trashed: Int64) async throws -> DeletionSession {
        let session = DeletionSession(totalBytes: trashed, totalItems: 1)
        session.readSnapshots(with: SnapshotSpaceReader(snapshots: { hourly }, availableBytes: { nil }))
        _ = await session.snapshotRead?.value
        while session.snapshotsBefore == nil { await Task.yield() }
        session.completeRun(
            bytesMovedToTrash: trashed, elapsedSeconds: 1, failedItems: [], movedToTrashCount: 1,
            bytesTrashedOnStartupDisk: trashed)
        return session
    }

    @Test @MainActor func theLineGoesOnceTheSpaceCameBack() async throws {
        let session = try await finishedSession(trashed: 3 * gigabyte)
        #expect(session.snapshotNote == .mayHoldTrashedFiles)
        session.noteFreedSpace(.gaveBack, leftTrash: 3 * gigabyte)
        #expect(session.snapshotNote == nil)
    }

    /// Part of the clean is still in the Trash, so the line still applies.
    @Test @MainActor func theLineStaysForWhatIsStillInTheTrash() async throws {
        let session = try await finishedSession(trashed: 3 * gigabyte)
        session.noteFreedSpace(.gaveBack, leftTrash: gigabyte)
        #expect(session.snapshotNote == .mayHoldTrashedFiles)
    }

    @Test @MainActor func aCheckThatCouldNotTellChangesNothing() async throws {
        let session = try await finishedSession(trashed: 3 * gigabyte)
        session.noteFreedSpace(.unknown, leftTrash: 3 * gigabyte)
        #expect(session.snapshotNote == .mayHoldTrashedFiles)
        session.noteFreedSpace(.heldBySnapshots, leftTrash: 3 * gigabyte)
        #expect(session.snapshotNote == .gaveBackLess)
    }

    @Test @MainActor func theLinkOpensTheOverviewSummary() {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        store.selectedTab = .largeFiles
        store.overviewPage = .everythingElse
        store.openOverview(at: .timeMachineSnapshots)
        #expect(store.selectedTab == .overview)
        #expect(store.overviewPage == .summary)
        #expect(store.overviewSpotlight == .timeMachineSnapshots)
    }

    /// No test may run `diskutil` through a store it makes.
    @Test @MainActor func theTestHostReadsNothing() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let reader = scans.makeStore().snapshotSpace
        #expect(await reader.snapshots() == nil)
        #expect(reader.availableBytes() == nil)
    }
}

/// Snapshots are named only when the disk really gave back too little.
@Suite("What the disk gave back after a permanent delete")
struct FreedSpaceVerdictTests {
    /// Free space readings in order; the last one repeats.
    private final class Readings: Sendable {
        private let left: OSAllocatedUnfairLock<[Int64?]>
        init(_ values: [Int64?]) { left = OSAllocatedUnfairLock(initialState: values) }
        func next() -> Int64? { left.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
    }

    private func verdict(
        deleted: Int64 = 10 * gigabyte,
        free: [Int64?],
        before: LocalSnapshots? = hourly,
        after: LocalSnapshots? = hourly
    ) async -> FreedSpaceVerdict {
        let readings = Readings(free)
        let reader = SnapshotSpaceReader(
            snapshots: { after }, availableBytes: { readings.next() },
            settleInterval: .zero, recheckDelay: .zero)
        return await reader.verdict(
            deletedBytes: deleted, since: .init(availableBytes: 0, snapshots: Task { before }))
    }

    @Test func halfOrMoreCameBack() async {
        #expect(await verdict(free: [5 * gigabyte]) == .gaveBack)
    }

    @Test func mostIsMissingAndASnapshotIsStillThere() async {
        #expect(await verdict(free: [5 * gigabyte - 1]) == .heldBySnapshots)
        #expect(await verdict(free: [0]) == .heldBySnapshots)
        // The newest snapshot holds files too, although Remove keeps it.
        #expect(await verdict(free: [0], before: onlyNewest, after: onlyNewest) == .heldBySnapshots)
    }

    /// APFS gives space back late: two low readings that agree are not the end.
    @Test func spaceThatComesBackLateIsNotBlamedOnSnapshots() async {
        #expect(await verdict(free: [0, 0, 0, 0, 10 * gigabyte]) == .gaveBack)
    }

    @Test func aSnapshotThatHasGoneIsNotNamed() async {
        let newer = SnapshotFixtures.reading([SnapshotFixtures.entry("2026-12-26-110000.local", order: 9)])
        #expect(await verdict(free: [0], after: newer) == .unknown)
        #expect(await verdict(free: [0], after: LocalSnapshots(all: [])) == .unknown)
        #expect(await verdict(free: [0], after: nil) == .unknown)
    }

    @Test func nothingToGoOnSaysNothing() async {
        #expect(await verdict(free: [nil]) == .unknown)
        #expect(await verdict(free: [0], before: nil) == .unknown)
        #expect(await verdict(free: [0], before: LocalSnapshots(all: [])) == .unknown)
        #expect(await verdict(deleted: gigabyte - 1, free: [0]) == .unknown)
    }
}

/// Delete Now measures the disk, then tells the screen and Cleaning History.
@MainActor
@Suite("Delete Now says when the space didn't come back")
struct DeleteNowSnapshotTests {
    private func deleteNow(freed: Int64) async throws -> (DeletionSession, CleanupHistoryEntry) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("purge-608-\(UUID().uuidString)", isDirectory: true)
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = trash.appendingPathComponent("cache")
        try Data("x".utf8).write(to: file)
        let bytes = 10 * gigabyte
        let itemPath = "/608/\(root.lastPathComponent)"
        let copy = try #require(TrashedCopy(
            at: file, source: TrashedCopy.Identity(at: file), itemPath: itemPath, sizeBytes: bytes))

        let entryID = UUID()
        CleanupHistoryStore.shared.append(id: entryID, trigger: .manual, report: DeletionReport(
            bytesMovedToTrash: bytes, bytesRemovedDirectly: 0,
            deletedItems: [DeletedItem(path: itemPath, sizeBytes: bytes, displayName: nil)],
            failedItems: [], skippedItems: [], capacityBefore: nil, capacityAfter: nil, timestamp: Date()))
        let session = DeletionSession.completed(
            bytesMovedToTrash: bytes, elapsedSeconds: 1, movedToTrashCount: 1, failedItems: [])
        session.allowPermanentDeletion(historyEntryID: entryID)
        session.offerTrashedCopies([copy])

        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore(trashedCopyRemover: TrashedCopyRemover(trashFolder: trash))
        store.defaults.set(true, forKey: PermanentDeletionOffer.userDefaultsKey)
        store.snapshotSpace = SnapshotSpaceReader(
            snapshots: { hourly },
            availableBytes: { FileManager.default.fileExists(atPath: file.path) ? 0 : freed },
            settleInterval: .zero, recheckDelay: .zero)

        #expect(await store.deleteTrashedCopies(of: session))
        await session.freedSpaceCheck?.value
        let entry = try #require(CleanupHistoryStore.shared.archive.entries.first { $0.id == entryID })
        return (session, entry)
    }

    @Test func aShortfallIsOnTheScreenAndInHistory() async throws {
        let (session, entry) = try await deleteNow(freed: gigabyte)
        #expect(session.snapshotNote == .gaveBackLess)
        #expect(entry.snapshotsHeldSpace == true)
        #expect(CleanupHistoryDetailView(entry: entry).snapshotNote != nil)
        #expect(entry.permanentlyDeletedItems.count == 1)
    }

    @Test func spaceThatCameBackSaysNothing() async throws {
        let (session, entry) = try await deleteNow(freed: 10 * gigabyte)
        #expect(session.snapshotNote == nil)
        #expect(entry.snapshotsHeldSpace == nil)
        #expect(CleanupHistoryDetailView(entry: entry).snapshotNote == nil)
    }

    @Test func theReasonIsSavedAndOlderEntriesHaveNone() throws {
        let entry = CleanupHistoryEntry(trigger: .manual, bytesMovedToTrash: 1, deletedItems: [], snapshotsHeldSpace: true)
        let saved = try JSONEncoder().encode(entry)
        #expect(try JSONDecoder().decode(CleanupHistoryEntry.self, from: saved).snapshotsHeldSpace == true)
        #expect(entry.markingDeletedFromTrash(.init()).snapshotsHeldSpace == true)

        var old = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        old["snapshotsHeldSpace"] = nil
        let data = try JSONSerialization.data(withJSONObject: old)
        #expect(try JSONDecoder().decode(CleanupHistoryEntry.self, from: data).snapshotsHeldSpace == nil)
    }
}

import Foundation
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
        session.readSnapshots(with: SnapshotSpaceReader(snapshots: { hourly }))
        _ = await session.snapshotRead?.value
        while session.snapshotsBefore == nil { await Task.yield() }
        session.completeRun(
            bytesMovedToTrash: trashed, elapsedSeconds: 1, failedItems: [], movedToTrashCount: 1,
            bytesTrashedOnStartupDisk: trashed)
        return session
    }

    @Test @MainActor func theNoteGoesWhenSnapshotsDoNotHoldIt() async throws {
        let session = try await finishedSession(trashed: 3 * gigabyte)
        #expect(session.snapshotNote == .mayHoldTrashedFiles)
        session.noteFreedSpace(.notHeld, leftTrash: 3 * gigabyte)
        #expect(session.snapshotNote == nil)
    }

    /// Part of the clean is still in the Trash, so the line still applies.
    @Test @MainActor func theLineStaysForWhatIsStillInTheTrash() async throws {
        let session = try await finishedSession(trashed: 3 * gigabyte)
        session.noteFreedSpace(.notHeld, leftTrash: gigabyte)
        #expect(session.snapshotNote == .mayHoldTrashedFiles)
    }

    /// The copies are gone from the Trash either way, so a note about them goes too.
    @Test @MainActor func aCheckThatCouldNotTellNamesNoSnapshots() async throws {
        let session = try await finishedSession(trashed: 3 * gigabyte)
        session.noteFreedSpace(.unknown, leftTrash: gigabyte)
        #expect(session.snapshotNote == .mayHoldTrashedFiles)
        session.noteFreedSpace(.unknown, leftTrash: 2 * gigabyte)
        #expect(session.snapshotNote == nil)
        session.noteFreedSpace(.heldBySnapshots, leftTrash: 0)
        #expect(session.snapshotNote == .gaveBackLess)
    }

    /// `diskutil` can take 10 seconds to give up. No delete waits for that.
    @Test @MainActor func aSlowListDoesNotHoldADeleteUp() async {
        let slow = SnapshotSpaceReader(
            snapshots: { try? await Task.sleep(for: .seconds(60)); return hourly }, listLimit: .milliseconds(20))
        #expect(await slow.snapshotsBeforeDelete() == nil)
        let quick = SnapshotSpaceReader(snapshots: { hourly }, listLimit: .seconds(60))
        #expect(await quick.snapshotsBeforeDelete() == hourly)
    }

    /// Only what goes to the startup disk's Trash keeps room for the card while the
    /// clean runs, or the header would jump when it ends.
    @Test @MainActor func roomIsKeptOnlyForTheTrashShare() async throws {
        let session = DeletionSession(totalBytes: 9 * gigabyte, totalItems: 2)
        session.readSnapshots(with: SnapshotSpaceReader(snapshots: { hourly }))
        while session.snapshotsBefore == nil { await Task.yield() }
        session.expectedTrashBytes = gigabyte / 10
        #expect(session.snapshotNote == nil)
        session.expectedTrashBytes = gigabyte
        #expect(session.snapshotNote == .mayHoldTrashedFiles)
    }

    /// Setup has no session while it cleans; its finished screen gets one after.
    @Test @MainActor func theScreenAfterSetupHasTheNote() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        store.snapshotSpace = SnapshotSpaceReader(snapshots: { hourly })
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidate = PurgeStore.DeletionCandidate(
            title: "Cache", path: home.appendingPathComponent("Library/Caches/purge-608-not-there"),
            sizeBytes: 3 * gigabyte,
            safetyInfo: SafetyInfo(level: .safe, headline: "", explanation: "", recoverySteps: "", reinstallCommand: nil),
            reinstallCommand: nil, subtitle: nil, reinstallSafety: .notApplicable, gitStatus: .clean)
        for bytes in [3 * gigabyte, gigabyte / 10] {
            #expect(store.beginInteractiveSafeCleanup(candidates: [candidate], reduceMotion: true))
            #expect(store.interactiveSafeCleanupSession == nil)
            store.completeInteractiveSafeCleanup(summary: .init(
                deletedCount: 1, bytesMovedToTrash: bytes, movedToTrashCount: 1))
            let session = try #require(store.interactiveSafeCleanupSession)
            while session.snapshotsBefore == nil { await Task.yield() }
            #expect(session.snapshotNote == (bytes >= gigabyte ? .mayHoldTrashedFiles : nil))
            store.cancelInteractiveSafeCleanup()
        }
    }

    /// Simulators, then Delete Now while their check still runs. What one says never
    /// undoes the other, whichever ends first.
    @Test @MainActor func twoChecksThatOverlapDoNotUndoEachOther() async throws {
        for verdicts in [[FreedSpaceVerdict.heldBySnapshots, .notHeld], [.notHeld, .heldBySnapshots]] {
            let session = try await finishedSession(trashed: 3 * gigabyte)
            for verdict in verdicts { session.noteFreedSpace(verdict, leftTrash: 3 * gigabyte) }
            #expect(session.snapshotNote == .gaveBackLess)
        }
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
    }
}

/// Snapshots are named only when they held most of what was deleted.
@Suite("Whether snapshots keep what was deleted permanently")
struct FreedSpaceVerdictTests {
    private func verdict(
        deleted: Int64 = 10 * gigabyte,
        held: Int64,
        before: LocalSnapshots = hourly,
        after: LocalSnapshots? = hourly
    ) async -> FreedSpaceVerdict {
        await SnapshotSpaceReader(snapshots: { after }, delay: .zero)
            .verdict(on: .init(bytes: deleted, heldBytes: held, snapshots: before))
    }

    @Test func snapshotsThatHeldHalfOrMoreAreNamed() async {
        #expect(await verdict(held: 10 * gigabyte) == .heldBySnapshots)
        #expect(await verdict(held: 5 * gigabyte) == .heldBySnapshots)
        // The newest snapshot holds files too, although Remove keeps it.
        #expect(await verdict(held: 10 * gigabyte, before: onlyNewest, after: onlyNewest) == .heldBySnapshots)
    }

    /// Files with a second name elsewhere, clones, and files an app has open give
    /// nothing back either, and a Mac with Time Machine nearly always has a snapshot.
    @Test func filesSnapshotsDidNotHoldAreNotBlamedOnThem() async {
        #expect(await verdict(held: 0) == .notHeld)
        #expect(await verdict(held: 5 * gigabyte - 1) == .notHeld)
    }

    @Test func aSnapshotThatHasGoneIsNotNamed() async {
        let newer = SnapshotFixtures.reading([SnapshotFixtures.entry("2026-12-26-110000.local", order: 9)])
        #expect(await verdict(held: 10 * gigabyte, after: newer) == .notHeld)
        #expect(await verdict(held: 10 * gigabyte, after: LocalSnapshots(all: [])) == .notHeld)
    }

    /// The one that went may be the one that held the file.
    @Test func snapshotsLeftOverProveNothingOnceOneHasGone() async {
        let first = LocalSnapshots(all: [hourly.all[0]])
        #expect(await verdict(held: 10 * gigabyte, after: first) == .unknown)
        let more = SnapshotFixtures.reading(endings: [
            "2026-12-26-090000.local", "2026-12-26-100000.local", "2026-12-26-110000.local",
        ])
        #expect(await verdict(held: 10 * gigabyte, after: more) == .heldBySnapshots)
    }

    @Test func nothingToGoOnSaysNothing() async {
        #expect(await verdict(held: 10 * gigabyte, after: nil) == .unknown)
        #expect(await verdict(held: 10 * gigabyte, before: LocalSnapshots(all: [])) == .unknown)
        #expect(await verdict(deleted: gigabyte - 1, held: gigabyte - 1) == .unknown)
    }
}

/// Delete Now asks what snapshots hold, then tells the screen and Cleaning History.
@MainActor
@Suite("Delete Now says when the space didn't come back")
struct DeleteNowSnapshotTests {
    private func deleteNow(
        held: Int64, byRetry: Bool = false, atClean: LocalSnapshots? = hourly, isGoneAlready: Bool = false,
        now: LocalSnapshots? = hourly
    ) async throws -> (DeletionSession, CleanupHistoryEntry) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("purge-608-\(UUID().uuidString)", isDirectory: true)
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = trash.appendingPathComponent("cache")
        try Data("x".utf8).write(to: file)
        let bytes = 10 * gigabyte
        let itemPath = "/608/\(root.lastPathComponent)"
        var copy = try #require(TrashedCopy(
            at: file, source: TrashedCopy.Identity(at: file), itemPath: itemPath, sizeBytes: bytes))
        copy.movedByRetry = byRetry

        let entryID = UUID()
        CleanupHistoryStore.shared.append(id: entryID, trigger: .manual, report: DeletionReport(
            bytesMovedToTrash: bytes, bytesRemovedDirectly: 0,
            deletedItems: [DeletedItem(path: itemPath, sizeBytes: bytes, displayName: nil)],
            failedItems: [], skippedItems: [], capacityBefore: nil, capacityAfter: nil, timestamp: Date()))
        let session = DeletionSession.completed(
            bytesMovedToTrash: bytes, elapsedSeconds: 1, movedToTrashCount: 1, failedItems: [])
        session.allowPermanentDeletion(historyEntryID: entryID)
        session.offerTrashedCopies([copy])
        session.adoptSnapshots(atClean, read: nil, trashedBytes: bytes)

        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore(trashedCopyRemover: TrashedCopyRemover(trashFolder: trash))
        store.defaults.set(true, forKey: PermanentDeletionOffer.userDefaultsKey)
        store.snapshotSpace = SnapshotSpaceReader(
            snapshots: { now },
            // Asked while the file is still there, by its place in the Trash.
            heldBytes: { FileManager.default.fileExists(atPath: file.path) ? $0.mapValues { _ in held } : [:] },
            delay: .zero)

        if isGoneAlready { try FileManager.default.removeItem(at: file) }

        #expect(await store.deleteTrashedCopies(of: session))
        await session.freedSpaceCheck?.value
        let entry = try #require(CleanupHistoryStore.shared.archive.entries.first { $0.id == entryID })
        return (session, entry)
    }

    @Test func aShortfallIsOnTheScreenAndInHistory() async throws {
        let (session, entry) = try await deleteNow(held: 9 * gigabyte)
        #expect(session.snapshotNote == .gaveBackLess)
        #expect(entry.snapshotsHeldSpace == true)
        #expect(CleanupHistoryDetailView(entry: entry).snapshotNote != nil)
        #expect(entry.permanentlyDeletedItems.count == 1)
    }

    /// The list from the clean hadn't landed, or a snapshot was taken since.
    @Test func snapshotsAreReadAgainBeforeTheDelete() async throws {
        for atClean in [nil, LocalSnapshots(all: [])] {
            let (session, entry) = try await deleteNow(held: 9 * gigabyte, atClean: atClean)
            #expect(session.snapshotNote == .gaveBackLess)
            #expect(entry.snapshotsHeldSpace == true)
        }
    }

    /// The delete goes on, but the clean's older list is not used to blame anything.
    @Test func aListThatCannotBeReadNamesNoSnapshots() async throws {
        let (session, entry) = try await deleteNow(held: 10 * gigabyte, now: nil)
        #expect(entry.permanentlyDeletedItems.count == 1)
        #expect(session.snapshotNote == nil)
        #expect(entry.snapshotsHeldSpace == nil)
    }

    /// The user emptied the Trash or put the item back. Purge deleted nothing, so
    /// nothing is blamed, and nothing of the clean is left for the card to be about.
    @Test func whatHadLeftTheTrashIsNoLongerCounted() async throws {
        let (session, entry) = try await deleteNow(held: 10 * gigabyte, isGoneAlready: true)
        #expect(session.someTrashedCopiesWereGone)
        #expect(session.snapshotNote == nil)
        #expect(entry.snapshotsHeldSpace == nil)
    }

    /// The clean's own 10 GB is still in the Trash; only what a Retry moved went.
    @Test func whatARetryMovedIsNotTakenOffTheClean() async throws {
        let (session, _) = try await deleteNow(held: 0, byRetry: true)
        #expect(session.snapshotNote == .mayHoldTrashedFiles)
    }

    @Test func filesNoSnapshotHeldSayNothing() async throws {
        let (session, entry) = try await deleteNow(held: 0)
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

/// What APFS says about real files. None of these is in a snapshot, so none may
/// count as held by one, whatever else would keep its space.
@Suite("Only a snapshot counts as holding a file")
struct SnapshotHeldBytesTests {
    @Test func plainFilesClonesAndSecondNamesAreNotHeld() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("purge-608-held-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let item = root.appendingPathComponent("item", isDirectory: true)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        func fill(_ url: URL) throws { try Data((0..<262_144).map { _ in UInt8.random(in: 0...255) }).write(to: url) }
        let clone = item.appendingPathComponent("clone"), original = root.appendingPathComponent("original")
        try fill(original)
        #expect(clonefile(original.path, clone.path, 0) == 0)
        let linked = item.appendingPathComponent("linked"), other = root.appendingPathComponent("other")
        try fill(other)
        #expect(link(other.path, linked.path) == 0)
        for url in [clone, linked] {
            #expect(SnapshotHeldBytes.read([url.path: 262_144]) == [url.path: 0], "\(url.lastPathComponent)")
        }
        #expect(SnapshotHeldBytes.read([root.appendingPathComponent("gone").path: 5]).values.allSatisfy { $0 == 0 })
        // Out of time: nothing is claimed.
        #expect(SnapshotHeldBytes.read([item.path: 262_144], timeLimit: .zero) == [item.path: 0])
    }
}

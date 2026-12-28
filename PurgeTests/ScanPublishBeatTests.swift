import Combine
import Foundation
import Testing
@testable import Purge

/// The leftovers and Large Files scans publish what they find in batches (#643).
/// Each publish redraws the open tab, whichever list changed. These check that a
/// batch loses nothing, that Stop keeps what was found, and that a row taken off
/// the list mid-scan stays off. Nothing exists at any path here.
@MainActor
@Suite("Scans publish in batches")
struct ScanPublishBeatTests {

    // MARK: Leftovers

    @Test
    func everyLeftoverArrivesInFewPublishes() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let found = (0..<200).map { Self.leftover($0) }
        scans.orphanLeftovers = { Self.stream(found) }
        let store = scans.makeStore()
        var shown: [Int] = []
        let watching = store.$orphanLeftovers.dropFirst().sink { shown.append($0.count) }
        defer { watching.cancel() }

        let started = ContinuousClock.now
        await store.scanOrphanLeftovers()
        let beats = Int(started.duration(to: .now) / .milliseconds(140))

        #expect(store.orphanLeftovers == found.sorted { $0.sizeBytes > $1.sizeBytes })
        #expect(store.hasCompletedOrphanScan)
        #expect(!store.isScanningOrphans)
        // Cleared by the scan, then the first leftover with no wait for the rest.
        #expect(shown.prefix(2) == [0, 1])
        // One per beat, and one each to clear, show the first and end. It was one
        // per leftover.
        #expect(shown.count <= beats + 3)
    }

    @Test
    func stoppingTheLeftoversScanKeepsWhatWasFound() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let list = HeldList<UninstallItem>()
        defer { list.finish() }
        scans.orphanLeftovers = { list.stream() }
        let store = scans.makeStore()
        let scan = Task { await store.scanOrphanLeftovers() }
        let found = (0..<7).map { Self.leftover($0) }
        list.send(found)
        #expect(await eventually { list.taken == 7 })

        scan.cancel()
        await scan.value

        #expect(Set(store.orphanLeftovers.map(\.id)) == Set(found.map(\.id)))
        #expect(!store.isScanningOrphans)
        #expect(!store.hasCompletedOrphanScan)
        #expect(store.scanRecords[.leftovers] == nil)
    }

    @Test
    func aNewLeftoversScanLeavesNothingOfTheOneItReplaced() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let list = HeldList<UninstallItem>()
        defer { list.finish() }
        let new = (100..<104).map { Self.leftover($0) }
        var isFirst = true
        scans.orphanLeftovers = {
            defer { isFirst = false }
            return isFirst ? list.stream() : Self.stream(new)
        }
        let store = scans.makeStore()
        let first = Task { await store.scanOrphanLeftovers() }
        list.send((0..<5).map { Self.leftover($0) })
        // One is on screen and four wait for the beat.
        #expect(await eventually { list.taken == 5 })

        await store.scanOrphanLeftovers()
        list.send((5..<9).map { Self.leftover($0) })
        list.finish()
        await first.value
        // Longer than a publish of the replaced scan could still be waiting.
        try await Task.sleep(for: .milliseconds(400))

        #expect(Set(store.orphanLeftovers.map(\.id)) == Set(new.map(\.id)))
        #expect(store.hasCompletedOrphanScan)
    }

    /// The leftovers clean does not read the exclusions again, so an excluded one
    /// has to leave the list and its tick: one that is listed, one that waits for
    /// the beat, and one that arrives later.
    @Test
    func aLeftoverExcludedMidScanStaysOffTheList() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let list = HeldList<UninstallItem>()
        defer { list.finish() }
        scans.orphanLeftovers = { list.stream() }
        let store = scans.makeStore()
        let scan = Task { await store.scanOrphanLeftovers() }
        let folder = "/Users/someone/excluded-\(UUID().uuidString)"
        let excluded = (0..<3).map { Self.leftover($0, in: folder) }
        let kept = (3..<6).map { Self.leftover($0) }
        list.send([excluded[0], kept[0]])
        #expect(await eventually { store.orphanLeftovers.count == 2 })
        store.setAllOrphansSelected(true, ids: [excluded[0].id, kept[0].id])
        list.send([excluded[1], kept[1]])
        #expect(await eventually { list.taken == 4 })

        store.excludeFoldersFromScans([URL(fileURLWithPath: folder, isDirectory: true)])
        defer { store.removeExclusion(path: URL(fileURLWithPath: folder, isDirectory: true)) }
        #expect(!store.orphanLeftovers.contains { $0.id == excluded[0].id })
        #expect(store.orphanSelectedIDs == [kept[0].id])
        list.send([excluded[2], kept[2]])
        list.finish()
        await scan.value

        #expect(Set(store.orphanLeftovers.map(\.id)) == Set(kept.map(\.id)))
        #expect(store.orphanSelectedIDs == [kept[0].id])
    }

    // MARK: Large Files

    @Test
    func everyLargeFileArrivesInFewPublishes() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let found = (0..<1_000).map { Self.file($0) }
        scans.largeFileEvents = found.map { .file($0) }
        let store = scans.makeStore()
        var publishes = 0
        let watching = store.$largeFiles.dropFirst().sink { _ in publishes += 1 }
        defer { watching.cancel() }

        let started = ContinuousClock.now
        await store.scanLargeFiles()
        let beats = Int(started.duration(to: .now) / .milliseconds(140))

        #expect(store.largeFiles.map(\.id) == found.sorted { $0.sizeBytes > $1.sizeBytes }.map(\.id))
        #expect(store.scanRecords[.largeFiles]?.count == 1_000)
        // One per beat, and one each to clear and end. It was one per 25 files.
        #expect(publishes <= beats + 2)
    }

    @Test
    func stoppingTheLargeFilesScanKeepsWhatWasFound() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let list = HeldList<LargeFileScanEvent>()
        defer { list.finish() }
        scans.largeFileList = list
        let store = scans.makeStore()
        let scan = Task { await store.scanLargeFiles() }
        let found = (0..<7).map { Self.file($0) }
        list.send(found.map { .file($0) })
        #expect(await eventually { list.taken == 7 })

        scan.cancel()
        await scan.value

        #expect(Set(store.largeFiles.map(\.id)) == Set(found.map(\.id)))
        #expect(!store.isScanningLargeFiles)
        #expect(!store.isSettled(.largeFiles))
        #expect(store.scanRecords[.largeFiles] == nil)
    }

    @Test
    func aNewLargeFilesScanLeavesNothingOfTheOneItReplaced() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let list = HeldList<LargeFileScanEvent>()
        defer { list.finish() }
        scans.largeFileList = list
        let store = scans.makeStore()
        let first = Task { await store.scanLargeFiles() }
        list.send((0..<5).map { .file(Self.file($0)) })
        #expect(await eventually { list.taken == 5 })

        let new = (100..<104).map { Self.file($0) }
        scans.largeFileList = nil
        scans.largeFileEvents = new.map { .file($0) }
        await store.scanLargeFiles()
        // The replaced scan is still open, and its waiting publish comes due.
        try await Task.sleep(for: .milliseconds(400))
        #expect(Set(store.largeFiles.map(\.id)) == Set(new.map(\.id)))
        list.send((5..<9).map { .file(Self.file($0)) })
        list.finish()
        await first.value

        #expect(Set(store.largeFiles.map(\.id)) == Set(new.map(\.id)))
        #expect(store.isSettled(.largeFiles))
    }

    /// The next publish used to put a row back that a clean had just taken off.
    @Test
    func aLargeFileCleanedMidScanStaysGone() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let list = HeldList<LargeFileScanEvent>()
        defer { list.finish() }
        scans.largeFileList = list
        let store = scans.makeStore()
        let scan = Task { await store.scanLargeFiles() }
        let found = (0..<6).map { Self.file($0) }
        list.send(found.prefix(3).map { .file($0) })
        #expect(await eventually { store.largeFiles.count == 3 })

        store.removeClearedLargeFileRows([found[0]])
        list.send(found.suffix(3).map { .file($0) })
        list.send([.finished(LargeFileScanSummary(minBytes: 0))])
        list.finish()
        await scan.value

        #expect(Set(store.largeFiles.map(\.id)) == Set(found.dropFirst().map(\.id)))
        #expect(store.scanRecords[.largeFiles]?.count == 5)
    }

    /// An exclusion added mid-scan drops rows on the list, rows waiting for the
    /// beat, and rows that arrive later.
    @Test
    func aFolderExcludedMidScanStaysOffTheList() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let list = HeldList<LargeFileScanEvent>()
        defer { list.finish() }
        scans.largeFileList = list
        let store = scans.makeStore()
        let scan = Task { await store.scanLargeFiles() }
        let folder = "/Users/someone/excluded-\(UUID().uuidString)"
        let excluded = (0..<3).map { Self.file($0, in: folder) }
        let kept = (3..<6).map { Self.file($0) }
        list.send([.file(excluded[0]), .file(kept[0])])
        #expect(await eventually { store.largeFiles.count == 2 })
        list.send([.file(excluded[1]), .file(kept[1])])
        #expect(await eventually { list.taken == 4 })

        store.excludeFoldersFromScans([URL(fileURLWithPath: folder, isDirectory: true)])
        defer { store.removeExclusion(path: URL(fileURLWithPath: folder, isDirectory: true)) }
        #expect(!store.largeFiles.contains { $0.id == excluded[0].id })
        list.send([.file(excluded[2]), .file(kept[2]), .finished(LargeFileScanSummary(minBytes: 0))])
        list.finish()
        await scan.value

        #expect(Set(store.largeFiles.map(\.id)) == Set(kept.map(\.id)))
    }

    // MARK: App Caches

    /// The paths still waiting for a size change once per flush, not once per row.
    @Test
    func waitingSizesArePublishedOncePerFlush() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let folders = (0..<150).map { "com.purge.test.scan-beat-\($0)" }
        scans.generalEvents = folders.map { .found(Self.cache($0)) }
        scans.holdsGeneral = true
        let store = scans.makeStore()
        var publishes = 0
        let watching = store.$pendingCacheSizePaths.dropFirst().sink { _ in publishes += 1 }
        defer { watching.cancel() }

        store.requestScan(.cachesAndDevTools)
        #expect(await eventually { store.pendingCacheSizePaths.count == 150 })
        scans.yieldGeneral(folders.map {
            .sizeResolved(path: Self.cache($0).path.standardizedFileURL.path, sizeBytes: 1_000_000, lastModified: .distantPast)
        })
        scans.finishHeldGeneral()
        #expect(await eventually { !store.isScanningGeneral })

        #expect(store.pendingCacheSizePaths.isEmpty)
        #expect(store.cacheItems.count == 150)
        // It was at least one per row found and one per size.
        #expect(publishes < 100)
    }

    // MARK: Helpers

    private static func stream<Element>(_ elements: [Element]) -> AsyncStream<Element> {
        AsyncStream { continuation in
            elements.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }

    private static func leftover(
        _ index: Int, in folder: String = "/Users/someone/Library/Application Support"
    ) -> UninstallItem {
        UninstallItem(
            path: URL(fileURLWithPath: "\(folder)/com.purgetest.gone\(index)"),
            // Not in size order, and no two alike.
            sizeBytes: Int64((index * 37) % 211) * 1_000 + Int64(index),
            category: .applicationSupport,
            safetyInfo: SafetyInfo(level: .medium, headline: "Example", explanation: "", recoverySteps: "", reinstallCommand: nil),
            matchReason: .bundleID,
            isSelected: false
        )
    }

    /// Every size differs, so the duplicate check has nothing to read.
    private static func file(_ index: Int, in folder: String = "/Users/someone/Movies") -> LargeFile {
        LargeFile(
            path: URL(fileURLWithPath: "\(folder)/beat-\(index).mov"),
            sizeBytes: 100_000_000 + Int64((index * 37) % 1_009) * 1_000 + Int64(index),
            lastUsed: Date(), category: .video
        )
    }

    private static func cache(_ folder: String) -> CacheItem {
        CacheItem(
            definitionKey: folder,
            location: CacheLocation(
                path: URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
                    .appendingPathComponent("Library/Caches/\(folder)", isDirectory: true),
                sizeBytes: 0, lastModified: .distantPast, folderName: folder
            ),
            appName: folder,
            safetyInfo: SafetyInfo(level: .safe, headline: folder, explanation: "", recoverySteps: "", reinstallCommand: nil),
            gitStatus: .clean
        )
    }
}

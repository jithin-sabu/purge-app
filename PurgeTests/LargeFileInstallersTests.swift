import Foundation
import Testing
@testable import Purge

/// The Installers chip (#592): disk images and packages in Downloads and on the
/// Desktop at any size, under a size filter of the chip's own. No other chip,
/// total or saved record may show one that is under the main size filter.
@MainActor
@Suite("Large Files Installers chip (#592)")
struct LargeFileInstallersTests {
    private static let floor: Int64 = 1024 * 1024

    // MARK: - The scan

    /// A home with the given files, each `bytes` long, scanned as the app does.
    private func scan(_ files: [String: Int], roots: [String], links: [String: String] = [:]) async throws -> [String: LargeFile] {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("purge-592-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        for (path, bytes) in files {
            let url = home.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: bytes).write(to: url)
        }
        for (link, target) in links {
            try fm.createSymbolicLink(
                at: home.appendingPathComponent(link), withDestinationURL: home.appendingPathComponent(target)
            )
        }
        let stream = LargeFileScanner().scanStream(
            minBytes: Self.floor,
            staleDays: 0,
            roots: roots.map { home.appendingPathComponent($0, isDirectory: true) },
            home: home,
            exclusions: ScanExclusions(keys: []),
            isExcluded: { _ in false }
        )
        var found: [String: LargeFile] = [:]
        for await file in stream { found[file.displayName] = file }
        return found
    }

    @Test
    func smallInstallersInDownloadsAndDesktopAreListed() async throws {
        let found = try await scan([
            "Downloads/a.dmg": 8192, "Downloads/b.PKG": 8192, "Downloads/c.mpkg": 8192,
            "Downloads/d.iso": 8192, "Downloads/Old/e.xip": 8192, "Desktop/f.dmg": 8192,
            "Downloads/big.dmg": 2 * 1024 * 1024,
        ], roots: ["Downloads", "Desktop"])

        #expect(Set(found.keys) == ["a.dmg", "b.PKG", "c.mpkg", "d.iso", "e.xip", "f.dmg", "big.dmg"])
        let marked = found.values.filter { $0.isInstaller }
        #expect(marked.count == 7)
        #expect(found["big.dmg"]?.isBelowSizeFilter == false)
        let below = found.values.filter { $0.isBelowSizeFilter }
        #expect(below.count == 6)
    }

    /// Everything else keeps the size filter: other small files anywhere, and a
    /// disk image outside the two folders, which may be someone's own archive.
    @Test
    func nothingElseUnderTheSizeFilterIsListed() async throws {
        let found = try await scan([
            "Downloads/notes.txt": 8192, "Downloads/app.zip": 8192, "Downloads/phone.ipsw": 8192,
            "Downloads/empty.dmg": 0,
            "Documents/vault.dmg": 8192, "Documents/Downloads/copy.dmg": 8192,
            "Documents/large.dmg": 2 * 1024 * 1024,
        ], roots: ["Downloads", "Documents"])

        #expect(Set(found.keys) == ["large.dmg"])
        #expect(found["large.dmg"]?.isInstaller == false)
        #expect(found["large.dmg"]?.isBelowSizeFilter == false)
    }

    /// A Desktop the user moved into Documents and linked back is still the Desktop.
    @Test
    func aLinkedDesktopStillCounts() async throws {
        let found = try await scan(
            ["Documents/Desktop/a.dmg": 8192, "Documents/b.dmg": 8192],
            roots: ["Documents", "Desktop"],
            links: ["Desktop": "Documents/Desktop"]
        )
        #expect(Set(found.keys) == ["a.dmg"])
    }

    /// A Desktop linked to a folder that is, or holds, another scanned folder
    /// must not turn the disk images there into installers.
    @Test(arguments: ["Documents", "."])
    func aDesktopLinkedToABroaderFolderMarksNothing(target: String) async throws {
        let found = try await scan(
            ["Documents/vault.dmg": 8192, "Documents/Old/backup.iso": 8192, "Documents/large.dmg": 2 * 1024 * 1024],
            roots: ["Documents", "Desktop"],
            links: ["Desktop": target]
        )
        #expect(Set(found.keys) == ["large.dmg"])
        #expect(found["large.dmg"]?.isInstaller == false)
    }

    private nonisolated static let namesIgnoreCase = (try? FileManager.default.temporaryDirectory
        .resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == false

    /// On the default volume `documents` is Documents, however a link spells it.
    @Test(.enabled(if: namesIgnoreCase))
    func aLinkCannotSpellItsWayPastDocuments() async throws {
        let found = try await scan(
            ["Documents/vault.dmg": 8192], roots: ["Documents", "Desktop"], links: ["Desktop": "documents"]
        )
        #expect(found.isEmpty)
    }

    /// On a case-sensitive volume the two are different folders, and a Desktop
    /// linked to the other one keeps its installers.
    @Test(.enabled(if: !namesIgnoreCase))
    func aFolderThatDiffersOnlyByCaseIsNotDocuments() async throws {
        let found = try await scan(
            ["Documents/vault.dmg": 8192, "documents/tool.dmg": 8192],
            roots: ["Documents", "Desktop"], links: ["Desktop": "documents"]
        )
        #expect(Set(found.keys) == ["tool.dmg"])
    }

    /// Documents moved into Downloads and linked back keeps its own rule, and
    /// the rest of Downloads keeps its installers.
    @Test
    func documentsInsideDownloadsMarksNothing() async throws {
        let found = try await scan(
            ["Downloads/Documents/vault.dmg": 8192, "Downloads/a.dmg": 8192],
            roots: ["Documents", "Downloads"],
            links: ["Documents": "Downloads/Documents"]
        )
        #expect(Set(found.keys) == ["a.dmg"])
    }

    /// The same for a folder the user added, wherever the Desktop leads.
    @Test
    func anAddedFolderTheDesktopLeadsToMarksNothing() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("purge-592-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let archive = home.appendingPathComponent("Archive", isDirectory: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent("Desktop"), withDestinationURL: archive)
        let image = archive.appendingPathComponent("vault.dmg")

        #expect(LargeFileScanPolicy.isInstaller(image, in: LargeFileScanPolicy.installerFolders(home: home)))
        #expect(!LargeFileScanPolicy.isInstaller(
            image, in: LargeFileScanPolicy.installerFolders(home: home, addedRoots: [archive])
        ))
    }

    // MARK: - The chips

    private let video = LargeFile(
        path: URL(fileURLWithPath: "/Users/someone/Movies/wedding.mov"),
        sizeBytes: 500_000_000, lastUsed: Date(), category: .video
    )

    private func installer(_ name: String, bytes: Int64, below: Bool) -> LargeFile {
        LargeFile(
            path: URL(fileURLWithPath: "/Users/someone/Downloads/\(name)"),
            sizeBytes: bytes, lastUsed: Date(), category: .archive,
            isInstaller: true, isBelowSizeFilter: below
        )
    }

    private var small: LargeFile { installer("Small.dmg", bytes: 8_000_000, below: true) }
    private var tiny: LargeFile { installer("Tiny.pkg", bytes: 3_000_000, below: true) }
    private var big: LargeFile { installer("Big.dmg", bytes: 900_000_000, below: false) }

    private func shown(_ files: [LargeFile], _ chip: String, size: LargeFileInstallerSize = .any) -> [String] {
        LargeFileCategoryFilter.visibleIndices(
            in: files, rawValue: chip, query: "", duplicates: .empty, installerMinBytes: size.bytes
        ).map { files[$0].displayName }
    }

    @Test
    func onlyTheInstallersChipShowsSmallInstallers() {
        let files = [video, small, tiny, big]
        #expect(shown(files, LargeFileCategoryFilter.installers) == ["Small.dmg", "Tiny.pkg", "Big.dmg"])
        #expect(shown(files, LargeFileCategoryFilter.all) == ["wedding.mov", "Big.dmg"])
        #expect(shown(files, LargeFileCategory.archive.rawValue) == ["Big.dmg"])
    }

    /// The chip's size filter is its own: it narrows the chip and nothing else.
    @Test
    func theInstallerSizeNarrowsOnlyItsChip() {
        let files = [video, small, tiny, big]
        #expect(shown(files, LargeFileCategoryFilter.installers, size: .mb5) == ["Small.dmg", "Big.dmg"])
        #expect(shown(files, LargeFileCategoryFilter.all, size: .gb1) == ["wedding.mov", "Big.dmg"])
        // Raised past every installer, the chip stays on so it can be lowered.
        #expect(shown(files, LargeFileCategoryFilter.installers, size: .gb1).isEmpty)
        #expect(LargeFileCategoryFilter.activeRawValue(
            rawValue: LargeFileCategoryFilter.installers, files: files, duplicates: .empty
        ) == LargeFileCategoryFilter.installers)
    }

    @Test
    func theChipFallsBackToAllWithoutInstallers() {
        #expect(LargeFileCategoryFilter.activeRawValue(
            rawValue: LargeFileCategoryFilter.installers, files: [video], duplicates: .empty
        ) == LargeFileCategoryFilter.all)
    }

    // MARK: - The store

    private func scannedStore(_ fake: FakeScans, _ files: [LargeFile]) async -> PurgeStore {
        fake.hasAccess = true
        fake.largeFileEvents = files.map { .file($0) }
        let store = fake.makeStore()
        await store.scanLargeFiles()
        return store
    }

    /// The Overview's Large Files figures and the saved record say "over 100 MB",
    /// so a small installer must not be in either.
    @Test
    func totalsAndTheSavedRecordLeaveSmallInstallersOut() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = await scannedStore(fake, [video, small, big])

        #expect(store.largeFiles.count == 3)
        #expect(store.largeFilesTotals.count == 2)
        #expect(store.largeFilesTotals.bytes == video.sizeBytes + big.sizeBytes)
        let record = try #require(store.scanRecords[.largeFiles])
        #expect(record.count == 2)
        #expect(record.largeFileCategories?.reduce(0) { $0 + $1.count } == 2)

        // The record is written again half a second after the rows change. Taking
        // the big installer off shows when that has happened.
        store.removeClearedLargeFileRows([big])
        #expect(await eventually { store.scanRecords[.largeFiles]?.count == 1 })
        let refreshed = try #require(store.scanRecords[.largeFiles])
        #expect(refreshed.largeFileCategories?.map(\.category) == [LargeFileCategory.video.rawValue])
    }

    /// With only small installers found, All says the scan found nothing over
    /// the filter; the Installers chip still has rows.
    @Test
    func onlySmallInstallersLeavesAllEmpty() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = await scannedStore(fake, [small])

        #expect(!store.hasLargeFileRowsToShow)
        store.largeFileCategoryFilter = LargeFileCategoryFilter.installers
        #expect(store.hasLargeFileRowsToShow)
    }

    /// Delete Selected acts on the selection, so it must never hold a small
    /// installer no chip on screen shows.
    @Test
    func leavingTheChipUnticksSmallInstallers() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = await scannedStore(fake, [video, small, tiny, big])
        store.largeFileCategoryFilter = LargeFileCategoryFilter.installers
        store.setAllLargeFilesSelected(true, ids: [small.id, tiny.id, big.id])

        store.installerSizeFilter = .mb5
        #expect(store.largeFileSelection.ids == [small.id, big.id])

        store.largeFileCategoryFilter = LargeFileCategoryFilter.all
        #expect(store.largeFileSelection.ids == [big.id])
        #expect(store.selectedTrashableLargeFiles.map(\.id) == [big.id])
    }

    @Test
    func theInstallerSizeIsSavedAndStartsAtAnySize() {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = fake.makeStore()
        #expect(store.installerSizeFilter == .any)
        store.installerSizeFilter = .mb50
        #expect(LargeFileInstallerSize.current(userDefaults: fake.defaults) == .mb50)
        #expect(fake.makeStore().installerSizeFilter == .mb50)
        // The main size filter is a different setting.
        #expect(fake.defaults.object(forKey: LargeFileSizeThreshold.userDefaultsKey) == nil
            || LargeFileSizeThreshold.current(userDefaults: fake.defaults) == .defaultOption)
    }
}

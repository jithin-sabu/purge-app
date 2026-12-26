import CoreServices
import Foundation
import Testing
@testable import Purge

/// Opening a folder on the Everything else map (#437): which folders open, how
/// an opened folder's tiles are counted so they add up to the tile that was
/// opened, the sizer on a real temporary folder, and the store's path down
/// and back up. The store tests use `FakeScans`, so nothing here walks this Mac.
@Suite("Everything else folders")
struct EverythingElseFolderTests {
    private static let gb: Int64 = 1_000_000_000
    private static let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

    private static func root(_ group: EverythingElseGroup, _ path: String, kind: EverythingElseMeasureRoot.Kind = .children) -> EverythingElseMeasureRoot {
        EverythingElseMeasureRoot(group: group, url: URL(fileURLWithPath: path, isDirectory: true), kind: kind, isLockedWithoutAccess: false)
    }

    private static func item(_ path: String, _ bytes: Int64) -> OverviewSizedItem {
        OverviewSizedItem(path: path, bytes: bytes)
    }

    // MARK: Which folders open

    @Test func onlyTheGroupsThatListFoldersOpen() {
        let opening = EverythingElseGroup.allCases.filter(\.opensFolders)
        #expect(opening == [.otherApps, .protectedCaches, .developer, .appData, .documents])
        for group in EverythingElseGroup.allCases {
            let url = Self.home.appendingPathComponent("Documents/Work")
            #expect(EverythingElseFolderOpening.canOpen(url, group: group, access: .full, home: Self.home) == group.opensFolders)
        }
    }

    @Test func aMediaLibraryNeverOpensWhereverItIs() {
        for name in ["Old.photoslibrary", "Photos Library.photoslibrary", "Trip.imovielibrary", "GarageBand", "Show.theater"] {
            let url = Self.home.appendingPathComponent("Documents/Archive/\(name)")
            #expect(!EverythingElseFolderOpening.canOpen(url, group: .documents, access: .full, home: Self.home), Comment(rawValue: name))
        }
    }

    @Test func aLimitedScanOpensOnlyWhereTheWalkMayRead() {
        let addressBook = Self.home.appendingPathComponent("Library/Application Support/AddressBook")
        #expect(EverythingElseFolderOpening.canOpen(addressBook, group: .appData, access: .full, home: Self.home))
        #expect(!EverythingElseFolderOpening.canOpen(addressBook, group: .appData, access: .limited, home: Self.home))
        let work = Self.home.appendingPathComponent("Developer/app")
        #expect(EverythingElseFolderOpening.canOpen(work, group: .developer, access: .limited, home: Self.home))
    }

    // MARK: Counting

    /// A project's `node_modules`, which Dev Tools lists, came out of the
    /// project's tile, so it comes out of the opened project too.
    @Test func whatACategoryCountedStaysOutOfTheOpenedFolder() throws {
        let documents = Self.root(.documents, "/Users/tester/Documents")
        var measurement = EverythingElseMeasurement(access: .full)
        measurement.apply(.measured(EverythingElseMeasuredRoot(
            root: documents,
            folders: [Self.item("/Users/tester/Documents/App", 100 * Self.gb)],
            looseFileBytes: 0
        )))
        measurement.isComplete = true
        let claimedFirst = [Self.item("/Users/tester/Documents/App/node_modules", 30 * Self.gb)]
        let breakdown = EverythingElseBreakdown(measurement: measurement, claimedFirst: claimedFirst, everythingElseBytes: 500 * Self.gb)
        let tile = try #require(breakdown[.documents]?.folders.first)
        #expect(tile.bytes == 70 * Self.gb)

        let contents = EverythingElseFolderContents(
            path: tile.path,
            folders: [
                Self.item("/Users/tester/Documents/App/node_modules", 30 * Self.gb),
                Self.item("/Users/tester/Documents/App/src", 50 * Self.gb)
            ],
            openablePaths: [],
            looseFileBytes: 20 * Self.gb
        )
        let level = EverythingElseFolderLevel(
            folder: tile,
            contents: contents,
            claims: measurement.claims(before: tile.path, claimedFirst: claimedFirst)
        )
        #expect(level.bytes == tile.bytes)
        #expect(level.items.map(\.id) == ["/Users/tester/Documents/App/src", "smaller.documents"])
        #expect(level.items.map(\.bytes) == [50 * Self.gb, 20 * Self.gb])
        #expect(level.items.allSatisfy { $0.group == .documents })
    }

    /// A Steam game counts under Other Apps, so opening Steam's App Data
    /// folder shows only the rest of it.
    @Test func whatAnEarlierGroupCountedStaysOutToo() throws {
        let support = "/Users/tester/Library/Application Support"
        let common = Self.root(.otherApps, "\(support)/Steam/steamapps/common")
        let appSupport = Self.root(.appData, support)
        var measurement = EverythingElseMeasurement(access: .full)
        measurement.apply(.measured(EverythingElseMeasuredRoot(root: common, folders: [
            Self.item("\(support)/Steam/steamapps/common/Game", 40 * Self.gb)
        ], looseFileBytes: 0)))
        measurement.apply(.measured(EverythingElseMeasuredRoot(root: appSupport, folders: [
            Self.item("\(support)/Steam", 50 * Self.gb),
            Self.item("\(support)/Other", 2 * Self.gb)
        ], looseFileBytes: 0)))
        measurement.isComplete = true
        let breakdown = EverythingElseBreakdown(measurement: measurement, claimedFirst: [], everythingElseBytes: 500 * Self.gb)
        let steam = try #require(breakdown[.appData]?.folders.first { $0.path.hasSuffix("/Steam") })
        #expect(steam.bytes == 10 * Self.gb)

        let contents = EverythingElseFolderContents(
            path: steam.path,
            folders: [
                Self.item("\(support)/Steam/steamapps", 45 * Self.gb),
                Self.item("\(support)/Steam/config", 5 * Self.gb)
            ],
            openablePaths: ["\(support)/Steam/steamapps", "\(support)/Steam/config"],
            looseFileBytes: 0
        )
        let claims = measurement.claims(before: steam.path, claimedFirst: [])
        let level = EverythingElseFolderLevel(folder: steam, contents: contents, claims: claims)
        #expect(level.bytes == steam.bytes)
        #expect(level.items.map(\.bytes) == [5 * Self.gb, 5 * Self.gb])

        // One level further down, the same claims still take the game out.
        let steamapps = try #require(level.items.compactMap { item -> EverythingElseFolder? in
            if case .folder(let folder) = item.kind, folder.path.hasSuffix("/steamapps") { return folder }
            return nil
        }.first)
        let inner = EverythingElseFolderContents(
            path: steamapps.path,
            folders: [Self.item("\(support)/Steam/steamapps/common", 44 * Self.gb)],
            openablePaths: [],
            looseFileBytes: 1 * Self.gb
        )
        let innerLevel = EverythingElseFolderLevel(folder: steamapps, contents: inner, claims: claims)
        #expect(innerLevel.bytes == steamapps.bytes)
    }

    @Test func theFolderAboveTheOpenedOneIsNeverClaimed() {
        // The rest-of-Library root's loose files claim `~/Library` itself; a
        // folder inside it must still have its own tiles.
        let library = Self.root(.appData, "/Users/tester/Library", kind: .children)
        var measurement = EverythingElseMeasurement(access: .full)
        measurement.apply(.measured(EverythingElseMeasuredRoot(root: library, folders: [
            Self.item("/Users/tester/Library/Fonts", 3 * Self.gb)
        ], looseFileBytes: 1 * Self.gb)))
        measurement.isComplete = true
        let claims = measurement.claims(before: "/Users/tester/Library/Fonts", claimedFirst: [])
        let folder = EverythingElseFolder(path: "/Users/tester/Library/Fonts", bytes: 3 * Self.gb, measuredBytes: 3 * Self.gb, group: .appData)
        let level = EverythingElseFolderLevel(
            folder: folder,
            contents: EverythingElseFolderContents(
                path: folder.path,
                folders: [Self.item("/Users/tester/Library/Fonts/Big", 3 * Self.gb)],
                openablePaths: [],
                looseFileBytes: 0
            ),
            claims: claims
        )
        #expect(level.bytes == 3 * Self.gb)
    }

    // MARK: The sizer

    @Test func theSizerListsHiddenFoldersAndNeverFollowsALink() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-ee-folder-\(UUID().uuidString)", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-ee-outside-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.removeItem(at: outside)
        }
        let src = base.appendingPathComponent("src", isDirectory: true)
        let git = base.appendingPathComponent(".git", isDirectory: true)
        let library = base.appendingPathComponent("Old.photoslibrary", isDirectory: true)
        for folder in [src, git, library, outside] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data(count: 200_000).write(to: src.appendingPathComponent("a.bin"))
        try Data(count: 300_000).write(to: git.appendingPathComponent("pack"))
        try Data(count: 50_000).write(to: base.appendingPathComponent("notes.txt"))
        try Data(count: 5_000_000).write(to: outside.appendingPathComponent("big.bin"))
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("link"), withDestinationURL: outside)

        let contents = try #require(EverythingElseFolderSizer.contents(
            of: base,
            group: .documents,
            access: .full,
            home: FileManager.default.homeDirectoryForCurrentUser,
            progress: { _ in }
        ))
        let byName = Dictionary(uniqueKeysWithValues: contents.folders.map { (URL(fileURLWithPath: $0.path).lastPathComponent, $0.bytes) })
        #expect(Set(byName.keys) == ["src", ".git", "Old.photoslibrary"])
        #expect((byName["src"] ?? 0) >= 200_000)
        #expect((byName[".git"] ?? 0) >= 300_000)
        // The link is its own few bytes; the folder it points at is not counted.
        #expect(contents.looseFileBytes >= 50_000)
        #expect(contents.looseFileBytes < 1_000_000)
        #expect(contents.totalBytes < 5_000_000)
        // A media library is a tile but never opens.
        let openable = Set(contents.openablePaths.map { URL(fileURLWithPath: $0).lastPathComponent })
        #expect(openable == ["src", ".git"])
    }

    @Test func theSizerReturnsNothingForAFolderItCannotList() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("purge-ee-missing-\(UUID().uuidString)")
        #expect(EverythingElseFolderSizer.contents(of: missing, group: .documents, access: .full, home: Self.home, progress: { _ in }) == nil)
    }
}

/// The store's path down into folders and back up (#437).
@MainActor
@Suite("Everything else folders in the store")
struct EverythingElseFolderStoreTests {
    private let gb: Int64 = 1_000_000_000
    private let base = "/Users/tester/Documents"

    /// A store with one walk done: Documents holds Work (60 GB) and Photos (20 GB).
    private func measuredStore(_ fake: FakeScans) async -> PurgeStore {
        fake.hasAccess = true
        let root = EverythingElseMeasureRoot(group: .documents, url: URL(fileURLWithPath: base, isDirectory: true), kind: .children, isLockedWithoutAccess: false)
        fake.everythingElseEvents = [
            .planned([root]),
            .measured(EverythingElseMeasuredRoot(root: root, folders: [
                OverviewSizedItem(path: "\(base)/Work", bytes: 60 * gb),
                OverviewSizedItem(path: "\(base)/Photos", bytes: 20 * gb)
            ], looseFileBytes: 0)),
            .macOS(14 * gb)
        ]
        fake.everythingElseFolders = [
            "\(base)/Work": EverythingElseFolderContents(
                path: "\(base)/Work",
                folders: [
                    OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 50 * gb),
                    OverviewSizedItem(path: "\(base)/Work/Source", bytes: 8 * gb)
                ],
                openablePaths: ["\(base)/Work/Renders"],
                looseFileBytes: 2 * gb
            ),
            "\(base)/Work/Renders": EverythingElseFolderContents(
                path: "\(base)/Work/Renders",
                folders: [OverviewSizedItem(path: "\(base)/Work/Renders/2023", bytes: 50 * gb)],
                openablePaths: [],
                looseFileBytes: 0
            )
        ]
        let store = fake.makeStore()
        store.showEverythingElsePage()
        await store.waitUntilEverythingElseSettled()
        #expect(store.everythingElsePhase == .ready)
        return store
    }

    private func tile(_ store: PurgeStore, _ name: String) throws -> EverythingElseFolder {
        let breakdown = try #require(store.everythingElseBreakdown(totalBytes: 1_000 * gb, freeBytes: 100 * gb, trashBytes: 0))
        return try #require(breakdown[.documents]?.folders.first { $0.path.hasSuffix("/\(name)") })
    }

    private func child(_ level: EverythingElseFolderLevel?, _ name: String) throws -> EverythingElseFolder {
        let level = try #require(level)
        return try #require(level.items.compactMap { item -> EverythingElseFolder? in
            if case .folder(let folder) = item.kind, folder.path.hasSuffix("/\(name)") { return folder }
            return nil
        }.first)
    }

    @Test func openingAFolderSizesItThenGoingBackUpKeepsWhatWasSized() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        #expect(store.everythingElsePhase == .ready)
        let work = try tile(store, "Work")
        #expect(store.everythingElseCanOpen(work))

        store.openEverythingElseFolder(work)
        // A quick sizing puts the folder on the map with its tiles, never
        // without them.
        #expect(await eventually { !store.everythingElseOpenFolders.isEmpty })
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work"])
        #expect(store.everythingElseOpenLevel() != nil)
        #expect(store.everythingElseFolderSizing == nil)
        #expect(fake.everythingElseFolderRequests.map(\.path) == ["\(base)/Work"])
        #expect(fake.everythingElseFolderRequests.map(\.access) == [.full])
        let level = try #require(store.everythingElseOpenLevel())
        #expect(level.bytes == work.bytes)

        // Only a folder the sizing found it could open goes further.
        let renders = try child(level, "Renders")
        let source = try child(level, "Source")
        #expect(store.everythingElseCanOpen(renders))
        #expect(!store.everythingElseCanOpen(source))
        store.openEverythingElseFolder(source)
        #expect(store.everythingElseOpenFolders.count == 1)

        // Renders holds one folder, but it can't open, so the path stops here.
        store.openEverythingElseFolder(renders)
        #expect(await eventually { store.everythingElseOpenLevel()?.folder.path == "\(base)/Work/Renders" })
        #expect(store.everythingElseOpenFolders.count == 2)
        #expect(store.everythingElseOpenLevel()?.items.count == 1)

        // Back up one, then into Renders again: no second sizing.
        store.closeEverythingElseFolders(keeping: 1)
        #expect(store.everythingElseOpenLevel()?.folder.path == "\(base)/Work")
        store.openEverythingElseFolder(renders)
        #expect(store.everythingElseOpenLevel()?.folder.path == "\(base)/Work/Renders")
        #expect(fake.everythingElseFolderRequests.count == 2)

        store.closeEverythingElseFolders(keeping: 0)
        #expect(store.everythingElseOpenFolders.isEmpty)
        #expect(store.everythingElseOpenLevel() == nil)
        fake.cleanUp()
    }

    /// A slow sizing leaves the map alone for a moment, then opens the folder
    /// as one tile under the glass until its tiles land.
    @Test func aSlowSizingOpensTheFolderAfterAMoment() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.holdsEverythingElseFolders = true
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(store.everythingElseOpenFolders.isEmpty)
        #expect(store.everythingElseFolderSizing?.path == "\(base)/Work")
        #expect(await eventually { !store.everythingElseOpenFolders.isEmpty })
        #expect(store.everythingElseOpenLevel() == nil)
        fake.finishHeldEverythingElseFolders()
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work"])
        fake.cleanUp()
    }

    /// A folder whose content is nearly all one folder that opens is passed
    /// through, so `Metadata/CoreSpotlight` is one click. Going back up never
    /// stops at the folder passed through: its level is one tile filling the
    /// map, with nothing to zoom back out to.
    @Test func aFolderHoldingOneFolderOpensThroughToIt() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.everythingElseFolders["\(base)/Photos"] = EverythingElseFolderContents(
            path: "\(base)/Photos",
            folders: [OverviewSizedItem(path: "\(base)/Photos/Library", bytes: 20 * gb)],
            openablePaths: ["\(base)/Photos/Library"],
            // A `.DS_Store`'s worth of loose files doesn't stop it.
            looseFileBytes: 8_192
        )
        fake.everythingElseFolders["\(base)/Photos/Library"] = EverythingElseFolderContents(
            path: "\(base)/Photos/Library",
            folders: [
                OverviewSizedItem(path: "\(base)/Photos/Library/2024", bytes: 12 * gb),
                OverviewSizedItem(path: "\(base)/Photos/Library/2025", bytes: 8 * gb)
            ],
            openablePaths: [],
            looseFileBytes: 0
        )
        store.openEverythingElseFolder(try tile(store, "Photos"))
        #expect(await eventually { !store.everythingElseOpenFolders.isEmpty })
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Photos", "\(base)/Photos/Library"])
        #expect(store.everythingElseOpenLevel()?.items.count == 2)
        #expect(fake.everythingElseFolderRequests.map(\.path) == ["\(base)/Photos", "\(base)/Photos/Library"])

        #expect(store.everythingElsePassedThroughFolders() == ["\(base)/Photos"])

        store.closeEverythingElseFolders(keeping: 1)
        #expect(store.everythingElseOpenFolders.isEmpty)

        // Opening it again passes through again, from what was sized.
        store.openEverythingElseFolder(try tile(store, "Photos"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 })
        #expect(fake.everythingElseFolderRequests.count == 2)

        // A new walk runs behind the open folders: they stay open, and the
        // first still passes through, claimed against the new figures.
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseAccesses.count == 2 && isIdle(store) })
        #expect(store.everythingElsePhase == .ready)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Photos", "\(base)/Photos/Library"])
        #expect(store.everythingElsePassedThroughFolders() == ["\(base)/Photos"])
        fake.cleanUp()
    }

    /// Excluding the one folder a folder held stops it passing through, and
    /// the excluded folder's space stays in the level, in its loose files, so
    /// the level still adds up to the tile that was opened.
    @Test func excludingTheFolderPassedThroughToKeepsTheLevelWhole() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.everythingElseFolders["\(base)/Photos"] = EverythingElseFolderContents(
            path: "\(base)/Photos",
            folders: [OverviewSizedItem(path: "\(base)/Photos/Library", bytes: 20 * gb)],
            openablePaths: ["\(base)/Photos/Library"],
            looseFileBytes: 0
        )
        fake.everythingElseFolders["\(base)/Photos/Library"] = EverythingElseFolderContents(
            path: "\(base)/Photos/Library",
            folders: [OverviewSizedItem(path: "\(base)/Photos/Library/2024", bytes: 20 * gb)],
            openablePaths: [],
            looseFileBytes: 0
        )
        let photos = try tile(store, "Photos")
        store.openEverythingElseFolder(photos)
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 })
        #expect(store.everythingElsePassedThroughFolders() == ["\(base)/Photos"])

        // Photos was passed through, so going up from Library goes past it.
        let library = try #require(store.everythingElseOpenFolders.last)
        store.hideFromEverythingElse(library)
        #expect(store.everythingElseOpenFolders.isEmpty)

        // Opened again, it no longer passes through: Library has no tile.
        store.openEverythingElseFolder(try tile(store, "Photos"))
        #expect(await eventually { !store.everythingElseOpenFolders.isEmpty })
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Photos"])
        #expect(store.everythingElsePassedThroughFolders().isEmpty)
        let level = try #require(store.everythingElseOpenLevel())
        #expect(level.bytes == photos.bytes)
        #expect(level.excludedFolderCount == 1)
        #expect(level.items.count == 1)
        if case .smaller(let count, _) = level.items.first?.kind {
            #expect(count == 0)
        } else {
            Issue.record("the excluded folder's space should be in the loose files row")
        }
        fake.cleanUp()
    }

    /// A folder with folders inside that a limited scan could not read is
    /// never passed through, so its note that they need Full Disk Access shows.
    @Test func aFolderWithLockedFoldersIsNeverPassedThrough() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.everythingElseFolders["\(base)/Photos"] = EverythingElseFolderContents(
            path: "\(base)/Photos",
            folders: [OverviewSizedItem(path: "\(base)/Photos/Library", bytes: 20 * gb)],
            openablePaths: ["\(base)/Photos/Library"],
            looseFileBytes: 0,
            lockedFolderCount: 2
        )
        store.openEverythingElseFolder(try tile(store, "Photos"))
        #expect(await eventually { !store.everythingElseOpenFolders.isEmpty })
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Photos"])
        #expect(store.everythingElseOpenLevel()?.lockedFolderCount == 2)
        #expect(fake.everythingElseFolderRequests.map(\.path) == ["\(base)/Photos"])
        fake.cleanUp()
    }

    @Test func goingBackUpStopsASizingThatIsStillRunning() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.holdsEverythingElseFolders = true
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(store.everythingElseFolderSizing?.path == "\(base)/Work")
        #expect(await eventually { store.everythingElseFolderSizing?.fraction == 0.5 })

        store.closeEverythingElseFolders(keeping: 0)
        #expect(store.everythingElseFolderSizing == nil)
        fake.finishHeldEverythingElseFolders()
        try await Task.sleep(nanoseconds: 100_000_000)
        // The stopped sizing's answer is dropped, so opening again sizes again.
        #expect(store.everythingElseFolderContents.isEmpty)
        #expect(store.everythingElseOpenFolders.isEmpty)
        fake.cleanUp()
    }

    @Test func aFolderThatCannotBeReadClosesAgain() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Photos"))
        #expect(await eventually { fake.everythingElseFolderRequests.count == 1 && store.everythingElseFolderSizing == nil })
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(store.everythingElseOpenFolders.isEmpty)
        #expect(fake.everythingElseFolderRequests.map(\.path) == ["\(base)/Photos"])
        fake.cleanUp()
    }

    @Test func aNewWalkKeepsTheOpenFolderAndForgetsTheOthers() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        // A folder opened and closed again keeps its sizes for this walk only.
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        store.closeEverythingElseFolders(keeping: 0)
        #expect(store.everythingElseFolderContents.keys.sorted() == ["\(base)/Work"])
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseAccesses.count == 2 && isIdle(store) })
        #expect(store.everythingElseFolderContents.isEmpty)

        // The walk runs behind an open folder, which stays open and is
        // claimed against the new figures once they land.
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        // Work shrank on disk since it was opened: the new walk measures it
        // at 50 GB, and sizes it again, so its tiles add up to its new tile.
        let root = EverythingElseMeasureRoot(group: .documents, url: URL(fileURLWithPath: base, isDirectory: true), kind: .children, isLockedWithoutAccess: false)
        fake.everythingElseEvents = [
            .planned([root]),
            .measured(EverythingElseMeasuredRoot(root: root, folders: [
                OverviewSizedItem(path: "\(base)/Work", bytes: 50 * gb),
                OverviewSizedItem(path: "\(base)/Photos", bytes: 20 * gb)
            ], looseFileBytes: 0)),
            .macOS(14 * gb)
        ]
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [
                OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 40 * gb),
                OverviewSizedItem(path: "\(base)/Work/Source", bytes: 8 * gb)
            ],
            openablePaths: ["\(base)/Work/Renders"],
            looseFileBytes: 2 * gb
        )
        let requestsBefore = fake.everythingElseFolderRequests.count
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseAccesses.count == 3 && isIdle(store) })
        #expect(await eventually {
            store.everythingElseFolderContents["\(base)/Work"]?.folders.first?.bytes == 40 * gb
        })
        #expect(fake.everythingElseFolderRequests.count == requestsBefore + 1)
        #expect(store.everythingElsePhase == .ready)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work"])
        #expect(store.everythingElseFolderContents.keys.sorted() == ["\(base)/Work"])
        let level = try #require(store.everythingElseOpenLevel())
        #expect(try tile(store, "Work").bytes == 50 * gb)
        #expect(level.bytes == 50 * gb)

        // Closing Work while the next walk sizes it again drops that sizing,
        // and its contents from the walk before go: reopening sizes it again.
        fake.everythingElseEvents = [
            .planned([root]),
            .measured(EverythingElseMeasuredRoot(root: root, folders: [
                OverviewSizedItem(path: "\(base)/Work", bytes: 45 * gb),
                OverviewSizedItem(path: "\(base)/Photos", bytes: 20 * gb)
            ], looseFileBytes: 0)),
            .macOS(14 * gb)
        ]
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 40 * gb)],
            openablePaths: ["\(base)/Work/Renders"],
            looseFileBytes: 5 * gb
        )
        fake.holdsEverythingElseFolders = true
        let requestsBeforeHeld = fake.everythingElseFolderRequests.count
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requestsBeforeHeld + 1 })
        store.closeEverythingElseFolders(keeping: 0)
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        #expect(await eventually { isIdle(store) })
        #expect(store.everythingElseFolderContents["\(base)/Work"] == nil)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        #expect(fake.everythingElseFolderRequests.count == requestsBeforeHeld + 2)
        #expect(try tile(store, "Work").bytes == 45 * gb)
        #expect(store.everythingElseOpenLevel()?.bytes == 45 * gb)

        // Work can't be read when the next walk sizes it again: it closes,
        // with Renders open under it, rather than keep tiles that add up to
        // the old figure, and neither keeps its old contents.
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 && store.everythingElseOpenLevel() != nil })
        #expect(store.everythingElseFolderContents["\(base)/Work/Renders"] != nil)
        fake.everythingElseFolders["\(base)/Work"] = nil
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseAccesses.count == 5 && isIdle(store) })
        #expect(await eventually { store.everythingElseOpenFolders.isEmpty })
        #expect(store.everythingElseFolderContents["\(base)/Work"] == nil)
        #expect(store.everythingElseFolderContents["\(base)/Work/Renders"] == nil)
        #expect(store.everythingElseOpenLevel() == nil)
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 40 * gb)],
            openablePaths: ["\(base)/Work/Renders"],
            looseFileBytes: 10 * gb
        )

        // Leaving the page and coming back also starts at the whole map.
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        store.showOverviewSummary()
        store.showEverythingElsePage()
        #expect(store.everythingElseOpenFolders.isEmpty)
        fake.cleanUp()
    }

    /// However the sizing after a walk is stopped, the folders it had not
    /// sized again keep their old contents marked stale, and reopening one
    /// sizes it, so its tiles add up to the new figures.
    @Test(.tags(.goodTest)) func aStoppedSizingLeavesFoldersToSizeAgain() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let root = EverythingElseMeasureRoot(group: .documents, url: URL(fileURLWithPath: base, isDirectory: true), kind: .children, isLockedWithoutAccess: false)
        func walk(work: Int64) -> [EverythingElseMeasureEvent] {
            [
                .planned([root]),
                .measured(EverythingElseMeasuredRoot(root: root, folders: [
                    OverviewSizedItem(path: "\(base)/Work", bytes: work * gb),
                    OverviewSizedItem(path: "\(base)/Photos", bytes: 20 * gb)
                ], looseFileBytes: 0)),
                .macOS(14 * gb)
            ]
        }
        let renders = "\(base)/Work/Renders"

        // A folder closed under one that stays open: Renders is sized first
        // (#527), closed while held, so that sizing is thrown away; Work is
        // sized after it, and Renders' old sizes go when the walk lands.
        store.openEverythingElseFolder(try tile(store, "Work"))
        await store.waitForEverythingElseFolderSizing()
        #expect(store.everythingElseOpenLevel() != nil)
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        await store.waitForEverythingElseFolderSizing()
        #expect(store.everythingElseOpenFolders.count == 2)
        #expect(store.everythingElseOpenLevel() != nil)
        fake.everythingElseEvents = walk(work: 55)
        fake.everythingElseFolders[renders] = EverythingElseFolderContents(
            path: renders,
            folders: [OverviewSizedItem(path: "\(renders)/2023", bytes: 45 * gb)],
            openablePaths: [],
            looseFileBytes: 0
        )
        fake.holdsEverythingElseFolders = true
        var requests = fake.everythingElseFolderRequests.count
        store.measureEverythingElseAgain()
        await fake.until { fake.everythingElseFolderRequests.count == requests + 1 }
        #expect(fake.everythingElseFolderRequests.last?.path == renders)
        store.closeEverythingElseFolders(keeping: 1)
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        await store.waitUntilEverythingElseSettled()
        #expect(isIdle(store))
        #expect(!store.everythingElseStaleContents.contains("\(base)/Work"))
        #expect(fake.everythingElseFolderRequests.count == requests + 2)
        #expect(store.everythingElseFolderContents[renders] == nil)
        requests = fake.everythingElseFolderRequests.count
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        await store.waitForEverythingElseFolderSizing()
        #expect(store.everythingElseOpenFolders.count == 2)
        #expect(!store.everythingElseStaleContents.contains(renders))
        #expect(fake.everythingElseFolderRequests.count == requests + 1)
        #expect(store.everythingElseFolderContents[renders]?.folders.first?.bytes == 45 * gb)
        store.closeEverythingElseFolders(keeping: 0)

        // Work is sized again before a walk (#527), and the walk is stopped:
        // Work keeps its new tiles, the map keeps the walk it showed with
        // what changed under Work carried in, and Work is not sized a third
        // time.
        store.openEverythingElseFolder(try tile(store, "Work"))
        await store.waitForEverythingElseFolderSizing()
        #expect(store.everythingElseOpenLevel() != nil)
        fake.everythingElseEvents = walk(work: 48)
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [OverviewSizedItem(path: renders, bytes: 40 * gb)],
            openablePaths: [renders],
            looseFileBytes: 8 * gb
        )
        fake.holdsEverythingElseFolders = true
        fake.holdsEverythingElse = true
        requests = fake.everythingElseFolderRequests.count
        let walks = fake.everythingElseAccesses.count
        store.measureEverythingElseAgain()
        await fake.until { fake.everythingElseFolderRequests.count == requests + 1 }
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        await fake.until { fake.everythingElseAccesses.count == walks + 1 }
        store.stopEverythingElse()
        fake.holdsEverythingElse = false
        fake.finishHeldEverythingElse()
        await store.waitUntilEverythingElseSettled()
        #expect(isIdle(store))
        #expect(fake.everythingElseFolderRequests.count == requests + 1)
        #expect(store.everythingElseStaleContents.isEmpty)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work"])
        // Work was sized at 60 GB and is 48 GB now: its tile drops 12 GB from
        // the walk's 55 GB.
        #expect(try tile(store, "Work").bytes == 43 * gb)
        #expect(store.everythingElseFolderContents["\(base)/Work"]?.looseFileBytes == 8 * gb)

        // Closed while it is sized before the walk, Work's new sizes are not
        // taken, its old ones go when the walk lands, and reopening sizes it
        // again.
        fake.holdsEverythingElseFolders = true
        requests = fake.everythingElseFolderRequests.count
        store.measureEverythingElseAgain()
        await fake.until { fake.everythingElseFolderRequests.count == requests + 1 }
        store.closeEverythingElseFolders(keeping: 0)
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        await store.waitUntilEverythingElseSettled()
        #expect(isIdle(store))
        #expect(store.everythingElseFolderContents["\(base)/Work"] == nil)
        #expect(try tile(store, "Work").bytes == 48 * gb)
        // Reopened with a slow sizing, Work opens past the grace period with
        // no level, so the map shows its placeholder under the glass, never
        // the old tiles, and takes the new ones when the sizing lands.
        fake.holdsEverythingElseFolders = true
        requests = fake.everythingElseFolderRequests.count
        store.openEverythingElseFolder(try tile(store, "Work"))
        await fake.until { fake.everythingElseFolderRequests.count == requests + 1 }
        await store.waitForEverythingElseOpenGrace()
        #expect(store.everythingElseOpenFolders.count == 1)
        #expect(fake.everythingElseFolderRequests.count == requests + 1)
        #expect(store.everythingElseFolderContents["\(base)/Work"] == nil)
        #expect(store.everythingElseOpenLevel() == nil)
        #expect(store.everythingElseFolderSizing?.path == "\(base)/Work")
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        await store.waitForEverythingElseFolderSizing()
        #expect(store.everythingElseOpenLevel()?.bytes == 48 * gb)
        fake.cleanUp()
    }

    /// The first walk has no map to open folders on: they open once it lands.
    @Test func nothingOpensWhileTheFirstWalkRuns() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = try tile(store, "Work")
        store.stopEverythingElse()
        store.everythingElseMeasurement = nil
        fake.holdsEverythingElse = true
        store.measureEverythingElseAgain()
        #expect(await eventually { store.everythingElsePhase == .measuring })
        store.openEverythingElseFolder(work)
        #expect(store.everythingElseOpenFolders.isEmpty)
        #expect(fake.everythingElseFolderRequests.isEmpty)
        fake.cleanUp()
    }

    /// A new walk behind a finished map leaves the map usable.
    @Test func aFolderOpensWhileANewWalkRunsBehindTheMap() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = try tile(store, "Work")
        fake.holdsEverythingElse = true
        store.measureEverythingElseAgain()
        #expect(await eventually { store.everythingElsePhase == .refreshing && store.scanQueue.active == .everythingElse })
        store.openEverythingElseFolder(work)
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        #expect(fake.everythingElseFolderRequests.map(\.path) == ["\(base)/Work"])
        fake.cleanUp()
    }

    /// Measure again with folders open (#527): the folder on screen is sized
    /// again first, then the folder above it, and each shows its new tiles
    /// before the walk starts. Once the walk lands, neither is sized a second
    /// time.
    @Test func measureAgainSizesTheOpenFoldersBeforeTheWalk() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let renders = "\(base)/Work/Renders"
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 && store.everythingElseOpenLevel() != nil })

        // 20 GB of 2023 went to the Trash in Finder.
        fake.everythingElseFolders[renders] = EverythingElseFolderContents(
            path: renders,
            folders: [OverviewSizedItem(path: "\(renders)/2023", bytes: 30 * gb)],
            openablePaths: [],
            looseFileBytes: 0
        )
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [
                OverviewSizedItem(path: renders, bytes: 30 * gb),
                OverviewSizedItem(path: "\(base)/Work/Source", bytes: 8 * gb)
            ],
            openablePaths: [renders],
            looseFileBytes: 2 * gb
        )
        let root = EverythingElseMeasureRoot(group: .documents, url: URL(fileURLWithPath: base, isDirectory: true), kind: .children, isLockedWithoutAccess: false)
        fake.everythingElseEvents = [
            .planned([root]),
            .measured(EverythingElseMeasuredRoot(root: root, folders: [
                OverviewSizedItem(path: "\(base)/Work", bytes: 40 * gb),
                OverviewSizedItem(path: "\(base)/Photos", bytes: 20 * gb)
            ], looseFileBytes: 0)),
            .macOS(14 * gb)
        ]

        // Each sizing is held, so the order can be read one step at a time.
        fake.holdsEverythingElseFolders = true
        fake.holdsEverythingElse = true
        let requests = fake.everythingElseFolderRequests.count
        let walks = fake.everythingElseAccesses.count
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(fake.everythingElseFolderRequests.last?.path == renders)
        #expect(fake.everythingElseAccesses.count == walks)
        #expect(store.everythingElsePhase == .refreshing)

        // Renders lands while Work is sized and the walk has not started.
        fake.finishHeldEverythingElseFolders()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 2 })
        #expect(fake.everythingElseFolderRequests.last?.path == "\(base)/Work")
        #expect(store.everythingElseFolderContents[renders]?.folders.first?.bytes == 30 * gb)
        #expect(store.everythingElseOpenLevel()?.items.first?.bytes == 30 * gb)
        #expect(fake.everythingElseAccesses.count == walks)

        // Work lands, then the walk starts behind the map.
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        #expect(await eventually { fake.everythingElseAccesses.count == walks + 1 })
        #expect(store.everythingElseFolderContents["\(base)/Work"]?.folders.first?.bytes == 30 * gb)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work", renders])
        // The map still shows the walk before until the new one lands, with
        // the 20 GB that went from Work already taken off.
        #expect(try tile(store, "Work").bytes == 40 * gb)

        fake.holdsEverythingElse = false
        fake.finishHeldEverythingElse()
        #expect(await eventually { isIdle(store) })
        #expect(fake.everythingElseFolderRequests.count == requests + 2)
        #expect(store.everythingElseStaleContents.isEmpty)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work", renders])
        #expect(try tile(store, "Work").bytes == 40 * gb)
        #expect(store.everythingElseOpenLevel()?.bytes == 30 * gb)
        fake.cleanUp()
    }

    /// Stop while the open folders are sized again before the walk: the walk
    /// never starts, the folder being sized stays open with the tiles it had
    /// (a stopped sizing is not a folder that can't be read), and the map
    /// keeps the walk it showed.
    @Test func stoppingWhileTheOpenFolderIsSizedStartsNoWalk() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        let before = store.everythingElseFolderContents["\(base)/Work"]

        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 10 * gb)],
            openablePaths: ["\(base)/Work/Renders"],
            looseFileBytes: 0
        )
        fake.holdsEverythingElseFolders = true
        let requests = fake.everythingElseFolderRequests.count
        let walks = fake.everythingElseAccesses.count
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        store.stopEverythingElse()
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        #expect(await eventually { isIdle(store) })
        #expect(fake.everythingElseAccesses.count == walks)
        #expect(store.everythingElsePhase == .ready)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work"])
        #expect(store.everythingElseFolderContents["\(base)/Work"] == before)
        #expect(try tile(store, "Work").bytes == 60 * gb)

        // Nor does it read as unreadable when the sizing finds nothing.
        fake.everythingElseFolders["\(base)/Work"] = nil
        fake.holdsEverythingElseFolders = true
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 2 })
        store.stopEverythingElse()
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        #expect(await eventually { isIdle(store) })
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work"])
        #expect(store.everythingElseFolderContents["\(base)/Work"] == before)
        fake.cleanUp()
    }

    /// Going back up while the open folder is sized before the walk: the walk
    /// starts at once, without waiting for a sizing nobody will see, and that
    /// sizing's result is dropped when it comes. Stop is just as quick.
    @Test func closingTheFolderSizedBeforeTheWalkStartsTheWalkAtOnce() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        let before = store.everythingElseFolderContents["\(base)/Work"]
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [
                OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 10 * gb),
                OverviewSizedItem(path: "\(base)/Work/Source", bytes: 8 * gb)
            ],
            openablePaths: ["\(base)/Work/Renders"],
            looseFileBytes: 0
        )

        // The sizing is held and never released until the end.
        fake.holdsEverythingElseFolders = true
        var requests = fake.everythingElseFolderRequests.count
        var walks = fake.everythingElseAccesses.count
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(fake.everythingElseAccesses.count == walks)
        store.closeEverythingElseFolders(keeping: 0)
        #expect(await eventually { fake.everythingElseAccesses.count == walks + 1 })
        #expect(await eventually { isIdle(store) })
        #expect(store.everythingElseOpenFolders.isEmpty)
        #expect(store.everythingElsePreSizing == nil)

        // Stop while the sizing is held: the page is idle again with the
        // hold still in place, and Work keeps the tiles it had.
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        let reopened = try #require(store.everythingElseFolderContents["\(base)/Work"])
        #expect(reopened.folders.first?.bytes == 10 * gb)
        fake.everythingElseFolders["\(base)/Work"] = before
        fake.holdsEverythingElseFolders = true
        requests = fake.everythingElseFolderRequests.count
        walks = fake.everythingElseAccesses.count
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        store.stopEverythingElse()
        #expect(await eventually { isIdle(store) })
        #expect(fake.everythingElseAccesses.count == walks)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work"])
        #expect(store.everythingElseFolderContents["\(base)/Work"] == reopened)

        // A held sizing released late changes nothing.
        fake.everythingElseFolders["\(base)/Work"] = nil
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(store.everythingElseOpenFolders.map(\.path) == ["\(base)/Work"])
        #expect(store.everythingElseFolderContents["\(base)/Work"] == reopened)
        fake.cleanUp()
    }

    // MARK: Following changes on disk (#527)

    /// One watch, on the outermost open folder, which covers the folders
    /// opened below it. Back on the whole map, nothing is watched.
    @Test func theWatchFollowsTheOutermostOpenFolder() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        #expect(fake.watchedFolderRequests.isEmpty)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        #expect(fake.watchedFolderRequests == ["\(base)/Work"])
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 })
        #expect(fake.watchedFolderRequests == ["\(base)/Work"])
        #expect(fake.activeFolderWatch?.path == "\(base)/Work")
        store.closeEverythingElseFolders(keeping: 1)
        #expect(fake.activeFolderWatch?.path == "\(base)/Work")
        store.closeEverythingElseFolders(keeping: 0)
        #expect(fake.activeFolderWatch == nil)
        #expect(store.everythingElseFolderWatch == nil)
        fake.cleanUp()
    }

    /// A watch that could not start is not kept: opening the next folder
    /// tries again.
    @Test func aWatchThatFailsToStartIsTriedAgain() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.failsFolderWatch = true
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        #expect(fake.watchedFolderRequests == ["\(base)/Work"])
        #expect(store.everythingElseFolderWatch == nil)
        fake.failsFolderWatch = false
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 })
        #expect(fake.watchedFolderRequests == ["\(base)/Work", "\(base)/Work"])
        #expect(store.everythingElseFolderWatch?.path == "\(base)/Work")
        #expect(fake.activeFolderWatch != nil)
        fake.cleanUp()
    }

    /// A folder deleted inside the folder on screen: it is sized again and
    /// its new tiles show, without Measure again. A second change right after
    /// waits out the gap rather than sizing it again at once.
    @Test func aChangeInTheFolderOnScreenSizesItAgain() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        // Source went to the Trash in Finder.
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 50 * gb)],
            openablePaths: ["\(base)/Work/Renders"],
            looseFileBytes: 2 * gb
        )
        let requests = fake.everythingElseFolderRequests.count
        let walks = fake.everythingElseAccesses.count
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(base)/Work"]))
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(await eventually { store.everythingElseFolderContents["\(base)/Work"]?.folders.count == 1 })
        #expect(store.everythingElseOpenLevel()?.items.contains { $0.bytes == 8 * gb } == false)
        #expect(store.everythingElseStaleContents.isEmpty)
        #expect(fake.everythingElseAccesses.count == walks)

        #expect(await eventually { store.everythingElseLastWatchResize != nil })
        let firstEnded = try #require(store.everythingElseLastWatchResize)
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(base)/Work"]))
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 2 })
        let second = try #require(fake.everythingElseFolderRequestTimes.last)
        #expect(firstEnded.duration(to: second) >= PurgeStore.everythingElseWatchInterval)
        fake.cleanUp()
    }

    /// A change deep down marks every folder on the path above it. The folder
    /// on screen is sized again at once, the folder above it only when the
    /// map goes back up to it. A change in the folder above leaves the folder
    /// on screen alone.
    @Test func aChangeBelowIsSizedWhenTheMapGoesBackUp() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let renders = "\(base)/Work/Renders"
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 && store.everythingElseOpenLevel() != nil })

        // A change in Work itself, beside Renders: Work is stale, Renders is not.
        var requests = fake.everythingElseFolderRequests.count
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(base)/Work"]))
        #expect(store.everythingElseStaleContents == ["\(base)/Work"])
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fake.everythingElseFolderRequests.count == requests)

        // 30 GB of 2023 deleted, under Renders.
        fake.everythingElseFolders[renders] = EverythingElseFolderContents(
            path: renders,
            folders: [OverviewSizedItem(path: "\(renders)/2023", bytes: 20 * gb)],
            openablePaths: [],
            looseFileBytes: 0
        )
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [
                OverviewSizedItem(path: renders, bytes: 20 * gb),
                OverviewSizedItem(path: "\(base)/Work/Source", bytes: 8 * gb)
            ],
            openablePaths: [renders],
            looseFileBytes: 2 * gb
        )
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(renders)/2023"]))
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(fake.everythingElseFolderRequests.last?.path == renders)
        #expect(await eventually { store.everythingElseOpenLevel()?.bytes == 20 * gb })
        #expect(store.everythingElseStaleContents == ["\(base)/Work"])

        requests = fake.everythingElseFolderRequests.count
        store.closeEverythingElseFolders(keeping: 1)
        #expect(await eventually(timeout: 5) { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(fake.everythingElseFolderRequests.last?.path == "\(base)/Work")
        #expect(await eventually { store.everythingElseStaleContents.isEmpty })
        #expect(store.everythingElseFolderContents["\(base)/Work"]?.folders.first?.bytes == 20 * gb)
        fake.cleanUp()
    }

    /// A change that comes in while the folder on screen is being sized is
    /// not cleared when that sizing lands: the folder is sized again. The gap
    /// before that counts from when the slow sizing ended, not when it began.
    @Test func aChangeDuringASizingIsSizedAgainAfterTheGap() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = "\(base)/Work"
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        let requests = fake.everythingElseFolderRequests.count
        // Source went: the sizing that change asks for is held, as a slow one.
        let withoutSource = EverythingElseFolderContents(
            path: work,
            folders: [OverviewSizedItem(path: "\(work)/Renders", bytes: 50 * gb)],
            openablePaths: ["\(work)/Renders"],
            looseFileBytes: 2 * gb
        )
        fake.everythingElseFolders[work] = withoutSource
        fake.holdsEverythingElseFolders = true
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: [work]))
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        // Renders goes too while that sizing reads, after it counted Renders.
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: [work]))
        // Longer than the gap, so a gap counted from when this sizing began
        // would be over by the time it ends.
        try await Task.sleep(for: PurgeStore.everythingElseWatchInterval + .milliseconds(100))
        let released = ContinuousClock.now
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        #expect(await eventually { store.everythingElseFolderContents[work] == withoutSource })
        // The folder is still stale, so it is sized again, but not at once.
        #expect(store.everythingElseStaleContents.contains(work))
        fake.everythingElseFolders[work] = EverythingElseFolderContents(
            path: work, folders: [], openablePaths: [], looseFileBytes: 2 * gb
        )
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 2 })
        let second = try #require(fake.everythingElseFolderRequestTimes.last)
        #expect(released.duration(to: second) >= PurgeStore.everythingElseWatchInterval)
        #expect(await eventually { store.everythingElseFolderContents[work]?.folders.isEmpty == true })
        #expect(await eventually { store.everythingElseStaleContents.isEmpty })
        fake.cleanUp()
    }

    /// A change in a folder still on its first sizing: once that sizing
    /// lands, the folder is sized again.
    @Test func aChangeDuringTheFirstSizingIsNotLost() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = "\(base)/Work"
        fake.holdsEverythingElseFolders = true
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { fake.everythingElseFolderRequests.last?.path == work })
        let requests = fake.everythingElseFolderRequests.count
        #expect(await eventually { fake.activeFolderWatch != nil })
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: [work]))
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        #expect(await eventually(timeout: 5) { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(fake.everythingElseFolderRequests.last?.path == work)
        #expect(await eventually { store.everythingElseStaleContents.isEmpty })
        fake.cleanUp()
    }

    /// The folder on screen moved to the Trash in Finder, with the folder
    /// above it open: FSEvents reports only a change in that folder. The
    /// folder on screen is found gone and closes.
    @Test func anOpenFolderTrashedFromTheFolderAboveCloses() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let renders = "\(base)/Work/Renders"
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 && store.everythingElseOpenLevel() != nil })
        let requests = fake.everythingElseFolderRequests.count
        fake.missingFolders = [renders]
        fake.everythingElseFolders[renders] = nil
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(base)/Work"]))
        #expect(store.everythingElseStaleContents.contains(renders))
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(fake.everythingElseFolderRequests.last?.path == renders)
        #expect(await eventually { store.everythingElseOpenFolders.count == 1 })
        #expect(store.everythingElseFolderContents[renders] == nil)
        fake.cleanUp()
    }

    /// A change while Measure again sizes the open folder before its walk:
    /// no second sizing runs beside it. Once those sizings are done, the
    /// folder is sized again.
    @Test func aChangeDuringTheSizingBeforeAWalkWaitsForIt() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = "\(base)/Work"
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        let requests = fake.everythingElseFolderRequests.count
        fake.holdsEverythingElseFolders = true
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(store.everythingElsePreSizing != nil)
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: [work]))
        try await Task.sleep(for: .milliseconds(500))
        #expect(fake.everythingElseFolderRequests.count == requests + 1)
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        // Sized again after the walk or by the watch, whichever comes first.
        #expect(await eventually(timeout: 5) { fake.everythingElseFolderRequests.count >= requests + 2 })
        #expect(fake.everythingElseFolderRequests.last?.path == work)
        #expect(await eventually { isIdle(store) && store.everythingElseStaleContents.isEmpty })
        fake.cleanUp()
    }

    /// A change while another tab shows: nothing is read until the page
    /// shows again, and then the folder on screen is sized again.
    @Test func aChangeWhileThePageIsAwayWaitsForThePage() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        store.selectedTab = .largeFiles
        let requests = fake.everythingElseFolderRequests.count
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(base)/Work"]))
        #expect(store.everythingElseStaleContents == ["\(base)/Work"])
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fake.everythingElseFolderRequests.count == requests)
        // The Overview summary is out of sight too.
        store.selectedTab = .overview
        store.showOverviewSummary()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fake.everythingElseFolderRequests.count == requests)
        store.overviewPage = .everythingElse
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(await eventually { store.everythingElseStaleContents.isEmpty })
        fake.cleanUp()
    }

    /// A change in a folder sized just before a walk, while the walk runs:
    /// the walk landing sizes it again rather than trust the earlier sizing.
    @Test func aChangeDuringTheWalkIsNotLostWhenItLands() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        fake.holdsEverythingElse = true
        let requests = fake.everythingElseFolderRequests.count
        let walks = fake.everythingElseAccesses.count
        store.measureEverythingElseAgain()
        // Work is sized before the walk, then the walk is held.
        #expect(await eventually { fake.everythingElseAccesses.count == walks + 1 })
        #expect(fake.everythingElseFolderRequests.count == requests + 1)
        // A change while the walk runs, with the gap still running from no
        // earlier change-driven sizing: Work is sized again at once...
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 50 * gb)],
            openablePaths: ["\(base)/Work/Renders"],
            looseFileBytes: 2 * gb
        )
        fake.holdsEverythingElseFolders = true
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(base)/Work"]))
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 2 })
        // ...and the walk lands while that sizing is held, which stops it:
        // Work is still stale, so the landing sizes it again.
        fake.holdsEverythingElse = false
        fake.finishHeldEverythingElse()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 3 })
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        #expect(await eventually { isIdle(store) && store.everythingElseStaleContents.isEmpty })
        #expect(store.everythingElseFolderContents["\(base)/Work"]?.folders.count == 1)
        fake.cleanUp()
    }

    // MARK: The whole map follows (#527)

    /// Source (8 GB) went while Work was on screen. Work's tile on the whole
    /// map takes the difference, so going back shows 52 GB, not the walk's
    /// 60 GB, and nothing is sized again on the way back.
    @Test func aChangeInTheOutermostFolderMovesItsTileOnTheWholeMap() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 50 * gb)],
            openablePaths: ["\(base)/Work/Renders"],
            looseFileBytes: 2 * gb
        )
        let landed = store.everythingElseRefreshLandedCount
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(base)/Work"]))
        #expect(await eventually { store.everythingElseStaleContents.isEmpty && store.everythingElseFolderContents["\(base)/Work"]?.folders.count == 1 })
        #expect(try tile(store, "Work").measuredBytes == 52 * gb)
        #expect(try tile(store, "Photos").measuredBytes == 20 * gb)
        #expect(store.everythingElseRefreshLandedCount > landed)
        // The walk's time stays: this is not a new walk.
        #expect(store.everythingElseMeasurement?.isComplete == true)

        let requests = fake.everythingElseFolderRequests.count
        store.closeEverythingElseFolders(keeping: 0)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fake.everythingElseFolderRequests.count == requests)
        #expect(try tile(store, "Work").measuredBytes == 52 * gb)
        #expect(store.everythingElseMapResizeTasks.isEmpty)
        fake.cleanUp()
    }

    /// 30 GB went under Renders while Renders was on screen. Renders is
    /// sized again at once; Work, whose tile is on the whole map, is stale.
    /// Going straight back to the whole map sizes Work once more and its tile
    /// takes the difference. Opening Work again needs no sizing.
    @Test func aChangeBelowMovesTheTileWhenTheMapGoesBackToTheWholeMap() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let renders = "\(base)/Work/Renders"
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 && store.everythingElseOpenLevel() != nil })

        fake.everythingElseFolders[renders] = EverythingElseFolderContents(
            path: renders,
            folders: [OverviewSizedItem(path: "\(renders)/2023", bytes: 20 * gb)],
            openablePaths: [],
            looseFileBytes: 0
        )
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [
                OverviewSizedItem(path: renders, bytes: 20 * gb),
                OverviewSizedItem(path: "\(base)/Work/Source", bytes: 8 * gb)
            ],
            openablePaths: [renders],
            looseFileBytes: 2 * gb
        )
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(renders)/2023"]))
        #expect(await eventually { store.everythingElseOpenLevel()?.bytes == 20 * gb })
        #expect(store.everythingElseStaleContents == ["\(base)/Work"])
        // Renders has no tile of its own on the whole map.
        #expect(try tile(store, "Work").measuredBytes == 60 * gb)

        let requests = fake.everythingElseFolderRequests.count
        store.closeEverythingElseFolders(keeping: 0)
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(fake.everythingElseFolderRequests.last?.path == "\(base)/Work")
        #expect(await eventually { (try? tile(store, "Work").measuredBytes) == 30 * gb })
        #expect(await eventually { store.everythingElseStaleContents.isEmpty && store.everythingElseMapResizeTasks.isEmpty })

        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        #expect(fake.everythingElseFolderRequests.count == requests + 1)
        #expect(store.everythingElseOpenLevel()?.bytes == 30 * gb)
        fake.cleanUp()
    }

    /// Work itself went to the Trash while it was open. It closes, and its
    /// tile leaves the whole map instead of showing 60 GB that is gone.
    @Test func theOutermostFolderTrashedLeavesTheWholeMap() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        fake.missingFolders = ["\(base)/Work"]
        fake.everythingElseFolders["\(base)/Work"] = nil
        fake.sendFolderChanges(EverythingElseFolderChanges(subtrees: ["\(base)/Work"]))
        #expect(await eventually { store.everythingElseOpenFolders.isEmpty })
        #expect(await eventually { store.everythingElseMapResizeTasks.isEmpty })
        let breakdown = try #require(store.everythingElseBreakdown(totalBytes: 1_000 * gb, freeBytes: 100 * gb, trashBytes: 0))
        #expect(breakdown[.documents]?.folders.contains { $0.path.hasSuffix("/Work") } == false)
        #expect(try tile(store, "Photos").measuredBytes == 20 * gb)
        fake.cleanUp()
    }

    /// A walk landed behind Work while it changed, and the sizing after the
    /// walk was stopped by going back to the whole map. Work's contents are
    /// from the walk before, so they say nothing about what changed: the
    /// tile keeps the new walk's figure and nothing is sized.
    @Test func contentsFromTheWalkBeforeLeaveTheWholeMapAlone() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        fake.holdsEverythingElse = true
        let requests = fake.everythingElseFolderRequests.count
        let walks = fake.everythingElseAccesses.count
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseAccesses.count == walks + 1 })
        #expect(fake.everythingElseFolderRequests.count == requests + 1)
        fake.everythingElseFolders["\(base)/Work"] = EverythingElseFolderContents(
            path: "\(base)/Work",
            folders: [OverviewSizedItem(path: "\(base)/Work/Renders", bytes: 50 * gb)],
            openablePaths: ["\(base)/Work/Renders"],
            looseFileBytes: 2 * gb
        )
        fake.holdsEverythingElseFolders = true
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(base)/Work"]))
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 2 })
        fake.holdsEverythingElse = false
        fake.finishHeldEverythingElse()
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 3 })
        #expect(store.everythingElseTileBaselines["\(base)/Work"] == nil)

        store.closeEverythingElseFolders(keeping: 0)
        fake.holdsEverythingElseFolders = false
        fake.finishHeldEverythingElseFolders()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fake.everythingElseFolderRequests.count == requests + 3)
        #expect(try tile(store, "Work").measuredBytes == 60 * gb)
        #expect(store.everythingElseMapResizeTasks.isEmpty)
        fake.cleanUp()
    }

    /// Work's first sizing read 60 GB. Before it landed, a walk read Work
    /// after 20 GB went and landed with 40 GB. Then a change made Work be
    /// sized again at 40 GB. The first sizing started before the walk, so it
    /// is not where the tile moves from: the tile keeps the walk's 40 GB,
    /// not 20 GB.
    @Test func aSizingThatStartedBeforeTheWalkLandedLeavesTheWalksFigure() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = "\(base)/Work"
        fake.holdsEverythingElseFolderPaths = [work]
        let requests = fake.everythingElseFolderRequests.count
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })

        let root = EverythingElseMeasureRoot(group: .documents, url: URL(fileURLWithPath: base, isDirectory: true), kind: .children, isLockedWithoutAccess: false)
        fake.everythingElseEvents = [
            .planned([root]),
            .measured(EverythingElseMeasuredRoot(root: root, folders: [
                OverviewSizedItem(path: work, bytes: 40 * gb),
                OverviewSizedItem(path: "\(base)/Photos", bytes: 20 * gb)
            ], looseFileBytes: 0)),
            .macOS(14 * gb)
        ]
        let walks = fake.everythingElseAccesses.count
        store.measureEverythingElseAgain()
        #expect(await eventually { fake.everythingElseAccesses.count == walks + 1 })
        #expect(await eventually { (try? tile(store, "Work").measuredBytes) == 40 * gb && !store.isMeasuringEverythingElse })

        fake.holdsEverythingElseFolderPaths = []
        fake.finishHeldEverythingElseFolder(work)
        #expect(await eventually { store.everythingElseOpenLevel()?.bytes == 60 * gb })
        #expect(try tile(store, "Work").measuredBytes == 40 * gb)

        fake.everythingElseFolders[work] = EverythingElseFolderContents(
            path: work,
            folders: [
                OverviewSizedItem(path: "\(work)/Renders", bytes: 30 * gb),
                OverviewSizedItem(path: "\(work)/Source", bytes: 8 * gb)
            ],
            openablePaths: ["\(work)/Renders"],
            looseFileBytes: 2 * gb
        )
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: [work]))
        #expect(await eventually { store.everythingElseOpenLevel()?.bytes == 40 * gb })
        #expect(try tile(store, "Work").measuredBytes == 40 * gb)
        fake.cleanUp()
    }

    /// Work changed below while open, so going back sizes it once more. That
    /// sizing is still running when Photos opens and closes again. Leaving
    /// Photos doesn't stop Work's sizing, and Work's tile still follows.
    @Test func leavingAnotherFolderKeepsTheWholeMapSizingOfTheFirst() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = "\(base)/Work"
        try await makeWorkStaleAt30GB(store, fake)

        fake.holdsEverythingElseFolderPaths = [work]
        let requests = fake.everythingElseFolderRequests.count
        store.closeEverythingElseFolders(keeping: 0)
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        #expect(fake.everythingElseFolderRequests.last?.path == work)

        fake.everythingElseFolders["\(base)/Photos"] = EverythingElseFolderContents(
            path: "\(base)/Photos",
            folders: [OverviewSizedItem(path: "\(base)/Photos/2024", bytes: 20 * gb)],
            openablePaths: [],
            looseFileBytes: 0
        )
        store.openEverythingElseFolder(try tile(store, "Photos"))
        #expect(await eventually { store.everythingElseOpenFolders.first?.path == "\(base)/Photos" && store.everythingElseOpenLevel() != nil })
        store.closeEverythingElseFolders(keeping: 0)
        #expect(try tile(store, "Work").measuredBytes == 60 * gb)

        fake.finishHeldEverythingElseFolder(work)
        #expect(await eventually { (try? tile(store, "Work").measuredBytes) == 30 * gb })
        #expect(await eventually { store.everythingElseMapResizeTasks.isEmpty })
        fake.cleanUp()
    }

    /// Going back started a sizing of Work that read 30 GB. Before it landed,
    /// Work opened again and was sized at 30 GB, then 10 GB more went and it
    /// was sized at 20 GB. The first sizing lands last and moves nothing: the
    /// tile shows 20 GB, the figure the open folder shows.
    @Test func aSizingOvertakenByALaterOneMovesNoTile() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = "\(base)/Work"
        let renders = "\(work)/Renders"
        try await makeWorkStaleAt30GB(store, fake)

        fake.holdsEverythingElseFolderPaths = [work]
        let requests = fake.everythingElseFolderRequests.count
        store.closeEverythingElseFolders(keeping: 0)
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        fake.holdsEverythingElseFolderPaths = []

        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 1 && store.everythingElseOpenLevel()?.bytes == 30 * gb })
        #expect(try tile(store, "Work").measuredBytes == 30 * gb)

        let thirty = try #require(fake.everythingElseFolders[work])
        fake.everythingElseFolders[work] = EverythingElseFolderContents(
            path: work,
            folders: [
                OverviewSizedItem(path: renders, bytes: 10 * gb),
                OverviewSizedItem(path: "\(work)/Source", bytes: 8 * gb)
            ],
            openablePaths: [renders],
            looseFileBytes: 2 * gb
        )
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: [work]))
        #expect(await eventually { store.everythingElseOpenLevel()?.bytes == 20 * gb })
        #expect(try tile(store, "Work").measuredBytes == 20 * gb)

        // The held sizing gives what it read before the open.
        let twenty = fake.everythingElseFolders[work]
        fake.everythingElseFolders[work] = thirty
        fake.finishHeldEverythingElseFolder(work)
        #expect(await eventually { store.everythingElseMapResizeTasks.isEmpty })
        fake.everythingElseFolders[work] = twenty
        #expect(try tile(store, "Work").measuredBytes == 20 * gb)
        fake.cleanUp()
    }

    /// Going back started a sizing of Work. Before it landed, Work opened
    /// again and its sizing found the same contents as before. The first
    /// sizing then lands with other contents. It is older, so the open
    /// folder keeps what its own sizing found.
    @Test func anOlderMapSizingLeavesTheContentsANewerOneFound() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = "\(base)/Work"
        let original = try #require(fake.everythingElseFolders[work])
        try await makeWorkStaleAt30GB(store, fake)
        fake.everythingElseFolders[work] = original

        fake.holdsEverythingElseFolderPaths = [work]
        let requests = fake.everythingElseFolderRequests.count
        store.closeEverythingElseFolders(keeping: 0)
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        fake.holdsEverythingElseFolderPaths = []

        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 1 && store.everythingElseOpenLevel()?.bytes == 60 * gb })
        let opened: EverythingElseFolderContents? = store.everythingElseFolderContents[work]
        #expect(opened == Optional(original))

        fake.everythingElseFolders[work] = EverythingElseFolderContents(
            path: work,
            folders: [OverviewSizedItem(path: "\(work)/Renders", bytes: 10 * gb)],
            openablePaths: ["\(work)/Renders"],
            looseFileBytes: 0
        )
        fake.finishHeldEverythingElseFolder(work)
        #expect(await eventually { store.everythingElseMapResizeTasks.isEmpty })
        fake.everythingElseFolders[work] = original
        let kept: EverythingElseFolderContents? = store.everythingElseFolderContents[work]
        #expect(kept == Optional(original))
        #expect(store.everythingElseOpenLevel()?.bytes == 60 * gb)
        #expect(try tile(store, "Work").measuredBytes == 60 * gb)
        fake.cleanUp()
    }

    // MARK: Tiles whose folder is in the Trash (#527)

    private func breakdown(_ store: PurgeStore, trash: Int64 = 0) throws -> EverythingElseBreakdown {
        try #require(store.everythingElseBreakdown(totalBytes: 1_000 * gb, freeBytes: 100 * gb, trashBytes: trash))
    }

    private func shows(_ breakdown: EverythingElseBreakdown, _ name: String) -> Bool {
        breakdown[.documents]?.folders.contains { $0.path == "\(base)/\(name)" } == true
    }

    /// Runs one look and waits for it to finish.
    private func look(_ store: PurgeStore) async {
        store.lookForTrashedEverythingElseTiles()
        #expect(await eventually { store.everythingElseTrashedTilesTask == nil })
    }

    /// Work goes to the Trash from Finder without being opened. Its tile
    /// leaves the map, so its 60 GB shows once, in the Trash's tile, and
    /// System Data stays where it was. The walk keeps Work's figure.
    @Test func aTileTrashedFromFinderLeavesTheWholeMap() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let before = try breakdown(store)
        #expect(shows(before, "Work"))

        fake.goneTiles.set(["\(base)/Work"])
        fake.trashNames.set(["work"])
        let landed = store.everythingElseRefreshLandedCount
        await look(store)
        #expect(store.everythingElseRefreshLandedCount == landed + 1)
        let after = try breakdown(store, trash: 60 * gb)
        #expect(!shows(after, "Work"))
        #expect(shows(after, "Photos"))
        #expect(after.systemDataBytes == before.systemDataBytes)
        #expect(store.everythingElseMeasurement?.measuredRoots.first?.folders.contains { $0.path == "\(base)/Work" } == true)
        fake.cleanUp()
    }

    /// A whole root, such as a Photos library, is its own tile and leaves
    /// the same way.
    @Test func aWholeRootInTheTrashLeavesTheWholeMap() async throws {
        let fake = FakeScans()
        fake.hasAccess = true
        let library = "/Users/tester/Pictures/Old.photoslibrary"
        let root = EverythingElseMeasureRoot(group: .mediaLibraries, url: URL(fileURLWithPath: library, isDirectory: true), kind: .whole, isLockedWithoutAccess: false)
        fake.everythingElseEvents = [
            .planned([root]),
            .measured(EverythingElseMeasuredRoot(root: root, totalBytes: 40 * gb)),
            .macOS(14 * gb)
        ]
        let store = fake.makeStore()
        store.showEverythingElsePage()
        await store.waitUntilEverythingElseSettled()
        #expect(try breakdown(store)[.mediaLibraries]?.folders.contains { $0.path == library } == true)

        fake.goneTiles.set([library])
        fake.trashNames.set(["old.photoslibrary"])
        await look(store)
        #expect(try breakdown(store)[.mediaLibraries]?.folders.contains { $0.path == library } != true)
        fake.cleanUp()
    }

    /// Finder renames an item whose name the Trash already holds, so a name
    /// and a space counts too.
    @Test func aTileWhoseNameTheTrashAlreadyHeldStillLeaves() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.goneTiles.set(["\(base)/Work"])
        fake.trashNames.set(["work", "work 10.21.34"])
        await look(store)
        #expect(!shows(try breakdown(store), "Work"))
        fake.cleanUp()
    }

    /// Put back from the Trash, Work shows again with the walk's figure.
    @Test func aFolderPutBackGetsItsTileBack() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.goneTiles.set(["\(base)/Work"])
        fake.trashNames.set(["work"])
        await look(store)
        #expect(!shows(try breakdown(store), "Work"))

        fake.goneTiles.set([])
        fake.trashNames.set([])
        await look(store)
        #expect(try tile(store, "Work").measuredBytes == 60 * gb)
        fake.cleanUp()
    }

    /// Work renamed, or moved elsewhere on the disk: its path is gone, but
    /// nothing of its name is in the Trash, so its bytes are still on disk
    /// and its tile stays until Measure again.
    @Test func aRenamedFolderKeepsItsTile() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.goneTiles.set(["\(base)/Work"])
        fake.trashNames.set(["workshop", "old work"])
        let revision = store.everythingElseMeasurementRevision
        await look(store)
        #expect(store.everythingElseMeasurementRevision == revision)
        #expect(try tile(store, "Work").measuredBytes == 60 * gb)
        fake.cleanUp()
    }

    /// An item of Work's name in the Trash means nothing while Work is
    /// still there.
    @Test func aFolderStillThereKeepsItsTile() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.trashNames.set(["work"])
        let revision = store.everythingElseMeasurementRevision
        await look(store)
        #expect(store.everythingElseMeasurementRevision == revision)
        #expect(shows(try breakdown(store), "Work"))
        fake.cleanUp()
    }

    /// An open folder, and the tile that holds it, are left to the open
    /// folders' own watch. Another tile in the Trash still leaves.
    @Test func anOpenTileStaysForItsOwnWatch() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })

        fake.goneTiles.set(["\(base)/Work", "\(base)/Photos"])
        fake.trashNames.set(["work", "photos"])
        await look(store)
        let shown = try breakdown(store)
        #expect(shows(shown, "Work"))
        #expect(!shows(shown, "Photos"))
        #expect(store.everythingElseOpenFolders.count == 1)
        fake.cleanUp()
    }

    /// A new walk counts what is on disk, so nothing stays hidden after it.
    @Test func aNewWalkShowsWhatItCounted() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        fake.goneTiles.set(["\(base)/Work"])
        fake.trashNames.set(["work"])
        await look(store)
        #expect(store.everythingElseTrashedTiles == ["\(base)/Work"])

        store.measureEverythingElseAgain()
        await store.waitUntilEverythingElseSettled()
        #expect(store.everythingElseTrashedTiles.isEmpty)
        #expect(try tile(store, "Work").measuredBytes == 60 * gb)
        fake.cleanUp()
    }

    /// A look that started before a walk started or landed says nothing
    /// about the walk on screen.
    @Test func aLookFromBeforeTheWalkMovesNoTile() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = "\(base)/Work"
        store.showTrashedEverythingElseTiles(
            [work],
            generation: store.everythingElseMeasureGeneration,
            walk: store.everythingElseWalksLanded - 1
        )
        store.showTrashedEverythingElseTiles(
            [work],
            generation: store.everythingElseMeasureGeneration - 1,
            walk: store.everythingElseWalksLanded
        )
        #expect(try tile(store, "Work").measuredBytes == 60 * gb)
        fake.cleanUp()
    }

    /// As above, but Work is gone by the time the older sizing lands, so it
    /// finds nothing. Work's tile leaves the map, and the open folder keeps
    /// what the newer sizing found until its own watch closes it.
    @Test func anOlderMapSizingThatFindsNothingLeavesTheNewerContents() async throws {
        let fake = FakeScans()
        let store = await measuredStore(fake)
        let work = "\(base)/Work"
        let original = try #require(fake.everythingElseFolders[work])
        try await makeWorkStaleAt30GB(store, fake)
        fake.everythingElseFolders[work] = original

        fake.holdsEverythingElseFolderPaths = [work]
        let requests = fake.everythingElseFolderRequests.count
        store.closeEverythingElseFolders(keeping: 0)
        #expect(await eventually { fake.everythingElseFolderRequests.count == requests + 1 })
        fake.holdsEverythingElseFolderPaths = []

        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 1 && store.everythingElseOpenLevel()?.bytes == 60 * gb })

        fake.missingFolders = [work]
        fake.everythingElseFolders[work] = nil
        fake.finishHeldEverythingElseFolder(work)
        #expect(await eventually { store.everythingElseMapResizeTasks.isEmpty })
        let kept: EverythingElseFolderContents? = store.everythingElseFolderContents[work]
        #expect(kept == Optional(original))
        #expect(store.everythingElseOpenLevel() != nil)
        let breakdown = try #require(store.everythingElseBreakdown(totalBytes: 1_000 * gb, freeBytes: 100 * gb, trashBytes: 0))
        #expect(breakdown[.documents]?.folders.contains { $0.path == work } == false)
        fake.cleanUp()
    }

    /// Opens Work, then Renders, then 30 GB goes under Renders. Work is then
    /// stale and holds 30 GB on disk; its tile still shows the walk's 60 GB.
    private func makeWorkStaleAt30GB(_ store: PurgeStore, _ fake: FakeScans) async throws {
        let work = "\(base)/Work"
        let renders = "\(work)/Renders"
        store.openEverythingElseFolder(try tile(store, "Work"))
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        store.openEverythingElseFolder(try child(store.everythingElseOpenLevel(), "Renders"))
        #expect(await eventually { store.everythingElseOpenFolders.count == 2 && store.everythingElseOpenLevel() != nil })
        fake.everythingElseFolders[renders] = EverythingElseFolderContents(
            path: renders,
            folders: [OverviewSizedItem(path: "\(renders)/2023", bytes: 20 * gb)],
            openablePaths: [],
            looseFileBytes: 0
        )
        fake.everythingElseFolders[work] = EverythingElseFolderContents(
            path: work,
            folders: [
                OverviewSizedItem(path: renders, bytes: 20 * gb),
                OverviewSizedItem(path: "\(work)/Source", bytes: 8 * gb)
            ],
            openablePaths: [renders],
            looseFileBytes: 2 * gb
        )
        fake.sendFolderChanges(EverythingElseFolderChanges(folders: ["\(renders)/2023"]))
        #expect(await eventually { store.everythingElseOpenLevel()?.bytes == 20 * gb })
        #expect(store.everythingElseStaleContents == [work])
        #expect(try tile(store, "Work").measuredBytes == 60 * gb)
    }

    private func isIdle(_ store: PurgeStore) -> Bool {
        store.scanQueueTask == nil && !store.scanQueue.isRunning && !store.isScanningAll && !store.isMeasuringEverythingElse
    }
}

/// What counts as gone when the whole map looks for tiles whose folder left
/// (#527), on a real temporary folder.
@Suite("Everything else gone folders")
struct EverythingElseGoneFolderTests {
    @Test func onlyAMissingFolderOrAFileInItsPlaceIsGone() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-ee-gone-\(UUID().uuidString)", isDirectory: true)
        let folder = base.appendingPathComponent("Folder", isDirectory: true)
        let locked = base.appendingPathComponent("Locked", isDirectory: true)
        let inside = locked.appendingPathComponent("Inside", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        defer {
            chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: base)
        }

        #expect(!ScanSources.isFolderGone(folder))
        try FileManager.default.removeItem(at: folder)
        #expect(ScanSources.isFolderGone(folder))
        try Data([1]).write(to: folder)
        #expect(ScanSources.isFolderGone(folder))

        // A folder that can't be looked at is not gone: its tile stays.
        #expect(chmod(locked.path, 0) == 0)
        #expect(!ScanSources.isFolderGone(inside))
    }

    @Test func theTrashHoldsAFolderByItsNameOrItsNameAndASpace() {
        let entries: Set<String> = ["old renders", "photos 10.21.34", "workshop"]
        #expect(ScanSources.trashHolds("Old Renders", in: entries))
        #expect(ScanSources.trashHolds("Photos", in: entries))
        #expect(!ScanSources.trashHolds("Work", in: entries))
        #expect(!ScanSources.trashHolds("Old", in: entries.subtracting(["old renders"])))
        #expect(!ScanSources.trashHolds("Renders", in: entries))
    }

    /// Every Trash's top-level names, lowercased; one that is missing adds
    /// nothing.
    @Test func trashNamesComeFromTheTopOfEveryTrash() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-ee-trash-\(UUID().uuidString)", isDirectory: true)
        let home = base.appendingPathComponent("Home Trash", isDirectory: true)
        let cloud = base.appendingPathComponent("Cloud Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Old Renders/Inside"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloud.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let names = ScanSources.trashEntryNames(in: [home, cloud, base.appendingPathComponent("Missing")])
        #expect(names == ["old renders", "photos"])
    }
}

/// Which sized folders a change on disk touches, and how FSEvents paths are
/// read back into the map's spelling (#527).
@Suite("Everything else folder changes")
struct EverythingElseFolderChangeTests {
    @Test func aChangeTouchesTheFolderItIsInAndEveryFolderAbove() {
        let changes = EverythingElseFolderChanges(folders: ["/Users/t/.cache/hub/models--a"])
        #expect(changes.touches("/Users/t/.cache/hub/models--a"))
        #expect(changes.touches("/Users/t/.cache/hub"))
        #expect(changes.touches("/Users/t/.cache"))
        #expect(!changes.touches("/Users/t/.cache/hub/models--a/blobs"))
        #expect(!changes.touches("/Users/t/.cache/hub/models--b"))
        // A sibling whose name starts the same is not inside.
        #expect(!changes.touches("/Users/t/.cache/hu"))
    }

    @Test func aSubtreeChangeTouchesEverythingUnderItToo() {
        let changes = EverythingElseFolderChanges(subtrees: ["/Users/t/.cache/hub"])
        #expect(changes.touches("/Users/t/.cache/hub/models--a/blobs"))
        #expect(changes.touches("/Users/t/.cache"))
        #expect(!changes.touches("/Users/t/Documents"))
    }

    @Test func eventPathsAreReadBackIntoTheMapsSpelling() {
        let plain = FSEventStreamEventFlags(kFSEventStreamEventFlagNone)
        let dropped = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
        let changes = EverythingElseFolderWatcher.changes(
            paths: ["/private/var/x/hub/models--a/", "/private/var/x/hub", "/Users/t/elsewhere", "/private/var/x/hub/models--b"],
            flags: [plain, plain, plain, dropped],
            folder: "/private/var/x/hub",
            eventFolder: "/private/var/x/hub"
        )
        #expect(changes.folders == ["/private/var/x/hub/models--a", "/private/var/x/hub"])
        #expect(changes.subtrees == ["/private/var/x/hub/models--b"])

        // A folder reached through a link: events come under the link's target.
        let linked = EverythingElseFolderWatcher.changes(
            paths: ["/Volumes/Work/cache/models--a"],
            flags: [plain],
            folder: "/Users/t/.cache",
            eventFolder: "/Volumes/Work/cache"
        )
        #expect(linked.folders == ["/Users/t/.cache/models--a"])
    }
}

/// The real FSEvents watch on a folder made for the test (#527). The temp
/// folder sits under `/var`, which FSEvents spells `/private/var`, so this
/// also checks that paths come back in the map's spelling.
@MainActor
@Suite("Everything else folder watcher on disk")
struct EverythingElseFolderWatcherDiskTests {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-527-watch-\(UUID().uuidString)", isDirectory: true)
        let model = folder.appendingPathComponent("hub/models--a", isDirectory: true)
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        try Data(count: 4096).write(to: model.appendingPathComponent("weights.bin"))
        return folder
    }

    @Test func aFolderDeletedInsideIsReportedForTheFolderThatHeldIt() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mapPath = OverviewSizedItem.normalized(folder.standardizedFileURL.path)
        var received: [EverythingElseFolderChanges] = []
        let watcher = try #require(EverythingElseFolderWatcher(folder: folder, latency: 0.1) { received.append($0) })
        defer { watcher.stop() }
        // FSEvents only reports what happens after the stream is running.
        try await Task.sleep(for: .milliseconds(500))
        received = []
        try FileManager.default.removeItem(at: folder.appendingPathComponent("hub/models--a"))
        #expect(await eventually(timeout: 10) {
            received.contains { $0.touches("\(mapPath)/hub") }
        })
        // Paths come back as the map spells them, not as `/private/var/...`.
        let paths = received.flatMap { $0.folders + $0.subtrees }
        #expect(!paths.isEmpty)
        #expect(paths.allSatisfy { PathContainment.isSameOrInside($0, mapPath) })
    }

    @Test func aStoppedWatchReportsNothing() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var received: [EverythingElseFolderChanges] = []
        let watcher = try #require(EverythingElseFolderWatcher(folder: folder, latency: 0.1) { received.append($0) })
        try await Task.sleep(for: .milliseconds(500))
        watcher.stop()
        received = []
        try FileManager.default.removeItem(at: folder.appendingPathComponent("hub/models--a"))
        try await Task.sleep(for: .seconds(1))
        #expect(received.isEmpty)
    }
}

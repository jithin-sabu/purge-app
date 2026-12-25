import Foundation
import Testing
@testable import Purge

/// An open Everything else folder that changes on disk is sized again only
/// while Purge's window can be seen. In menu bar mode the store outlives the
/// window, so a busy folder left open was read again and again with nobody
/// looking at it.
@Suite("Everything else folder watch with the window out of sight")
@MainActor
struct HiddenFolderWatchTests {
    private static let gb: Int64 = 1_000_000_000
    private static let base = "/Users/tester/Documents"
    private static let work = "\(base)/Work"

    /// One walk that finds Work, a watch the test drives, and a window the test
    /// shows and hides. Reads nothing on this Mac.
    @MainActor
    private final class Fixture {
        final class Watch: FolderChangeWatch {
            func stop() {}
        }

        var isWindowVisible = true
        /// How many times Work was sized.
        private(set) var sizings = 0
        /// Whether Work changes again during every sizing, as a folder an app
        /// writes to all the time does.
        var isBusy = false
        private var onChange: ((EverythingElseFolderChanges) -> Void)?
        private let suite = ThrowawayDefaults()

        func change() {
            onChange?(EverythingElseFolderChanges(folders: [HiddenFolderWatchTests.work]))
        }

        func makeStore() -> PurgeStore {
            let root = EverythingElseMeasureRoot(
                group: .documents,
                url: URL(fileURLWithPath: HiddenFolderWatchTests.base, isDirectory: true),
                kind: .children,
                isLockedWithoutAccess: false
            )
            let events: [EverythingElseMeasureEvent] = [
                .planned([root]),
                .measured(EverythingElseMeasuredRoot(
                    root: root,
                    folders: [OverviewSizedItem(path: HiddenFolderWatchTests.work, bytes: 60 * HiddenFolderWatchTests.gb)],
                    looseFileBytes: 0
                )),
                .macOS(14 * HiddenFolderWatchTests.gb)
            ]
            let sources = ScanSources(
                fullDiskAccess: { true },
                general: { _ in AsyncStream { $0.finish() } },
                developer: { _ in AsyncStream { $0.finish() } },
                projects: { _ in AsyncStream { $0.finish() } },
                largeFiles: { _, _ in AsyncStream { $0.finish() } },
                aiModels: { _, _, _, _ in AsyncStream { $0.finish() } },
                fullAccessStep: { _, _ in },
                everythingElse: { _, _ in
                    AsyncStream { continuation in
                        events.forEach { continuation.yield($0) }
                        continuation.finish()
                    }
                },
                everythingElseFolder: { _, _, _, _ in
                    self.sizings += 1
                    if self.isBusy { self.change() }
                    return EverythingElseFolderContents(
                        path: HiddenFolderWatchTests.work,
                        folders: [OverviewSizedItem(path: "\(HiddenFolderWatchTests.work)/Renders", bytes: 50 * HiddenFolderWatchTests.gb)],
                        openablePaths: [],
                        looseFileBytes: 0
                    )
                },
                commandLineTools: { CommandLineToolScanResult() },
                gitStatuses: { _ in [:] },
                watchFolder: { _, onChange in
                    self.onChange = onChange
                    return Watch()
                },
                isAppWindowVisible: { self.isWindowVisible }
            )
            let store = PurgeStore(
                defaults: suite.defaults,
                scanSources: sources,
                scanRecordStore: ScanRecordStore(storage: MemoryScanRecordStorage())
            )
            store.refreshPermission()
            return store
        }
    }

    /// A store with Work open on the map.
    private func storeWithWorkOpen(_ fixture: Fixture) async throws -> PurgeStore {
        let store = fixture.makeStore()
        store.showEverythingElsePage()
        await store.waitUntilEverythingElseSettled()
        let breakdown = try #require(store.everythingElseBreakdown(totalBytes: 1_000 * Self.gb, freeBytes: 100 * Self.gb, trashBytes: 0))
        let tile = try #require(breakdown[.documents]?.folders.first { $0.path == Self.work })
        store.openEverythingElseFolder(tile)
        #expect(await eventually { store.everythingElseOpenLevel() != nil })
        return store
    }

    /// A change while the window is out of sight is noted and nothing is read.
    /// The folder is sized once when the window shows again, so what it shows
    /// is current.
    @Test func aChangeWaitsForTheWindow() async throws {
        let fixture = Fixture()
        let store = try await storeWithWorkOpen(fixture)
        let sizings = fixture.sizings

        fixture.isWindowVisible = false
        fixture.change()
        #expect(store.everythingElseStaleContents == [Self.work])
        // No sizing is running and none is waiting to.
        #expect(store.everythingElseWatchTask == nil)
        store.everythingElseVisibilityChanged()
        #expect(store.everythingElseWatchTask == nil)

        fixture.isWindowVisible = true
        store.everythingElseVisibilityChanged()
        #expect(await eventually { store.everythingElseStaleContents.isEmpty && store.everythingElseWatchTask == nil })
        #expect(fixture.sizings == sizings + 1)
    }

    /// A folder that changes during every sizing keeps the loop going only
    /// while the window shows.
    @Test func hidingTheWindowEndsTheLoopOnABusyFolder() async throws {
        let fixture = Fixture()
        let store = try await storeWithWorkOpen(fixture)
        let sizings = fixture.sizings

        fixture.isBusy = true
        fixture.change()
        #expect(await eventually { fixture.sizings > sizings })
        #expect(store.everythingElseWatchTask != nil)

        fixture.isWindowVisible = false
        #expect(await eventually { store.everythingElseWatchTask == nil })
        // It is still marked as changed, for when the window shows again.
        #expect(store.everythingElseStaleContents == [Self.work])
    }
}

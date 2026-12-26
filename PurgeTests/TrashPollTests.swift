import Combine
import Foundation
import Testing
@testable import Purge

/// The 30-second poll sizes the Trash only when something could have changed.
/// Sizing reads every file in the Trash, and the poll ran it every time even with
/// a live watcher on each Trash folder. These ask `pollNeedsPass` directly, so no
/// test waits for a tick.
@Suite("Trash poll")
@MainActor
struct TrashPollTests {
    private nonisolated final class Readings: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: Int64? = 1000

        func set(_ bytes: Int64?) { lock.withLock { self.bytes = bytes } }

        func measure(_ urls: [URL]) -> [String: Int64] {
            guard let bytes = lock.withLock({ self.bytes }) else { return [:] }
            return Dictionary(uniqueKeysWithValues: urls.map { ($0.path, bytes) })
        }
    }

    /// A temporary folder that holds one Trash with an item in it, and a second
    /// Trash that does not exist, as with iCloud Drive off.
    private final class Fixture {
        let parent: URL
        let trash: URL
        let absent: URL

        init() throws {
            parent = FileManager.default.temporaryDirectory
                .appendingPathComponent("purge-trash-poll-\(UUID().uuidString)", isDirectory: true)
            trash = parent.appendingPathComponent("a", isDirectory: true)
            absent = parent.appendingPathComponent("b", isDirectory: true)
            try FileManager.default.createDirectory(at: trash.appendingPathComponent("folder"), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: trash.appendingPathComponent("item"))
        }

        deinit { try? FileManager.default.removeItem(at: parent) }
    }

    private func countedStore(_ fixture: Fixture, _ readings: Readings = Readings()) async -> TrashStore {
        let store = TrashStore(
            trashURLs: [fixture.trash, fixture.absent],
            measureSizes: { readings.measure($0) },
            pollsWhileActive: false
        )
        await store.refresh(trigger: "test")
        return store
    }

    @Test func nothingChangedNeedsNoPass() async throws {
        let fixture = try Fixture()
        let store = await countedStore(fixture)
        #expect(store.access == .readable)
        #expect(await store.pollNeedsPass() == false)
    }

    @Test func anItemAddedOrRemovedNeedsAPass() async throws {
        let fixture = try Fixture()
        let store = await countedStore(fixture)
        try Data("y".utf8).write(to: fixture.trash.appendingPathComponent("second"))
        #expect(await store.pollNeedsPass())
        await store.refresh(trigger: "test")
        #expect(await store.pollNeedsPass() == false)
        try FileManager.default.removeItem(at: fixture.trash.appendingPathComponent("item"))
        #expect(await store.pollNeedsPass())
    }

    /// A folder put in the Trash's place, which its old watcher can't see.
    @Test func aReplacedTrashNeedsAPass() async throws {
        let fixture = try Fixture()
        let store = await countedStore(fixture)
        try FileManager.default.moveItem(at: fixture.trash, to: fixture.parent.appendingPathComponent("moved"))
        try FileManager.default.createDirectory(at: fixture.trash, withIntermediateDirectories: true)
        #expect(await store.pollNeedsPass())
    }

    /// iCloud Drive's Trash appearing after the last pass.
    @Test func aTrashThatAppearsNeedsAPass() async throws {
        let fixture = try Fixture()
        let store = await countedStore(fixture)
        try FileManager.default.createDirectory(at: fixture.absent, withIntermediateDirectories: true)
        #expect(await store.pollNeedsPass())
    }

    /// A write deep inside a trashed folder shows only to a full pass, so one
    /// still runs after a while.
    @Test func aLongTimeWithoutAPassNeedsOne() async throws {
        let fixture = try Fixture()
        let store = await countedStore(fixture)
        let later = ContinuousClock.now + TrashStore.longestUncountedInterval
        #expect(await store.pollNeedsPass(now: later))
    }

    /// Without a total to stand on, the poll measures: before Full Disk Access,
    /// and after a pass that `du` gave nothing for.
    @Test func aPassWithoutATotalNeedsAnother() async throws {
        let fixture = try Fixture()
        let readings = Readings()
        let store = await countedStore(fixture, readings)
        readings.set(nil)
        await store.refresh(trigger: "test")
        #expect(store.trashBytes == 1000)
        #expect(await store.pollNeedsPass())
    }

    /// An empty Trash that gains an item no pass could size yet is being
    /// measured. It must not go on reading as empty.
    @Test func anEmptyTrashThatGainsAnItemIsNotCalledEmpty() async throws {
        let fixture = try Fixture()
        for name in ["folder", "item"] {
            try FileManager.default.removeItem(at: fixture.trash.appendingPathComponent(name))
        }
        let readings = Readings()
        let store = await countedStore(fixture, readings)
        #expect(store.access == .readable)
        #expect(store.trashBytes == 0)

        readings.set(nil)
        try Data("y".utf8).write(to: fixture.trash.appendingPathComponent("item"))
        await store.refresh(trigger: "test")
        #expect(store.access == .measuring)

        readings.set(2000)
        await store.refresh(trigger: "test")
        #expect(store.access == .readable)
        #expect(store.trashBytes == 2000)
    }

    /// A Trash that holds only an empty folder reads 0 on every pass, so the
    /// retry has to slow down rather than run for ever at the first delay.
    @Test func retriesInARowWaitLongerUpToFiveMinutes() {
        let delays = (1...12).map { TrashStore.retryDelay(afterEmptyPasses: $0) }
        #expect(delays[0] == .milliseconds(1200))
        #expect(delays[1] == .milliseconds(2400))
        #expect(delays == delays.sorted())
        #expect(delays.last == .seconds(300))
        #expect(TrashStore.retryDelay(afterEmptyPasses: 1_000) == .seconds(300))
    }

    /// Views redraw on every assignment to a published value, even an equal one.
    @Test func theSameTotalIsNotPublishedAgain() async throws {
        let fixture = try Fixture()
        let readings = Readings()
        let store = await countedStore(fixture, readings)
        var changes = 0
        let watching = store.objectWillChange.sink { changes += 1 }
        await store.refresh(trigger: "test")
        #expect(changes == 0)
        readings.set(2000)
        await store.refresh(trigger: "test")
        #expect(changes == 1)
        #expect(store.trashBytes == 2000)
        watching.cancel()
    }
}

import Foundation
import Testing
@testable import Purge

/// Settings' Scan when Purge opens (#366), on the real store and queue.
@MainActor
@Suite("Scan when Purge opens")
struct ScanOnOpenPreferenceTests {
    @Test("A missing setting counts as on")
    func onByDefault() {
        let suite = ThrowawayDefaults()
        #expect(ScanOnOpenPreference.isEnabled(userDefaults: suite.defaults))
        suite.defaults.set(false, forKey: ScanOnOpenPreference.userDefaultsKey)
        #expect(!ScanOnOpenPreference.isEnabled(userDefaults: suite.defaults))
    }

    @Test("On, opening the window scans every category")
    func onScansEverything() async {
        let fake = FakeScans()
        fake.hasAccess = true
        let store = fake.makeStore()

        store.startScansOnOpen()

        #expect(await eventually { fake.log.count == 3 && isIdle(store) })
        #expect(fake.generalAccesses == [.full])
        #expect(fake.log == ["step largeFiles", "step apps", "step leftovers"])
        fake.cleanUp()
    }

    @Test("Off, opening the window queues nothing")
    func offScansNothing() {
        let fake = FakeScans()
        fake.hasAccess = true
        fake.defaults.set(false, forKey: ScanOnOpenPreference.userDefaultsKey)
        let store = fake.makeStore()

        store.startScansOnOpen()

        #expect(isIdle(store))
        #expect(store.scanQueue.pending.isEmpty)
        #expect(store.overviewPhase(for: .appCaches) == .notScanned)
        fake.cleanUp()
    }

    @Test("Off, opening App Caches or Dev Tools scans both, once")
    func offScansOnTabOpen() async {
        let fake = FakeScans()
        fake.hasAccess = true
        fake.defaults.set(false, forKey: ScanOnOpenPreference.userDefaultsKey)
        let store = fake.makeStore()
        store.startScansOnOpen()

        store.requestCacheScanForOpenedTab()
        #expect(await eventually { store.hasSessionResults(for: .cachesAndDevTools) && isIdle(store) })
        store.requestCacheScanForOpenedTab()

        #expect(isIdle(store))
        #expect(fake.generalAccesses == [.full])
        #expect(fake.log.isEmpty)
        fake.cleanUp()
    }

    @Test("On, opening a cache tab adds no scan of its own")
    func onTabOpenAddsNothing() {
        let fake = FakeScans()
        let store = fake.makeStore()

        store.requestCacheScanForOpenedTab()

        #expect(isIdle(store))
        fake.cleanUp()
    }

    @Test("Off, Scan Everything still scans every category")
    func offKeepsScanEverything() async {
        let fake = FakeScans()
        fake.hasAccess = true
        fake.defaults.set(false, forKey: ScanOnOpenPreference.userDefaultsKey)
        let store = fake.makeStore()
        store.startScansOnOpen()

        store.scanEverything()

        #expect(await eventually { fake.log.count == 3 && isIdle(store) })
        #expect(fake.generalAccesses == [.full])
        fake.cleanUp()
    }

    private func isIdle(_ store: PurgeStore) -> Bool {
        store.scanQueueTask == nil
            && !store.scanQueue.isRunning
            && !store.isScanningAll
            && !store.isScanningProjects
    }
}

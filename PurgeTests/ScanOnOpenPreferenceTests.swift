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

    @Test("Off at launch and turned on later, opening a cache tab still scans")
    func turnedOnLaterScansOnTabOpen() async {
        let fake = FakeScans()
        fake.defaults.set(false, forKey: ScanOnOpenPreference.userDefaultsKey)
        let store = fake.makeStore()
        store.startScansOnOpen()
        fake.defaults.set(true, forKey: ScanOnOpenPreference.userDefaultsKey)

        store.requestCacheScanForOpenedTab()

        #expect(await eventually { store.hasSessionResults(for: .cachesAndDevTools) && isIdle(store) })
        #expect(fake.generalAccesses.count == 1)
        fake.cleanUp()
    }

    /// macOS's "Quit & Reopen" after a grant: the next launch scans what it unlocked.
    @Test("Off, the launch after a Full Disk Access grant scans every category")
    func offScansAfterGrant() async {
        let fake = FakeScans()
        fake.hasAccess = true
        fake.defaults.set(false, forKey: ScanOnOpenPreference.userDefaultsKey)
        let store = fake.makeStore()

        store.startScansOnOpen(accessJustGranted: true)

        #expect(await eventually { fake.log.count == 3 && isIdle(store) })
        #expect(fake.generalAccesses == [.full])
        fake.cleanUp()
    }

    @Test("Off, scans cut short by an uninstall that stopped run again")
    func offResumesScansAfterUninstall() async {
        let fake = FakeScans()
        fake.hasAccess = true
        fake.defaults.set(false, forKey: ScanOnOpenPreference.userDefaultsKey)
        let store = fake.makeStore()
        store.startScansOnOpen()
        store.isUninstallingPurge = true
        store.requestScanIfNeeded(.apps, .cachesAndDevTools)
        store.pauseScansForUninstall()
        #expect(store.scanQueue.pending.isEmpty)

        store.isUninstallingPurge = false
        store.resumeScansAfterUninstall()

        #expect(await eventually { fake.log == ["step apps"] && isIdle(store) })
        #expect(fake.generalAccesses == [.full])
        fake.cleanUp()
    }

    /// Stop must hold for a default user: opening a tab after it starts nothing.
    @Test("On, opening a cache tab adds no scan of its own")
    func onTabOpenAddsNothing() {
        let fake = FakeScans()
        let store = fake.makeStore()
        store.startScansOnOpen()
        store.stopScans()

        store.requestCacheScanForOpenedTab()

        #expect(store.scanQueue.pending.isEmpty)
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

import Combine
import Foundation
import Testing
@testable import Purge

/// App Nap is held off while Purge scans or cleans, and only then (#643).
@MainActor
@Suite("App Nap is held off while Purge is busy")
struct AppNapGuardTests {
    @Test
    func itHoldsWhileAnyFlagIsOn() {
        let first = CurrentValueSubject<Bool, Never>(false)
        let second = CurrentValueSubject<Bool, Never>(false)
        let nap = AppNapGuard()
        nap.watch([first.eraseToAnyPublisher(), second.eraseToAnyPublisher()])
        #expect(!nap.isHolding)

        first.send(true)
        #expect(nap.isHolding)
        second.send(true)
        first.send(false)
        #expect(nap.isHolding)
        second.send(false)
        #expect(!nap.isHolding)

        // And again for the next scan.
        first.send(true)
        first.send(true)
        #expect(nap.isHolding)
        first.send(false)
        #expect(!nap.isHolding)
    }

    @Test
    func aQueuedScanHoldsUntilItEnds() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        scans.holdsFullAccessSteps = true
        let store = scans.makeStore()
        #expect(!store.appNapGuard.isHolding)

        store.requestScan(.largeFiles)
        #expect(await eventually { !scans.log.isEmpty })
        #expect(store.appNapGuard.isHolding)

        scans.holdsFullAccessSteps = false
        scans.finishHeldSteps()
        #expect(await eventually { !store.isAnyScanRunning && !store.appNapGuard.isHolding })
    }

    @Test
    func aStoppedScanLetsGo() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        scans.holdsLargeFiles = true
        let store = scans.makeStore()
        let scan = Task { await store.scanLargeFiles() }
        await scans.until { scans.largeFileScanCount == 1 }
        #expect(store.appNapGuard.isHolding)

        scan.cancel()
        await scan.value
        #expect(!store.appNapGuard.isHolding)
    }

    @Test
    func aFullScanHoldsUntilItEnds() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.holdsGeneral = true
        let store = scans.makeStore()
        store.requestScan(.cachesAndDevTools)
        #expect(await eventually { store.isScanningGeneral })
        #expect(store.appNapGuard.isHolding)

        scans.finishHeldGeneral()
        #expect(await eventually { !store.isAnyScanRunning && !store.appNapGuard.isHolding })
    }

    /// Every kind of work the guard has to know about, switched on by itself.
    @Test(arguments: [
        \PurgeStore.isScanningGeneral, \.isScanningDeveloper, \.isScanningLargeFiles,
        \.isScanningInstalledApps, \.isScanningOrphans, \.isScanningCommandLineTools,
        \.isMeasuringEverythingElse, \.isDeleting
    ] as [ReferenceWritableKeyPath<PurgeStore, Bool>])
    func eachKindOfWorkHolds(flag: ReferenceWritableKeyPath<PurgeStore, Bool>) {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        #expect(!store.appNapGuard.isHolding)
        store[keyPath: flag] = true
        #expect(store.appNapGuard.isHolding)
        store[keyPath: flag] = false
        #expect(!store.appNapGuard.isHolding)
    }

    @Test
    func aDuplicateCheckHolds() {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        store.largeFileDuplicates.beginChecking()
        #expect(store.appNapGuard.isHolding)
        store.largeFileDuplicates.cancelChecking()
        #expect(!store.appNapGuard.isHolding)
    }

    /// After the rescan a safe clean checks git and access before it moves anything,
    /// with no scan and no deletion running. An empty list goes through only that part.
    @Test
    func buildingASafeCleansListHolds() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        var changes: [Bool] = []
        store.appNapGuard.onChange = { changes.append($0) }

        let summary = await store.performManualSafeCleanNow(pinnedCandidates: [])

        #expect(summary.deletedCount == 0)
        #expect(changes == [true, false])
    }
}

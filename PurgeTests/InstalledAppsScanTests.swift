import Combine
import Foundation
import Testing
@testable import Purge

/// The uninstaller's app scan, driven through the real store (#457). Rows, sizes
/// and totals are published in batches, so these check that a batch loses
/// nothing, and that the scan does not go back to one publish per app. The apps
/// are made-up bundles in a temporary folder, and no Library folder is read.
@MainActor
@Suite("Uninstaller app scan")
struct InstalledAppsScanTests {
    private let fm = FileManager.default

    // MARK: The whole scan

    @Test
    func everyAppSizeAndTotalArrivesInFewPublishes() async throws {
        let fixture = try Fixture(apps: 100)
        defer { fixture.cleanUp() }
        await fixture.loadIcons()
        // The same path found for two apps counts for the first one in the list.
        fixture.leftovers = { [root = fixture.root] index in
            let own = Self.item(root.appendingPathComponent("own-\(index)"), bytes: Int64(index + 1) * 100)
            guard index == 40 || index == 90 else { return [own] }
            return [own, Self.item(root.appendingPathComponent("shared"), bytes: 7_000)]
        }
        let store = fixture.scans.makeStore()
        var listPublishes = 0
        var totalPublishes = 0
        var footprintsBehind = 0
        let watching = [
            store.$installedApps.dropFirst().sink { _ in listPublishes += 1 },
            store.$removableBytesByAppID.dropFirst().sink { totals in
                totalPublishes += 1
                // The Overview reads the paths behind a total as soon as it lands.
                if totals.keys.contains(where: { store.appFootprintItemsByAppID[$0] == nil }) { footprintsBehind += 1 }
            }
        ]
        defer { watching.forEach { $0.cancel() } }

        let started = ContinuousClock.now
        await store.scanInstalledApps()
        #expect(store.installedApps.map(\.id) == fixture.apps.map(\.id))
        await store.awaitRemovableTotals()
        let beats = Int(started.duration(to: .now) / .milliseconds(140))

        let sizes = FolderSizing.directorySizes(at: fixture.apps.map(\.bundleURL), split: .spread)
        try #require(sizes.count == fixture.apps.count)
        #expect(store.installedApps.map(\.id) == fixture.apps.map(\.id))
        #expect(store.installedApps.map(\.bundleSizeBytes) == fixture.apps.map { sizes[$0.id] })
        for (index, app) in fixture.apps.enumerated() {
            let expected = (sizes[app.id] ?? 0) + Int64(index + 1) * 100 + (index == 40 ? 7_000 : 0)
            #expect(store.removableBytes(for: app) == expected)
            #expect(store.appFootprintItemsByAppID[app.id]?.reduce(0) { $0 + $1.bytes } == expected)
        }
        #expect(footprintsBehind == 0)
        // One publish per beat, and one each to clear the list, show the first
        // app, end the list and end the sizes. It was one per app and one per size.
        #expect(listPublishes <= beats + 4)
        #expect(totalPublishes <= beats + 2)
    }

    @Test
    func theFirstAppIsShownOnItsOwn() async throws {
        let fixture = try Fixture(apps: 30)
        defer { fixture.cleanUp() }
        let store = fixture.scans.makeStore()
        var shown: [Int] = []
        let watching = store.$installedApps.sink { shown.append($0.count) }
        defer { watching.cancel() }

        await store.scanInstalledApps()
        await store.awaitRemovableTotals()

        // Empty at launch, emptied by the scan, then the first app with no wait
        // for the 29 behind it.
        #expect(shown.prefix(3) == [0, 0, 1])
        #expect(shown == shown.sorted())
        #expect(shown.last == 30)
    }

    // MARK: The end of the scan

    @Test
    func theLastTotalsLandBeforeTheScanIsDoneAndSaved() async throws {
        let fixture = try Fixture(apps: 25)
        defer { fixture.cleanUp() }
        let file = fixture.root.appendingPathComponent("last-scan.json")
        let store = fixture.scans.makeStore(lastScanStore: LastScanStore(fileURL: file))
        var listedAtEnd: Int?
        var measuredAtEnd: Bool?
        let watching = [
            store.$isScanningInstalledApps.dropFirst().filter { !$0 }.sink { _ in listedAtEnd = store.installedApps.count },
            store.$isMeasuringRemovableTotals.dropFirst().removeDuplicates().filter { !$0 }.sink { _ in
                if store.hasCompletedInstalledAppsScan { measuredAtEnd = store.hasMeasuredAllRemovableTotals }
            }
        ]
        defer { watching.forEach { $0.cancel() } }

        await store.scanInstalledApps()
        await store.awaitRemovableTotals()

        #expect(listedAtEnd == 25)
        #expect(measuredAtEnd == true)
        #expect(store.isSettled(.apps))
        let sum = store.installedApps.reduce(Int64(0)) { $0 + store.removableBytes(for: $1) }
        #expect(sum > 0)
        #expect(store.scanRecords[.apps]?.bytes == sum)
        #expect(store.scanRecords[.apps]?.count == 25)

        store.flushLastScanWrites()
        let saved = try #require(LastScanStore(fileURL: file).load()?.apps)
        #expect(saved.rows.map(\.removableBytes) == store.installedApps.map { store.removableBytesByAppID[$0.id] })
    }

    /// What `installedApps` sets off as it changes: the vendor groups' inputs,
    /// the last scan's rows, and the Overview's figures.
    @Test
    func everythingThatFollowsTheListEndsUpToDate() async throws {
        let fixture = try Fixture(apps: 20)
        defer { fixture.cleanUp() }
        let gone = InstalledApp(
            name: "Gone", bundleURL: fixture.root.appendingPathComponent("Applications/Gone.app"),
            bundleID: nil, bundleSizeBytes: 5, isRunning: false
        )
        let store = fixture.scans.makeStore()
        store.lastScanRows.installedApps = [gone] + fixture.apps
        var staleTwins = 0
        let watching = store.$installedApps.sink { [weak store] _ in
            // One publish behind, by when the rows the last one listed are out.
            guard let store else { return }
            let live = Set(store.installedApps.map(\.id))
            if store.lastScanRows.installedApps.contains(where: { live.contains($0.id) }) { staleTwins += 1 }
        }
        defer { watching.cancel() }

        await store.scanInstalledApps()
        await store.awaitRemovableTotals()

        #expect(staleTwins == 0)
        #expect(store.lastScanRows.installedApps.isEmpty)
        #expect(store.appSuiteInputs.paths == fixture.apps.map(\.bundleURL.path).sorted())
        let totals = store.totals(for: .apps)
        #expect(totals.count == 20)
        #expect(totals.bytes == store.removableBytesByAppID.values.reduce(0, +))
        #expect(store.hasSessionResults(for: .apps))
    }

    // MARK: Cut short

    @Test
    func aNewScanLeavesNothingOfTheOneItReplaced() async throws {
        let old = try Fixture(apps: 12)
        defer { old.cleanUp() }
        let new = try Fixture(apps: 8)
        defer { new.cleanUp() }
        let list = HeldList<InstalledApp>()
        old.list = list
        let store = old.scans.makeStore()
        let first = Task { await store.scanInstalledApps() }
        list.send(old.apps.prefix(6))
        // One is on screen and five wait for the beat.
        #expect(await eventually { list.taken == 6 })

        old.list = nil
        old.found = new.apps
        await store.scanInstalledApps()
        let oldIDs = Set(old.apps.map(\.id))
        var oldRowsAfter = 0
        let watching = store.$installedApps.sink { apps in
            if apps.contains(where: { oldIDs.contains($0.id) }) { oldRowsAfter += 1 }
        }
        defer { watching.cancel() }
        list.send(old.apps.suffix(6))
        list.finish()
        await first.value
        await store.awaitRemovableTotals()
        // Longer than a publish of the replaced scan could still be waiting.
        try await Task.sleep(for: .milliseconds(400))

        #expect(oldRowsAfter == 0)
        #expect(store.installedApps.map(\.id) == new.apps.map(\.id))
        #expect(Set(store.removableBytesByAppID.keys) == Set(new.apps.map(\.id)))
        #expect(store.isSettled(.apps))
    }

    @Test
    func aRescanDuringTheTotalsCountsOnlyItsOwn() async throws {
        let fixture = try Fixture(apps: 10)
        defer { fixture.cleanUp() }
        let root = fixture.root
        fixture.leftovers = { _ in [Self.item(root.appendingPathComponent(UUID().uuidString), bytes: 1_000_000)] }
        fixture.holdsLeftovers = { $0 >= 3 }
        let store = fixture.scans.makeStore()
        await store.scanInstalledApps()
        let replaced = Task { await store.awaitRemovableTotals() }
        #expect(await eventually { fixture.heldLeftovers > 0 })

        fixture.leftovers = { _ in [Self.item(root.appendingPathComponent(UUID().uuidString), bytes: 50)] }
        fixture.holdsLeftovers = { _ in false }
        await store.scanInstalledApps()
        fixture.letLeftoversGo()
        await replaced.value
        await store.awaitRemovableTotals()

        #expect(store.installedApps.count == 10)
        for app in store.installedApps {
            #expect(store.removableBytesByAppID[app.id] == app.bundleSizeBytes + 50)
        }
        #expect(store.isSettled(.apps))
    }

    /// Stop keeps every app found before it, as one publish per app did, so an
    /// uninstall from the partial list still sees them all. Nothing lands after.
    @Test
    func stoppingTheListKeepsWhatWasFound() async throws {
        let fixture = try Fixture(apps: 12)
        defer { fixture.cleanUp() }
        await fixture.loadIcons()
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let store = fixture.scans.makeStore()
        let scan = Task { await store.scanInstalledApps() }
        list.send(fixture.apps.prefix(7))
        #expect(await eventually { list.taken == 7 })

        scan.cancel()
        list.send(fixture.apps.suffix(5))
        await scan.value
        #expect(store.installedApps.map(\.id) == fixture.apps.prefix(7).map(\.id))
        try await Task.sleep(for: .milliseconds(400))

        #expect(store.installedApps.count == 7)
        #expect(!store.isScanningInstalledApps)
        #expect(!store.hasCompletedInstalledAppsScan)
        #expect(!store.isMeasuringRemovableTotals)
        #expect(store.scanRecords[.apps] == nil)
    }

    @Test
    func stoppingTheTotalsDoesNotMarkTheScanDone() async throws {
        let fixture = try Fixture(apps: 10)
        defer { fixture.cleanUp() }
        fixture.holdsLeftovers = { $0 >= 4 }
        let store = fixture.scans.makeStore()
        await store.scanInstalledApps()
        #expect(await eventually { fixture.heldLeftovers == 4 && store.removableBytesByAppID.count == 4 })

        store.cancelRemovableTotals()
        await store.awaitRemovableTotals()
        fixture.letLeftoversGo()
        try await Task.sleep(for: .milliseconds(400))

        #expect(store.installedApps.count == 10)
        #expect(Set(store.removableBytesByAppID.keys) == Set(fixture.apps.prefix(4).map(\.id)))
        #expect(!store.isMeasuringRemovableTotals)
        #expect(!store.isSettled(.apps))
        #expect(store.scanRecords[.apps] == nil)
    }

    // MARK: The list changing mid-scan

    @Test
    func anAppRemovedWhileTheListFillsStaysGone() async throws {
        let fixture = try Fixture(apps: 9)
        defer { fixture.cleanUp() }
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let store = fixture.scans.makeStore()
        let scan = Task { await store.scanInstalledApps() }
        list.send(fixture.apps.prefix(5))
        #expect(await eventually { list.taken == 5 })

        // The first is on screen by now, and the fifth waits for the beat.
        for removed in [fixture.apps[0], fixture.apps[4]] {
            try fm.removeItem(at: removed.bundleURL)
            store.forgetRemovedApp(at: removed.bundleURL)
        }
        list.send(fixture.apps.suffix(4))
        list.finish()
        await scan.value
        await store.awaitRemovableTotals()

        let kept = [1, 2, 3, 5, 6, 7, 8].map { fixture.apps[$0].id }
        #expect(store.installedApps.map(\.id) == kept)
        #expect(Set(store.removableBytesByAppID.keys) == Set(kept))
        #expect(store.isSettled(.apps))
    }

    @Test
    func anAppRemovedDuringTheTotalsStaysGone() async throws {
        let fixture = try Fixture(apps: 8)
        defer { fixture.cleanUp() }
        fixture.holdsLeftovers = { $0 == 2 }
        let store = fixture.scans.makeStore()
        await store.scanInstalledApps()
        #expect(await eventually { fixture.heldLeftovers == 1 })

        let removed = fixture.apps[2]
        try fm.removeItem(at: removed.bundleURL)
        store.forgetRemovedApp(at: removed.bundleURL)
        fixture.letLeftoversGo()
        await store.awaitRemovableTotals()

        let kept = fixture.apps.map(\.id).filter { $0 != removed.id }
        #expect(store.installedApps.map(\.id) == kept)
        #expect(Set(store.removableBytesByAppID.keys) == Set(kept))
        #expect(store.isSettled(.apps))
    }

    // MARK: Deletion safety while the list fills

    /// A leftover two installed copies share stays while one of them does, also
    /// when the scan has found that copy but not published it yet.
    @Test
    func anUninstallMidScanSeesAppsNotPublishedYet() async throws {
        let fixture = try Fixture(apps: 2, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash))
        let scan = Task { await store.scanInstalledApps() }
        list.send(fixture.apps)
        #expect(await eventually { list.taken == 2 })

        try await withTemporaryHandoffRoot {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }
        #expect(trash.trashedPaths == [fixture.apps[0].id])

        list.finish()
        await scan.value
        #expect(store.installedApps.map(\.id) == [fixture.apps[1].id])
    }

    /// The same for Retry on an app that was held because its bundle would not move.
    @Test
    func aRetryMidScanSeesAppsNotPublishedYet() async throws {
        let fixture = try Fixture(apps: 2, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let trash = FakeTrash()
        trash.failNextCalls(1)
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(
            privilegedMover: { PrivilegedMoveResult(moved: [], failed: $0, indeterminate: [], helperAvailable: false) },
            home: fixture.root, trash: trash.trash, fullDiskAccessGranted: { false }
        ))
        store.helperIsEnabled = { true }
        store.installedApps = [fixture.apps[0]]
        try await withTemporaryHandoffRoot {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }
        let session = try #require(store.manualDeletionSession)
        let held = try #require(session.failedItems.first { $0.path == fixture.apps[0].id })
        #expect(trash.trashedPaths.isEmpty)

        let scan = Task { await store.scanInstalledApps() }
        list.send(fixture.apps)
        #expect(await eventually { list.taken == 2 })
        _ = try await withTemporaryHandoffRoot { await store.retryCleanFailure(held, session: session) }

        #expect(trash.trashedPaths == [fixture.apps[0].id])
        list.finish()
        await scan.value
        #expect(store.installedApps.map(\.id) == [fixture.apps[1].id])
    }

    /// The review sheet plans every ticked app the scan has found, and unticks
    /// what a copy that is found and not ticked still claims.
    @Test
    func aReviewMidScanSeesAppsNotPublishedYet() async throws {
        let fixture = try Fixture(apps: 3, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let store = fixture.scans.makeStore(uninstallScanner: AppUninstallScanner(
            home: fixture.root, homebrewPrefixes: []
        ))
        store.selectedAppIDs = Set(fixture.apps.prefix(2).map(\.id))
        let scan = Task { await store.scanInstalledApps() }
        list.send(fixture.apps.prefix(2))
        #expect(await eventually { list.taken == 2 })

        // The third app is on its way before the review reads its first folder, and
        // the review has a long Library to list, twice, before it needs the app.
        try fixture.fillCaches(files: 3_000)
        let sending = store.$isBuildingUninstallPlan.filter { $0 }.first().sink { _ in
            list.send(fixture.apps.suffix(1))
        }
        defer { sending.cancel() }
        await store.requestUninstallSelectedApps()

        let plan = try #require(store.uninstallPlan)
        #expect(plan.apps.map(\.app.id) == fixture.apps.prefix(2).map(\.id))
        #expect(store.installedApps.count == 3)
        let shared = plan.apps.flatMap(\.items).filter { $0.id == leftover.path }
        #expect(!shared.isEmpty)
        #expect(shared.allSatisfy { $0.isKeptForOtherApp && !$0.isSelected })
        list.finish()
        await scan.value
    }

    /// Ticking works for an app that is found and not published yet.
    @Test
    func tickingMidScanSeesAppsNotPublishedYet() async throws {
        let fixture = try Fixture(apps: 4)
        defer { fixture.cleanUp() }
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let store = fixture.scans.makeStore()
        let scan = Task { await store.scanInstalledApps() }
        list.send(fixture.apps.prefix(2))
        #expect(await eventually { list.taken == 2 })
        store.toggleAppSelected(id: fixture.apps[1].id)
        #expect(store.selectedAppIDs == [fixture.apps[1].id])

        list.send(fixture.apps.suffix(2))
        #expect(await eventually { list.taken == 4 })
        store.setAppsSelected(fixture.apps.map(\.id), true)
        #expect(store.selectedAppIDs == Set(fixture.apps.map(\.id)))
        list.finish()
        await scan.value
    }

    // MARK: Deletion safety for apps the scan has not reached

    /// The other copy is on disk in an app folder, and the running scan has not
    /// come to it. Its files stay all the same.
    @Test
    func anUninstallMidScanSeesAppsTheScanHasNotReached() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        try fixture.makeCopyOnADrive()
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash))
        let scan = Task { await store.scanInstalledApps() }
        list.send(fixture.apps)
        #expect(await eventually { list.taken == 1 })

        try await fixture.withDrives {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }

        #expect(trash.trashedPaths == [fixture.apps[0].id])
        let session = try #require(store.manualDeletionSession)
        #expect(session.failedItems.first { $0.path == leftover.path }?.reason == .keptForOtherApp)
        #expect(store.isScanningInstalledApps)
        list.finish()
        await scan.value
    }

    /// The same for Retry on an app that was held because its bundle would not move.
    @Test
    func aRetryMidScanSeesAppsTheScanHasNotReached() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        try fixture.makeCopyOnADrive()
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let trash = FakeTrash()
        trash.failNextCalls(1)
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(
            privilegedMover: { PrivilegedMoveResult(moved: [], failed: $0, indeterminate: [], helperAvailable: false) },
            home: fixture.root, trash: trash.trash, fullDiskAccessGranted: { false }
        ))
        store.helperIsEnabled = { true }
        store.installedApps = fixture.apps
        try await fixture.withDrives {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }
        let session = try #require(store.manualDeletionSession)
        let held = try #require(session.failedItems.first { $0.path == fixture.apps[0].id })
        #expect(trash.trashedPaths.isEmpty)

        // Nothing is listed yet when Retry is tapped.
        let scan = Task { await store.scanInstalledApps() }
        #expect(await eventually { list.taken == 0 })
        #expect(store.installedApps.isEmpty)
        _ = try await fixture.withDrives { await store.retryCleanFailure(held, session: session) }

        #expect(trash.trashedPaths == [fixture.apps[0].id])
        #expect(session.failedItems.first { $0.path == leftover.path }?.reason == .keptForOtherApp)
        list.finish()
        await scan.value
    }

    /// The review unticks what such a copy still claims, and opens while the scan runs.
    @Test
    func aReviewMidScanSeesAppsTheScanHasNotReached() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        try fixture.makeCopyOnADrive()
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let store = fixture.scans.makeStore(uninstallScanner: AppUninstallScanner(
            home: fixture.root, homebrewPrefixes: []
        ))
        store.selectedAppIDs = [fixture.apps[0].id]
        let scan = Task { await store.scanInstalledApps() }
        list.send(fixture.apps)
        #expect(await eventually { list.taken == 1 })

        try await fixture.withDrives { await store.requestUninstallSelectedApps() }

        #expect(store.isScanningInstalledApps)
        let plan = try #require(store.uninstallPlan)
        let shared = plan.apps.flatMap(\.items).filter { $0.id == leftover.path }
        #expect(!shared.isEmpty)
        #expect(shared.allSatisfy { $0.keptForApp == "Second Copy" && !$0.isSelected })
        list.finish()
        await scan.value
    }

    /// An app folder that is there and can't be read, or a folder inside one, may
    /// hold an app that uses the files. They stay, and the review offers none of
    /// them. Retry asks again: it takes them only once every folder can be read and
    /// no app in them uses the files.
    @Test(arguments: ["", "Vendor"], ["com.purgetest.sharedcopy", "com.purgetest.unrelated"])
    func leftoversStayWhileAnAppFolderCannotBeRead(folder: String, otherAppID: String) async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        let locked = try fixture.makeCopyOnADrive(bundleID: otherAppID, in: folder).deletingLastPathComponent()
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(
            fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash),
            uninstallScanner: AppUninstallScanner(home: fixture.root, homebrewPrefixes: [])
        )
        store.installedApps = fixture.apps
        store.selectedAppIDs = [fixture.apps[0].id]

        try await fixture.withDrives { await store.requestUninstallSelectedApps() }
        let reviewed = try #require(store.uninstallPlan).apps.flatMap(\.items)
        #expect(reviewed.contains { $0.id == leftover.path })
        #expect(reviewed.allSatisfy { $0.isSelected == ($0.category == .bundle) })
        // None can be ticked, on its own row or from the app's checkbox.
        #expect(reviewed.allSatisfy { $0.isLockedInReview == ($0.category != .bundle) })
        var toggled = try #require(store.uninstallPlan?.apps.first)
        toggled.toggleAllFromHeader()
        toggled.toggleAllFromHeader()
        #expect(toggled.selectedItems.map(\.category) == [.bundle])
        // The sheet and the finished screen name the folder.
        #expect(store.uninstallPlan?.unreadableAppFolders.map(\.standardizedFileURL.path) == [locked.standardizedFileURL.path])

        try await fixture.withDrives {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }
        #expect(trash.trashedPaths == [fixture.apps[0].id])
        let session = try #require(store.manualDeletionSession)
        let kept = try #require(session.failedItems.first { $0.path == leftover.path })
        #expect(kept.reason.showsRetry)
        #expect(session.notes.count { $0.contains(locked.lastPathComponent) } == 1)

        _ = try await fixture.withDrives { await store.retryCleanFailure(kept, session: session) }
        #expect(trash.trashedPaths == [fixture.apps[0].id])
        let stillKept = try #require(session.failedItems.first { $0.path == leftover.path })
        #expect(stillKept.reason.showsRetry)
        #expect(session.notes.count { $0.contains(locked.lastPathComponent) } == 1)

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        _ = try await fixture.withDrives { await store.retryCleanFailure(stillKept, session: session) }
        if otherAppID == "com.purgetest.sharedcopy" {
            #expect(trash.trashedPaths == [fixture.apps[0].id])
            #expect(session.failedItems.first { $0.path == leftover.path }?.reason == .keptForOtherApp)
        } else {
            #expect(trash.trashedPaths == [fixture.apps[0].id, leftover.path])
            #expect(session.failedItems.isEmpty)
        }
    }

    /// So does an app that is there and won't say which one it is: it may be a second
    /// copy. One that just has no bundle id, as some old apps, keeps nothing.
    @Test(arguments: [true, false])
    func leftoversStayWhileAnAppsInfoCannotBeRead(infoIsThere: Bool) async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        let copy = try fixture.makeCopyOnADrive()
        let info = copy.appendingPathComponent("Contents/Info.plist")
        if infoIsThere {
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: info.path)
        } else {
            try fm.removeItem(at: info)
        }
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(
            fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash),
            uninstallScanner: AppUninstallScanner(home: fixture.root, homebrewPrefixes: [])
        )
        store.installedApps = fixture.apps
        store.selectedAppIDs = [fixture.apps[0].id]

        try await fixture.withDrives { await store.requestUninstallSelectedApps() }
        let unreadable = store.uninstallPlan?.unreadableAppFolders.map(\.standardizedFileURL.path)
        #expect(unreadable == (infoIsThere ? [copy.standardizedFileURL.path] : []))

        try await fixture.withDrives {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }
        #expect(trash.trashedPaths == [fixture.apps[0].id] + (infoIsThere ? [] : [leftover.path]))
    }

    /// An app that took the removed one's place counts too, when it can't be read,
    /// also when the removed one had no bundle id.
    @Test(arguments: ["com.purgetest.sharedcopy", nil])
    func leftoversStayWhenAnUnreadableAppTookThePlace(removedID: String?) async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        // The fake Trash leaves the bundle in place, as if another app came there.
        let place = try fixture.makeCopyOnADrive()
        let info = place.appendingPathComponent("Contents/Info.plist")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: info.path)
        let removed = InstalledApp(
            name: "Second Copy", bundleURL: place, bundleID: removedID, bundleSizeBytes: 0, isRunning: false
        )
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(
            fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash),
            uninstallScanner: AppUninstallScanner(home: fixture.root, homebrewPrefixes: [])
        )
        store.installedApps = [removed]
        store.selectedAppIDs = [removed.id]
        try await fixture.withDrives {
            // Before the move, an app that never had an id is itself the unreadable one,
            // so it doesn't lock its own leftovers.
            await store.requestUninstallSelectedApps()
            #expect(store.uninstallPlan?.unreadableAppFolders.isEmpty == (removedID == nil))
            await store.confirmUninstallPlan(Self.plan(for: removed, leftover: leftover))
        }
        #expect(trash.trashedPaths == [removed.id])
    }

    /// A folder the user added for apps still counts when Purge can't reach it, though
    /// it is no longer listed as there.
    @Test
    func leftoversStayWhileAnAddedFolderCannotBeReached() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        let parent = fixture.root.appendingPathComponent("Tools", isDirectory: true)
        let added = parent.appendingPathComponent("Apps", isDirectory: true)
        try fm.createDirectory(at: added, withIntermediateDirectories: true)
        defer { try? unlock(parent) }
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash))
        store.installedApps = fixture.apps
        try await fixture.withDrives {
            #expect(AppFolders.add(added, home: fixture.root) == (nil, false))
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: parent.path)
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }
        #expect(trash.trashedPaths == [fixture.apps[0].id])
        let session = try #require(store.manualDeletionSession)
        #expect(session.notes.contains { $0.contains("Tools/Apps") })
    }

    /// The same for the leftovers of a held app, once its bundle has gone on Retry.
    @Test
    func aHeldAppsLeftoversCanBeRetriedOnceTheAppFoldersCanBeRead() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        let locked = try fixture.makeCopyOnADrive(bundleID: "com.purgetest.unrelated").deletingLastPathComponent()
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let trash = FakeTrash()
        trash.failNextCalls(1)
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(
            privilegedMover: { PrivilegedMoveResult(moved: [], failed: $0, indeterminate: [], helperAvailable: false) },
            home: fixture.root, trash: trash.trash, fullDiskAccessGranted: { false }
        ))
        store.helperIsEnabled = { true }
        store.installedApps = fixture.apps
        try await fixture.withDrives {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }
        let session = try #require(store.manualDeletionSession)
        let held = try #require(session.failedItems.first { $0.path == fixture.apps[0].id })
        _ = try await fixture.withDrives { await store.retryCleanFailure(held, session: session) }
        #expect(trash.trashedPaths == [fixture.apps[0].id])
        let kept = try #require(session.failedItems.first { $0.path == leftover.path })
        #expect(kept.reason.showsRetry)
        #expect(session.notes.count { $0.contains(locked.lastPathComponent) } == 1)

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        _ = try await fixture.withDrives { await store.retryCleanFailure(kept, session: session) }
        #expect(trash.trashedPaths == [fixture.apps[0].id, leftover.path])
        #expect(session.failedItems.isEmpty)
    }

    /// A listed app that another one replaced at the same path doesn't hide it: the
    /// app on disk now keeps its files.
    @Test
    func anAppThatReplacedAListedOneKeepsItsFiles() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        let copy = try fixture.makeCopyOnADrive()
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash))
        store.installedApps = fixture.apps + [InstalledApp(
            name: "Before", bundleURL: copy, bundleID: "com.purgetest.before", bundleSizeBytes: 0, isRunning: false
        )]
        try await fixture.withDrives {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }
        #expect(trash.trashedPaths == [fixture.apps[0].id])
    }

    /// Two drives can hold different apps at one path (#99). Removing the one that is
    /// plugged in takes nothing the other still uses.
    @Test
    func anotherDrivesAppAtTheRemovedPathKeepsItsFiles() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = fixture.root.appendingPathComponent("Library/Application Support/Field Kit", isDirectory: true)
        try fm.createDirectory(at: leftover, withIntermediateDirectories: true)
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash))
        store.installedApps = fixture.apps
        try await fixture.withDrives {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode([DriveAppMemory.Entry(
                bundlePath: fixture.apps[0].id, bundleID: "com.purgetest.fieldkit", name: "Field Kit",
                rootPath: fixture.apps[0].bundleURL.deletingLastPathComponent().path, lastSeen: Date(),
                volumeID: "ANOTHER-DRIVE"
            )]).write(to: DriveAppMemory.file)
            await store.confirmUninstallPlan(
                Self.plan(for: fixture.apps[0], leftover: leftover, category: .applicationSupport)
            )
        }
        #expect(trash.trashedPaths == [fixture.apps[0].id])
    }

    // MARK: Retry of a leftover kept over an app folder that can't be read

    /// Uninstalls the fixture's app while the drive's app folder can't be read, and
    /// returns the leftover's row.
    private func keepLeftover(
        _ leftover: URL, category: UninstallCategory, fixture: Fixture, store: PurgeStore, locked: URL
    ) async throws -> (CleanFailureItem, DeletionSession) {
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        store.installedApps = fixture.apps
        try await fixture.withDrives {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover, category: category))
        }
        let session = try #require(store.manualDeletionSession)
        return (try #require(session.failedItems.first { $0.path == leftover.path }), session)
    }

    private func unlock(_ folder: URL) throws {
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }

    /// A hidden home folder from the catalog (#228) is checked like any leftover.
    @Test
    func aRetriedHomeFolderStaysWhileItsAppIsInstalled() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.trae.app")
        defer { fixture.cleanUp() }
        let leftover = fixture.root.appendingPathComponent(".trae", isDirectory: true)
        try fm.createDirectory(at: leftover, withIntermediateDirectories: true)
        let locked = try fixture.makeCopyOnADrive().deletingLastPathComponent()
        defer { try? unlock(locked) }
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash))
        let (kept, session) = try await keepLeftover(
            leftover, category: .homeFolderData, fixture: fixture, store: store, locked: locked
        )

        _ = try await fixture.withDrives { await store.retryCleanFailure(kept, session: session) }
        #expect(trash.trashedPaths == [fixture.apps[0].id])
        try unlock(locked)
        _ = try await fixture.withDrives { await store.retryCleanFailure(kept, session: session) }
        #expect(trash.trashedPaths == [fixture.apps[0].id])
        #expect(session.failedItems.map(\.reason) == [.keptForOtherApp])
    }

    /// A startup item's job stops before its plist moves on Retry too (#462), and
    /// quitting asks first meanwhile.
    @Test
    func aRetriedStartupItemStopsItsJobFirst() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = fixture.root.appendingPathComponent("Library/LaunchAgents/com.purgetest.sharedcopy.plist")
        try fm.createDirectory(at: leftover.deletingLastPathComponent(), withIntermediateDirectories: true)
        let job: NSDictionary = ["Label": "com.purgetest.sharedcopy", "Program": "/nonexistent/purgetest"]
        try job.write(to: leftover)
        let locked = try fixture.makeCopyOnADrive(bundleID: "com.purgetest.unrelated").deletingLastPathComponent()
        defer { try? unlock(locked) }
        let trash = FakeTrash()
        let events = EventLog()
        let moveToTrash = trash.trash
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(home: fixture.root, trash: {
            events.add("move \($0.lastPathComponent)")
            try moveToTrash($0)
            // Gone, as after a real move, so nothing starts its job again.
            if $0.standardizedFileURL.path == leftover.path { try FileManager.default.removeItem(at: $0) }
        }))
        // Both run off the main thread, while the Retry waits for them.
        let holdsQuit: @Sendable () -> Bool = { [weak store] in
            DispatchQueue.main.sync { MainActor.assumeIsolated { store?.holdsQuit ?? false } }
        }
        store.startupJobStopper = {
            events.add("stop \($0.label), holds quit \(holdsQuit())")
            return .stopped
        }
        store.startupJobStarter = { _ in
            events.add("start")
            return true
        }
        let (kept, session) = try await keepLeftover(
            leftover, category: .launchAgents, fixture: fixture, store: store, locked: locked
        )
        #expect(events.all == ["move \(fixture.apps[0].bundleURL.lastPathComponent)"])
        #expect(!store.holdsQuit)

        try unlock(locked)
        _ = try await fixture.withDrives { await store.retryCleanFailure(kept, session: session) }
        #expect(trash.trashedPaths == [fixture.apps[0].id, leftover.path])
        #expect(events.all.dropFirst() == [
            "stop com.purgetest.sharedcopy, holds quit true",
            "move com.purgetest.sharedcopy.plist"
        ])
        #expect(!store.holdsQuit)
        #expect(session.startupRestart == .finishRemoving)
    }

    /// One the user removed in Finder meanwhile leaves the list, whatever Purge can read.
    @Test
    func aKeptLeftoverThatIsGoneLeavesTheList() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        let locked = try fixture.makeCopyOnADrive(bundleID: "com.purgetest.unrelated").deletingLastPathComponent()
        defer { try? unlock(locked) }
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash))
        let (kept, session) = try await keepLeftover(
            leftover, category: .preferences, fixture: fixture, store: store, locked: locked
        )

        try fm.removeItem(at: leftover)
        _ = try await fixture.withDrives { await store.retryCleanFailure(kept, session: session) }
        #expect(session.failedItems.isEmpty)
        #expect(trash.trashedPaths == [fixture.apps[0].id])
    }

    /// With no other copy anywhere, a removal during a scan still takes the files.
    @Test
    func anUninstallMidScanTakesFilesNoOtherAppUses() async throws {
        let fixture = try Fixture(apps: 1, bundleID: "com.purgetest.sharedcopy")
        defer { fixture.cleanUp() }
        let leftover = try fixture.makeSharedLeftover()
        try fixture.makeCopyOnADrive(bundleID: "com.purgetest.unrelated")
        let list = HeldList<InstalledApp>()
        fixture.list = list
        let trash = FakeTrash()
        let store = fixture.scans.makeStore(fileDeleter: FileDeleter(home: fixture.root, trash: trash.trash))
        let scan = Task { await store.scanInstalledApps() }
        list.send(fixture.apps)
        #expect(await eventually { list.taken == 1 })

        try await fixture.withDrives {
            await store.confirmUninstallPlan(Self.plan(for: fixture.apps[0], leftover: leftover))
        }

        #expect(trash.trashedPaths == [fixture.apps[0].id, leftover.path])
        list.finish()
        await scan.value
    }

    // MARK: Helpers

    private static func plan(
        for app: InstalledApp, leftover: URL, category: UninstallCategory = .preferences
    ) -> UninstallPlan {
        UninstallPlan(id: app.id, apps: [UninstallAppPlan(app: app, items: [
            item(app.bundleURL, bytes: 4_096, category: .bundle, reason: .appBundle),
            item(leftover, bytes: 512, category: category)
        ])])
    }

    private static func item(
        _ url: URL,
        bytes: Int64,
        category: UninstallCategory = .caches,
        reason: MatchReason = .bundleID
    ) -> UninstallItem {
        UninstallItem(
            path: url, sizeBytes: bytes, category: category,
            safetyInfo: SafetyInfo(level: .medium, headline: "Example", explanation: "", recoverySteps: "", reinstallCommand: nil),
            matchReason: reason, isSelected: true
        )
    }

    /// What the fakes were asked to do, in order.
    private final class EventLog: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        var all: [String] { lock.withLock { events } }
        func add(_ event: String) { lock.withLock { events.append(event) } }
    }

    /// Made-up bundles in a temporary home, and what a scan of them finds.
    @MainActor
    private final class Fixture {
        let root: URL
        let apps: [InstalledApp]
        let scans = FakeScans()
        /// The apps the next scan lists, all at once, unless `list` is set.
        var found: [InstalledApp]
        var list: HeldList<InstalledApp>?
        /// What an app's total counts beside its bundle, by its place in `apps`.
        var leftovers: (Int) -> [UninstallItem] = { _ in [] }
        /// The apps whose leftover scan waits for `letLeftoversGo`.
        var holdsLeftovers: (Int) -> Bool = { _ in false }
        private var held: [() -> Void] = []
        var heldLeftovers: Int { held.count }

        init(apps count: Int, bundleID: String? = nil) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("InstalledAppsScanTests-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            var apps: [InstalledApp] = []
            for index in 0..<count {
                // Not in name order, so a list that got sorted would show.
                let name = "Zqx \((index * 7) % count) \(index)"
                let url = root.appendingPathComponent("Applications/\(name).app", isDirectory: true)
                let contents = url.appendingPathComponent("Contents", isDirectory: true)
                try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
                try Data(repeating: 1, count: (index % 5 + 1) * 5_000).write(to: contents.appendingPathComponent("data"))
                apps.append(InstalledApp(
                    name: name, bundleURL: url, bundleID: bundleID ?? "com.purgetest.app\(index)",
                    bundleSizeBytes: 0, isRunning: false
                ))
            }
            self.apps = apps
            found = apps
            scans.hasAccess = true
            // Weak: a totals pass can outlast its test, and then finds nothing.
            scans.installedApps = { [weak self] in
                if let list = self?.list { return list.stream() }
                let (stream, continuation) = AsyncStream<InstalledApp>.makeStream()
                self?.found.forEach { continuation.yield($0) }
                continuation.finish()
                return stream
            }
            scans.appLeftovers = { [weak self] in self?.leftoverStream(for: $0) ?? AsyncStream { $0.finish() } }
        }

        /// The scan loads each app's icon, which for a bundle macOS has not seen
        /// takes long enough that a beat holds only a few. Loaded ahead, the whole
        /// list arrives within one beat, as it does for apps already on the Mac.
        func loadIcons() async {
            for app in apps {
                _ = BrandIconService.shared.installedAppIcon(standardizedPath: app.id)
                await Task.yield()
            }
        }

        private func leftoverStream(for app: InstalledApp) -> AsyncStream<UninstallItem> {
            let (stream, continuation) = AsyncStream<UninstallItem>.makeStream()
            let index = apps.firstIndex { $0.id == app.id } ?? 0
            // The bundle's own size comes from the bundle pass, never from here.
            let items = [InstalledAppsScanTests.item(app.bundleURL, bytes: 0, category: .bundle, reason: .appBundle)]
                + leftovers(index)
            let finish = {
                items.forEach { continuation.yield($0) }
                continuation.finish()
            }
            if holdsLeftovers(index) { held.append(finish) } else { finish() }
            return stream
        }

        /// A preferences file every app in the fixture claims by its bundle id.
        func makeSharedLeftover() throws -> URL {
            let id = apps[0].bundleID ?? ""
            let url = root.appendingPathComponent("Library/Preferences/\(id).plist")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: 512).write(to: url)
            return url
        }

        /// Another app, on disk in the `Applications` folder of a made-up drive.
        /// The held list never sends it, so only a read of the disk finds it.
        /// Without a bundle id it is a second copy of the fixture's first app.
        @discardableResult
        func makeCopyOnADrive(bundleID: String? = nil, in folder: String = "") throws -> URL {
            let bundle = root.appendingPathComponent("Volumes/SSD/Applications", isDirectory: true)
                .appendingPathComponent(folder, isDirectory: true)
                .appendingPathComponent("Second Copy.app", isDirectory: true)
            let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info: NSDictionary = ["CFBundleIdentifier": bundleID ?? apps[0].bundleID ?? ""]
            try info.write(to: contents.appendingPathComponent("Info.plist"))
            return bundle
        }

        /// Runs `body` with the made-up drives attached, no app folder of this Mac in
        /// sight, and the app records in a temporary folder.
        func withDrives<T>(_ body: () async throws -> T) async throws -> T {
            try await withTemporaryHandoffRoot {
                let volumes = root.appendingPathComponent("Volumes", isDirectory: true)
                let apps = volumes.appendingPathComponent("SSD/Applications", isDirectory: true)
                return try await AppFolders.$volumes.withValue(volumes) {
                    try await AppUninstallScanner.$appsOnDiskRoots.withValue([apps]) { try await body() }
                }
            }
        }

        /// Files no app here claims, for a leftover scan to go through.
        func fillCaches(files: Int) throws {
            let folder = root.appendingPathComponent("Library/Caches", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for index in 0..<files {
                try Data().write(to: folder.appendingPathComponent("org.example.unclaimed-\(index)"))
            }
        }

        func letLeftoversGo() {
            let waiting = held
            held = []
            holdsLeftovers = { _ in false }
            waiting.forEach { $0() }
        }

        func cleanUp() {
            letLeftoversGo()
            list?.finish()
            scans.cleanUp()
            try? FileManager.default.removeItem(at: root)
        }
    }
}

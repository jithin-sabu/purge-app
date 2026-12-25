import AppKit
import Foundation
import Testing
@testable import Purge

/// The App Intents call into `IntentRouter`; these check what each one does to
/// the store and the window, with no window and no real defaults.
@MainActor
@Suite("App Intents route into the window")
struct IntentRouterTests {

    /// Counts reveals instead of touching `NSApp`.
    private final class RevealCounter {
        var count = 0
    }

    private static func makeRouter(
        store: PurgeStore,
        reveals: RevealCounter,
        onboardingDone: Bool = true
    ) -> IntentRouter {
        IntentRouter(store: store, reveal: { reveals.count += 1 }, onboardingDone: { onboardingDone })
    }

    // MARK: Scan for Junk

    @Test("Scanning while idle runs the limited scan without Full Disk Access")
    func scanWhileIdleWithoutAccess() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        let reveals = RevealCounter()
        let router = Self.makeRouter(store: store, reveals: reveals)

        let outcome = await router.scanMac()

        #expect(outcome == .scanned(safeBytes: 0))
        #expect(fake.generalAccesses == [.limited])
        #expect(fake.log.isEmpty)
        #expect(store.selectedTab == .overview)
        #expect(reveals.count == 1)
        fake.cleanUp()
    }

    @Test("Scanning while idle with Full Disk Access queues every category")
    func scanWhileIdleWithAccess() async {
        let fake = FakeScans()
        fake.hasAccess = true
        let store = fake.makeStore()
        let router = Self.makeRouter(store: store, reveals: RevealCounter())

        _ = await router.scanMac()

        #expect(fake.generalAccesses == [.full])
        #expect(await eventually { fake.log == ["step largeFiles", "step apps", "step leftovers"] })
        fake.cleanUp()
    }

    @Test("A scan already running is joined, not started again")
    func scanJoinsRunningScan() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        let router = Self.makeRouter(store: store, reveals: RevealCounter())
        fake.holdsGeneral = true
        store.startLaunchScans()
        #expect(await eventually { fake.generalAccesses.count == 1 })

        let answer = Task { await router.scanMac() }
        // Give the intent a chance to queue anything it wrongly would.
        try? await Task.sleep(for: .milliseconds(50))
        fake.cleanUp()

        #expect(await answer.value == .scanned(safeBytes: 0))
        #expect(fake.generalAccesses.count == 1)
    }

    /// With Scan when Purge opens off, a running queue can be one tab's scan (#366).
    @Test("Joining one tab's scan still scans every category")
    func scanJoinsOneTabsScan() async {
        let fake = FakeScans()
        fake.hasAccess = true
        fake.holdsGeneral = true
        let store = fake.makeStore()
        let router = Self.makeRouter(store: store, reveals: RevealCounter())
        store.requestScanIfNeeded(.cachesAndDevTools)
        #expect(await eventually { fake.generalAccesses.count == 1 })

        let answer = Task { await router.scanMac() }
        #expect(await eventually { store.isScanQueued(.leftovers) })
        fake.finishHeldGeneral()

        #expect(await answer.value == .scanned(safeBytes: 0))
        #expect(await eventually { fake.log == ["step largeFiles", "step apps", "step leftovers"] })
        #expect(fake.generalAccesses.count == 1)
        fake.cleanUp()
    }

    @Test("Nothing scans while a clean is running")
    func scanWaitsForClean() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        store.isDeleting = true
        let reveals = RevealCounter()
        let router = Self.makeRouter(store: store, reveals: reveals)

        #expect(await router.scanMac() == .busyCleaning)
        #expect(fake.generalAccesses.isEmpty)
        #expect(reveals.count == 1)
        fake.cleanUp()
    }

    @Test("Before onboarding is done nothing scans")
    func scanBeforeOnboarding() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        let router = Self.makeRouter(store: store, reveals: RevealCounter(), onboardingDone: false)

        #expect(await router.scanMac() == .needsSetup)
        #expect(fake.generalAccesses.isEmpty)
        fake.cleanUp()
    }

    @Test("The answer wording fits each outcome")
    func scanAnswerValues() {
        #expect(IntentRouter.ScanOutcome.scanned(safeBytes: 0).dialog == "No junk to clean right now.")
        #expect(IntentRouter.ScanOutcome.scanned(safeBytes: 2_000_000).dialog.contains("safe to clean"))
    }

    @Test("The answer puts the size in bold")
    func styledAnswerBoldsSize() {
        let answer = IntentRouter.ScanOutcome.scanned(safeBytes: 1_576_079_360).styledAnswer
        #expect(String(answer.characters).hasPrefix("Found "))
        let bold = answer.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        #expect(bold.count == 1)
        #expect(String(answer[bold[0].range].characters) == formatBytes(1_576_079_360))
        #expect(String(IntentRouter.ScanOutcome.busyCleaning.styledAnswer.characters) == IntentRouter.ScanOutcome.busyCleaning.dialog)
    }

    // MARK: Clean Safe Junk

    @Test("With nothing safe found, nothing is cleaned")
    func cleanWithNothingFound() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        let reveals = RevealCounter()
        let router = Self.makeRouter(store: store, reveals: reveals)

        #expect(await router.cleanSafeJunk(reduceMotion: true) == .nothingToClean)
        #expect(!store.isDeleting)
        #expect(store.selectedTab == .overview)
        #expect(reveals.count == 1)
        fake.cleanUp()
    }

    /// The tests above all end before anything moves. Here the scan finds a Safe
    /// row and a Check First one: only the Safe one moves, through a fake Trash
    /// that moves nothing (#171), and the answer says how much (#189). Neither
    /// folder is ever made.
    @Test("Safe rows the scan found are cleaned, and nothing else")
    func cleanMovesOnlySafeRows() async {
        func row(_ level: SafetyLevel) -> CacheItem {
            // Named so the tier list rates it (`.ShipIt`): before a move, a folder in
            // `~/Library/Caches` no rule knows must have a browser cache's shape (#452).
            let folder = "com.purge.test.intent-\(UUID().uuidString).ShipIt"
            return CacheItem(
                definitionKey: nil,
                location: CacheLocation(
                    path: URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
                        .appendingPathComponent("Library/Caches/\(folder)", isDirectory: true),
                    sizeBytes: 2_000_000,
                    lastModified: .distantPast,
                    folderName: folder
                ),
                appName: folder,
                safetyInfo: SafetyInfo(level: level, headline: folder, explanation: "", recoverySteps: "", reinstallCommand: nil)
            )
        }
        let safe = row(.safe)
        let checkFirst = row(.medium)
        let fake = FakeScans()
        fake.hasAccess = true
        fake.generalEvents = [safe, checkFirst].flatMap { item -> [CacheScanEvent] in
            [.found(item), .sizeResolved(path: item.path.standardizedFileURL.path, sizeBytes: 2_000_000, lastModified: .distantPast)]
        }
        let trash = FakeTrash()
        let store = fake.makeStore(fileDeleter: FileDeleter(trash: trash.trash))
        let router = Self.makeRouter(store: store, reveals: RevealCounter())

        #expect(await router.cleanSafeJunk(reduceMotion: true) == .cleaned(bytes: 2_000_000, failedCount: 0))
        #expect(trash.trashedPaths == [safe.path.standardizedFileURL.path])
        #expect(fake.generalAccesses.count == 1)
        fake.cleanUp()
    }

    /// An automation can run this with nobody at the Mac, so a build cache in use
    /// stays, and the answer and the cleaning screen both say why (#567).
    @Test("A build cache in use stays, and the answer says so")
    func cleanLeavesACacheInUse() async throws {
        func row(_ name: String) -> CacheItem {
            let folder = "com.purge.test.intent-\(name)-\(UUID().uuidString).ShipIt"
            return CacheItem(
                definitionKey: nil,
                location: CacheLocation(
                    path: URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
                        .appendingPathComponent("Library/Caches/\(folder)", isDirectory: true),
                    sizeBytes: 2_000_000,
                    lastModified: .distantPast,
                    folderName: folder
                ),
                appName: name,
                safetyInfo: SafetyInfo(level: .safe, headline: name, explanation: "", recoverySteps: "", reinstallCommand: nil)
            )
        }
        let check: FileDeleter.InUseCheck = { url in
            if url.path.contains("intent-busy") { return .inUse }
            return url.path.contains("intent-unknown") ? .unavailable : .free
        }
        func run(_ rows: [CacheItem]) async -> (IntentRouter.CleanOutcome, FakeTrash, DeletionSession?) {
            let fake = FakeScans()
            defer { fake.cleanUp() }
            fake.hasAccess = true
            fake.generalEvents = rows.flatMap { item -> [CacheScanEvent] in
                [.found(item), .sizeResolved(path: item.path.standardizedFileURL.path, sizeBytes: 2_000_000, lastModified: .distantPast)]
            }
            let trash = FakeTrash()
            let store = fake.makeStore(fileDeleter: FileDeleter(trash: trash.trash))
            let router = Self.makeRouter(store: store, reveals: RevealCounter())
            let outcome = await router.cleanSafeJunk(reduceMotion: true, inUseCheck: check)
            return (outcome, trash, store.interactiveSafeCleanupSession)
        }

        let (kept, untouched, keptSession) = await run([row("busy"), row("unknown")])
        #expect(kept == .nothingMovedWithCacheInUse)
        #expect(kept.dialog == "Nothing moved. Something safe to clean was in use, or Purge couldn't check it.")
        #expect(untouched.trashedPaths.isEmpty)
        let session = try #require(keptSession)
        #expect(session.outcome == .skippedOnly)
        #expect(Set(session.failedItems.map(\.reason)) == [.cacheInUse, .cacheNotChecked])
        // A Retry doesn't look again, so it would move a cache still in use.
        #expect(session.failedItems.allSatisfy { !$0.reason.showsRetry })

        let idle = row("idle")
        let (some, trash, _) = await run([row("busy"), idle])
        #expect(some == .cleaned(bytes: 2_000_000, failedCount: 1))
        #expect(trash.trashedPaths == [idle.path.standardizedFileURL.path])
    }

    @Test("Results from the last hour are cleaned from without scanning again")
    func cleanReusesFreshResults() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        let router = Self.makeRouter(store: store, reveals: RevealCounter())
        _ = await router.scanMac()
        #expect(fake.generalAccesses.count == 1)

        #expect(await router.cleanSafeJunk(reduceMotion: true) == .nothingToClean)
        #expect(fake.generalAccesses.count == 1)
        fake.cleanUp()
    }

    @Test("Results older than an hour are rescanned, App Caches and Dev Tools only")
    func cleanRescansStaleResults() async {
        let fake = FakeScans()
        fake.hasAccess = true
        let store = fake.makeStore()
        let router = Self.makeRouter(store: store, reveals: RevealCounter())
        store.requestScan(.cachesAndDevTools)
        #expect(await eventually { store.hasSessionResults(for: .cachesAndDevTools) && !store.scanQueue.isRunning })
        #expect(fake.generalAccesses.count == 1)

        let later = Date().addingTimeInterval(MenuViewModel.stalenessWindow + 60)
        #expect(await router.cleanSafeJunk(reduceMotion: true, now: later) == .nothingToClean)
        #expect(fake.generalAccesses.count == 2)
        // Large Files, apps and leftovers are not part of a clean.
        #expect(fake.log.isEmpty)
        fake.cleanUp()
    }

    @Test("With no results yet it scans once before cleaning")
    func cleanScansWhenNoResults() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        let router = Self.makeRouter(store: store, reveals: RevealCounter())

        #expect(await router.cleanSafeJunk(reduceMotion: true) == .nothingToClean)
        #expect(fake.generalAccesses.count == 1)
        fake.cleanUp()
    }

    @Test("Nothing is cleaned while a clean is already running")
    func cleanWhileCleaning() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        store.isDeleting = true
        let router = Self.makeRouter(store: store, reveals: RevealCounter())

        #expect(await router.cleanSafeJunk(reduceMotion: true) == .busyCleaning)
        #expect(fake.generalAccesses.isEmpty)
        fake.cleanUp()
    }

    @Test("Before onboarding is done nothing is scanned or cleaned")
    func cleanBeforeOnboarding() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        let router = Self.makeRouter(store: store, reveals: RevealCounter(), onboardingDone: false)

        #expect(await router.cleanSafeJunk(reduceMotion: true) == .needsSetup)
        #expect(fake.generalAccesses.isEmpty)
        fake.cleanUp()
    }

    @Test("The clean answer bolds the size and owns up to failures")
    func cleanAnswerWording() {
        let size = formatBytes(1_610_000_000)
        let clean = IntentRouter.CleanOutcome.cleaned(bytes: 1_610_000_000, failedCount: 0)
        #expect(clean.dialog == "Moved \(size) of junk to the Trash.")
        #expect(clean.styledAnswer.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.count == 1)
        #expect(IntentRouter.CleanOutcome.cleaned(bytes: 1_610_000_000, failedCount: 2).dialog
            == "Moved \(size) of junk to the Trash. 2 items couldn't be moved.")
        #expect(IntentRouter.CleanOutcome.cleaned(bytes: 0, failedCount: 3).dialog
            == "Purge couldn't move the junk to the Trash. Open Purge to see why.")
    }

    // MARK: Uninstall an app

    @Test("Uninstall opens the review for that app alone once the app list has it")
    func uninstallOpensReview() async throws {
        let fake = FakeScans()
        fake.hasAccess = true
        let store = fake.makeStore()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = folder.appendingPathComponent("Zoom.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let zoom = InstalledApp(name: "Zoom", bundleURL: bundle, bundleID: "test.zoom", bundleSizeBytes: 0, isRunning: false)
        store.installedApps = [zoom, Self.app("Other")]
        store.selectedAppIDs = [Self.app("Other").id]
        store.uninstallSection = .leftovers
        let reveals = RevealCounter()
        var reviews: [Set<String>] = []
        let router = IntentRouter(
            store: store,
            reveal: { reveals.count += 1 },
            onboardingDone: { true },
            reviewUninstall: { reviews.append(store.selectedAppIDs) }
        )

        await router.showUninstaller(appID: zoom.id, name: "Zoom")

        #expect(store.selectedTab == .uninstaller)
        #expect(store.uninstallSection == .installedApps)
        #expect(store.uninstallerFocus == UninstallerFocus(appID: zoom.id, name: "Zoom"))
        #expect(reviews == [[zoom.id]])
        #expect(reveals.count == 1)
        fake.cleanUp()
    }

    /// A list that still holds an app removed from disk opens no review for it (#176).
    @Test("A listed app that is gone from disk gets the gone alert, not a review")
    func uninstallListedButGoneShowsAlert() async {
        let fake = FakeScans()
        fake.hasAccess = true
        let store = fake.makeStore()
        let gone = Self.app("Gone-\(UUID().uuidString)")
        store.installedApps = [gone]
        var reviewed = false
        var refusals: [String] = []
        let router = IntentRouter(
            store: store, reveal: {}, onboardingDone: { true },
            reviewUninstall: { reviewed = true },
            showRefusal: { title, _ in refusals.append(title) }
        )

        await router.showUninstaller(appID: gone.id, name: "Gone")

        #expect(!reviewed)
        #expect(refusals == [IntentRouter.UninstallMiss.gone(name: "Gone").refusal.title])
        fake.cleanUp()
    }

    @Test("Without Full Disk Access the tab asks for it and the review waits")
    func uninstallWithoutAccessSkipsReview() async {
        let fake = FakeScans()
        let store = fake.makeStore()
        let zoom = Self.app("Zoom")
        store.installedApps = [zoom]
        var reviewed = false
        let router = IntentRouter(
            store: store, reveal: {}, onboardingDone: { true },
            reviewUninstall: { reviewed = true }
        )

        await router.showUninstaller(appID: zoom.id, name: "Zoom")

        #expect(store.selectedTab == .uninstaller)
        #expect(store.selectedAppIDs == [zoom.id])
        #expect(!reviewed)
        fake.cleanUp()
    }

    @Test("An app missing from the finished list opens no review")
    func uninstallMissingAppSkipsReview() async {
        let fake = FakeScans()
        fake.hasAccess = true
        let store = fake.makeStore()
        var reviewed = false
        var refusals: [String] = []
        let router = IntentRouter(
            store: store, reveal: {}, onboardingDone: { true },
            reviewUninstall: { reviewed = true },
            showRefusal: { title, _ in refusals.append(title) }
        )

        await router.showUninstaller(appID: "/Applications/Gone-\(UUID().uuidString).app", name: "Gone")

        // Nothing is on disk there, so a second scan would not find it either.
        #expect(fake.log.filter { $0 == "step apps" }.count == 1)
        #expect(!reviewed)
        #expect(refusals == [IntentRouter.UninstallMiss.gone(name: "Gone").refusal.title])
        fake.cleanUp()
    }

    /// The Finder, Dock and Shortcuts route for an app installed after this
    /// session's list was made (#176): the list is scanned again, and the review
    /// opens once the app is in it.
    @Test("An app on disk that the list leaves out gets one more scan, then the review")
    func uninstallRescansForNewlyInstalledApp() async throws {
        let fake = FakeScans()
        fake.hasAccess = true
        let store = fake.makeStore()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = folder.appendingPathComponent("New.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let newApp = InstalledApp(name: "New", bundleURL: bundle, bundleID: "test.new", bundleSizeBytes: 0, isRunning: false)
        store.installedApps = [Self.app("Other")]
        // The first apps step sees the old list; the second finds the new app.
        var appSteps = 0
        fake.onFullAccessStep = { step in
            guard step == .apps else { return }
            appSteps += 1
            if appSteps == 2 { store.installedApps.append(newApp) }
        }
        var reviews: [Set<String>] = []
        var refusals: [String] = []
        let router = IntentRouter(
            store: store, reveal: {}, onboardingDone: { true },
            reviewUninstall: { reviews.append(store.selectedAppIDs) },
            showRefusal: { title, _ in refusals.append(title) }
        )

        await router.showUninstaller(appID: newApp.id, name: "New")

        #expect(appSteps == 2)
        #expect(reviews == [[newApp.id]])
        #expect(refusals.isEmpty)
        fake.cleanUp()
    }

    @Test("An app on disk that a fresh list still leaves out gets an alert")
    func uninstallUnlistedAppShowsAlert() async throws {
        let fake = FakeScans()
        fake.hasAccess = true
        let store = fake.makeStore()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = folder.appendingPathComponent("Unlisted.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let appID = bundle.standardizedFileURL.path
        var reviewed = false
        var refusals: [String] = []
        let router = IntentRouter(
            store: store, reveal: {}, onboardingDone: { true },
            reviewUninstall: { reviewed = true },
            showRefusal: { title, _ in refusals.append(title) }
        )

        await router.showUninstaller(appID: appID, name: "Unlisted")

        #expect(fake.log.filter { $0 == "step apps" }.count == 2)
        #expect(!reviewed)
        #expect(refusals == [IntentRouter.UninstallMiss.notListed(name: "Unlisted").refusal.title])
        fake.cleanUp()
    }

    @Test("No alert once the person has left the uninstaller")
    func uninstallMissNoAlertAfterMovingOn() async {
        let fake = FakeScans()
        fake.hasAccess = true
        let store = fake.makeStore()
        fake.onFullAccessStep = { _ in store.selectedTab = .overview }
        var refusals: [String] = []
        let router = IntentRouter(
            store: store, reveal: {}, onboardingDone: { true },
            reviewUninstall: {},
            showRefusal: { title, _ in refusals.append(title) }
        )

        await router.showUninstaller(appID: "/Applications/Gone-\(UUID().uuidString).app", name: "Gone")

        #expect(refusals.isEmpty)
        fake.cleanUp()
    }

    @Test("Before onboarding is done uninstall only opens the window")
    func uninstallBeforeOnboarding() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = fake.makeStore()
        let reveals = RevealCounter()
        var reviewed = false
        let router = IntentRouter(
            store: store, reveal: { reveals.count += 1 }, onboardingDone: { false },
            reviewUninstall: { reviewed = true }
        )

        await router.showUninstaller(appID: "/Applications/Zoom.app", name: "Zoom")

        #expect(store.selectedTab == .overview)
        #expect(store.selectedAppIDs.isEmpty)
        #expect(store.uninstallerFocus == nil)
        #expect(!reviewed)
        #expect(reveals.count == 1)
    }

    private static func app(_ name: String) -> InstalledApp {
        InstalledApp(
            name: name,
            bundleURL: URL(fileURLWithPath: "/Applications/\(name).app"),
            bundleID: "test.\(name.lowercased())",
            bundleSizeBytes: 0,
            isRunning: false
        )
    }

    @Test("The app picker uses the uninstaller's ids and never lists system apps or Purge")
    func appPickerMatchesUninstaller() {
        let discovered = AppUninstallScanner.discoverInstalledApps()
        // Resolved, because `/Applications/Safari.app` links into `/System` (#176).
        #expect(discovered.allSatisfy { !$0.bundleURL.resolvingSymlinksInPath().path.hasPrefix("/System/") })
        #expect(discovered.allSatisfy { $0.bundleID != "io.getpurge.app" })

        let url = URL(fileURLWithPath: "/Applications/Zoom.app")
        let entity = InstalledAppEntity(.init(name: "Zoom", bundleURL: url, bundleID: "us.zoom.xos"))
        let app = InstalledApp(name: "Zoom", bundleURL: url, bundleID: "us.zoom.xos", bundleSizeBytes: 0, isRunning: false)
        #expect(entity.id == app.id)
    }

    @Test("Each app in the picker carries its own 64 px icon")
    func appPickerIcons() throws {
        let png = try #require(InstalledAppIndex.iconPNG(atPath: "/System/Library/CoreServices/Finder.app"))
        let rep = try #require(NSBitmapImageRep(data: png))
        #expect(rep.pixelsWide == 64)
        #expect(rep.pixelsHigh == 64)
        #expect(png.count < 40_000)
    }

    @Test("The filled-in search shows only the chosen installation until it is edited")
    func focusedSearchShowsOneInstallation() {
        let xcode = InstalledApp(name: "Xcode", bundleURL: URL(fileURLWithPath: "/Applications/Xcode.app"),
                                 bundleID: "com.apple.dt.Xcode", bundleSizeBytes: 0, isRunning: false)
        let beta = InstalledApp(name: "Xcode-beta", bundleURL: URL(fileURLWithPath: "/Applications/Xcode-beta.app"),
                                bundleID: "com.apple.dt.Xcode", bundleSizeBytes: 0, isRunning: false)
        let copy = InstalledApp(name: "Xcode", bundleURL: URL(fileURLWithPath: "/Users/me/Applications/Xcode.app"),
                                bundleID: "com.apple.dt.Xcode", bundleSizeBytes: 0, isRunning: false)
        let apps = [xcode, beta, copy]
        let focus = UninstallerFocus(appID: xcode.id, name: "Xcode")

        #expect(UninstallView.matchingApps(apps, query: "Xcode", focus: focus).map(\.id) == [xcode.id])
        // Edited: back to plain name search.
        #expect(UninstallView.matchingApps(apps, query: "Xcod", focus: focus).count == 3)
        #expect(UninstallView.matchingApps(apps, query: "", focus: nil).count == 3)
        #expect(UninstallView.matchingApps(apps, query: "Xcode", focus: nil).count == 3)
    }

    @Test("Typing an app name matches name or bundle id, like the search box")
    func appPickerMatching() {
        let apps = [
            InstalledAppEntity(.init(name: "Zoom", bundleURL: URL(fileURLWithPath: "/Applications/Zoom.app"), bundleID: "us.zoom.xos")),
            InstalledAppEntity(.init(name: "Slack", bundleURL: URL(fileURLWithPath: "/Applications/Slack.app"), bundleID: "com.tinyspeck.slackmacgap")),
        ]
        #expect(InstalledAppIndex.matching("zo", in: apps).map(\.name) == ["Zoom"])
        #expect(InstalledAppIndex.matching("tinyspeck", in: apps).map(\.name) == ["Slack"])
        #expect(InstalledAppIndex.matching("  ", in: apps).count == 2)
        #expect(InstalledAppIndex.matching("figma", in: apps).isEmpty)
    }
}

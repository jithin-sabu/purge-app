import Foundation
import Testing
@testable import Purge

@MainActor
@Suite("Manual deletion destination")
struct PermanentDeletionSettingTests {
    private let trash = FakeTrash()
    private let permanent = FakeTrash()
    private let fm = FileManager.default
    private let home = FileManager.default.temporaryDirectory
        .appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
    private let caches = URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
        .appendingPathComponent("Library/Caches", isDirectory: true)

    private func file(_ relative: String) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4096).write(to: url)
        return url
    }

    private func makeStore(_ scans: FakeScans) -> PurgeStore {
        scans.hasAccess = true
        return scans.makeStore(fileDeleter: FileDeleter(home: home, trash: trash.trash, removePermanently: permanent.trash))
    }

    @Test func optInPersistsInTheStoresOwnDefaults() {
        let suite = ThrowawayDefaults()
        let store = PurgeStore(defaults: suite.defaults)
        #expect(!store.deletePermanently)
        store.setDeletePermanently(true)
        #expect(suite.defaults.bool(forKey: "cleaning.deletePermanently"))
        let reopened = PurgeStore(defaults: suite.defaults)
        #expect(reopened.deletePermanently)
        reopened.setDeletePermanently(false)
        #expect(!PurgeStore(defaults: suite.defaults).deletePermanently)
    }

    @Test func cacheAndSelectedFilesDefaultToTrash() async throws {
        defer { try? fm.removeItem(at: home) }
        let payload = try file("Downloads/payload.bin")
        let cache = caches.appendingPathComponent("com.purge.test.\(UUID().uuidString).ShipIt", isDirectory: true)
        let engine = FileDeleter(home: home, trash: trash.trash, removePermanently: permanent.trash)
        let sizes: [String: Int64] = [cache.path: 100, payload.path: 4096]
        _ = try await engine.deleteItems(at: [cache], pathToExpectedSizeBytes: sizes)
        _ = try await engine.deleteUserSelectedFiles(at: [payload])
        #expect(trash.trashedPaths == [cache.path, payload.path])
        #expect(permanent.trashedPaths.isEmpty)
        let regular = try await engine.deleteItems(at: [cache], disposition: .deletePermanently, pathToExpectedSizeBytes: sizes)
        let picked = try await engine.deleteUserSelectedFiles(at: [payload], disposition: .deletePermanently, pathToExpectedSizeBytes: sizes)
        #expect(regular.bytesRemovedDirectly == 100)
        #expect(picked.bytesRemovedDirectly == 4096)
        for report in [regular, picked] {
            #expect(report.bytesMovedToTrash == 0)
            #expect(report.deletedItems.map(\.movedToTrash) == [false])
        }
        #expect(permanent.trashedPaths == [cache.path, payload.path])
        #expect(trash.trashedPaths.count == 2)
    }

    @Test func checksStillRunForEachEntryAndBusyOrProtectedPathsStay() async throws {
        let offered = caches.appendingPathComponent("com.purge.test.\(UUID().uuidString).ShipIt", isDirectory: true)
        let blocked = caches.appendingPathComponent("com.apple.akd", isDirectory: true)
        let engine = FileDeleter(trash: trash.trash, removePermanently: permanent.trash, listContents: { _ in [blocked, offered] })
        _ = try await engine.deleteItems(at: [offered], disposition: .deletePermanently, inUseCheck: { _ in .inUse })
        _ = try await engine.deleteItems(at: [blocked, home, URL(fileURLWithPath: "/System")], disposition: .deletePermanently)
        #expect(permanent.trashedPaths.isEmpty)
        let result = try await engine.deleteItems(at: [caches], disposition: .deletePermanently)
        #expect(permanent.trashedPaths == [offered.path])
        #expect(result.deletedItems.map(\.movedToTrash) == [false])
        #expect(result.bytesMovedToTrash == 0)
        #expect(trash.trashedPaths.isEmpty)
    }

    @Test func helperAlwaysCreditsTrash() async throws {
        defer { try? fm.removeItem(at: home) }
        let pref = try file("Library/Preferences/com.purgetest.locked.plist")
        let update = MacOSInstallLeftovers.root.appendingPathComponent("InstallInfo.plist")
        let helper = FakeTrash()
        let engine = FileDeleter(
            privilegedMover: { urls in
                for url in urls { try? helper.trash(url) }
                return PrivilegedMoveResult(moved: urls, failed: [], indeterminate: [], ownershipIncomplete: [])
            },
            installLeftoverRule: { true }, home: home, trash: trash.trash,
            removePermanently: permanent.trash, fullDiskAccessGranted: { true }
        )
        permanent.failNextCalls(1)
        let fallback = try await engine.deleteUserSelectedFiles(
            at: [pref], disposition: .deletePermanently,
            pathToExpectedSizeBytes: [pref.path: 4096], privilegedEligiblePaths: [pref.path]
        )
        let install = try await engine.deleteItems(
            at: [update], disposition: .deletePermanently, pathToExpectedSizeBytes: [update.path: 4096]
        )
        #expect(helper.trashedPaths == [pref.path, update.path])
        #expect(permanent.trashedPaths.isEmpty)
        #expect(trash.trashedPaths.isEmpty)
        for result in [fallback, install] {
            #expect(result.bytesMovedToTrash == 4096)
            #expect(result.bytesRemovedDirectly == 0)
            #expect(result.deletedItems.map(\.movedToTrash) == [true])
        }
    }

    @Test(arguments: [true, false])
    func retryKeepsOriginalChoice(permanently: Bool) async throws {
        defer { try? fm.removeItem(at: home) }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = makeStore(scans)
        let payload = try file("Downloads/payload.bin")
        let row = LargeFile(path: payload, sizeBytes: 4096, lastUsed: Date(), category: .other)
        store.largeFiles = [row]
        store.setDeletePermanently(permanently)
        let destination = permanently ? permanent : trash
        destination.failNextCalls(1)
        try #require(store.presentLargeFileDeletionSheet(for: row))
        await store.confirmLargeFileDeletion()
        let session = try #require(store.manualDeletionSession)
        let failure = try #require(session.failedItems.first)
        store.setDeletePermanently(!permanently)
        _ = await store.retryCleanFailure(failure, session: session)
        #expect(destination.trashedPaths == [payload.path])
        #expect((permanently ? trash : permanent).trashedPaths.isEmpty)
        #expect(session.removedPermanentlyCount == (permanently ? 1 : 0))
        #expect(session.movedToTrashCount == (permanently ? 0 : 1))
    }

    @Test func permanentWorktreeRemovalIncludesItsGitEntry() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let root = try folders.make("PurgeTests-368-\(UUID().uuidString)")
        let repo = try TemporaryGitRepository(root: root)
        let tree = try repo.addDetachedWorktree("done")
        let admin = try #require(FinishedWorktreeScanPolicy.adminFolder(ofWorktree: tree))
        let record = permanent.trash
        let engine = FileDeleter(
            trash: trash.trash,
            removePermanently: { url in
                try record(url)
                // The admin gate requires the original .git file to be gone.
                if url == tree { try FileManager.default.moveItem(at: tree, to: root.appendingPathComponent("aside")) }
            },
            immediateMoveCheck: FileDeleter.defaultImmediateMoveCheck(openFiles: { "" })
        )
        let report = try await engine.deleteItems(at: [tree], disposition: .deletePermanently)
        #expect(permanent.trashedPaths == [tree.path, admin.folder.path])
        #expect(trash.trashedPaths.isEmpty)
        #expect(report.deletedItems.map(\.movedToTrash) == [false, false])
        #expect(report.bytesRemovedDirectly == report.deletedItems.reduce(Int64(0)) { $0 + $1.sizeBytes })
    }

    @Test func symlinkedUserFileStays() async throws {
        defer { try? fm.removeItem(at: home) }
        let protected = try file("Library/Private/original.bin")
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        let link = downloads.appendingPathComponent("redirect", isDirectory: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: protected.deletingLastPathComponent())
        let engine = FileDeleter(home: home, trash: trash.trash, removePermanently: permanent.trash)
        let report = try await engine.deleteUserSelectedFiles(at: [link.appendingPathComponent("original.bin")], disposition: .deletePermanently, largeFilesOnly: true)
        #expect(report.deletedItems.isEmpty)
        #expect(permanent.trashedPaths.isEmpty)
    }

    @Test func largeFileAndUninstallLeftoversRecordPermanentRemoval() async throws {
        defer { try? fm.removeItem(at: home) }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = makeStore(scans)
        store.setDeletePermanently(true)
        let payload = try file("Downloads/payload.bin")
        let row = LargeFile(path: payload, sizeBytes: 4096, lastUsed: Date(), category: .other)
        store.largeFiles = [row]
        try #require(store.presentLargeFileDeletionSheet(for: row))
        await store.confirmLargeFileDeletion()
        #expect(store.manualDeletionSession?.removedPermanentlyCount == 1)
        store.dismissManualDeletionSession()

        let id = "com.purgetest.\(UUID().uuidString.lowercased())"
        let folder = try file("Library/Caches/\(id)/data").deletingLastPathComponent()
        let app = InstalledApp(name: "Example", bundleURL: home.appendingPathComponent("Applications/Example.app"),
                               bundleID: id, bundleSizeBytes: 1, isRunning: false)
        let item = UninstallItem(
            path: folder, sizeBytes: 4096, category: .caches,
            safetyInfo: SafetyInfo(level: .medium, headline: "Example", explanation: "", recoverySteps: "", reinstallCommand: nil),
            matchReason: .bundleID, isSelected: true
        )
        let plan = UninstallPlan(id: app.id, apps: [UninstallAppPlan(app: app, items: [item])])
        #expect(UninstallReviewSheet.primaryButtonTitle(for: plan, deletePermanently: true) == ManualRemoval.title(1, permanently: true))
        #expect(UninstallReviewSheet.introText(for: plan, deletePermanently: true) == ManualRemoval.helperNotice)
        store.uninstallPlan = plan
        await store.confirmUninstallPlan(plan)
        #expect(store.manualDeletionSession?.removedPermanentlyCount == 1)
        #expect(store.lastDeletionReport?.bytesRemovedDirectly == 4096)
        #expect(permanent.trashedPaths == [payload.path, folder.path])
        #expect(trash.trashedPaths.isEmpty)
        for path in permanent.trashedPaths {
            #expect(CleanupHistoryStore.shared.archive.entries.contains { entry in
                entry.permanentlyDeletedItems.contains { $0.path == path }
            })
        }
    }

    @Test func moveToAnotherDriveStillTrashesTheOriginal() async throws {
        defer { try? fm.removeItem(at: home) }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = makeStore(scans)
        store.setDeletePermanently(true)
        let payload = try file("Downloads/payload.bin")
        let drive = home.appendingPathComponent("drive", isDirectory: true)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        store.pickLargeFileMoveDestination = { _ in drive }
        store.largeFileMoverFactory = { storeTrash in
            LargeFileMover(isEligible: { _ in true }, listOpenFiles: { "" }, trash: storeTrash,
                           destinationRefusal: { _, _ in nil }, trashCopy: { _ in false })
        }
        let row = LargeFile(path: payload, sizeBytes: 4096, lastUsed: Date(), category: .other)
        store.largeFiles = [row]
        store.setLargeFileSelected(id: row.id, isSelected: true)
        await store.requestLargeFileMove()
        let request = try #require(store.pendingLargeFileMove)
        store.confirmLargeFileMove()
        await request.session.task?.value
        #expect(trash.trashedPaths == [payload.path])
        #expect(permanent.trashedPaths.isEmpty)
        #expect(CleanupHistoryStore.shared.archive.entries.contains { entry in
            entry.trashedItems.contains { $0.path == payload.path }
        })
    }

    @Test func standaloneCommandLineToolAndShimArePermanent() async throws {
        defer { try? fm.removeItem(at: home) }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let program = try file(".purgetest-cli/bin/purgetest-cli")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let folder = home.appendingPathComponent(".purgetest-cli", isDirectory: true)
        let shim = home.appendingPathComponent(".local/bin/purgetest-cli")
        try fm.createDirectory(at: shim.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: shim.path, withDestinationPath: program.path)
        let install = CommandLineToolInstall(name: "purgetest-cli", folder: folder, shims: [shim], launchAgents: [], kept: [], source: .shim)
        let tool = StandaloneCommandLineTool(install: install, sizeBytes: 4096, settingsFiles: [])
        scans.commandLineTools = CommandLineToolScanResult(standalone: [tool], managed: [])
        let store = makeStore(scans)
        store.setDeletePermanently(true)
        await store.scanCommandLineTools()
        store.toggleCommandLineToolSelected(id: tool.id)
        store.requestCommandLineToolRemoval()
        await store.confirmCommandLineToolRemoval()
        #expect(store.commandLineToolRemovalPlan?.state(of: tool.id) == .deletedPermanently)
        #expect(Set(permanent.trashedPaths) == [folder.path, shim.path])
        #expect(trash.trashedPaths.isEmpty)
        #expect(store.lastDeletionReport?.movedToTrashCount == 0)
    }
}

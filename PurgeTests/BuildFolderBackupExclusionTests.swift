import CoreServices
import Foundation
import Testing
@testable import Purge

/// Skip build folders in Time Machine, and the Spotlight counts beside it
/// (#560). Every folder is in a throwaway folder in the temporary folder, every
/// list Purge keeps goes to the test run's support folder, and the switch lives
/// in throwaway defaults.
@Suite("Search and backups in project folders (#560)", .serialized)
@MainActor
struct BuildFolderBackupExclusionTests {
    private let defaults = ThrowawayDefaults()

    // MARK: - Fixtures

    private final class Fixture {
        let base: URL

        init() throws {
            base = FileManager.default.temporaryDirectory
                .appendingPathComponent("purge-backup-exclusion-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: base)
        }

        @discardableResult
        func folder(_ relative: String) throws -> URL {
            let url = base.appendingPathComponent(relative, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
    }

    private func ledger() -> BuildFolderBackupExclusion.Ledger {
        BuildFolderBackupExclusion.ledger(fileName: "backup-exclusions-\(UUID().uuidString).json")
    }

    private func artifact(
        _ kind: DeletableArtifactKind,
        at path: URL,
        root: URL? = nil,
        level: SafetyLevel = .safe,
        reinstallSafety: ReinstallSafetyStatus = .notApplicable
    ) -> ProjectCacheArtifact {
        ProjectCacheArtifact(
            kind: kind,
            path: path,
            projectRoot: root ?? path.deletingLastPathComponent(),
            sizeBytes: 1024,
            lastModified: .distantPast,
            isSelected: false,
            safetyInfo: SafetyInfo.forStaleProjectArtifact(kind: kind, level: level, checkFirstReason: nil),
            reinstallSafety: reinstallSafety,
            gitStatus: .clean,
            checkFirstReason: nil
        )
    }

    /// As `tmutil addexclusion` does it, standing in for the user.
    private func setExcluded(_ excluded: Bool, _ url: URL) throws {
        let status = CSBackupSetItemExcluded(url as CFURL, excluded, false)
        try #require(status == noErr)
        try #require(BuildFolderBackupExclusion.isExcluded(url.path) == excluded)
    }

    @Test("A mark cleared after several passes is really gone from disk", .tags(.goodTest))
    func clearAfterReadsReachesDisk() throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let ledger = ledger()
        for _ in 0..<3 { _ = BuildFolderBackupExclusion.mark([modules.path], ledger: ledger) }
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 1)
        let cleared = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(cleared == .init(cleared: 1, failedPaths: [], saveFailed: false))
        // Read again a moment later: an earlier way of clearing reported the
        // mark gone and then left it on the folder.
        usleep(300_000)
        let size = getxattr(modules.path, BuildFolderBackupExclusion.exclusionAttribute, nil, 0, 0, XATTR_NOFOLLOW)
        let error = errno
        #expect(size < 0)
        #expect(error == ENOATTR)
    }

    @Test("tmutil reads a folder Purge marked as excluded")
    func tmutilAgrees() async throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        _ = BuildFolderBackupExclusion.mark([modules.path], ledger: ledger())
        let output = await ProcessRunner.runAsync(executablePath: "/usr/bin/tmutil", arguments: ["isexcluded", modules.path], timeout: 20)
        let text = try #require(output).stdoutText
        #expect(text.contains("[Excluded]"))
    }

    // MARK: - Which folders

    @Test("Only a folder a Safe catalog rule names for its project qualifies")
    func eligibility() throws {
        let fixture = try Fixture()
        let project = try fixture.folder("app")
        let modules = project.appendingPathComponent("node_modules", isDirectory: true)
        #expect(BuildFolderBackupExclusion.isEligible(artifact(.nodeModules, at: modules)))

        // `.terraform` can hold state, so its rule is Check First.
        let terraform = project.appendingPathComponent(".terraform", isDirectory: true)
        #expect(!BuildFolderBackupExclusion.isEligible(artifact(.terraformPlugins, at: terraform)))

        // A path the rule doesn't name, even with the right kind.
        let elsewhere = project.appendingPathComponent("src/node_modules", isDirectory: true)
        #expect(!BuildFolderBackupExclusion.isEligible(artifact(.nodeModules, at: elsewhere, root: project)))

        let paths = BuildFolderBackupExclusion.candidates([
            artifact(.nodeModules, at: modules),
            artifact(.nodeModules, at: modules),
            artifact(.terraformPlugins, at: terraform),
        ])
        #expect(paths.map(\.path) == [modules.standardizedFileURL.path])
    }

    @Test("A folder whose project has no lockfile is never marked")
    func missingLockfileIsNotEligible() throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app").appendingPathComponent("node_modules", isDirectory: true)
        #expect(BuildFolderBackupExclusion.isEligible(artifact(.nodeModules, at: modules, reinstallSafety: .reinstallable)))
        let unpinned = artifact(.nodeModules, at: modules, reinstallSafety: .missingLockfile)
        #expect(!BuildFolderBackupExclusion.isEligible(unpinned))
        #expect(BuildFolderBackupExclusion.candidates([unpinned]).isEmpty)
    }

    @Test("A row shown as Check First is never marked, even under a Safe rule")
    func checkFirstRowIsNotEligible() throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app").appendingPathComponent("node_modules", isDirectory: true)
        #expect(!BuildFolderBackupExclusion.isEligible(artifact(.nodeModules, at: modules, level: .medium)))
    }

    // MARK: - When the list fails

    @Test("A list that can't be read is never written over, and nothing is marked or cleared")
    func unreadableListIsLeftAlone() throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let ledger = ledger()
        let garbage = Data("not json".utf8)
        try FileManager.default.createDirectory(at: AppSupportFolder.url(), withIntermediateDirectories: true)
        try garbage.write(to: ledger.fileURL)
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }

        let marked = BuildFolderBackupExclusion.mark([modules.path], ledger: ledger)
        #expect(marked.listUnreadable)
        #expect(marked.marked == 0)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)

        let cleared = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(cleared.listUnreadable)
        #expect(try Data(contentsOf: ledger.fileURL) == garbage)
    }

    /// v1.22.0 took a `bin` beside a lone `.sln` for build output.
    @Test("A listed bin that no project file vouches for goes back into backups")
    func unprovenBuildOutputIsUnmarked() throws {
        let fixture = try Fixture()
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        let scripts = try fixture.folder("solution/bin")
        let output = try fixture.folder("project/bin")
        let modules = try fixture.folder("app/node_modules")
        let theirs = try fixture.folder("other/bin")
        try Data().write(to: scripts.deletingLastPathComponent().appendingPathComponent("All.sln"))
        try Data().write(to: output.deletingLastPathComponent().appendingPathComponent("App.csproj"))
        _ = BuildFolderBackupExclusion.mark([scripts.path, output.path, modules.path], ledger: ledger)
        try setExcluded(true, theirs)

        #expect(BuildFolderBackupExclusion.clearMarksOnUnprovenBuildOutput(ledger: ledger, access: { .full }) == [scripts.path])

        #expect(BuildFolderBackupExclusion.isExcluded(scripts.path) == false)
        for kept in [output, modules, theirs] {
            #expect(BuildFolderBackupExclusion.isExcluded(kept.path) == true, "\(kept.path)")
        }
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 2)
    }

    @Test("Without Full Disk Access, a listed bin a limited scan may not look at keeps its mark")
    func limitedScanLeavesProtectedMarks() throws {
        let fixture = try Fixture()
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        let home = try fixture.folder("home")
        let open = try fixture.folder("home/Developer/solution/bin")
        let guarded = try fixture.folder("home/Documents/solution/bin")
        let outside = try fixture.folder("drive/solution/bin")
        // Marked as a real folder, then moved away with a link left in its place.
        let linked = try fixture.folder("home/Developer/moved/bin")
        _ = BuildFolderBackupExclusion.mark([open.path, guarded.path, outside.path, linked.path], ledger: ledger)
        let away = outside.deletingLastPathComponent().appendingPathComponent("moved")
        try FileManager.default.moveItem(at: linked.deletingLastPathComponent(), to: away)
        try FileManager.default.createSymbolicLink(at: linked.deletingLastPathComponent(), withDestinationURL: away)

        #expect(BuildFolderBackupExclusion.clearMarksOnUnprovenBuildOutput(ledger: ledger, home: home, access: { .limited }) == [open.path])
        for kept in [guarded, outside, linked] {
            #expect(BuildFolderBackupExclusion.isExcluded(kept.path) == true, "\(kept.path)")
        }
        #expect(BuildFolderBackupExclusion.clearMarksOnUnprovenBuildOutput(ledger: ledger, home: home, access: { .full }) == [guarded.path, outside.path, linked.path])
    }

    @Test("A mark stays when the folder beside it can't be listed, was replaced or is locked")
    func marksTheRepairCannotJudgeOrChangeStay() throws {
        let fixture = try Fixture()
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        let unlisted = try fixture.folder("unlisted/bin")
        let replaced = try fixture.folder("replaced/bin")
        let locked = try fixture.folder("locked/bin")
        _ = BuildFolderBackupExclusion.mark([unlisted.path, replaced.path, locked.path], ledger: ledger)

        let parent = unlisted.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o311], ofItemAtPath: parent)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent) }
        // The same name, marked by someone else.
        try FileManager.default.moveItem(at: replaced, to: replaced.deletingLastPathComponent().appendingPathComponent("old"))
        _ = try fixture.folder("replaced/bin")
        try setExcluded(true, replaced)
        try #require(chflags(locked.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(locked.path, 0) }

        #expect(BuildFolderBackupExclusion.clearMarksOnUnprovenBuildOutput(ledger: ledger, access: { .full }).isEmpty)
        for kept in [unlisted, replaced, locked] {
            #expect(BuildFolderBackupExclusion.isExcluded(kept.path) == true, "\(kept.path)")
        }
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 3, "a later scan tries again")
    }

    @Test("A folder that just lost its mark isn't marked again by the same pass")
    func clearedFolderIsNotMarkedAgain() async throws {
        let fixture = try Fixture()
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        let bin = try fixture.folder("app/bin")
        let project = bin.deletingLastPathComponent().appendingPathComponent("App.csproj")
        try Data().write(to: project)
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger, access: { .full })
        controller.setOn(true, artifacts: [artifact(.dotnetBin, at: bin)])
        await controller.waitForPasses()
        #expect(BuildFolderBackupExclusion.isExcluded(bin.path) == true)

        // The project file goes after the scan listed the folder.
        try FileManager.default.removeItem(at: project)
        let otherCase = bin.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("APP/bin", isDirectory: true)
        controller.markIfOn([artifact(.dotnetBin, at: bin), artifact(.dotnetBin, at: otherCase)])
        await controller.waitForPasses()
        #expect(BuildFolderBackupExclusion.isExcluded(bin.path) == false)
        #expect(controller.listedCount == 0)
    }

    @Test("When the list can't be saved, nothing is marked")
    func unsavedListMarksNothing() throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        // A file where the list's folder should be, so the write fails.
        let blocker = "blocker-\(UUID().uuidString)"
        let blockerURL = AppSupportFolder.url().appendingPathComponent(blocker)
        try FileManager.default.createDirectory(at: AppSupportFolder.url(), withIntermediateDirectories: true)
        try Data().write(to: blockerURL)
        defer { try? FileManager.default.removeItem(at: blockerURL) }
        let ledger = BuildFolderBackupExclusion.ledger(fileName: "\(blocker)/list.json")

        let marked = BuildFolderBackupExclusion.mark([modules.path], ledger: ledger)
        #expect(marked.saveFailed)
        #expect(marked.marked == 0)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
    }

    @Test("The switch row hears when the list can't be read")
    func controllerReportsUnreadableList() async throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let ledger = ledger()
        try FileManager.default.createDirectory(at: AppSupportFolder.url(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: ledger.fileURL)
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger)

        controller.setOn(true, artifacts: [artifact(.nodeModules, at: modules)])
        await controller.waitForPasses()
        #expect(controller.listProblem == .unreadable)
        controller.setOn(false, artifacts: [])
        await controller.waitForPasses()
        #expect(controller.listProblem == .unreadable)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
    }

    // MARK: - Marking and clearing

    @Test("A marked folder is listed, and clearing takes the mark away", .tags(.goodTest))
    func markThenClear() throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let ledger = ledger()

        let marked = BuildFolderBackupExclusion.mark([modules.path], ledger: ledger)
        #expect(marked == .init(marked: 1, listed: 1, saveFailed: false))
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)

        // A second pass changes nothing.
        let again = BuildFolderBackupExclusion.mark([modules.path], ledger: ledger)
        #expect(again == .init(marked: 0, listed: 1, saveFailed: false))

        let cleared = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(cleared == .init(cleared: 1, failedPaths: [], saveFailed: false))
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 0)
    }

    @Test("A folder the user excluded is never listed, so clearing leaves it excluded")
    func usersOwnMarkStays() throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        try setExcluded(true, modules)
        let ledger = ledger()

        let marked = BuildFolderBackupExclusion.mark([modules.path], ledger: ledger)
        #expect(marked.marked == 0)
        #expect(marked.listed == 0)

        _ = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)
    }

    @Test("A folder replaced since it was marked is dropped from the list untouched")
    func replacedFolderIsNotTouched() throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let ledger = ledger()
        _ = BuildFolderBackupExclusion.mark([modules.path], ledger: ledger)

        // A fresh install puts a new folder at the same path, which the user
        // then excludes themselves.
        try FileManager.default.removeItem(at: modules)
        try fixture.folder("app/node_modules")
        try setExcluded(true, modules)

        let cleared = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(cleared.cleared == 0)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 0)
    }

    @Test("A link is never marked, and neither is what it points to")
    func linkIsRefused() throws {
        let fixture = try Fixture()
        let target = try fixture.folder("elsewhere")
        try fixture.folder("app")
        let link = fixture.base.appendingPathComponent("app/node_modules")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let ledger = ledger()

        let marked = BuildFolderBackupExclusion.mark([link.path], ledger: ledger)
        #expect(marked.marked == 0)
        #expect(BuildFolderBackupExclusion.isExcluded(target.path) == false)
    }

    @Test("A folder that is gone is dropped from the list at the next pass")
    func goneFolderIsPruned() throws {
        let fixture = try Fixture()
        let first = try fixture.folder("one/node_modules")
        let second = try fixture.folder("two/node_modules")
        let ledger = ledger()
        _ = BuildFolderBackupExclusion.mark([first.path], ledger: ledger)

        try FileManager.default.removeItem(at: first)
        let result = BuildFolderBackupExclusion.mark([second.path], ledger: ledger)
        #expect(result == .init(marked: 1, listed: 1, saveFailed: false))
    }

    // MARK: - The switch

    @Test("The switch marks the scan's folders, a pass while off marks nothing, and off clears")
    func controllerFollowsTheSwitch() async throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let later = try fixture.folder("later/node_modules")
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger())
        #expect(!controller.isOn)

        controller.markIfOn([artifact(.nodeModules, at: later)])
        await controller.waitForPasses()
        #expect(BuildFolderBackupExclusion.isExcluded(later.path) == false)

        controller.setOn(true, artifacts: [artifact(.nodeModules, at: modules)])
        await controller.waitForPasses()
        #expect(defaults.defaults.bool(forKey: BuildFolderBackupExclusion.userDefaultsKey))
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)
        #expect(controller.listedCount == 1)

        controller.markIfOn([artifact(.nodeModules, at: later)])
        await controller.waitForPasses()
        #expect(BuildFolderBackupExclusion.isExcluded(later.path) == true)
        #expect(controller.listedCount == 2)

        // A scan's pass queued just before the switch goes off is cleared too.
        let third = try fixture.folder("third/node_modules")
        controller.markIfOn([artifact(.nodeModules, at: third)])
        controller.setOn(false, artifacts: [])
        await controller.waitForPasses()
        #expect(!defaults.defaults.bool(forKey: BuildFolderBackupExclusion.userDefaultsKey))
        for folder in [modules, later, third] {
            #expect(BuildFolderBackupExclusion.isExcluded(folder.path) == false)
        }
        #expect(controller.listedCount == 0)
        #expect(controller.failedToClearCount == 0)
    }

    // MARK: - Uninstall Purge (#579)

    /// Records whether `folder` was still marked when each move ran.
    private final class RecordingMover: SelfUninstallFileMover {
        let folder: URL?
        private(set) var markedAtDataMove: Bool??
        private(set) var markedAtAppMove: Bool??
        private(set) var dataMoves = 0
        private(set) var appMoves = 0

        init(watching folder: URL? = nil) {
            self.folder = folder
        }

        func moveData() async -> SelfUninstallDataMove {
            dataMoves += 1
            markedAtDataMove = folder.map { BuildFolderBackupExclusion.isExcluded($0.path) }
            return .moved
        }

        func appRefusal() async -> SelfUninstallPolicy.Refusal? { nil }

        func moveApp() async -> SelfUninstallAppMove {
            appMoves += 1
            markedAtAppMove = folder.map { BuildFolderBackupExclusion.isExcluded($0.path) }
            return .moved
        }
    }

    @Test("Uninstall Purge clears Purge's marks and turns the switch off before anything moves")
    func uninstallClearsMarksFirst() async throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let target = try fixture.folder("web/node_modules")
        let ledger = ledger()
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger)
        controller.setOn(true, artifacts: [artifact(.nodeModules, at: modules), artifact(.nodeModules, at: target)])
        await controller.waitForPasses()
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)
        #expect(BuildFolderBackupExclusion.isExcluded(target.path) == true)

        let mover = RecordingMover(watching: modules)
        let model = SelfUninstaller(parts: [TimeMachineMarksPart(controller: controller)], mover: mover)
        await model.load()
        #expect(model.partsOn == [.timeMachineMarks])
        model.movesData = true
        await model.start()

        #expect(model.phase == .done)
        #expect(mover.markedAtDataMove == .some(.some(false)))
        #expect(mover.markedAtAppMove == .some(.some(false)))
        #expect(BuildFolderBackupExclusion.isExcluded(target.path) == false)
        #expect(!controller.isOn)
        #expect(!defaults.defaults.bool(forKey: BuildFolderBackupExclusion.userDefaultsKey))
        #expect(ledger.reload()?.isEmpty == true)
    }

    @Test("With the switch on and nothing listed, the part is still on, and a mark that lands after the sheet opens is cleared")
    func uninstallCoversAScanThatEndsWhileTheSheetIsOpen() async throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let ledger = ledger()
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger)
        controller.setOn(true, artifacts: [])
        await controller.waitForPasses()
        #expect(ledger.reload()?.isEmpty == true)

        let mover = RecordingMover(watching: modules)
        let model = SelfUninstaller(parts: [TimeMachineMarksPart(controller: controller)], mover: mover)
        await model.load()
        #expect(model.partsOn == [.timeMachineMarks])

        // A project scan ends while the sheet is open.
        controller.markIfOn([artifact(.nodeModules, at: modules)])
        await controller.waitForPasses()
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)

        model.movesData = true
        await model.start()
        #expect(model.phase == .done)
        #expect(mover.markedAtDataMove == .some(.some(false)))
        #expect(ledger.reload()?.isEmpty == true)

        // And one that ends after the part is off marks nothing.
        controller.markIfOn([artifact(.nodeModules, at: modules)])
        await controller.waitForPasses()
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
    }

    @Test("Only the released app clears the marks: a copy with another bundle ID leaves them")
    func onlyTheReleasedAppClearsMarks() {
        #expect(SelfUninstaller.clearsTimeMachineMarks(bundleIdentifier: SelfUninstallPolicy.releasedBundleIdentifier))
        #expect(!SelfUninstaller.clearsTimeMachineMarks(bundleIdentifier: "io.getpurge.app.dev"))
        #expect(!SelfUninstaller.clearsTimeMachineMarks(bundleIdentifier: ""))
    }

    @Test("Uninstall Purge leaves a folder the user excluded as it was")
    func uninstallLeavesTheUsersOwnExclusion() async throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let own = try fixture.folder("mine/node_modules")
        // Excluded before Purge looked, so it never joins Purge's list.
        try (own as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger())
        controller.setOn(true, artifacts: [artifact(.nodeModules, at: modules), artifact(.nodeModules, at: own)])
        await controller.waitForPasses()

        let model = SelfUninstaller(parts: [TimeMachineMarksPart(controller: controller)], mover: RecordingMover())
        await model.load()
        await model.start()

        #expect(model.phase == .done)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
        #expect(BuildFolderBackupExclusion.isExcluded(own.path) == true)
    }

    @Test("The part is listed for marks left on the list with the switch off, and not for an empty list")
    func uninstallListsLeftoverMarks() async throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let ledger = ledger()
        let marking = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger)
        #expect(await marking.needsTurningOffForUninstall() == false)
        marking.setOn(true, artifacts: [artifact(.nodeModules, at: modules)])
        await marking.waitForPasses()

        // Another launch whose switch reads off, with the mark still listed.
        let other = ThrowawayDefaults()
        let controller = BuildFolderBackupController(defaults: other.defaults, ledger: ledger)
        #expect(!controller.isOn)
        #expect(await controller.needsTurningOffForUninstall())

        await controller.turnOffForUninstall()
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
        #expect(await controller.needsTurningOffForUninstall() == false)
    }

    @Test("A list that can't be read stops Uninstall Purge before anything moves, and is left alone")
    func uninstallStopsOnUnreadableList() async throws {
        let ledger = ledger()
        try FileManager.default.createDirectory(at: AppSupportFolder.url(), withIntermediateDirectories: true)
        let unreadable = Data("not json".utf8)
        try unreadable.write(to: ledger.fileURL)
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger)

        let mover = RecordingMover()
        let model = SelfUninstaller(parts: [TimeMachineMarksPart(controller: controller)], mover: mover)
        await model.load()
        #expect(model.partsOn == [.timeMachineMarks])
        model.movesData = true
        await model.start()

        #expect(model.phase == .stepFailed)
        #expect(model.failedSteps.map(\.kind) == [.part(.timeMachineMarks)])
        #expect(mover.dataMoves == 0)
        #expect(mover.appMoves == 0)
        #expect(try Data(contentsOf: ledger.fileURL) == unreadable)

        // The user's own call: the rest goes ahead.
        await model.uninstallAnyway()
        #expect(model.phase == .done)
        #expect(mover.dataMoves == 1)
    }

    @Test("A marked folder that can't be read stops Uninstall Purge, and Try Again clears it once it can")
    func uninstallStopsWhileAMarkCannotBeRead() async throws {
        let fixture = try Fixture()
        let parent = try fixture.folder("locked")
        let modules = try fixture.folder("locked/node_modules")
        defer { chmod(parent.path, 0o755) }
        let ledger = ledger()
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger)
        controller.setOn(true, artifacts: [artifact(.nodeModules, at: modules)])
        await controller.waitForPasses()
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)

        try #require(chmod(parent.path, 0o000) == 0)
        let mover = RecordingMover()
        let model = SelfUninstaller(parts: [TimeMachineMarksPart(controller: controller)], mover: mover)
        await model.load()
        model.movesData = true
        await model.start()

        #expect(model.phase == .stepFailed)
        #expect(mover.dataMoves == 0)
        #expect(mover.appMoves == 0)
        // Still listed, so a later try can find it.
        #expect(ledger.reload()?.count == 1)

        try #require(chmod(parent.path, 0o755) == 0)
        await model.retry()
        #expect(model.phase == .done)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
        #expect(ledger.reload()?.isEmpty == true)
    }

    @Test("A list in a folder that can't be searched reads as unreadable, not empty, and stops Uninstall Purge")
    func uninstallStopsWhileTheListCannotBeReached() async throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app/node_modules")
        let holder = "backup-list-\(UUID().uuidString)"
        let holderURL = AppSupportFolder.url().appendingPathComponent(holder, isDirectory: true)
        try FileManager.default.createDirectory(at: holderURL, withIntermediateDirectories: true)
        defer {
            chmod(holderURL.path, 0o755)
            try? FileManager.default.removeItem(at: holderURL)
        }
        let ledger = BuildFolderBackupExclusion.ledger(fileName: "\(holder)/list.json")
        let marking = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger)
        marking.setOn(true, artifacts: [artifact(.nodeModules, at: modules)])
        await marking.waitForPasses()
        #expect(ledger.reload()?.count == 1)

        try #require(chmod(holderURL.path, 0o000) == 0)
        #expect(ledger.reload() == nil)
        #expect(!ledger.fileIsReadable)

        // The switch reads off here, so only the list can say the part is on.
        let other = ThrowawayDefaults()
        let controller = BuildFolderBackupController(defaults: other.defaults, ledger: ledger)
        let mover = RecordingMover()
        let model = SelfUninstaller(parts: [TimeMachineMarksPart(controller: controller)], mover: mover)
        await model.load()
        #expect(model.partsOn == [.timeMachineMarks])
        await model.start()
        #expect(model.phase == .stepFailed)
        #expect(mover.appMoves == 0)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)

        try #require(chmod(holderURL.path, 0o755) == 0)
        await model.retry()
        #expect(model.phase == .done)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
    }

    // MARK: - Spotlight

    @Test("mdfind's count is read from its one line")
    func parsesCount() {
        #expect(SpotlightIndexCount.parseCount("81188\n") == 81188)
        #expect(SpotlightIndexCount.parseCount("0") == 0)
        #expect(SpotlightIndexCount.parseCount("") == nil)
        #expect(SpotlightIndexCount.parseCount("mdfind: error") == nil)
    }

    @Test("Project folders leave out home and personal folders, and list each folder once")
    func projectFolders() throws {
        let fixture = try Fixture()
        let home = try fixture.folder("home")
        try fixture.folder("home/Developer")
        try fixture.folder("home/Documents")
        try fixture.folder("home/Downloads")
        try fixture.folder("home/Projects")
        // Another spelling of Developer, by a link here so the test holds on a
        // case-sensitive volume too.
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("Code"),
            withDestinationURL: home.appendingPathComponent("Developer")
        )
        let drive = try fixture.folder("drive/work")
        let unplugged = fixture.base.appendingPathComponent("gone").path

        let folders = SpotlightIndexCount.projectFolders(home: home, added: [
            ScanFolders.Entry(path: drive.path, refusal: nil),
            ScanFolders.Entry(path: unplugged, refusal: .notAFolder),
        ])
        #expect(folders.map(\.name) == ["Developer", "Projects", "work"])
        #expect(folders.map(\.isAdded) == [false, false, true])
    }
}

// MARK: - The review fixes (#560)

@Suite("Search and backups: lists and links (#560)", .serialized)
@MainActor
struct BuildFolderBackupLedgerTests {
    private let defaults = ThrowawayDefaults()

    private func base() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-backup-ledger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func ledger() -> BuildFolderBackupExclusion.Ledger {
        BuildFolderBackupExclusion.ledger(fileName: "backup-exclusions-\(UUID().uuidString).json")
    }

    private func artifact(at path: URL, root: URL) -> ProjectCacheArtifact {
        ProjectCacheArtifact(
            kind: .nodeModules,
            path: path,
            projectRoot: root,
            sizeBytes: 1024,
            lastModified: .distantPast,
            isSelected: false,
            safetyInfo: SafetyInfo.forStaleProjectArtifact(kind: .nodeModules, level: .safe, checkFirstReason: nil),
            reinstallSafety: .notApplicable,
            gitStatus: .clean,
            checkFirstReason: nil
        )
    }

    @Test("A project replaced by a link is not marked through it")
    func linkAboveIsRefused() throws {
        let base = try base()
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("elsewhere/app", isDirectory: true)
        let modules = real.appendingPathComponent("node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let project = base.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: project, withDestinationURL: real)

        let through = project.appendingPathComponent("node_modules", isDirectory: true)
        let candidates = BuildFolderBackupExclusion.candidates([artifact(at: through, root: project)], addedFolders: [])
        #expect(candidates.map(\.linkBoundary) == [base.standardizedFileURL.deletingLastPathComponent().path])
        let result = BuildFolderBackupExclusion.mark(candidates, ledger: ledger())
        #expect(result.marked == 0)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)

        // The same folder reached without the link is marked.
        let direct = BuildFolderBackupExclusion.candidates([artifact(at: modules, root: real)])
        let ledger = ledger()
        #expect(BuildFolderBackupExclusion.mark(direct, ledger: ledger).marked == 1)
        #expect(BuildFolderBackupExclusion.clearAll(ledger: ledger).cleared == 1)
    }

    @Test("A folder that can't be read keeps its entry, and is cleared once it can")
    func unreadableFolderStaysListed() throws {
        let base = try base()
        let parent = base.appendingPathComponent("app", isDirectory: true)
        let modules = parent.appendingPathComponent("node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        defer {
            chmod(parent.path, 0o755)
            try? FileManager.default.removeItem(at: base)
        }
        let ledger = ledger()
        let candidates = BuildFolderBackupExclusion.candidates([artifact(at: modules, root: parent)])
        #expect(BuildFolderBackupExclusion.mark(candidates, ledger: ledger).marked == 1)

        // No search permission on the folder above: the mark can't be read.
        try #require(chmod(parent.path, 0o000) == 0)
        let pruned = BuildFolderBackupExclusion.mark([String](), ledger: ledger)
        #expect(pruned.listed == 1)
        let blocked = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(blocked.cleared == 0)
        #expect(blocked.failedPaths == [modules.standardizedFileURL.path])
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 1)

        try #require(chmod(parent.path, 0o755) == 0)
        let cleared = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(cleared.cleared == 1)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
    }

    @Test("A list that couldn't be read is read again later, not taken as empty")
    func unreadableListIsNotCachedAsEmpty() throws {
        let ledger = ledger()
        try FileManager.default.createDirectory(at: AppSupportFolder.url(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        try Data("not json".utf8).write(to: ledger.fileURL)
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 0)
        let refused = ledger.update { entries in
            entries["/b"] = .init(device: 1, inode: 2, markedAt: .distantPast)
            return true
        }
        #expect(!refused)
        #expect(try Data(contentsOf: ledger.fileURL) == Data("not json".utf8))

        // The file reads again, holding a mark made earlier.
        let earlier = #"{"/a":{"device":1,"inode":1,"markedAt":"2026-01-01T00:00:00Z"}}"#
        try Data(earlier.utf8).write(to: ledger.fileURL)
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 1)
        let saved = ledger.update { entries in
            entries["/b"] = .init(device: 1, inode: 2, markedAt: .distantPast)
            return true
        }
        #expect(saved)
        #expect(ledger.read { Set($0.keys) } == ["/a", "/b"])
    }

    @Test("Opening the folder refuses a link at any step below the boundary")
    func openFolderRefusesLinksOnTheWay() throws {
        let base = try base()
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("elsewhere/app/node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: base.appendingPathComponent("code", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: base.appendingPathComponent("code/app"),
            withDestinationURL: real.deletingLastPathComponent()
        )
        let boundary = base.standardizedFileURL.path

        let linked = BuildFolderBackupExclusion.openFolder(
            base.appendingPathComponent("code/app/node_modules").path,
            below: boundary
        )
        let error = errno
        #expect(linked == -1)
        #expect(error == ELOOP || error == ENOTDIR)

        let direct = BuildFolderBackupExclusion.openFolder(real.standardizedFileURL.path, below: boundary)
        #expect(direct >= 0)
        if direct >= 0 {
            #expect(BuildFolderBackupExclusion.descriptorIdentity(direct)
                == BuildFolderBackupExclusion.folderIdentity(real.path))
            close(direct)
        }
        #expect(BuildFolderBackupExclusion.openFolder(boundary, below: boundary) == -1)
        #expect(BuildFolderBackupExclusion.openFolder("\(boundary)/elsewhere/../code", below: boundary) == -1)
    }

    @Test("Turning off clears a list restored after Purge last read it")
    func clearReadsTheListFromDisk() throws {
        let base = try base()
        defer { try? FileManager.default.removeItem(at: base) }
        let modules = base.appendingPathComponent("app/node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let ledger = ledger()
        let other = self.ledger()
        defer {
            try? FileManager.default.removeItem(at: ledger.fileURL)
            try? FileManager.default.removeItem(at: other.fileURL)
        }
        // The list is read while its file is missing, so the cache is empty.
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 0)

        // A list holding a marked folder is put back.
        let candidates = BuildFolderBackupExclusion.candidates([
            artifact(at: modules, root: modules.deletingLastPathComponent()),
        ])
        #expect(BuildFolderBackupExclusion.mark(candidates, ledger: other).marked == 1)
        try FileManager.default.copyItem(at: other.fileURL, to: ledger.fileURL)

        let result = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(result.cleared == 1)
        #expect(result.failedPaths.isEmpty)
        #expect(!result.saveFailed)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 0)
        #expect(ledger.reload()?.isEmpty == true)
    }

    @Test("Marking never takes over a mark that is already there")
    func markIsCreateOnly() throws {
        let base = try base()
        defer { try? FileManager.default.removeItem(at: base) }
        let modules = base.appendingPathComponent("app/node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let identity = try #require(BuildFolderBackupExclusion.folderIdentity(modules.path))

        // Someone else marks it first.
        #expect(BuildFolderBackupExclusion.setExcluded(true, path: modules.path, identity: identity) == .done)
        #expect(BuildFolderBackupExclusion.setExcluded(true, path: modules.path, identity: identity) == .alreadyExcluded)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)
        #expect(BuildFolderBackupExclusion.setExcluded(false, path: modules.path, identity: identity) == .done)
    }

    @Test("A mark is confirmed on the list once Purge's own write succeeds")
    func markIsConfirmed() throws {
        let base = try base()
        defer { try? FileManager.default.removeItem(at: base) }
        let modules = base.appendingPathComponent("app/node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        let candidates = BuildFolderBackupExclusion.candidates([
            artifact(at: modules, root: modules.deletingLastPathComponent()),
        ], addedFolders: [])
        let now = Date(timeIntervalSince1970: 1_800_000_000.75)
        #expect(BuildFolderBackupExclusion.mark(candidates, ledger: ledger, now: now).marked == 1)
        let entry = try #require(ledger.reload()?[modules.standardizedFileURL.path])
        #expect(entry.provisional == nil)
        #expect(entry.markedAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(BuildFolderBackupExclusion.clearAll(ledger: ledger).cleared == 1)
    }

    @Test("Another app's mark set mid-pass drops Purge's entry, at any time of the second")
    func markSetMidPassDropsTheEntry() throws {
        let base = try base()
        defer { try? FileManager.default.removeItem(at: base) }
        let modules = base.appendingPathComponent("app/node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let identity = try #require(BuildFolderBackupExclusion.folderIdentity(modules.path))
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        let candidates = BuildFolderBackupExclusion.candidates([
            artifact(at: modules, root: modules.deletingLastPathComponent()),
        ], addedFolders: [])

        let result = BuildFolderBackupExclusion.mark(
            candidates,
            ledger: ledger,
            now: Date(timeIntervalSince1970: 1_800_000_000.75)
        ) { path in
            _ = BuildFolderBackupExclusion.setExcluded(true, path: path, identity: identity)
        }
        #expect(result.marked == 0)
        #expect(!result.saveFailed)
        #expect(ledger.reload()?.isEmpty == true)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)
        #expect(BuildFolderBackupExclusion.setExcluded(false, path: modules.path, identity: identity) == .done)
    }

    @Test("When dropping that entry can't be saved, turning off still leaves the other app's mark")
    func unsavedDropStillLeavesTheirMark() throws {
        let base = try base()
        defer { try? FileManager.default.removeItem(at: base) }
        let modules = base.appendingPathComponent("app/node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let identity = try #require(BuildFolderBackupExclusion.folderIdentity(modules.path))
        let ledger = BuildFolderBackupExclusion.ledger(fileName: "backup-ledger-\(UUID().uuidString)/list.json")
        let folder = ledger.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            chmod(folder.path, 0o755)
            try? FileManager.default.removeItem(at: folder)
        }
        let candidates = BuildFolderBackupExclusion.candidates([
            artifact(at: modules, root: modules.deletingLastPathComponent()),
        ], addedFolders: [])

        // Another app marks the folder, and the list's folder stops taking writes.
        let result = BuildFolderBackupExclusion.mark(candidates, ledger: ledger) { path in
            _ = BuildFolderBackupExclusion.setExcluded(true, path: path, identity: identity)
            chmod(folder.path, 0o555)
        }
        #expect(result.marked == 0)
        #expect(result.saveFailed)
        try #require(chmod(folder.path, 0o755) == 0)
        // The first save went through, so the entry is on disk.
        let left = try #require(ledger.reload()?[modules.standardizedFileURL.path])
        #expect(left.provisional == true)

        let cleared = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(cleared.cleared == 0)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)
        #expect(ledger.reload()?.isEmpty == true)
        #expect(BuildFolderBackupExclusion.setExcluded(false, path: modules.path, identity: identity) == .done)
    }

    @Test("A mark Purge never confirmed is left on the folder when the switch goes off")
    func unconfirmedMarkIsNotCleared() throws {
        let base = try base()
        defer { try? FileManager.default.removeItem(at: base) }
        let modules = base.appendingPathComponent("app/node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let identity = try #require(BuildFolderBackupExclusion.folderIdentity(modules.path))
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        // The entry was saved, then another app set the mark first and the
        // save that would drop the entry failed.
        let saved = ledger.update { entries in
            entries[modules.standardizedFileURL.path] = .init(
                device: identity.device, inode: identity.inode, markedAt: .distantPast, provisional: true
            )
            return true
        }
        try #require(saved)
        #expect(BuildFolderBackupExclusion.setExcluded(true, path: modules.path, identity: identity) == .done)

        let result = BuildFolderBackupExclusion.clearAll(ledger: ledger)
        #expect(result.cleared == 0)
        #expect(result.failedPaths.isEmpty)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == true)
        #expect(ledger.reload()?.isEmpty == true)
        #expect(BuildFolderBackupExclusion.setExcluded(false, path: modules.path, identity: identity) == .done)
    }

    @Test("An added folder replaced by a link is not marked through", .tags(.goodTest))
    func linkedAddedFolderIsRefused() throws {
        let base = try base().standardizedFileURL
        defer { try? FileManager.default.removeItem(at: base) }
        let added = base.appendingPathComponent("drive", isDirectory: true)
        let modules = added.appendingPathComponent("app/node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let artifact = artifact(at: modules, root: modules.deletingLastPathComponent())

        let direct = BuildFolderBackupExclusion.candidates([artifact], addedFolders: [added.path])
        #expect(direct.map(\.linkBoundary) == [base.path])
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        #expect(BuildFolderBackupExclusion.mark(direct, ledger: ledger).marked == 1)
        #expect(BuildFolderBackupExclusion.clearAll(ledger: ledger).cleared == 1)

        // The added folder itself becomes a link to a copy elsewhere.
        let moved = base.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: added, to: moved)
        try FileManager.default.createSymbolicLink(at: added, withDestinationURL: moved)
        let linked = BuildFolderBackupExclusion.candidates([artifact], addedFolders: [added.path])
        #expect(BuildFolderBackupExclusion.mark(linked, ledger: ledger).marked == 0)
        #expect(BuildFolderBackupExclusion.isExcluded(
            moved.appendingPathComponent("app/node_modules").path
        ) == false)
    }

    @Test("A list already read is not written over once its file goes bad")
    func cachedListThatGoesBadIsKept() throws {
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        let first = ledger.update { entries in
            entries["/a"] = .init(device: 1, inode: 1, markedAt: .distantPast)
            return true
        }
        try #require(first)
        #expect(BuildFolderBackupExclusion.listedCount(ledger: ledger) == 1)

        // Something else breaks the file after Purge cached it.
        try Data("not json".utf8).write(to: ledger.fileURL)
        let refused = ledger.update { entries in
            entries["/b"] = .init(device: 1, inode: 2, markedAt: .distantPast)
            return true
        }
        #expect(!refused)
        #expect(try Data(contentsOf: ledger.fileURL) == Data("not json".utf8))
    }

    @Test("A failed save still shows after the list was unreadable for a while")
    func saveFailureOutlastsAnUnreadableList() async throws {
        let base = try base()
        defer { try? FileManager.default.removeItem(at: base) }
        let modules = base.appendingPathComponent("app/node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        // A file where the list's folder should be, so the save fails.
        let blocker = "blocker-\(UUID().uuidString)"
        let blockerURL = AppSupportFolder.url().appendingPathComponent(blocker)
        try FileManager.default.createDirectory(at: AppSupportFolder.url(), withIntermediateDirectories: true)
        try Data().write(to: blockerURL)
        defer { try? FileManager.default.removeItem(at: blockerURL) }
        let ledger = BuildFolderBackupExclusion.ledger(fileName: "\(blocker)/list.json")
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger)

        controller.setOn(true, artifacts: [artifact(at: modules, root: modules.deletingLastPathComponent())])
        await controller.waitForPasses()
        #expect(controller.listProblem == .notSaved)

        // The list turns up and can't be read.
        try FileManager.default.removeItem(at: blockerURL)
        try FileManager.default.createDirectory(at: blockerURL, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: ledger.fileURL)
        controller.refresh()
        await controller.waitForPasses()
        #expect(controller.listProblem == .unreadable)

        // It reads again: the earlier failed save shows again.
        try FileManager.default.removeItem(at: ledger.fileURL)
        controller.refresh()
        await controller.waitForPasses()
        #expect(controller.listProblem == .notSaved)
        #expect(BuildFolderBackupExclusion.isExcluded(modules.path) == false)
    }

    @Test("Opening Settings shows a list that can't be read, and clears it once it reads")
    func refreshReportsUnreadableList() async throws {
        let ledger = ledger()
        try FileManager.default.createDirectory(at: AppSupportFolder.url(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ledger.fileURL) }
        try Data("not json".utf8).write(to: ledger.fileURL)
        let controller = BuildFolderBackupController(defaults: defaults.defaults, ledger: ledger)

        controller.refresh()
        await controller.waitForPasses()
        #expect(controller.listProblem == .unreadable)

        try FileManager.default.removeItem(at: ledger.fileURL)
        controller.refresh()
        await controller.waitForPasses()
        #expect(controller.listProblem == nil)
    }
}

extension BuildFolderBackupExclusion {
    /// Marks `paths`, checking for links from two folders up: the fixture
    /// folder that holds each project.
    static func mark(_ paths: [String], ledger: Ledger) -> MarkResult {
        mark(
            paths.map { path in
                let url = URL(fileURLWithPath: path)
                return Candidate(path: path, linkBoundary: url.deletingLastPathComponent().deletingLastPathComponent().path)
            },
            ledger: ledger
        )
    }
}

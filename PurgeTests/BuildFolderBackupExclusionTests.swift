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
        BuildFolderBackupExclusion.Ledger(fileName: "backup-exclusions-\(UUID().uuidString).json")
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

    @Test("A mark cleared after several passes is really gone from disk")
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

        let paths = BuildFolderBackupExclusion.candidatePaths([
            artifact(.nodeModules, at: modules),
            artifact(.nodeModules, at: modules),
            artifact(.terraformPlugins, at: terraform),
        ])
        #expect(paths == [modules.standardizedFileURL.path])
    }

    @Test("A folder whose project has no lockfile is never marked")
    func missingLockfileIsNotEligible() throws {
        let fixture = try Fixture()
        let modules = try fixture.folder("app").appendingPathComponent("node_modules", isDirectory: true)
        #expect(BuildFolderBackupExclusion.isEligible(artifact(.nodeModules, at: modules, reinstallSafety: .reinstallable)))
        let unpinned = artifact(.nodeModules, at: modules, reinstallSafety: .missingLockfile)
        #expect(!BuildFolderBackupExclusion.isEligible(unpinned))
        #expect(BuildFolderBackupExclusion.candidatePaths([unpinned]).isEmpty)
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
        let ledger = BuildFolderBackupExclusion.Ledger(fileName: "\(blocker)/list.json")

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

    @Test("A marked folder is listed, and clearing takes the mark away")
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

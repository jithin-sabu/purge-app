import Combine
import Foundation

/// The Settings switch for skipping build folders in Time Machine (#560), and
/// the passes that follow it. One pass runs at a time, in the order asked, so
/// turning the switch off while a scan's pass runs clears that pass's marks too.
///
/// Only the switch, the end of a project scan and Uninstall Purge (#579) call
/// it. Clean Safe Items and scheduled cleans never do.
@MainActor
final class BuildFolderBackupController: ObservableObject {
    @Published private(set) var isOn: Bool
    /// Folders on Purge's list. Nil until it is first read.
    @Published private(set) var listedCount: Int?
    @Published private(set) var isApplying = false
    /// Marks the last off pass couldn't take away. They stay listed.
    @Published private(set) var failedToClearCount = 0
    /// What went wrong with Purge's list of marked folders in the last pass.
    var listProblem: ListProblem? {
        if listUnreadable { return .unreadable }
        return saveFailed ? .notSaved : nil
    }
    /// Kept apart, so a list that can't be read for a while doesn't wipe out
    /// a save that failed before it: once the list reads again, that shows.
    @Published private var listUnreadable = false
    @Published private var saveFailed = false

    enum ListProblem: Equatable {
        /// The list on disk can't be read, so Purge marks and clears nothing.
        case unreadable
        /// The list couldn't be saved. A mark pass then marked nothing new.
        case notSaved
    }

    private let defaults: UserDefaults
    let ledger: BuildFolderBackupExclusion.Ledger
    private let access: @Sendable () -> ScanAccess
    private var lastPass: Task<Void, Never>?

    init(
        defaults: UserDefaults, ledger: BuildFolderBackupExclusion.Ledger,
        access: @escaping @Sendable () -> ScanAccess = { PermissionChecker().hasFullDiskAccess() ? .full : .limited }
    ) {
        self.access = access
        self.defaults = defaults
        self.ledger = ledger
        isOn = defaults.bool(forKey: BuildFolderBackupExclusion.userDefaultsKey)
    }

    /// Reads how many folders are listed, and whether the list can be read,
    /// off the main actor. A save that failed in an earlier pass stays shown.
    func refresh() {
        enqueue { [ledger] in
            let (count, readable) = await Task.detached(priority: .utility) {
                (BuildFolderBackupExclusion.listedCount(ledger: ledger), ledger.fileIsReadable)
            }.value
            self.listedCount = count
            self.listUnreadable = !readable
        }
    }

    /// Turns the switch on and marks `artifacts`, or off and clears every mark
    /// Purge added.
    func setOn(_ on: Bool, artifacts: [ProjectCacheArtifact]) {
        guard on != isOn else { return }
        isOn = on
        defaults.set(on, forKey: BuildFolderBackupExclusion.userDefaultsKey)
        if on {
            markIfOn(artifacts)
        } else {
            enqueueClear()
        }
    }

    /// For Uninstall Purge (#579): whether the switch is on or a mark of
    /// Purge's may still be on a folder. True while the switch is on, even
    /// with nothing listed yet: a scan that ends while the sheet is open
    /// would mark folders after the part was read as off. Also true while the
    /// list on disk holds an entry, and when it can't be read, since its marks
    /// can't be ruled out then. Waits for the passes asked for so far.
    func needsTurningOffForUninstall() async -> Bool {
        await lastPass?.value
        if isOn { return true }
        return await Task.detached(priority: .userInitiated) { [ledger] in
            guard let listed = ledger.reload() else { return true }
            return !listed.isEmpty
        }.value
    }

    /// For Uninstall Purge (#579): turns the switch off and clears every mark
    /// Purge added, then waits for that pass. It clears even when the switch
    /// was already off, because marks an earlier pass couldn't take away stay
    /// listed.
    func turnOffForUninstall() async {
        isOn = false
        defaults.set(false, forKey: BuildFolderBackupExclusion.userDefaultsKey)
        enqueueClear()
        await lastPass?.value
    }

    private func enqueueClear() {
        enqueue { [ledger] in
            let result = await Task.detached(priority: .userInitiated) {
                BuildFolderBackupExclusion.clearAll(ledger: ledger)
            }.value
            if result.listUnreadable {
                self.listUnreadable = true
                self.failedToClearCount = 0
                return
            }
            self.listUnreadable = false
            self.saveFailed = result.saveFailed
            self.failedToClearCount = result.failedPaths.count
            self.listedCount = result.failedPaths.count
        }
    }

    /// Marks the eligible folders in `artifacts` while the switch is on.
    func markIfOn(_ artifacts: [ProjectCacheArtifact]) {
        enqueue { [ledger, access] in
            // Read when the pass starts, so a pass queued before the switch
            // went off marks nothing.
            guard self.isOn else { return }
            let result = await Task.detached(priority: .utility) {
                let cleared = BuildFolderBackupExclusion.clearMarksOnUnprovenBuildOutput(ledger: ledger, access: access)
                // Off the main actor: the added folders may be read from disk.
                // Not a folder that just lost its mark: its project file went
                // after the scan listed it. Without case, as most drives compare.
                let lost = Set(cleared.map { $0.lowercased() })
                let candidates = BuildFolderBackupExclusion.candidates(artifacts).filter { !lost.contains($0.path.lowercased()) }
                return BuildFolderBackupExclusion.mark(candidates, ledger: ledger)
            }.value
            self.failedToClearCount = 0
            self.listUnreadable = result.listUnreadable
            // A pass that couldn't read the list saved nothing, so it says
            // nothing new about saving.
            if !result.listUnreadable { self.saveFailed = result.saveFailed }
            self.listedCount = result.listed
        }
    }

    /// Waits for every pass asked for so far. For tests.
    func waitForPasses() async {
        await lastPass?.value
    }

    private func enqueue(_ pass: @escaping @MainActor () async -> Void) {
        let previous = lastPass
        lastPass = Task { @MainActor in
            await previous?.value
            self.isApplying = true
            await pass()
            self.isApplying = false
        }
    }
}

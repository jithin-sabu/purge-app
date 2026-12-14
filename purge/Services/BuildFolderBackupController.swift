import Combine
import Foundation

/// The Settings switch for skipping build folders in Time Machine (#560), and
/// the passes that follow it. One pass runs at a time, in the order asked, so
/// turning the switch off while a scan's pass runs clears that pass's marks too.
///
/// Only the switch and the end of a project scan call it. Clean Safe Items and
/// scheduled cleans never do.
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
    private var lastPass: Task<Void, Never>?

    init(defaults: UserDefaults, ledger: BuildFolderBackupExclusion.Ledger) {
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
    }

    /// Marks the eligible folders in `artifacts` while the switch is on.
    func markIfOn(_ artifacts: [ProjectCacheArtifact]) {
        enqueue { [ledger] in
            // Read when the pass starts, so a pass queued before the switch
            // went off marks nothing.
            guard self.isOn else { return }
            let result = await Task.detached(priority: .utility) {
                // Off the main actor: the added folders may be read from disk.
                BuildFolderBackupExclusion.mark(BuildFolderBackupExclusion.candidates(artifacts), ledger: ledger)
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

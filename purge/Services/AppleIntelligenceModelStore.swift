import AppKit
import Combine
import Foundation

/// The Apple Intelligence models the Overview shows, and the two things Purge
/// can do with them: Remove, and Download Again (issue #133).
///
/// Remove installs a profile that blocks the downloads, asks Apple's asset
/// service to release each set, and measures what the volume gave back.
/// Download Again waits for the user to remove that profile, then asks the
/// service for the sets. Both private calls run in a throwaway child process,
/// `io.getpurge.assetworker`. Nothing here ever runs on its own: not scheduled,
/// not part of Clean Safe Items.
///
/// macOS 27 only: on 15 and 26 Apple's own switch releases the models, and the
/// records there have not been measured. Not 28 either until it is checked: a
/// renamed request key there could make the service read a release as naming
/// no sets, which it takes as every asset on the Mac.
@MainActor
final class AppleIntelligenceModelStore: ObservableObject {
    static let shared = AppleIntelligenceModelStore()

    enum Phase: Equatable {
        case idle
        /// Checking that every set still maps to its asset type before removing.
        case checking
        /// The profile is open in System Settings; waiting for the user to install it.
        case waitingForProfileInstall
        case releasing
        case measuring
        /// System Settings is open on the profile; waiting for the user to remove it.
        case waitingForProfileRemoval
        case requestingDownload
    }

    /// Nil until the first reading lands.
    @Published private(set) var reading: AppleIntelligenceReading?
    @Published private(set) var hasTriedReading = false
    /// Purge's block as last read, both lists from one read.
    @Published private(set) var blocks = AppleIntelligenceBlocks()
    /// Remove replaced an earlier version's profile on its way. A macOS update
    /// already stuck on the old address stays stuck for up to about 2 hours,
    /// so the row says so after the removal too (#570). Cleared by the next action.
    @Published private(set) var replacedOutdatedProfile = false
    /// The types of an outdated profile's replacement that Remove or Update
    /// Profile stopped waiting for, by timeout or a cancel. System Settings
    /// can still install it after that, and a refresh then says to restart
    /// if an update is stuck. Nothing is released then.
    private var unfinishedReplacement: [String]?
    /// Asset types the installed profile blocks; empty when none is installed.
    var installedBlocks: [String] { blocks.installed }
    /// The blocked types whose profile an earlier version installed, with an
    /// address that stalls macOS updates (#570). Empty when it is current.
    var outdatedBlocks: [String] { blocks.outdated }
    @Published private(set) var otherAccounts: [AppleIntelligenceAccount] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastOutcome: AppleIntelligenceOutcome?
    /// The user asked a removal to stop. It takes effect between sets, because a
    /// request already sent to the service can't be taken back.
    @Published private(set) var isStopping = false

    private var latestPass = 0
    private var waitCancelled = false
    /// The sets as last read, and when they last changed, so a download request
    /// is considered over once nothing more arrives.
    private var previousSets: [AppleIntelligenceSetReading]?
    private var lastArrivalChange = Date()
    /// The Download Again request macOS accepted, until its models settle. It
    /// is kept in defaults because closing the window quits Purge in on-demand
    /// mode: without it a relaunch before the models arrive forgets the request,
    /// and the row, its progress and its retry go with it.
    private var downloadRequest: DownloadRequest? {
        didSet { Self.saveDownloadRequest(downloadRequest, to: defaults) }
    }
    /// The sets Purge removed and has not brought back, by name, so Download
    /// Again asks for those and no other, after a relaunch too (#179). A set
    /// that is on the Mac again is dropped at the next reading.
    private var removedSetNames: [String] {
        didSet {
            Self.saveRemovedSetNames(removedSetNames, to: defaults)
            let kept = recoverySnapshots.filter { removedSetNames.contains($0.key) }
            if kept != recoverySnapshots { recoverySnapshots = kept }
        }
    }
    /// What each removed set held right before Purge removed it, by set name,
    /// so Download Again asks for that (#387). Only sets in `removedSetNames`
    /// keep one, so a set that is back on the Mac drops its snapshot.
    private var recoverySnapshots: [String: AppleIntelligenceSetSnapshot] {
        didSet { Self.saveRecoverySnapshots(recoverySnapshots, to: defaults) }
    }
    /// Sets a removal left on the Mac, watched for a while afterwards: macOS
    /// can finish deleting after Purge has stopped watching, and the row
    /// should then say they went rather than keep the failure.
    private var leftWatch: LeftWatch?
    private let defaults: UserDefaults
    private let services: Services

    /// The Mac behind the store. Tests replace it so `remove` and
    /// `downloadAgain` run against a fake Mac and never touch this one: no
    /// worker, no profile, no history entry.
    struct Services {
        var read: @Sendable () -> AppleIntelligenceReading = { AppleIntelligenceModelReader.read() }
        var blocks: @Sendable () -> AppleIntelligenceBlocks = { AppleIntelligenceDownloadBlock.blocks() }
        var runWorker: (String, [String: Any], TimeInterval) async -> AppleIntelligenceWorker.Outcome = {
            await AppleIntelligenceWorker.run($0, $1, timeout: $2)
        }
        var siriLanguage: () -> String? = { AppleIntelligenceAliasLanguage.siriLanguage() }
        var recordRemoval: ([AppleIntelligenceModelSet], AppleIntelligenceReading, Int64?) -> Void = {
            CleanupHistoryStore.shared.appendAppleIntelligenceRemoval(sets: $0, bytesBefore: $1, freedShownBytes: $2)
        }
        /// Waits between a dropped request and the next, and between readings
        /// while macOS deletes. Tests make it return at once.
        var pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
        /// What the asset service logged since a moment, for a failure's details.
        var serviceLog: @Sendable (Date) async -> [String] = { await AppleIntelligenceServiceLog.lines(since: $0) }
        /// The Mac's usage alias table and Apple's subscriptions, which
        /// Download Again asks from (#387).
        var aliasTable: @Sendable () -> AppleIntelligenceAliasTable? = { AppleIntelligenceAliasTable.read() }
        var subscriptions: @Sendable () -> [AppleIntelligenceSavedSubscription] = {
            AppleIntelligenceSubscriptionDatabase.read()
        }
        var osBuild: () -> String? = { AppleIntelligenceRecoveryPlanner.currentBuild() }
        var recordKeys: @Sendable () -> [String] = { AppleIntelligenceModelReader.descriptorKeys() }
        var osVersion: () -> OperatingSystemVersion = { ProcessInfo.processInfo.operatingSystemVersion }
        /// Writes the block profile for these types and opens it, so macOS
        /// asks the user to install it. Returns the file, which goes once the
        /// wait ends. Tests record the call instead.
        var offerProfile: ([String]) throws -> URL = { types in
            let url = try AppleIntelligenceDownloadBlock.writeProfile(
                AppleIntelligenceDownloadBlock.profileData(blocking: types))
            NSWorkspace.shared.open(url)
            return url
        }
        /// Whether a profile install opens the Profiles pane and the guide
        /// beside it. Tests turn it off, so nothing shows on the Mac.
        var opensSettings = true
        /// How long the user gets to act in System Settings, and how often
        /// Purge looks. Tests shorten both.
        var settingsWait: TimeInterval = AppleIntelligenceModelStore.settingsWait
        var settingsPoll: Duration = .seconds(1)

        init() {}
    }

    init(defaults: UserDefaults = .standard, services: Services = Services()) {
        self.defaults = defaults
        self.services = services
        downloadRequest = Self.loadDownloadRequest(from: defaults)
        removedSetNames = Self.loadRemovedSetNames(from: defaults)
        recoverySnapshots = Self.loadRecoverySnapshots(from: defaults)
    }

    /// How long the user gets to act in System Settings before Purge gives up.
    static let settingsWait: TimeInterval = 10 * 60

    /// macOS 27 on Apple silicon, where the spike was run.
    nonisolated static let isSupported: Bool = {
        var info = utsname()
        uname(&info)
        let machine = withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
        }
        return isSupported(os: ProcessInfo.processInfo.operatingSystemVersion, machine: machine)
    }()

    /// Every 27.x, and nothing before or after it. Point releases keep the
    /// service's keys; a new major version needs the spike run again first.
    nonisolated static func isSupported(os: OperatingSystemVersion, machine: String) -> Bool {
        os.majorVersion == 27 && machine == "arm64"
    }

    var isBusy: Bool { phase != .idle }
    var isWaitingInSettings: Bool { phase == .waitingForProfileInstall || phase == .waitingForProfileRemoval }
    var isProfileInstalled: Bool { !installedBlocks.isEmpty }
    /// An earlier version's profile, whose address stalls macOS updates (#570).
    var isProfileOutdated: Bool { !outdatedBlocks.isEmpty }
    /// The row offers Update Profile. While Purge works, its own line says what to do.
    var showsProfileUpdate: Bool { Self.showsProfileUpdate(isProfileOutdated: isProfileOutdated, isIdle: phase == .idle) }

    nonisolated static func showsProfileUpdate(isProfileOutdated: Bool, isIdle: Bool) -> Bool {
        isProfileOutdated && isIdle
    }

    /// One read of the block shows every type in `blockTypes` with today's
    /// address. Remove installs a new profile until this holds, so a removal
    /// also replaces an outdated one (#570). A type at the old address, or
    /// one that is not blocked at all, does not count.
    nonisolated static func profileIsCurrent(blocking blockTypes: [String], in blocks: AppleIntelligenceBlocks) -> Bool {
        blockTypes.allSatisfy { blocks.current.contains($0) }
    }

    /// A removal can stop while it checks the sets or between releases.
    var canStop: Bool { phase == .checking || phase == .releasing }

    /// Remove while any set is still on the Mac. Download Again whenever the
    /// block is installed, even beside Remove after a partial removal, since it
    /// is the only way back in the app; when nothing is on the Mac; and while a
    /// set Purge removed is missing, so a failed download request can be asked
    /// again after the profile is gone.
    var offersRemove: Bool { Self.offers(reading: reading, isProfileInstalled: isProfileInstalled).remove }
    var offersDownloadAgain: Bool {
        Self.offers(reading: reading, isProfileInstalled: isProfileInstalled, hasSetsToRequest: hasSetsToRequest)
            .downloadAgain
    }

    /// Sets Purge removed that are not back, so Download Again has something
    /// to ask for even when the profile is already gone, as after a download
    /// request that failed. Without the profile it counts only after a failed
    /// request: while one macOS accepted is still arriving, a click would
    /// clear it and start over.
    private var hasSetsToRequest: Bool {
        guard let reading else { return false }
        if !isProfileInstalled {
            guard case .downloadRequestFailed = lastOutcome, !removedSetNames.isEmpty else { return false }
        }
        return !Self.setsToRequest(removed: removedSetNames, blockedTypes: installedBlocks, sets: reading.sets).isEmpty
    }

    /// The button that lifts the block. With nothing of Purge's to bring back,
    /// as after a removal that removed nothing, all it does is remove the
    /// profile, and it says so.
    var undoTitle: String {
        undoOnlyLiftsBlock ? String(localized: "Remove Profile") : String(localized: "Download Again")
    }

    var undoOnlyLiftsBlock: Bool {
        Self.undoOnlyLiftsBlock(isProfileInstalled: isProfileInstalled, hasSetsToRequest: hasSetsToRequest)
    }

    nonisolated static func undoOnlyLiftsBlock(isProfileInstalled: Bool, hasSetsToRequest: Bool) -> Bool {
        isProfileInstalled && !hasSetsToRequest
    }

    /// What the user can try after the last action failed.
    var nextSteps: [String] {
        guard phase == .idle else { return [] }
        return lastOutcome?.nextSteps(undoTitle: undoTitle) ?? []
    }

    nonisolated static func offers(
        reading: AppleIntelligenceReading?,
        isProfileInstalled: Bool,
        hasSetsToRequest: Bool = false
    ) -> (remove: Bool, downloadAgain: Bool) {
        let present = reading?.isAnythingPresent
        return (present == true, isProfileInstalled || present == false || (present != nil && hasSetsToRequest))
    }

    /// Whether the row has anything to say: models on disk, a block in place, or
    /// a removal this session or a download still pending. A Mac with none of
    /// those shows no row at all: there is nothing to remove, and nothing of
    /// Purge's to bring back.
    var isRelevant: Bool {
        Self.isSupported && Self.isRelevant(reading: reading, isProfileInstalled: isProfileInstalled, lastOutcome: lastOutcome)
    }

    nonisolated static func isRelevant(
        reading: AppleIntelligenceReading?,
        isProfileInstalled: Bool,
        lastOutcome: AppleIntelligenceOutcome?
    ) -> Bool {
        (reading?.isAnythingPresent ?? false) || isProfileInstalled || lastOutcome != nil
    }

    /// Models arriving after Download Again: the block is gone and files are landing.
    var isDownloading: Bool {
        guard case .downloadRequested = lastOutcome else { return false }
        return !isProfileInstalled
    }

    func refresh() async {
        guard Self.isSupported else { return }
        _ = await readLatest()
    }

    private func readLatest() async -> AppleIntelligenceReading {
        latestPass += 1
        let pass = latestPass
        let read = services.read
        let fresh = await Task.detached(priority: .utility) { read() }.value
        let latestBlocks = services.blocks()
        hasTriedReading = true
        if pass == latestPass {
            reading = fresh
            blocks = latestBlocks
            if phase == .idle { noteLateReplacement(latestBlocks) }
            noteArrivals(fresh)
            noteLateRemovals(fresh)
            let stillGone = Self.forgetting(present: fresh.present.map(\.set.name), from: removedSetNames)
            if stillGone != removedSetNames { removedSetNames = stillGone }
        }
        return fresh
    }

    /// A removal's leftovers, and what is needed to book them if they go later.
    /// `sets` holds only those macOS accepted or answered with a lock, so a set
    /// it refused, or one never sent, is never booked as Purge's removal.
    private struct LeftWatch {
        var sets: [AppleIntelligenceModelSet]
        let reading: AppleIntelligenceReading
        let since: Date
        /// What each set held before the removal, kept once it goes.
        let snapshots: [String: AppleIntelligenceSetSnapshot]
        /// Readings in a row that showed each set gone, by set name.
        var goneReadings: [String: Int] = [:]
    }

    /// Readings in a row that must show the watched sets gone before they are
    /// booked, so one failed read never books sets still on disk.
    nonisolated static let leftWatchConfirmations = 2

    /// The set is gone by a reading that could see it: no records and a folder
    /// that was read. A folder that couldn't be read proves nothing.
    nonisolated static func isPositivelyGone(_ set: AppleIntelligenceModelSet, in reading: AppleIntelligenceReading) -> Bool {
        guard let item = reading.sets.first(where: { $0.set == set }) else { return false }
        return !item.isPresent && item.folder != .unknown
    }

    /// How long after a removal the row keeps checking whether the sets that
    /// stayed have gone after all.
    nonisolated static let leftWatchTime: TimeInterval = 15 * 60

    /// Once a watched set has gone, in two readings in a row, the history
    /// books it and the row counts it as removed, instead of keeping the
    /// failure. Each set is booked on its own, so one that goes while another
    /// stays still counts.
    private func noteLateRemovals(_ fresh: AppleIntelligenceReading) {
        guard phase == .idle, var watch = leftWatch else { return }
        guard Date().timeIntervalSince(watch.since) < Self.leftWatchTime,
              Self.outcomeAfterLateRemoval(lastOutcome, sets: 0) != nil else {
            leftWatch = nil
            return
        }
        for set in watch.sets {
            watch.goneReadings[set.name] = Self.isPositivelyGone(set, in: fresh)
                ? (watch.goneReadings[set.name] ?? 0) + 1 : 0
        }
        let went = watch.sets.filter { (watch.goneReadings[$0.name] ?? 0) >= Self.leftWatchConfirmations }
        guard !went.isEmpty, let next = Self.outcomeAfterLateRemoval(lastOutcome, sets: went.count) else {
            leftWatch = watch
            return
        }
        watch.sets.removeAll { went.contains($0) }
        leftWatch = watch.sets.isEmpty ? nil : watch
        lastOutcome = next
        removedSetNames = Self.remembering(removed: went.map(\.name), in: removedSetNames)
        keepSnapshots(of: went, from: watch.snapshots)
        services.recordRemoval(went, watch.reading, nil)
    }

    /// What the row says once `sets` watched sets went late: Removed when they
    /// were all that stayed, otherwise the same outcome with the counts moved.
    /// Nil when another action has replaced the removal's outcome.
    nonisolated static func outcomeAfterLateRemoval(_ outcome: AppleIntelligenceOutcome?, sets: Int) -> AppleIntelligenceOutcome? {
        switch outcome {
        case .someLeft(let removed, let left, let reason, let details):
            guard left > sets else { return .removed(sets: removed + sets, freedShownBytes: nil, freedRawBytes: nil) }
            return .someLeft(removed: removed + sets, left: left - sets, reason: reason, details: details)
        case .stopped(let removed, let left):
            guard left > sets else { return .removed(sets: removed + sets, freedShownBytes: nil, freedRawBytes: nil) }
            return .stopped(removed: removed + sets, left: left - sets)
        case .removed, .profileNotInstalled, .profileNotUpdated, .profileUpdated, .notReady, .downloadRequested,
             .downloadNotStarted, .profileStillInstalled, .downloadRequestFailed, nil:
            return nil
        }
    }

    /// After Download Again, the row says "downloading" and re-reads every 20
    /// seconds until the sets stop changing. See `downloadWatch`.
    private func noteArrivals(_ fresh: AppleIntelligenceReading) {
        if previousSets != fresh.sets {
            lastArrivalChange = Date()
        }
        previousSets = fresh.sets
        guard let request = downloadRequest else { return }
        let next = Self.arrivalOutcome(
            current: lastOutcome,
            request: request,
            now: fresh.sets,
            lastArrivalChange: lastArrivalChange,
            at: Date()
        )
        lastOutcome = next.outcome
        if next.requestDone { downloadRequest = nil }
    }

    /// What the row says after a reading while a request is pending, and
    /// whether the request is over and can be forgotten.
    ///
    /// No outcome means Purge relaunched since the request, so it picks up
    /// where it was: still watching, or "nothing has arrived yet" with Download
    /// Again there to retry. A request with nothing arrived for a week is
    /// dropped, so a Mac that never downloads doesn't keep the row for good.
    nonisolated static func arrivalOutcome(
        current: AppleIntelligenceOutcome?,
        request: DownloadRequest,
        now sets: [AppleIntelligenceSetReading],
        lastArrivalChange: Date,
        at now: Date
    ) -> (outcome: AppleIntelligenceOutcome?, requestDone: Bool) {
        let arrived = hasArrivals(since: request.sets, now: sets)
        let pending = pendingOutcome(requestedAt: request.requestedAt, now: now)
        switch current ?? pending {
        case .downloadRequested:
            // Not read for a week, as in menu bar mode with the Overview never
            // opened, or the clock moved well back: drop it now rather than say
            // "nothing yet" first, or say "downloading" until the clock catches up.
            if !arrived, isStale(requestedAt: request.requestedAt, now: now) {
                return (nil, true)
            }
            // Settling counts from the last change; giving up counts from the request,
            // so a change to a set that was already there doesn't push it back.
            switch downloadWatch(
                anythingArrived: arrived,
                quietFor: now.timeIntervalSince(arrived ? lastArrivalChange : request.requestedAt)
            ) {
            case .keepWatching: return (.downloadRequested, false)
            case .settled: return (nil, true)
            case .nothingArrived: return (.downloadNotStarted, false)
            }
        case .downloadNotStarted:
            // macOS got to it later: watch again until the rest settle, then the
            // row goes back to showing the size.
            if arrived { return (.downloadRequested, false) }
            if pending == nil { return (nil, true) }
            return (.downloadNotStarted, false)
        case .none:
            // Too old to pick up again.
            return (nil, true)
        case .removed, .someLeft, .stopped, .profileNotInstalled, .profileNotUpdated, .profileUpdated, .notReady,
             .profileStillInstalled, .downloadRequestFailed:
            // Another action has taken over from the request.
            return (current, true)
        }
    }

    /// What a request of this age says on its own: still watching for the first
    /// fifteen minutes, then "nothing has arrived yet" until it expires. Nil once
    /// it is stale.
    nonisolated static func pendingOutcome(requestedAt: Date, now: Date) -> AppleIntelligenceOutcome? {
        guard !isStale(requestedAt: requestedAt, now: now) else { return nil }
        return now.timeIntervalSince(requestedAt) < downloadStartWait ? .downloadRequested : .downloadNotStarted
    }

    /// A week old, or dated well in the future because the clock moved back.
    /// A few minutes ahead is a clock adjustment, and the request stands.
    nonisolated static func isStale(requestedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(requestedAt)
        return age >= downloadRequestExpiry || age < -clockStepAllowance
    }

    nonisolated static let clockStepAllowance: TimeInterval = 5 * 60

    /// A week covers a Mac that waits for power, Wi-Fi or a quiet moment before
    /// macOS downloads. Past that, turning Apple Intelligence on in System
    /// Settings asks for the models the usual way.
    nonisolated static let downloadRequestExpiry: TimeInterval = 7 * 24 * 60 * 60

    /// How often the row re-reads while it waits for models: every 20 seconds
    /// while they arrive, and once a minute after Purge has said nothing came,
    /// so a late download still shows without leaving the Overview.
    var arrivalPollInterval: TimeInterval? {
        if isDownloading { return 20 }
        if case .downloadNotStarted = lastOutcome { return 60 }
        // Sets a removal left, which macOS may still be deleting.
        if leftWatch != nil, Self.outcomeAfterLateRemoval(lastOutcome, sets: 0) != nil { return 30 }
        return nil
    }

    /// Whether any set gained records or bytes, or appeared, since `before`.
    nonisolated static func hasArrivals(
        since before: [DownloadRequest.SetAtRequest],
        now: [AppleIntelligenceSetReading]
    ) -> Bool {
        now.contains { item in
            guard let old = before.first(where: { $0.name == item.set.name }) else { return item.isPresent }
            return item.recordsOnDisk > old.recordsOnDisk
                || (item.latestBytes ?? 0) > (old.latestBytes ?? 0)
                || (item.isPresent && !old.isPresent)
        }
    }

    enum DownloadWatch: Equatable {
        case keepWatching
        /// Models arrived and nothing changed for a while: done.
        case settled
        /// Nothing at all arrived: stop saying "downloading".
        case nothingArrived
    }

    /// A set can take minutes to start after the one before it, so arrivals
    /// count as over only after five quiet minutes. With nothing arrived, the
    /// watch gives up after fifteen, for a Mac that is offline or that macOS
    /// decided not to download to.
    nonisolated static let downloadSettleTime: TimeInterval = 5 * 60
    nonisolated static let downloadStartWait: TimeInterval = 15 * 60

    nonisolated static func downloadWatch(anythingArrived: Bool, quietFor: TimeInterval) -> DownloadWatch {
        if anythingArrived {
            return quietFor >= downloadSettleTime ? .settled : .keepWatching
        }
        return quietFor >= downloadStartWait ? .nothingArrived : .keepWatching
    }

    func refreshAccounts() async {
        otherAccounts = await AppleIntelligenceAccounts.others()
    }

    func cancelWaiting() {
        waitCancelled = true
        SettingsGuidePanel.shared.hide(.installProfile, owner: self)
        SettingsGuidePanel.shared.hide(.removeProfile, owner: self)
    }

    /// Stops a removal before its next request to the service.
    func stop() {
        guard canStop else { return }
        isStopping = true
    }

    // MARK: Remove

    /// Blocks the downloads, releases the confirmed sets, and records what the
    /// volume gave back. Stops at the first step the Mac does not pass.
    ///
    /// `planned` is what the confirmation showed. A set that has gone since
    /// has nothing to release, and one that appeared since was never confirmed,
    /// so neither is touched (#179).
    func remove(sets planned: [AppleIntelligenceModelSet]) async {
        guard !isBusy, Self.isSupported else { return }
        // Busy before the first await, so a second click can't start another run.
        phase = .checking
        isStopping = false
        lastOutcome = nil
        replacedOutdatedProfile = false
        unfinishedReplacement = nil
        leftWatch = nil
        downloadRequest = nil
        let before = await readLatest()
        let targets = Self.targets(planned: planned, present: before.present.map(\.set))
        guard !targets.isEmpty else {
            phase = .idle
            return
        }

        // Every set has to map to the catalog's asset type on this macOS, or a
        // renamed set would be sent to the service under a stale name.
        for set in targets {
            // Nothing has been changed yet, so a stop here leaves no trace.
            guard !isStopping else {
                phase = .idle
                isStopping = false
                return
            }
            let mapping = await services.runWorker("asset-type", ["assetSet": set.name], 30)
            guard mapping.ok, mapping.result["assetType"] as? String == set.assetType else {
                phase = .idle
                isStopping = false
                // The reason can be the worker's own English diagnostics, so it
                // follows a translated sentence rather than stand alone (#187).
                if mapping.ok {
                    lastOutcome = .notReady(
                        String(localized: "This version of macOS names \(set.title) differently, so Purge left them alone."),
                        details: nil)
                } else {
                    lastOutcome = .notReady(
                        String(localized: "Purge couldn't look up \(set.title), so it left them alone: \(mapping.problem)"),
                        details: AppleIntelligenceWorker.details([mapping.detailLine(op: "asset-type", subject: set.name)]))
                }
                return
            }
        }
        // What each set holds and which of Apple's subscriptions feed it, read
        // before anything changes, for Download Again (#387). Kept only for
        // the sets that go. Read before the last Stop check, so a click
        // during it still stops before the profile.
        let snapshots = await snapshots(of: targets, in: before)
        guard !isStopping else {
            phase = .idle
            isStopping = false
            return
        }

        // 1. The block first, so nothing comes back between release and the reading.
        // The profile replaces any earlier one of Purge's, so it carries every
        // block already installed as well as today's sets.
        // Read again here, not from the reading before the awaits above: a
        // profile installed meanwhile may block more types, and the new one
        // replaces it whole. A read that fails proves nothing, and a profile
        // built from it could leave out a type that is blocked now, so the
        // removal stops there.
        let freshBlocks = services.blocks()
        guard freshBlocks.isReadable else {
            phase = .idle
            lastOutcome = .notReady(
                String(localized: "Purge couldn't read which downloads are blocked, so nothing was removed"), details: nil)
            return
        }
        blocks = freshBlocks
        let blockTypes = AppleIntelligenceDownloadBlock.typesToBlock(
            installed: installedBlocks, adding: targets.map(\.assetType))
        if !Self.profileIsCurrent(blocking: blockTypes, in: blocks) {
            let replacesOutdated = isProfileOutdated
            switch await installProfile(blocking: blockTypes) {
            case .installed:
                replacedOutdatedProfile = replacesOutdated
            case .writeFailed(let message):
                phase = .idle
                lastOutcome = .notReady(String(localized: "Purge couldn't write the profile: \(message)"), details: nil)
                return
            case .notInstalled:
                phase = .idle
                // A cancel is the user changing their mind: the row goes back to
                // how it was, with nothing to report.
                lastOutcome = waitCancelled ? nil : .profileNotInstalled
                if replacesOutdated { unfinishedReplacement = blockTypes }
                return
            }
        }

        // 2. Release, one set per request so one the service rejects does not stop the rest.
        phase = .releasing
        let releaseStarted = Date()
        let shownBefore = VolumeCapacityReader.read()?.availableBytes
        let rawBefore = VolumeRawCapacityReader.readAvailableBytes()
        var replies: [String: Release] = [:]
        var stopped = false
        for set in targets {
            if isStopping {
                stopped = true
                break
            }
            replies[set.name] = await release(set)
        }

        // A Stop clicked during the last set's request has no next pass to
        // catch it, so it is carried here before the flag clears.
        if isStopping { stopped = true }

        // 3. Wait for the sets macOS took to go. It answers before it has
        // deleted them, and judging at once reported sets as staying that
        // went seconds later.
        phase = .measuring
        isStopping = false
        var after = await waitForRemoval(of: targets.filter { replies[$0.name]?.isWorthWatching == true })
        // A lock reply can clear when asked again (RemoveMacAI's issue 56), so
        // a set that answered one and is still there gets one more request.
        let stillLocked = targets.filter { set in
            replies[set.name]?.isLockReply == true && after.present.contains { $0.set == set }
        }
        if !stillLocked.isEmpty, !stopped {
            phase = .releasing
            for set in stillLocked {
                // Stop holds here too: the row offers it while releasing.
                if isStopping {
                    stopped = true
                    break
                }
                let again = await release(set)
                let earlier = replies[set.name]?.failedLines ?? []
                replies[set.name] = Release(outcome: again.outcome, failedLines: earlier + again.failedLines)
            }
            if isStopping { stopped = true }
            phase = .measuring
            isStopping = false
            after = await waitForRemoval(of: stillLocked)
        }

        // 4. What the volume gave back once it settled.
        let freedShown = await VolumeCapacityReader.settledGain(since: shownBefore, attempts: 15) {
            VolumeCapacityReader.read()?.availableBytes
        }
        let rawAfter = VolumeRawCapacityReader.readAvailableBytes()
        let freedRaw: Int64? = {
            guard let rawBefore, let rawAfter else { return nil }
            let gained = rawAfter - rawBefore
            return gained >= VolumeCapacityReader.noiseFloorBytes ? gained : nil
        }()
        var gone: [AppleIntelligenceModelSet] = []
        var stayed: [AppleIntelligenceModelSet] = []
        var stayedDetails: [String] = []
        var reasons: [String] = []
        for set in targets {
            let stillThere = after.sets.first { $0.set.name == set.name }?.isPresent ?? true
            guard stillThere else {
                gone.append(set)
                continue
            }
            stayed.append(set)
            guard let reply = replies[set.name] else { continue }
            stayedDetails += reply.failedLines
            if let reason = reply.reason { reasons.append(reason) }
        }
        let removed = gone.count
        // Only sets macOS took, or answered with a lock, may still go.
        let watched = stayed.filter { replies[$0.name]?.isWorthWatching == true }
        if stayed.isEmpty {
            lastOutcome = .removed(sets: removed, freedShownBytes: freedShown, freedRawBytes: freedRaw)
        } else if stopped, stayedDetails.isEmpty {
            lastOutcome = .stopped(removed: removed, left: stayed.count)
            if !watched.isEmpty {
                leftWatch = LeftWatch(sets: watched, reading: before, since: Date(), snapshots: snapshots)
            }
        } else {
            // The service's own words over Purge's generic one.
            let generic = String(localized: "macOS says these are still in use")
            let reason = reasons.first { $0 != generic } ?? reasons.first
                ?? String(localized: "macOS hasn't finished removing them")
            // if/else rather than a ternary: Xcode 26.6 on CI crashed on
            // closures inside one before.
            var serviceLog: [String] = []
            if !stayedDetails.isEmpty {
                serviceLog = await services.serviceLog(releaseStarted)
            }
            lastOutcome = .someLeft(
                removed: removed, left: stayed.count, reason: reason,
                details: AppleIntelligenceWorker.details(stayedDetails, serviceLog: serviceLog))
            if !watched.isEmpty {
                leftWatch = LeftWatch(sets: watched, reading: before, since: Date(), snapshots: snapshots)
            }
        }
        phase = .idle
        if removed > 0 {
            removedSetNames = Self.remembering(removed: gone.map(\.name), in: removedSetNames)
            keepSnapshots(of: gone, from: snapshots)
            services.recordRemoval(gone, before, freedShown)
        }
    }

    /// One set's release: the last answer, and every failed answer in full.
    private struct Release {
        let outcome: AppleIntelligenceWorker.Outcome
        let failedLines: [String]

        /// macOS can answer "current locks" and still remove the set (pared,
        /// RemoveMacAI's issue 15, and the spike all saw it). The whole answer
        /// is searched, because the short reason leaves out the part after the
        /// description.
        var isLockReply: Bool { !outcome.ok && (outcome.error ?? "").contains("current locks") }

        /// Accepted, or a lock reply: the set may be on its way out.
        var isWorthWatching: Bool { outcome.ok || isLockReply }

        /// What the row says when the set stayed, or nil when the service
        /// accepted the release and simply hasn't finished.
        var reason: String? {
            if outcome.ok { return nil }
            if isLockReply { return String(localized: "macOS says these are still in use") }
            return outcome.problem
        }
    }

    /// How many times one request goes out while the connection drops.
    nonisolated static let connectionAttempts = 3

    /// Sends one release, again after a pause when the connection to the
    /// service drops. The service starts on demand and can go away while a
    /// request is on its way; the pause gives launchd time to start it again.
    /// Every request still names exactly one set.
    private func release(_ set: AppleIntelligenceModelSet) async -> Release {
        let sent = await send("reset", ["assetSets": [set.name]], timeout: 120, subject: set.name)
        return Release(outcome: sent.outcome, failedLines: sent.failedLines)
    }

    private func send(_ op: String, _ input: [String: Any], timeout: TimeInterval, subject: String)
        async -> (outcome: AppleIntelligenceWorker.Outcome, failedLines: [String]) {
        var failedLines: [String] = []
        var attempt = 1
        while true {
            let outcome = await services.runWorker(op, input, timeout)
            if outcome.ok { return (outcome, failedLines) }
            failedLines.append(outcome.detailLine(op: op, subject: attempt == 1 ? subject : "\(subject) (try \(attempt))"))
            // A stop means no more requests, and any other answer is the
            // service's own, which asking again won't change.
            guard outcome.isConnectionDrop, attempt < Self.connectionAttempts, !isStopping else {
                return (outcome, failedLines)
            }
            await services.pause(.seconds(3 * attempt))
            // Stop can be clicked during the pause.
            guard !isStopping else { return (outcome, failedLines) }
            attempt += 1
        }
    }

    /// How many readings, two seconds apart, Purge takes while it waits for
    /// released sets to go: about a minute. The spike's removal of 57 GB of
    /// records was done within that.
    nonisolated static let removalWatchReadings = 30

    /// Reads until none of `sets` is on the Mac or the readings run out, and
    /// returns the last reading.
    private func waitForRemoval(of sets: [AppleIntelligenceModelSet]) async -> AppleIntelligenceReading {
        var latest = await readLatest()
        var readings = 1
        while readings < Self.removalWatchReadings,
              sets.contains(where: { set in latest.present.contains { $0.set == set } }) {
            await services.pause(.seconds(2))
            latest = await readLatest()
            readings += 1
        }
        return latest
    }

    /// The confirmed sets that are still on the Mac, in the confirmed order.
    nonisolated static func targets(
        planned: [AppleIntelligenceModelSet],
        present: [AppleIntelligenceModelSet]
    ) -> [AppleIntelligenceModelSet] {
        planned.filter { present.contains($0) }
    }

    // MARK: Download again

    /// Lifts the block, then asks the asset service for the sets Purge removed,
    /// in the Mac's Siri language. macOS downloads them in the background; the
    /// row shows them arriving.
    func downloadAgain() async {
        guard !isBusy, Self.isSupported else { return }
        // Busy before the first await, so a second click can't start another run.
        phase = .measuring
        // A Stop left over from a removal must not cut this request's retries.
        isStopping = false
        lastOutcome = nil
        replacedOutdatedProfile = false
        unfinishedReplacement = nil
        leftWatch = nil
        downloadRequest = nil
        let setsAtRequest = await readLatest().sets
        // Read before the profile goes: a blocked set that is not on the Mac is
        // one Purge removed, whether or not a record of it survived.
        let sets = Self.setsToRequest(removed: removedSetNames, blockedTypes: installedBlocks, sets: setsAtRequest)
        if isProfileInstalled {
            // Cleared before the Cancel button shows, not in the wait (#179).
            waitCancelled = false
            phase = .waitingForProfileRemoval
            openProfilesPane()
            SettingsGuidePanel.shared.show(.removeProfile, owner: self) { [weak self] in self?.cancelWaiting() }
            let readBlocks = services.blocks
            let removed = await waitUntil { readBlocks().installed.isEmpty }
            if removed {
                SettingsGuidePanel.shared.finish(.removeProfile, owner: self)
            } else {
                SettingsGuidePanel.shared.hide(.removeProfile, owner: self)
            }
            blocks = services.blocks()
            guard removed else {
                phase = .idle
                lastOutcome = waitCancelled ? nil : .profileStillInstalled
                return
            }
        }
        guard !sets.isEmpty else {
            // Every set is on the Mac already, so the block was all there was
            // to lift. The row goes back to showing the size.
            phase = .idle
            _ = await readLatest()
            return
        }
        phase = .requestingDownload
        // Every name of ours, not only today's: a reset can leave an older
        // request of ours behind, and the service skips an identical
        // subscription, so ours are cleared first. One that was never there
        // answers with an error, which is fine.
        _ = await services.runWorker("unsubscribe", [
            "subscriber": AppleIntelligenceCatalog.subscriber,
            "names": AppleIntelligenceCatalog.sets.map(\.recovery.name),
        ], 60)
        let requests = await recoveryRequests(for: sets)
        let subscriptions = requests.map(\.workerInput)
        let requestStarted = Date()
        let subscribe = await send("subscribe", [
            "subscriber": AppleIntelligenceCatalog.subscriber, "subscriptions": subscriptions,
        ], timeout: 60, subject: sets.map(\.recovery.name).joined(separator: ", "))
        if subscribe.outcome.ok {
            downloadRequest = DownloadRequest(requestedAt: Date(), sets: setsAtRequest)
            lastOutcome = .downloadRequested
        } else {
            let serviceLog = await services.serviceLog(requestStarted)
            lastOutcome = .downloadRequestFailed(
                subscribe.outcome.problem,
                details: AppleIntelligenceWorker.details(
                    subscribe.failedLines + Self.sourceLines(requests), serviceLog: serviceLog))
        }
        phase = .idle
        lastArrivalChange = Date()
        _ = await readLatest()
    }

    /// The sets Download Again asks for: those Purge removed, by its record or
    /// by the block the profile still holds on them, that are not on the Mac.
    /// With no record and no block, as after an update from a Purge that kept
    /// neither, every absent set, which is what it asked for before (#179).
    nonisolated static func setsToRequest(
        removed: [String],
        blockedTypes: [String],
        sets: [AppleIntelligenceSetReading]
    ) -> [AppleIntelligenceModelSet] {
        let absent = sets.filter { !$0.isPresent }.map(\.set)
        if removed.isEmpty, blockedTypes.isEmpty { return absent }
        return absent.filter { removed.contains($0.name) || blockedTypes.contains($0.assetType) }
    }

    // MARK: Recovery

    /// The snapshot of each target, from the reading taken before the removal.
    private func snapshots(
        of targets: [AppleIntelligenceModelSet],
        in reading: AppleIntelligenceReading
    ) async -> [String: AppleIntelligenceSetSnapshot] {
        guard let build = services.osBuild() else { return [:] }
        let setup = await readSetup()
        var snapshots: [String: AppleIntelligenceSetSnapshot] = [:]
        for set in targets {
            guard let item = reading.sets.first(where: { $0.set == set }) else { continue }
            snapshots[set.name] = AppleIntelligenceRecoveryPlanner.snapshot(
                of: item, subscriptions: setup.subscriptions, table: setup.table, osBuild: build, at: Date())
        }
        return snapshots
    }

    /// The Mac's alias table and Apple's subscriptions, read off the main thread.
    private func readSetup() async -> (table: AppleIntelligenceAliasTable?, subscriptions: [AppleIntelligenceSavedSubscription]) {
        let readTable = services.aliasTable
        let readSubscriptions = services.subscriptions
        return await Task.detached(priority: .utility) { (readTable(), readSubscriptions()) }.value
    }

    /// Keeps the snapshots of the sets that went. Called after
    /// `removedSetNames` has them, which is what keeps a snapshot.
    private func keepSnapshots(of sets: [AppleIntelligenceModelSet], from snapshots: [String: AppleIntelligenceSetSnapshot]) {
        var next = recoverySnapshots
        for set in sets where removedSetNames.contains(set.name) {
            if let snapshot = snapshots[set.name] { next[set.name] = snapshot }
        }
        if next != recoverySnapshots { recoverySnapshots = next }
    }

    /// The subscription Download Again sends for each set, from what the set
    /// held before Purge removed it and from the Mac's own setup.
    func recoveryRequests(for sets: [AppleIntelligenceModelSet]) async -> [AppleIntelligenceRecoveryPlanner.Request] {
        let setup = await readSetup()
        let build = services.osBuild()
        let languageValues = AppleIntelligenceAliasLanguage.values(siriLanguage: services.siriLanguage())
        return sets.map { set in
            AppleIntelligenceRecoveryPlanner.plan(
                for: set, snapshot: recoverySnapshots[set.name], live: setup.subscriptions,
                table: setup.table, osBuild: build, languageValues: languageValues)
        }
    }

    /// Where each request came from, for a failure's details.
    nonisolated static func sourceLines(_ requests: [AppleIntelligenceRecoveryPlanner.Request]) -> [String] {
        requests.map { request in
            "\(request.name) from " + request.sources.map(\.detail).joined(separator: ", ")
        }
    }

    nonisolated static let recoverySnapshotsKey = "appleIntelligence.recoverySnapshot"

    nonisolated static func loadRecoverySnapshots(from defaults: UserDefaults) -> [String: AppleIntelligenceSetSnapshot] {
        guard let data = defaults.data(forKey: recoverySnapshotsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: AppleIntelligenceSetSnapshot].self, from: data)) ?? [:]
    }

    nonisolated static func saveRecoverySnapshots(_ snapshots: [String: AppleIntelligenceSetSnapshot], to defaults: UserDefaults) {
        if !snapshots.isEmpty, let data = try? JSONEncoder().encode(snapshots) {
            defaults.set(data, forKey: recoverySnapshotsKey)
        } else {
            defaults.removeObject(forKey: recoverySnapshotsKey)
        }
    }

    /// Whether Download Again would be accepted for `sets` after they are
    /// removed, for a note on the confirmation (#387). It builds the request
    /// from what the sets hold now and has the worker check it with
    /// `isValid:error:`, which sends nothing and writes no row. Remove is
    /// never blocked on it: people who remove the models don't want them, and
    /// removing the profile lets macOS download them by itself.
    func downloadAgainLooksAvailable(for sets: [AppleIntelligenceModelSet]) async -> Bool {
        guard Self.isSupported, !sets.isEmpty, let reading else { return true }
        let snapshots = await snapshots(of: sets, in: reading)
        let setup = await readSetup()
        let build = services.osBuild()
        let languageValues = AppleIntelligenceAliasLanguage.values(siriLanguage: services.siriLanguage())
        let requests = sets.map { set in
            AppleIntelligenceRecoveryPlanner.plan(
                for: set, snapshot: snapshots[set.name], live: setup.subscriptions,
                table: setup.table, osBuild: build, languageValues: languageValues)
        }
        let check = await services.runWorker("validate", ["subscriptions": requests.map(\.workerInput)], 60)
        return check.ok && Self.leftOutModels(check.result).isEmpty
            && Self.refusedPlannedValues(check.result, requests: requests, table: setup.table).isEmpty
    }

    /// Aliases where macOS refused the value the planner counted on and the
    /// worker fell back to a later one, as "<subscription> <alias>". The
    /// planner counts the first candidate's models as asked for, but the
    /// worker sends the first value `isValid:error:` accepts, which only it
    /// can run. A first candidate the alias plists name is one macOS should
    /// accept (every one did on 27.0), so a fallback there means the plists
    /// and the service disagree, and some models may not be asked for. A
    /// first candidate the plists don't name, as in pared's copy, proves
    /// nothing and is not counted.
    nonisolated static func refusedPlannedValues(
        _ result: [String: Any],
        requests: [AppleIntelligenceRecoveryPlanner.Request],
        table: AppleIntelligenceAliasTable?
    ) -> [String] {
        guard let table else { return [] }
        let sent = result["usageAliases"] as? [String: [String: String]] ?? [:]
        var refused: [String] = []
        for request in requests {
            for (alias, candidates) in request.usageAliasCandidates {
                guard let first = candidates.first, table.knows(alias: alias, value: first) else { continue }
                // An alias macOS took no value for is left out, as after
                // 27.2 dropped GenerativePlayground (#385), and is not this.
                if let chosen = sent[request.name]?[alias], chosen != first {
                    refused.append("\(request.name) \(alias)")
                }
            }
        }
        return refused.sorted()
    }

    /// The model names `validate` or `subscribe` left out because macOS
    /// doesn't know them, from the worker's reply. Each is "<set> <model>".
    /// A left-out alias is not counted: another alias or model in the same
    /// subscription still asks for the set, as after 27.2 dropped
    /// GenerativePlayground (#385). A left-out model is one that comes back
    /// only when macOS downloads it by itself.
    nonisolated static func leftOutModels(_ result: [String: Any]) -> [String] {
        let leftOut = result["leftOut"] as? [String: [String]] ?? [:]
        return leftOut.values.flatMap { $0 }.filter { $0.contains(" ") }.sorted()
    }

    // MARK: Report

    /// The fingerprint of this Mac's setup, for the row's Save Report button
    /// (#387). Reads only: the worker's `fingerprint` sends nothing.
    func makeReport() async -> AppleIntelligenceFingerprint {
        let setup = await readSetup()
        let current = await readLatest()
        let readKeys = services.recordKeys
        let recordKeys = await Task.detached(priority: .utility) { readKeys() }.value
        let names = AppleIntelligenceCatalog.sets.map(\.name)
        let worker = await services.runWorker("fingerprint", [
            "assetSets": names,
            "aliases": AppleIntelligenceFingerprint.aliasesToCheck(setup.table),
        ], 120)
        let table = setup.table?.restricted(to: names)
        let feeding = setup.subscriptions.filter { subscription in
            names.contains { set in
                !subscription.models(for: set, table: table ?? AppleIntelligenceAliasTable()).isEmpty
                    || subscription.assetSetUsages[set] != nil
            }
        }
        var onDisk: [String: [String]] = [:]
        for item in current.sets where !item.specifiers.isEmpty { onDisk[item.set.name] = item.specifiers }
        return AppleIntelligenceFingerprint(
            format: AppleIntelligenceFingerprint.currentFormat,
            macOS: AppleIntelligenceFingerprint.versionString(services.osVersion()),
            build: services.osBuild() ?? "unknown",
            purgeVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            aliases: AppleIntelligenceFingerprint.Aliases(table ?? AppleIntelligenceAliasTable(), sets: names),
            aliasTableRead: setup.table != nil,
            subscriptions: feeding,
            modelsOnDisk: onDisk,
            assetNames: table?.assetNames,
            recordKeys: recordKeys,
            worker: AppleIntelligenceFingerprint.worker(from: worker))
    }

    // MARK: Removed sets

    nonisolated static let removedSetsKey = "appleIntelligence.removedSets"

    nonisolated static func loadRemovedSetNames(from defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: removedSetsKey) ?? []
    }

    nonisolated static func saveRemovedSetNames(_ names: [String], to defaults: UserDefaults) {
        if names.isEmpty {
            defaults.removeObject(forKey: removedSetsKey)
        } else {
            defaults.set(names, forKey: removedSetsKey)
        }
    }

    /// The record with today's removals added, each name once, in catalog order.
    nonisolated static func remembering(removed: [String], in record: [String]) -> [String] {
        let names = Set(record).union(removed)
        return AppleIntelligenceCatalog.sets.map(\.name).filter { names.contains($0) }
    }

    /// The record without the sets that are on the Mac: downloaded again, by
    /// Purge or by System Settings, so no longer Purge's to bring back.
    nonisolated static func forgetting(present: [String], from record: [String]) -> [String] {
        record.filter { !present.contains($0) }
    }

    // MARK: Pending request

    /// A Download Again request as it is kept between launches.
    nonisolated struct DownloadRequest: Codable, Equatable, Sendable {
        /// One set when Download Again was asked for. After a partial removal
        /// some are already on the Mac, so arrivals are judged against these,
        /// not against whether anything is present.
        nonisolated struct SetAtRequest: Codable, Equatable, Sendable {
            let name: String
            let recordsOnDisk: Int
            let latestBytes: Int64?
            let isPresent: Bool

            init(_ reading: AppleIntelligenceSetReading) {
                name = reading.set.name
                recordsOnDisk = reading.recordsOnDisk
                latestBytes = reading.latestBytes
                isPresent = reading.isPresent
            }
        }

        /// When macOS accepted the request.
        let requestedAt: Date
        let sets: [SetAtRequest]

        init(requestedAt: Date, sets: [AppleIntelligenceSetReading]) {
            self.requestedAt = requestedAt
            self.sets = sets.map(SetAtRequest.init)
        }
    }

    nonisolated static let downloadRequestKey = "appleIntelligence.downloadRequest"

    nonisolated static func loadDownloadRequest(from defaults: UserDefaults) -> DownloadRequest? {
        guard let data = defaults.data(forKey: downloadRequestKey) else { return nil }
        return try? JSONDecoder().decode(DownloadRequest.self, from: data)
    }

    nonisolated static func saveDownloadRequest(_ request: DownloadRequest?, to defaults: UserDefaults) {
        if let request, let data = try? JSONEncoder().encode(request) {
            defaults.set(data, forKey: downloadRequestKey)
        } else {
            defaults.removeObject(forKey: downloadRequestKey)
        }
    }

    // MARK: Profile

    enum ProfileInstall: Equatable {
        case installed
        case writeFailed(String)
        /// Not installed before the wait ran out, or the user cancelled.
        case notInstalled
    }

    /// Writes Purge's profile for `blockTypes`, opens it in System Settings,
    /// and waits until it is in force with today's address. It replaces any
    /// earlier profile of Purge's, because it keeps one identifier.
    private func installProfile(blocking blockTypes: [String]) async -> ProfileInstall {
        let profileURL: URL
        do {
            profileURL = try services.offerProfile(blockTypes)
        } catch {
            return .writeFailed(error.localizedDescription)
        }
        // The Cancel button shows with the phase, so the flag is cleared
        // before it, not in the wait: a click during the pause was lost (#179).
        waitCancelled = false
        phase = .waitingForProfileInstall
        if services.opensSettings {
            try? await Task.sleep(for: .seconds(1))
            openProfilesPane()
            SettingsGuidePanel.shared.show(.installProfile, owner: self) { [weak self] in self?.cancelWaiting() }
        }
        let readBlocks = services.blocks
        let installed = await waitUntil {
            Self.profileIsCurrent(blocking: blockTypes, in: readBlocks())
        }
        if services.opensSettings {
            if installed {
                SettingsGuidePanel.shared.finish(.installProfile, owner: self)
            } else {
                SettingsGuidePanel.shared.hide(.installProfile, owner: self)
            }
        }
        // System Settings keeps its own copy once opened; the file would only
        // linger. Only Purge's own regular file goes, nothing that replaced it.
        AppleIntelligenceDownloadBlock.removeProfile(at: profileURL)
        blocks = services.blocks()
        return installed ? .installed : .notInstalled
    }

    /// Replaces an earlier version's profile with one that blocks the same
    /// types at today's address, so blocked downloads fail at once instead of
    /// holding up a macOS update (#570). Nothing is released or downloaded.
    func updateProfile() async {
        guard !isBusy, Self.isSupported else { return }
        // Read now, not from the last refresh: a profile installed since then
        // may block more types, and the new one replaces it whole, so a type
        // left out would come unblocked.
        blocks = services.blocks()
        guard isProfileOutdated else { return }
        lastOutcome = nil
        replacedOutdatedProfile = false
        unfinishedReplacement = nil
        let requested = installedBlocks
        switch await installProfile(blocking: requested) {
        case .installed:
            phase = .idle
            lastOutcome = .profileUpdated
        case .writeFailed(let message):
            phase = .idle
            lastOutcome = .notReady(String(localized: "Purge couldn't write the profile: \(message)"), details: nil)
        case .notInstalled:
            phase = .idle
            lastOutcome = waitCancelled ? nil : .profileNotUpdated
            unfinishedReplacement = requested
        }
    }

    /// Follows a replacement Purge stopped waiting for. Once one read shows
    /// every type it asked for at today's address, the failure goes and the
    /// row says how long a stuck update takes, as a finished one does. A
    /// profile that blocks only some of them doesn't count. With no profile
    /// left, the user removed it: "wasn't updated" no longer applies.
    private func noteLateReplacement(_ latest: AppleIntelligenceBlocks) {
        // A read that failed says nothing, so the next one decides.
        guard let types = unfinishedReplacement, !types.isEmpty, latest.isReadable else { return }
        if Self.profileIsCurrent(blocking: types, in: latest) {
            unfinishedReplacement = nil
            replacedOutdatedProfile = true
            if lastOutcome == .profileNotUpdated || lastOutcome == .profileNotInstalled { lastOutcome = nil }
        } else if latest.installed.isEmpty {
            unfinishedReplacement = nil
            if lastOutcome == .profileNotUpdated { lastOutcome = nil }
        }
    }

    // MARK: Helpers

    private func openProfilesPane() {
        for string in AppleIntelligenceDownloadBlock.profilesPaneURLs {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    /// Polls (once a second outside tests) until `condition` holds, the user cancels, or the
    /// settings wait runs out. It does not clear `waitCancelled` itself: the
    /// caller does that before it shows the Cancel button, so a click between
    /// the button and this wait is kept (#179).
    func waitUntil(_ condition: @escaping @Sendable () -> Bool, limit: TimeInterval? = nil) async -> Bool {
        let deadline = Date().addingTimeInterval(limit ?? services.settingsWait)
        while Date() < deadline, !waitCancelled {
            if condition() { return true }
            try? await Task.sleep(for: services.settingsPoll)
        }
        return false
    }
}

import AppKit
import Combine
import Foundation

/// Throttled, ANSI-stripped streaming log buffer for Homebrew, mise, and mas commands.
@MainActor
final class AppUpdateLogStore: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var hasLogs = false

    private var pendingBuffer = ""
    private var flushWorkItem: DispatchWorkItem?

    func append(_ chunk: String) {
        let cleaned = AppUpdateCLIBridge.stripANSI(chunk)
        guard !cleaned.isEmpty else { return }
        pendingBuffer.append(cleaned)
        if !hasLogs { hasLogs = true }
        if pendingBuffer.count > 48_000 {
            pendingBuffer = String(pendingBuffer.suffix(32_000))
        }
        guard flushWorkItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in self?.flushNow() }
        flushWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    func flushNow() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        guard !pendingBuffer.isEmpty else { return }
        text.append(pendingBuffer)
        pendingBuffer.removeAll(keepingCapacity: false)
        if text.count > 96_000 {
            text = String(text.suffix(64_000))
        }
        hasLogs = !text.isEmpty
    }

    func copy() {
        flushNow()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func clear() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        pendingBuffer.removeAll(keepingCapacity: false)
        text = ""
        hasLogs = false
    }
}

private struct QueuedUpgradeJob {
    let item: UnifiedUpdateItem
    let quitIfRunning: Bool
}

/// Manages Homebrew, mise, and Mac App Store update discovery, concurrent
/// upgrades, Convert-to-Brew migration, and installed package management.
/// Kept separate from `PurgeStore` so log/progress ticks never re-render other tabs.
@MainActor
final class AppUpdateStore: ObservableObject {
    private enum DefaultsKeys {
        static let ignoredCaskVersions = "appUpdates.ignoredCaskVersions"
        static let manualCaskOverrides = "appUpdates.manualCaskOverrides"
        static let includeGreedyCasks = "appUpdates.includeGreedyCasks"
        static let miseIncludeBump = "appUpdates.miseIncludeBump"
    }

    let bridge = AppUpdateCLIBridge()
    let logStore = AppUpdateLogStore()

    @Published var section: AppUpdateSection = .updates
    @Published var notice: String?
    @Published var noticeIsError = false
    @Published var showLogDrawer = false

    // Toolchains
    @Published var brewAvailability: ToolChainAvailability = .notFound
    @Published var miseAvailability: ToolChainAvailability = .notFound
    @Published var masAvailability: ToolChainAvailability = .notFound
    @Published var hasLoadedOnce = false

    // Busy states
    @Published var isRefreshing = false
    @Published var isSyncingBrewIndex = false
    @Published var isUpgrading = false
    @Published var isMigrating = false
    @Published var isRunningMaintenance = false
    @Published var upgradeCompleted = 0
    @Published var upgradeTotal = 0
    @Published var itemUpgradeStates: [String: AppUpgradeItemState] = [:]
    @Published var migrationProgressText = ""
    @Published var migrationCompleted = 0
    @Published var migrationTotal = 0

    // Data
    @Published var brewOutdated: [BrewOutdatedItem] = []
    @Published var brewInstalled: [BrewInstalledPackage] = []
    @Published var miseTools: [MiseToolItem] = []
    @Published var masOutdated: [MasOutdatedItem] = []
    @Published var localApps: [DiscoveredLocalApp] = []
    private var catalogIndex = BrewCaskIndex(entries: [])

    // Preferences
    @Published var ignoredCaskVersions: [String: String]
    @Published var manualCaskOverrides: [String: String]
    @Published var includeGreedyCasks: Bool
    @Published var miseIncludeBump: Bool

    // Filters & selection
    @Published var updatesSearchText = ""
    @Published var updatesSourceFilter: AppUpdateSourceFilter = .all
    @Published var selectedUpdateIDs: Set<String> = []

    @Published var migrateSearchText = ""
    @Published var migrateFilter: AppMigrateFilter = .convertible
    @Published var selectedMigrateAppIDs: Set<String> = []

    @Published var homebrewSearchText = ""
    @Published var homebrewFilter: BrewInstalledFilter = .all

    @Published var miseSearchText = ""
    @Published var miseOnlyOutdated = false

    // Sheets & confirmations
    @Published var manualCaskPickerApp: DiscoveredLocalApp?
    @Published var pendingMigrationConfirm: PendingMigrationConfirmation?
    @Published var pendingRunningAppUpgradeConfirm: PendingRunningAppUpgradeConfirmation?
    @Published var pendingBrewUninstallConfirm: PendingBrewUninstallConfirmation?
    @Published var pendingCleanAllOrphanedConfirm = false
    @Published var lastSummary: AppUpdateRunSummary?

    private var refreshTask: Task<Void, Never>?
    private var migrateTask: Task<Void, Never>?
    private var maintenanceTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var lastRefreshAt: CFAbsoluteTime = 0

    private var brewQueue: [QueuedUpgradeJob] = []
    private var miseQueue: [QueuedUpgradeJob] = []
    private var masQueue: [QueuedUpgradeJob] = []
    private var brewWorker: Task<Void, Never>?
    private var miseWorker: Task<Void, Never>?
    private var masWorker: Task<Void, Never>?
    private var cancelledItemIDs: Set<String> = []
    private var batchSucceededCount = 0
    private var batchFailedItems: [String] = []
    private var batchWasCancelled = false

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.ignoredCaskVersions = (defaults.dictionary(forKey: DefaultsKeys.ignoredCaskVersions) as? [String: String]) ?? [:]
        self.manualCaskOverrides = (defaults.dictionary(forKey: DefaultsKeys.manualCaskOverrides) as? [String: String]) ?? [:]
        self.includeGreedyCasks = defaults.object(forKey: DefaultsKeys.includeGreedyCasks) as? Bool ?? false
        self.miseIncludeBump = defaults.object(forKey: DefaultsKeys.miseIncludeBump) as? Bool ?? false
    }

    // MARK: - Computed Properties

    var isBusy: Bool {
        isRefreshing || isSyncingBrewIndex || isUpgrading || isMigrating || isRunningMaintenance
    }

    var unifiedUpdates: [UnifiedUpdateItem] {
        Self.buildUnifiedUpdates(
            brewOutdated: brewOutdated,
            brewInstalled: brewInstalled,
            miseTools: miseTools,
            catalogIndex: catalogIndex,
            includeBump: miseIncludeBump,
            masOutdated: masOutdated,
            ignoredCaskVersions: ignoredCaskVersions
        )
    }

    nonisolated static func buildUnifiedUpdates(
        brewOutdated: [BrewOutdatedItem],
        brewInstalled: [BrewInstalledPackage],
        miseTools: [MiseToolItem],
        catalogIndex: BrewCaskIndex,
        includeBump: Bool,
        masOutdated: [MasOutdatedItem] = [],
        ignoredCaskVersions: [String: String] = [:]
    ) -> [UnifiedUpdateItem] {
        let brewByKey = Dictionary(uniqueKeysWithValues: brewInstalled.map { ($0.id, $0) })
        var items: [UnifiedUpdateItem] = []

        for item in brewOutdated {
            let pkg = brewByKey[item.id]
            // Never offer to upgrade a cask whose desktop .app was removed.
            if pkg?.isAppMissing == true { continue }
            if item.kind == .cask, ignoredCaskVersions[item.name] == item.currentVersion { continue }

            let friendlyName: String = {
                if let pkg, !pkg.displayName.isEmpty { return pkg.displayName }
                if item.kind == .cask, let entry = catalogIndex.entry(forToken: item.name) {
                    return entry.primaryName
                }
                return item.displayName
            }()
            items.append(UnifiedUpdateItem(
                id: item.id,
                source: item.kind == .cask ? .brewCask(name: item.name) : .brewFormula(name: item.name),
                title: friendlyName,
                identifier: item.name,
                currentVersion: item.installedVersionSummary,
                latestVersion: item.currentVersion,
                detail: pkg?.desc ?? item.desc,
                badgeText: item.kind.badgeText,
                pinned: item.pinned,
                autoUpdates: pkg?.autoUpdates ?? item.autoUpdates,
                appPath: pkg?.appPaths.first ?? item.appPath,
                homepage: pkg?.homepage ?? item.homepage
            ))
        }

        var seenMise: Set<String> = []
        for tool in miseTools where tool.isOutdated {
            let targetVer = includeBump ? (tool.bumpVersion ?? tool.latestVersion) : tool.latestVersion
            guard let targetVer, !targetVer.isEmpty, targetVer != tool.version else { continue }
            let key = "mise:\(tool.name)"
            guard seenMise.insert(key).inserted else { continue }
            items.append(UnifiedUpdateItem(
                id: key,
                source: .mise(name: tool.name, useBump: includeBump && tool.bumpVersion != nil),
                title: tool.name,
                identifier: tool.requestedVersion.map { "mise · \($0)" } ?? "mise",
                currentVersion: tool.version,
                latestVersion: targetVer,
                detail: tool.sourceDisplay,
                badgeText: "mise",
                pinned: false,
                autoUpdates: false,
                appPath: nil,
                homepage: nil
            ))
        }

        for app in masOutdated {
            items.append(UnifiedUpdateItem(
                id: app.id,
                source: .mas(appID: app.appID, name: app.name),
                title: app.name,
                identifier: "App Store · \(app.appID)",
                currentVersion: app.installedVersion,
                latestVersion: app.latestVersion,
                detail: String(localized: "Mac App Store app"),
                badgeText: "App Store",
                pinned: false,
                autoUpdates: false,
                appPath: nil,
                homepage: nil
            ))
        }
        return items
    }

    var filteredUnifiedUpdates: [UnifiedUpdateItem] {
        let query = updatesSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return unifiedUpdates.filter { item in
            switch updatesSourceFilter {
            case .all: break
            case .brewCask: guard case .brewCask = item.source else { return false }
            case .brewFormula: guard case .brewFormula = item.source else { return false }
            case .mise: guard case .mise = item.source else { return false }
            case .mas: guard case .mas = item.source else { return false }
            }
            guard !query.isEmpty else { return true }
            return item.title.lowercased().contains(query)
                || item.identifier.lowercased().contains(query)
                || (item.detail ?? "").lowercased().contains(query)
        }
    }

    var upgradeableUpdateIDs: Set<String> {
        Set(unifiedUpdates.filter { !$0.pinned }.map(\.id))
    }

    var selectedUpgradeItems: [UnifiedUpdateItem] {
        unifiedUpdates.filter { selectedUpdateIDs.contains($0.id) && !$0.pinned && itemUpgradeStates[$0.id]?.isActive != true }
    }

    var convertibleApps: [DiscoveredLocalApp] {
        localApps.filter { if case .convertible = $0.origin { return true }; return false }
    }

    var selectedMigrateApps: [(DiscoveredLocalApp, BrewCaskMatch)] {
        localApps.compactMap { app in
            guard selectedMigrateAppIDs.contains(app.id), case .convertible(let match) = app.origin else { return nil }
            return (app, match)
        }
    }

    var filteredLocalApps: [DiscoveredLocalApp] {
        let query = migrateSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return localApps.filter { app in
            switch migrateFilter {
            case .convertible: guard case .convertible = app.origin else { return false }
            case .brewManaged: guard case .brewCask = app.origin else { return false }
            case .appStore: guard case .appStore = app.origin else { return false }
            case .unmatched: guard case .unmatched = app.origin else { return false }
            case .all: break
            }
            guard !query.isEmpty else { return true }
            if app.name.lowercased().contains(query)
                || app.bundleID.lowercased().contains(query)
                || app.bundleFilename.lowercased().contains(query) { return true }
            if case .convertible(let match) = app.origin, match.entry.token.lowercased().contains(query) { return true }
            if case .brewCask(let token, _, _) = app.origin, token.lowercased().contains(query) { return true }
            return false
        }
    }

    var orphanedBrewCasks: [BrewInstalledPackage] {
        brewInstalled.filter(\.isAppMissing)
    }

    var filteredHomebrewPackages: [BrewInstalledPackage] {
        let query = homebrewSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return brewInstalled.filter { pkg in
            switch homebrewFilter {
            case .all: break
            case .cask: guard pkg.kind == .cask else { return false }
            case .formula: guard pkg.kind == .formula else { return false }
            case .missingApp: guard pkg.isAppMissing else { return false }
            }
            guard !query.isEmpty else { return true }
            return pkg.displayName.lowercased().contains(query)
                || pkg.name.lowercased().contains(query)
                || (pkg.desc ?? "").lowercased().contains(query)
        }
    }

    var filteredMiseTools: [MiseToolItem] {
        let query = miseSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return miseTools.filter { tool in
            if miseOnlyOutdated && !tool.isOutdated { return false }
            guard !query.isEmpty else { return true }
            return tool.name.lowercased().contains(query)
                || tool.version.lowercased().contains(query)
                || tool.sourceDisplay.lowercased().contains(query)
        }
    }

    var ignoredCaskUpdates: [BrewOutdatedItem] {
        brewOutdated.filter { $0.kind == .cask && ignoredCaskVersions[$0.name] == $0.currentVersion }
    }

    // MARK: - Refresh

    func refreshIfNeeded() {
        guard !TestHost.isActive() else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if !hasLoadedOnce {
            refreshAll(syncBrewIndex: false)
        } else if now - lastRefreshAt > 300, !isBusy {
            refreshAll(syncBrewIndex: false)
        }
    }

    func refreshAll(syncBrewIndex: Bool = false, forceRemoteCatalog: Bool = false) {
        guard !TestHost.isActive() else { return }
        refreshTask?.cancel()
        isRefreshing = true
        lastRefreshAt = CFAbsoluteTimeGetCurrent()

        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            async let brewProbe = self.bridge.probeBrew()
            async let miseProbe = self.bridge.probeMise()
            async let masProbe = self.bridge.probeMas()
            async let catalogTask = BrewCaskCatalogService.loadCatalog(forceRemoteRefresh: forceRemoteCatalog)

            let (brewAvail, miseAvail, masAvail, catalog) = await (brewProbe, miseProbe, masProbe, catalogTask)
            guard !Task.isCancelled else { return }
            self.brewAvailability = brewAvail
            self.miseAvailability = miseAvail
            self.masAvailability = masAvail
            self.catalogIndex = BrewCaskIndex(entries: catalog)

            if syncBrewIndex, case .available(let brewPath, _) = brewAvail {
                self.isSyncingBrewIndex = true
                self.logStore.append("\n$ brew update\n")
                _ = try? await self.bridge.runStreamingCommand(
                    executablePath: brewPath,
                    arguments: ["update"],
                    taskKey: "refresh-brew-update",
                    noAutoUpdate: false,
                    onLogLine: { [weak self] line in
                        Task { @MainActor [weak self] in self?.logStore.append(line) }
                    }
                )
                self.isSyncingBrewIndex = false
                if Task.isCancelled { return }
                let updatedCatalog = await BrewCaskCatalogService.loadCatalog(forceRemoteRefresh: false)
                if !updatedCatalog.isEmpty {
                    self.catalogIndex = BrewCaskIndex(entries: updatedCatalog)
                }
            }

            var loadedOutdated: [BrewOutdatedItem] = []
            var loadedInstalled: [BrewInstalledPackage] = []
            var loadedMise: [MiseToolItem] = []
            var loadedMas: [MasOutdatedItem] = []

            let greedy = self.includeGreedyCasks
            let bump = self.miseIncludeBump

            await withTaskGroup(of: Void.self) { group in
                if case .available(let brewPath, _) = brewAvail {
                    group.addTask {
                        do {
                            let res = try await self.bridge.fetchBrewOutdated(brewPath: brewPath, greedy: greedy, taskKey: "refresh-brew-outdated")
                            await MainActor.run { loadedOutdated = res }
                        } catch {
                            await MainActor.run { self.logStore.append("[brew outdated] \(error.localizedDescription)\n") }
                        }
                    }
                    group.addTask {
                        do {
                            let res = try await self.bridge.fetchBrewInstalledPackages(brewPath: brewPath, taskKey: "refresh-brew-installed")
                            await MainActor.run { loadedInstalled = res }
                        } catch {
                            await MainActor.run { self.logStore.append("[brew info] \(error.localizedDescription)\n") }
                        }
                    }
                }
                if case .available(let misePath, _) = miseAvail {
                    group.addTask {
                        do {
                            let res = try await self.bridge.fetchMiseTools(misePath: misePath, includeBump: bump, taskKey: "refresh-mise")
                            await MainActor.run { loadedMise = res }
                        } catch {
                            await MainActor.run { self.logStore.append("[mise] \(error.localizedDescription)\n") }
                        }
                    }
                }
                if case .available(let masPath, _) = masAvail {
                    group.addTask {
                        do {
                            let res = try await self.bridge.fetchMasOutdated(masPath: masPath, taskKey: "refresh-mas")
                            await MainActor.run { loadedMas = res }
                        } catch {
                            await MainActor.run { self.logStore.append("[mas] \(error.localizedDescription)\n") }
                        }
                    }
                }
            }

            guard !Task.isCancelled else { return }
            let discovered = await LocalAppDiscovery.discover(
                installedBrewCasks: loadedInstalled,
                catalogIndex: self.catalogIndex,
                manualOverrides: self.manualCaskOverrides
            )

            guard !Task.isCancelled else { return }
            self.brewOutdated = loadedOutdated
            self.brewInstalled = loadedInstalled
            self.miseTools = loadedMise
            self.masOutdated = loadedMas
            self.localApps = discovered
            self.hasLoadedOnce = true
            self.isRefreshing = false

            if self.homebrewFilter == .missingApp && self.orphanedBrewCasks.isEmpty {
                self.homebrewFilter = .all
            }
            self.selectedUpdateIDs = self.upgradeableUpdateIDs
            let validConvertible = Set(discovered.compactMap { app -> String? in
                if case .convertible(let match) = app.origin, match.confidence >= .exactAppName { return app.id }
                return nil
            })
            self.selectedMigrateAppIDs = self.selectedMigrateAppIDs.intersection(Set(discovered.map(\.id)))
            if self.selectedMigrateAppIDs.isEmpty {
                self.selectedMigrateAppIDs = validConvertible
            }
        }
    }

    // MARK: - Ignore Cask Version

    func ignoreCaskVersion(token: String, version: String) {
        ignoredCaskVersions[token] = version
        defaults.set(ignoredCaskVersions, forKey: DefaultsKeys.ignoredCaskVersions)
        selectedUpdateIDs.remove("cask:\(token)")
        showNotice(String(localized: "Ignored \(token) \(version)."))
    }

    func clearIgnoredCaskVersions() {
        ignoredCaskVersions.removeAll()
        defaults.set(ignoredCaskVersions, forKey: DefaultsKeys.ignoredCaskVersions)
        showNotice(String(localized: "Restored ignored Cask updates."))
    }

    func setIncludeGreedyCasks(_ value: Bool) {
        includeGreedyCasks = value
        defaults.set(value, forKey: DefaultsKeys.includeGreedyCasks)
        refreshAll(syncBrewIndex: false)
    }

    func setMiseIncludeBump(_ value: Bool) {
        miseIncludeBump = value
        defaults.set(value, forKey: DefaultsKeys.miseIncludeBump)
        refreshAll(syncBrewIndex: false)
    }

    // MARK: - Upgrades

    func toggleUpdateSelection(_ item: UnifiedUpdateItem) {
        guard !item.pinned else { return }
        if selectedUpdateIDs.contains(item.id) { selectedUpdateIDs.remove(item.id) }
        else { selectedUpdateIDs.insert(item.id) }
    }

    func setAllUpdatesSelected(_ selected: Bool, ids: [String]) {
        if selected {
            let eligible = ids.filter { id in unifiedUpdates.first(where: { $0.id == id })?.pinned == false }
            selectedUpdateIDs.formUnion(eligible)
        } else {
            selectedUpdateIDs.subtract(ids)
        }
    }

    func requestUpgradeSingle(_ item: UnifiedUpdateItem) {
        guard !item.pinned, itemUpgradeStates[item.id]?.isActive != true else { return }
        requestUpgrades([item])
    }

    func requestUpgradeSelected() {
        let items = selectedUpgradeItems
        guard !items.isEmpty else { return }
        requestUpgrades(items)
    }

    private func requestUpgrades(_ items: [UnifiedUpdateItem]) {
        let running = items.filter { !runningApps(for: $0).isEmpty }
        if !running.isEmpty {
            pendingRunningAppUpgradeConfirm = PendingRunningAppUpgradeConfirmation(
                items: items,
                runningItems: running,
                runningAppNames: running.map(\.title)
            )
            return
        }
        enqueueUpgrades(items, quitRunning: false)
    }

    func confirmRunningAppUpgrade(quitRunning: Bool, skipRunning: Bool) {
        guard let confirm = pendingRunningAppUpgradeConfirm else { return }
        pendingRunningAppUpgradeConfirm = nil
        let targets: [UnifiedUpdateItem]
        if skipRunning {
            let skipIDs = Set(confirm.runningItems.map(\.id))
            targets = confirm.items.filter { !skipIDs.contains($0.id) }
        } else {
            targets = confirm.items
        }
        guard !targets.isEmpty else { return }
        enqueueUpgrades(targets, quitRunning: quitRunning)
    }

    private func enqueueUpgrades(_ items: [UnifiedUpdateItem], quitRunning: Bool) {
        if !isUpgrading {
            batchSucceededCount = 0
            batchFailedItems = []
            batchWasCancelled = false
            upgradeCompleted = 0
            upgradeTotal = 0
        }

        var addedBrew = false
        var addedMise = false
        var addedMas = false

        for item in items where !item.pinned && itemUpgradeStates[item.id]?.isActive != true {
            cancelledItemIDs.remove(item.id)
            itemUpgradeStates[item.id] = .queued
            upgradeTotal += 1
            let job = QueuedUpgradeJob(item: item, quitIfRunning: quitRunning)
            switch item.source {
            case .brewCask, .brewFormula: brewQueue.append(job); addedBrew = true
            case .mise: miseQueue.append(job); addedMise = true
            case .mas: masQueue.append(job); addedMas = true
            }
        }
        syncUpgradeFlags()
        if addedBrew { startBrewWorker() }
        if addedMise { startMiseWorker() }
        if addedMas { startMasWorker() }
    }

    func cancelUpgradeItem(id: String) {
        cancelledItemIDs.insert(id)
        brewQueue.removeAll { $0.item.id == id }
        miseQueue.removeAll { $0.item.id == id }
        masQueue.removeAll { $0.item.id == id }
        itemUpgradeStates.removeValue(forKey: id)
        Task { await bridge.cancel(taskKey: "upgrade:\(id)") }
        syncUpgradeFlags()
    }

    func cancelAllUpgrades() {
        batchWasCancelled = true
        brewQueue.removeAll()
        miseQueue.removeAll()
        masQueue.removeAll()
        brewWorker?.cancel(); brewWorker = nil
        miseWorker?.cancel(); miseWorker = nil
        masWorker?.cancel(); masWorker = nil
        for (id, state) in itemUpgradeStates where state.isActive {
            cancelledItemIDs.insert(id)
            itemUpgradeStates.removeValue(forKey: id)
        }
        Task { await bridge.cancelMatching(prefix: "upgrade:") }
        finalizeUpgradeBatchIfIdle()
    }

    private func startBrewWorker() {
        guard brewWorker == nil else { return }
        brewWorker = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.brewQueue.isEmpty {
                await self.processUpgradeJob(self.brewQueue.removeFirst())
            }
            self.brewWorker = nil
            self.finalizeUpgradeBatchIfIdle()
        }
    }

    private func startMiseWorker() {
        guard miseWorker == nil else { return }
        miseWorker = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.miseQueue.isEmpty {
                await self.processUpgradeJob(self.miseQueue.removeFirst())
            }
            self.miseWorker = nil
            self.finalizeUpgradeBatchIfIdle()
        }
    }

    private func startMasWorker() {
        guard masWorker == nil else { return }
        masWorker = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.masQueue.isEmpty {
                await self.processUpgradeJob(self.masQueue.removeFirst())
            }
            self.masWorker = nil
            self.finalizeUpgradeBatchIfIdle()
        }
    }

    private func processUpgradeJob(_ job: QueuedUpgradeJob) async {
        let item = job.item
        guard !cancelledItemIDs.contains(item.id) else {
            itemUpgradeStates.removeValue(forKey: item.id)
            return
        }
        if case .brewCask = item.source, job.quitIfRunning {
            let apps = runningApps(for: item)
            if !apps.isEmpty {
                itemUpgradeStates[item.id] = .waitingAppQuit
                if !(await terminateGracefully(apps)) {
                    itemUpgradeStates[item.id] = .failed(message: String(localized: "App did not quit. Skipped."), commandToCopy: nil)
                    batchFailedItems.append(item.title)
                    upgradeCompleted += 1
                    return
                }
            }
        }
        itemUpgradeStates[item.id] = .installing(stage: nil)

        let executable: String?
        let args: [String]
        let commandLabel: String

        switch item.source {
        case .brewCask(let name):
            guard AppUpdateCLIBridge.isValidIdentifier(name) else {
                batchFailedItems.append(item.title)
                itemUpgradeStates[item.id] = .failed(message: String(localized: "Invalid package name."), commandToCopy: nil)
                upgradeCompleted += 1
                return
            }
            executable = brewAvailability.executablePath
            args = includeGreedyCasks ? ["upgrade", "--cask", "--greedy", name] : ["upgrade", "--cask", name]
            commandLabel = "brew \(args.joined(separator: " "))"
        case .brewFormula(let name):
            guard AppUpdateCLIBridge.isValidIdentifier(name) else {
                batchFailedItems.append(item.title)
                itemUpgradeStates[item.id] = .failed(message: String(localized: "Invalid package name."), commandToCopy: nil)
                upgradeCompleted += 1
                return
            }
            executable = brewAvailability.executablePath
            args = ["upgrade", "--formula", name]
            commandLabel = "brew \(args.joined(separator: " "))"
        case .mise(let name, let useBump):
            guard AppUpdateCLIBridge.isValidIdentifier(name) else {
                batchFailedItems.append(item.title)
                itemUpgradeStates[item.id] = .failed(message: String(localized: "Invalid package name."), commandToCopy: nil)
                upgradeCompleted += 1
                return
            }
            executable = miseAvailability.executablePath
            args = useBump ? ["upgrade", "--bump", name] : ["upgrade", name]
            commandLabel = "mise \(args.joined(separator: " "))"
        case .mas(let appID, _):
            guard AppUpdateCLIBridge.isValidIdentifier(appID) else {
                batchFailedItems.append(item.title)
                itemUpgradeStates[item.id] = .failed(message: String(localized: "Invalid package name."), commandToCopy: nil)
                upgradeCompleted += 1
                return
            }
            executable = masAvailability.executablePath
            args = ["upgrade", appID]
            commandLabel = "mas upgrade \(appID)"
        }

        guard let executable else {
            batchFailedItems.append(item.title)
            itemUpgradeStates[item.id] = .failed(message: String(localized: "Tool not installed."), commandToCopy: commandLabel)
            upgradeCompleted += 1
            return
        }

        logStore.append("\n$ \(commandLabel)\n")
        do {
            let result = try await bridge.runStreamingCommand(
                executablePath: executable,
                arguments: args,
                taskKey: "upgrade:\(item.id)",
                onLogLine: { [weak self] line in
                    let stage = AppUpdateCLIBridge.parseUpgradeStage(from: line)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.logStore.append(line)
                        if let stage, case .installing = self.itemUpgradeStates[item.id] {
                            self.itemUpgradeStates[item.id] = .installing(stage: stage)
                        }
                    }
                }
            )
            upgradeCompleted += 1
            if cancelledItemIDs.contains(item.id) {
                itemUpgradeStates.removeValue(forKey: item.id)
                return
            }
            if result.exitCode == 0 {
                batchSucceededCount += 1
                applyLocalUpgradeSuccess(for: item)
            } else if AppUpdateCLIBridge.detectsPasswordRequirement(stdout: result.stdout, stderr: result.stderr) {
                batchFailedItems.append(item.title)
                itemUpgradeStates[item.id] = .failed(message: String(localized: "Administrator password required. Run this command in Terminal."), commandToCopy: commandLabel)
            } else {
                let detail = AppUpdateCLIBridge.lastMeaningfulStderrLine(result.stderr)
                batchFailedItems.append(item.title)
                itemUpgradeStates[item.id] = .failed(
                    message: detail.isEmpty ? String(localized: "Upgrade failed.") : detail,
                    commandToCopy: commandLabel
                )
            }
        } catch AppUpdateCLIError.cancelled {
            upgradeCompleted += 1
            itemUpgradeStates.removeValue(forKey: item.id)
        } catch {
            upgradeCompleted += 1
            batchFailedItems.append(item.title)
            itemUpgradeStates[item.id] = .failed(message: error.localizedDescription, commandToCopy: commandLabel)
        }
    }

    private func applyLocalUpgradeSuccess(for item: UnifiedUpdateItem) {
        itemUpgradeStates.removeValue(forKey: item.id)
        selectedUpdateIDs.remove(item.id)
        switch item.source {
        case .brewCask, .brewFormula:
            brewOutdated.removeAll { $0.id == item.id }
            if let idx = brewInstalled.firstIndex(where: { $0.id == item.id }) {
                let old = brewInstalled[idx]
                brewInstalled[idx] = BrewInstalledPackage(
                    name: old.name, displayName: old.displayName, kind: old.kind,
                    installedVersion: item.latestVersion, latestVersion: item.latestVersion,
                    outdated: false, pinned: old.pinned, autoUpdates: old.autoUpdates,
                    tap: old.tap, desc: old.desc, homepage: old.homepage,
                    appBundleNames: old.appBundleNames, appPaths: old.appPaths,
                    uninstallBundleIDs: old.uninstallBundleIDs
                )
            }
        case .mise(let name, _):
            if let idx = miseTools.firstIndex(where: { $0.name == name && $0.isOutdated }) {
                let old = miseTools[idx]
                miseTools[idx] = MiseToolItem(
                    name: old.name, version: item.latestVersion, requestedVersion: old.requestedVersion,
                    installPath: old.installPath, sourceType: old.sourceType, sourcePath: old.sourcePath,
                    installed: old.installed, active: old.active, broken: old.broken,
                    latestVersion: item.latestVersion, bumpVersion: nil, isOutdated: false
                )
            }
        case .mas(let appID, _):
            masOutdated.removeAll { $0.appID == appID }
        }
        showNotice(String(localized: "Upgraded \(item.title) to \(item.latestVersion)."))
    }

    private func syncUpgradeFlags() {
        isUpgrading = !brewQueue.isEmpty || !miseQueue.isEmpty || !masQueue.isEmpty
            || brewWorker != nil || miseWorker != nil || masWorker != nil
            || itemUpgradeStates.values.contains(where: \.isActive)
    }

    private func finalizeUpgradeBatchIfIdle() {
        syncUpgradeFlags()
        guard !isUpgrading, (batchSucceededCount > 0 || !batchFailedItems.isEmpty || batchWasCancelled) else { return }
        lastSummary = AppUpdateRunSummary(
            finishedAt: Date(),
            title: String(localized: "Upgrade finished"),
            succeededCount: batchSucceededCount,
            failedItems: batchFailedItems,
            wasCancelled: batchWasCancelled
        )
        batchSucceededCount = 0
        batchFailedItems = []
        batchWasCancelled = false
    }

    // MARK: - Migrate to Brew

    func toggleMigrateSelection(_ app: DiscoveredLocalApp) {
        guard case .convertible = app.origin else { return }
        if selectedMigrateAppIDs.contains(app.id) { selectedMigrateAppIDs.remove(app.id) }
        else { selectedMigrateAppIDs.insert(app.id) }
    }

    func setAllConvertibleSelected(_ selected: Bool, ids: [String]) {
        if selected { selectedMigrateAppIDs.formUnion(ids) }
        else { selectedMigrateAppIDs.subtract(ids) }
    }

    func searchCatalog(query: String) -> [BrewCaskCatalogEntry] {
        catalogIndex.search(query: query, limit: 40)
    }

    func assignManualCask(for app: DiscoveredLocalApp, entry: BrewCaskCatalogEntry) {
        manualCaskOverrides[app.path] = entry.token
        defaults.set(manualCaskOverrides, forKey: DefaultsKeys.manualCaskOverrides)
        manualCaskPickerApp = nil
        localApps = localApps.map { item in
            guard item.id == app.id else { return item }
            return DiscoveredLocalApp(
                id: item.id, name: item.name, bundleFilename: item.bundleFilename,
                bundleID: item.bundleID, version: item.version, buildVersion: item.buildVersion,
                path: item.path, sizeBytes: item.sizeBytes, hasMASReceipt: item.hasMASReceipt,
                origin: .convertible(BrewCaskMatch(entry: entry, confidence: .manual))
            )
        }
        selectedMigrateAppIDs.insert(app.id)
        if migrateFilter == .unmatched || migrateFilter == .appStore {
            migrateFilter = .convertible
        }
    }

    func requestMigrateSingle(_ app: DiscoveredLocalApp, match: BrewCaskMatch) {
        guard !isBusy else { return }
        let running = isAppRunning(app)
        let downgrade = AppVersionComparator.isDowngrade(localVersion: app.version, targetVersion: match.entry.version)
        pendingMigrationConfirm = PendingMigrationConfirmation(app: app, match: match, isRunning: running, isDowngrade: downgrade)
    }

    func confirmSingleMigration() {
        guard let confirm = pendingMigrationConfirm else { return }
        pendingMigrationConfirm = nil
        runMigrations([(confirm.app, confirm.match)])
    }

    func migrateSelectedApps() {
        let targets = selectedMigrateApps
        guard !targets.isEmpty, !isBusy else { return }
        runMigrations(targets)
    }

    private func runMigrations(_ targets: [(DiscoveredLocalApp, BrewCaskMatch)]) {
        guard case .available(let brewPath, _) = brewAvailability else {
            showNotice(String(localized: "Homebrew is not installed."), isError: true)
            return
        }
        migrateTask?.cancel()
        isMigrating = true
        migrationCompleted = 0
        migrationTotal = targets.count

        migrateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var succeeded = 0
            var failed: [String] = []
            var cancelled = false

            for (idx, pair) in targets.enumerated() {
                if Task.isCancelled { cancelled = true; break }
                let (app, match) = pair
                self.migrationCompleted = idx
                self.migrationProgressText = "\(app.name) → \(match.entry.token)"
                let ok = await self.migrateSingleSafely(app: app, token: match.entry.token, brewPath: brewPath)
                if Task.isCancelled { cancelled = true; break }
                if ok.succeeded { succeeded += 1 }
                else { failed.append("\(app.name): \(ok.reason ?? String(localized: "Failed"))") }
            }

            self.migrationCompleted = targets.count
            self.isMigrating = false
            self.lastSummary = AppUpdateRunSummary(
                finishedAt: Date(),
                title: String(localized: "Migration finished"),
                succeededCount: succeeded,
                failedItems: failed,
                wasCancelled: cancelled
            )
            self.refreshAll(syncBrewIndex: false)
        }
    }

    private func migrateSingleSafely(app: DiscoveredLocalApp, token: String, brewPath: String) async -> (succeeded: Bool, reason: String?) {
        guard AppUpdateCLIBridge.isValidIdentifier(token) else {
            return (false, String(localized: "Invalid cask token."))
        }
        logStore.append("\n=== \(app.name) → brew install --cask \(token) ===\n")
        do {
            _ = try await bridge.fetchBrewCaskInfo(brewPath: brewPath, token: token, taskKey: "migrate")
            let fetchRes = try await bridge.runStreamingCommand(
                executablePath: brewPath,
                arguments: ["fetch", "--cask", token],
                taskKey: "migrate",
                onLogLine: { [weak self] line in Task { @MainActor [weak self] in self?.logStore.append(line) } }
            )
            guard fetchRes.exitCode == 0 else {
                return (false, String(localized: "Download failed. The original app was kept."))
            }
        } catch {
            return (false, error.localizedDescription)
        }

        if isAppRunning(app) {
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.bundleURL?.standardizedFileURL.path == URL(fileURLWithPath: app.path).standardizedFileURL.path
                    || (app.bundleID != "unknown" && $0.bundleIdentifier?.caseInsensitiveCompare(app.bundleID) == .orderedSame)
            }
            if !(await terminateGracefully(apps)) {
                return (false, String(localized: "App is running and could not be closed."))
            }
        }

        let sourceURL = URL(fileURLWithPath: app.path)
        let fm = FileManager.default
        var trashedURL: NSURL?
        do {
            try fm.trashItem(at: sourceURL, resultingItemURL: &trashedURL)
        } catch {
            return (false, error.localizedDescription)
        }

        let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        var installArgs = ["install", "--cask"]
        if sourceURL.deletingLastPathComponent().path == homeApps {
            installArgs.append("--appdir=\(homeApps)")
        }
        installArgs.append(token)

        do {
            let installRes = try await bridge.runStreamingCommand(
                executablePath: brewPath,
                arguments: installArgs,
                taskKey: "migrate",
                onLogLine: { [weak self] line in Task { @MainActor [weak self] in self?.logStore.append(line) } }
            )
            if installRes.exitCode == 0 { return (true, nil) }
        } catch {
            // Roll back below
        }

        if let backup = trashedURL as URL?, !fm.fileExists(atPath: sourceURL.path), fm.fileExists(atPath: backup.path) {
            try? fm.moveItem(at: backup, to: sourceURL)
        }
        return (false, String(localized: "Install failed. The original app was restored."))
    }

    // MARK: - Homebrew & mise Actions

    func togglePinFormula(_ pkg: BrewInstalledPackage) {
        guard pkg.kind == .formula, case .available(let brewPath, _) = brewAvailability, !isBusy,
              AppUpdateCLIBridge.isValidIdentifier(pkg.name) else { return }
        let verb = pkg.pinned ? "unpin" : "pin"
        isRunningMaintenance = true
        maintenanceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRunningMaintenance = false }
            self.logStore.append("\n$ brew \(verb) \(pkg.name)\n")
            if let res = try? await self.bridge.runStreamingCommand(
                executablePath: brewPath,
                arguments: [verb, pkg.name],
                taskKey: "brew-action",
                onLogLine: { [weak self] line in Task { @MainActor [weak self] in self?.logStore.append(line) } }
            ), res.exitCode == 0 {
                self.showNotice(pkg.pinned ? String(localized: "Unpinned \(pkg.name).") : String(localized: "Pinned \(pkg.name)."))
                self.refreshAll(syncBrewIndex: false)
            } else {
                self.showNotice(String(localized: "Operation failed."), isError: true)
            }
        }
    }

    func requestUninstallBrewPackage(_ pkg: BrewInstalledPackage) {
        guard case .available(let brewPath, _) = brewAvailability, !isBusy else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var dependents: [String] = []
            var checkFailed = false
            if pkg.kind == .formula {
                do {
                    dependents = try await self.bridge.fetchBrewReverseDependents(brewPath: brewPath, formulaName: pkg.name, taskKey: "brew-uses")
                } catch {
                    checkFailed = true
                }
            }
            self.pendingBrewUninstallConfirm = PendingBrewUninstallConfirmation(
                package: pkg,
                reverseDependents: dependents,
                reverseDepsCheckFailed: checkFailed
            )
        }
    }

    func confirmUninstallBrewPackage() {
        guard let confirm = pendingBrewUninstallConfirm, case .available(let brewPath, _) = brewAvailability else { return }
        let pkg = confirm.package
        pendingBrewUninstallConfirm = nil
        guard AppUpdateCLIBridge.isValidIdentifier(pkg.name) else { return }
        let args: [String]
        switch pkg.kind {
        case .formula: args = ["uninstall", "--formula", pkg.name]
        case .cask: args = pkg.isAppMissing ? ["uninstall", "--cask", "--force", pkg.name] : ["uninstall", "--cask", pkg.name]
        }
        isRunningMaintenance = true
        maintenanceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRunningMaintenance = false }
            self.logStore.append("\n$ brew \(args.joined(separator: " "))\n")
            if let res = try? await self.bridge.runStreamingCommand(
                executablePath: brewPath,
                arguments: args,
                taskKey: "brew-action",
                onLogLine: { [weak self] line in Task { @MainActor [weak self] in self?.logStore.append(line) } }
            ), res.exitCode == 0 {
                self.brewInstalled.removeAll { $0.id == pkg.id }
                self.brewOutdated.removeAll { $0.id == pkg.id }
                self.selectedUpdateIDs.remove(pkg.id)
                self.showNotice(String(localized: "Uninstalled \(pkg.displayName)."))
            } else {
                self.showNotice(String(localized: "Uninstall failed."), isError: true)
            }
        }
    }

    func confirmCleanAllOrphanedCasks() {
        pendingCleanAllOrphanedConfirm = false
        guard case .available(let brewPath, _) = brewAvailability, !isBusy else { return }
        let targets = orphanedBrewCasks
        guard !targets.isEmpty else { return }
        isRunningMaintenance = true
        maintenanceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRunningMaintenance = false }
            var ok = 0
            for pkg in targets where AppUpdateCLIBridge.isValidIdentifier(pkg.name) {
                self.logStore.append("\n$ brew uninstall --cask --force \(pkg.name)\n")
                if let res = try? await self.bridge.runStreamingCommand(
                    executablePath: brewPath,
                    arguments: ["uninstall", "--cask", "--force", pkg.name],
                    taskKey: "brew-action",
                    onLogLine: { [weak self] line in Task { @MainActor [weak self] in self?.logStore.append(line) } }
                ), res.exitCode == 0 { ok += 1 }
            }
            self.showNotice(String(localized: "Removed \(ok) orphaned cask entries."))
            self.refreshAll(syncBrewIndex: false)
        }
    }

    func runMisePrune() {
        guard case .available(let misePath, _) = miseAvailability, !isBusy else { return }
        isRunningMaintenance = true
        maintenanceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRunningMaintenance = false }
            self.logStore.append("\n$ mise prune -y\n")
            if let res = try? await self.bridge.runStreamingCommand(
                executablePath: misePath,
                arguments: ["prune", "-y"],
                taskKey: "mise-action",
                onLogLine: { [weak self] line in Task { @MainActor [weak self] in self?.logStore.append(line) } }
            ), res.exitCode == 0 {
                self.showNotice(String(localized: "Pruned unused mise versions."))
                self.refreshAll(syncBrewIndex: false)
            } else {
                self.showNotice(String(localized: "mise prune failed."), isError: true)
            }
        }
    }

    // MARK: - Helpers

    private func runningApps(for item: UnifiedUpdateItem) -> [NSRunningApplication] {
        guard case .brewCask = item.source else { return [] }
        let pkg = brewInstalled.first { $0.id == item.id }
        var appPaths = pkg?.appPaths ?? []
        if let path = item.appPath, !path.isEmpty { appPaths.append(path) }
        var bundleIDs = Set((pkg?.uninstallBundleIDs ?? []).map { $0.lowercased() })
        for raw in appPaths {
            let plistURL = URL(fileURLWithPath: raw).appendingPathComponent("Contents/Info.plist")
            if let data = try? Data(contentsOf: plistURL),
               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               let bid = plist["CFBundleIdentifier"] as? String {
                bundleIDs.insert(bid.lowercased())
            }
        }
        let stdPaths = Set(appPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        return NSWorkspace.shared.runningApplications.filter { running in
            guard !running.isTerminated else { return false }
            if let bid = running.bundleIdentifier?.lowercased(), bundleIDs.contains(bid) { return true }
            if let url = running.bundleURL, stdPaths.contains(url.standardizedFileURL.path) { return true }
            return false
        }
    }

    private func isAppRunning(_ app: DiscoveredLocalApp) -> Bool {
        let stdPath = URL(fileURLWithPath: app.path).standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.contains { running in
            guard !running.isTerminated else { return false }
            if app.bundleID != "unknown", running.bundleIdentifier?.caseInsensitiveCompare(app.bundleID) == .orderedSame { return true }
            return running.bundleURL?.standardizedFileURL.path == stdPath
        }
    }

    private func terminateGracefully(_ apps: [NSRunningApplication]) async -> Bool {
        for app in apps { app.terminate() }
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if apps.allSatisfy(\.isTerminated) { return true }
        }
        return apps.allSatisfy(\.isTerminated)
    }

    func showNotice(_ message: String, isError: Bool = false) {
        noticeTask?.cancel()
        notice = message
        noticeIsError = isError
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}

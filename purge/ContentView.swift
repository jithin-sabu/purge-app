//
//  ContentView.swift
//  purge
//
//  Created by Jithin Sabu on 05/05/26.
//

import AppKit
import SwiftUI

struct ContentView: View {
    var isLifecycleActive: Bool = true

    @EnvironmentObject private var store: PurgeStore
    @EnvironmentObject private var diskStore: DiskSummaryStore
    @ObservedObject private var recapStore = YearRecapStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PurgeStore.pendingOnboardingCelebrationKey) private var pendingOnboardingCelebration = false
    // Same defaults as the tabs, so the subtitle counts what the list shows.
    @AppStorage(SafetyFilter.appCachesKey) private var appCachesFilterRaw: String = SafetyFilter.safe.rawValue
    @AppStorage(SafetyFilter.devToolsKey) private var devToolsFilterRaw: String = SafetyFilter.safe.rawValue

    /// Large Files search text. Held here rather than inside `LargeFilesView` so the
    /// page header subtitle can be filtered by it too, and deliberately `@State`
    /// rather than `@AppStorage` like the filters beside it: a query that survived
    /// relaunch would silently hide most of the list on next open, with the only clue
    /// a few characters in a field the user has long forgotten typing.
    @State private var largeFilesSearchQuery = ""

    /// Mirror of `store.largeFileDuplicates.index`, needed because the page header
    /// subtitle counts the same rows the Duplicates filter shows. The index lives
    /// in its own observable that this view does not observe (deliberately — see
    /// `LargeFileDuplicateIndex`), and nothing else re-renders `ContentView` when
    /// a duplicate pass lands, so without this the subtitle kept quoting the
    /// pre-grouping count.
    @State private var largeFilesDuplicateIndex: DuplicateIndex = .empty
    @AppStorage(AppearanceMode.userDefaultsKey)
    private var appearanceModeRaw = AppearanceMode.system.rawValue
    private let isRunningPreview = ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    /// Scheduled cleaning used to be kept out of the test host by accident: the host
    /// never has Full Disk Access, and cleaning required it. Cleaning no longer does,
    /// so the host is excluded on purpose.
    private let isRunningAsTestHost = TestHost.isActive()

#if DEBUG
    /// Launch with `-debug.previewCleanupCompletionBytes <bytes>` to open the cleanup
    /// completion screen without moving anything to the Trash.
    @State private var debugCompletionPreview: DeletionSession? = {
        // Read as a string: `integer(forKey:)` clamps argument values to 32 bits.
        let raw = UserDefaults.standard.string(forKey: "debug.previewCleanupCompletionBytes")
        guard let bytes = raw.flatMap({ Int64($0) }), bytes > 0 else { return nil }
        return .completed(bytesMovedToTrash: bytes, elapsedSeconds: 2.1, movedToTrashCount: 128, failedItems: [])
    }()
#endif

    var body: some View {
        windowWithSheets
            .disabled(store.isManualCleaningInProgress)
            .overlay {
                if isLifecycleActive, let session = store.interactiveSafeCleanupSession {
                    SafeCleanupCelebrationOverlay(session: session, onShowSnapshots: {
                        completeInteractiveSafeCleanupCelebration()
                        store.openOverview(at: .timeMachineSnapshots)
                    }, onDone: {
                        completeInteractiveSafeCleanupCelebration()
                    })
                    .transition(reduceMotion ? .opacity : .safeCleanupCelebrationBlur)
                    .zIndex(90)
                }

                if isLifecycleActive, let movedBytes = store.onboardingCelebrationMovedToTrashBytes {
                    OnboardingCelebrationView(bytesMovedToTrash: movedBytes) {
                        completeOnboardingCelebration()
                    }
                    .transition(.opacity)
                    .zIndex(100)
                }

                if isLifecycleActive, let session = store.manualDeletionSession {
                    SafeCleanupCelebrationOverlay(session: session, onShowSnapshots: {
                        completeDeletionSummary()
                        store.openOverview(at: .timeMachineSnapshots)
                    }, onDone: {
                        completeDeletionSummary()
                    })
                    .transition(reduceMotion ? .opacity : .safeCleanupCelebrationBlur)
                    .zIndex(90)
                }

#if DEBUG
                if isLifecycleActive, let session = debugCompletionPreview {
                    SafeCleanupCelebrationOverlay(session: session) {
                        debugCompletionPreview = nil
                    }
                    .zIndex(95)
                }
#endif
            }
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.35),
                value: store.interactiveSafeCleanupSession != nil
            )
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.35),
                value: store.manualDeletionSession != nil
            )
            .alert(
                "Clean items marked Not Sure?",
                isPresented: $store.showHighRiskDeletionSecondConfirm
            ) {
                Button("Cancel", role: .cancel) { store.cancelHighRiskDeletionSecondStep() }
                Button("Clean anyway", role: .destructive) { store.confirmHighRiskDeletionSecondStep() }
            } message: {
                Text(store.highRiskDeletionSecondConfirmMessage)
            }
            .alert("Something went wrong", isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )) {
                Button("OK") { store.errorMessage = nil }
            } message: {
                Text(store.errorMessage ?? "")
            }
            .frame(width: AppWindowLayout.width)
            .frame(minHeight: AppWindowLayout.minHeight)
            .fixedAppWindowWidth()
            // The uninstaller's app collection sets this tint again in its own
            // hosting view (`AppCollectionHost`); change both together.
            .tint(AppColors.textPrimary)
            .modifier(DiskSummaryRefreshModifier())
    }

    /// The columns, with the work that runs as the window comes and goes, and the
    /// recap over them.
    private var windowContent: some View {
        HStack(spacing: 0) {
            sidebar
            sidebarDivider
            detailColumn
        }
        .task {
            await runStartupMaintenance()
        }
        .onReceive(store.largeFileDuplicates.indexPublisher) { index in
            largeFilesDuplicateIndex = index
        }
        .onChange(of: isLifecycleActive) { isActive in
            guard isActive else { return }
            Task { await runStartupMaintenance() }
        }
        // Access granted while Purge is open: rescan with it, and the Overview fills in.
        .onChange(of: store.hasFullDiskAccess) { granted in
            guard granted, isLifecycleActive, !isRunningPreview, !isRunningAsTestHost else { return }
            store.scanAfterAccessGranted()
        }
        .sheet(isPresented: $store.isLookDeeperPresented) {
            LookDeeperSheet()
        }
        // The recap fades in over the window. A sheet would slide down from
        // the title bar, and the recap is meant to simply appear.
        .overlay {
            if let recap = recapStore.presented {
                YearRecapOverlay(recap: recap, diskBytes: diskStore.totalDiskBytes) {
                    recapStore.presented = nil
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: AppStyle.Recap.overlayFade), value: recapStore.presented != nil)
    }

    /// `windowContent` with the confirm and review sheets.
    private var windowWithSheets: some View {
        windowContent
            .sheet(isPresented: $store.showDeletionSheet) {
                DeletionConfirmSheet(
                    candidates: store.deletionCandidatesForSheet,
                    permanentIDs: store.permanentlyDeletedCandidateIDs(in: store.deletionCandidatesForSheet),
                    inUse: store.deletionSheetInUse,
                    quittingApps: store.deletionSheetQuittingApps,
                    stillOpenApps: store.deletionSheetStillOpenApps,
                    onQuit: { store.askToFreeBuildCache($0) },
                    onCleanAnyway: { store.userConfirmedDeletionFromPrimarySheet(cleaningAnyway: true) },
                    onCancel: { store.dismissDeletionSheet() },
                    onConfirm: {
                        store.userConfirmedDeletionFromPrimarySheet()
                    }
                )
            }
            .sheet(isPresented: $store.showLargeFileDeletionSheet) {
                LargeFileDeletionConfirmSheet(
                    files: store.largeFileDeletionSheetFiles,
                    fullyConsumedDuplicateGroups: store.duplicateGroupsFullyConsumedBySheet,
                    onCancel: { store.dismissLargeFileDeletionSheet() },
                    onConfirm: { Task { await store.confirmLargeFileDeletion() } }
                )
            }
            .sheet(item: $store.pendingLargeFileMove) { request in
                LargeFileMoveSheet(
                    request: request,
                    onChangeFolder: { Task { await store.changeLargeFileMoveDestination() } },
                    onCancel: { store.dismissLargeFileMove() },
                    onConfirm: { store.confirmLargeFileMove() },
                    onStop: { store.stopLargeFileMove() },
                    onDone: { store.dismissLargeFileMove() }
                )
            }
            .sheet(item: $store.pendingRemoveDownload) { request in
                RemoveDownloadConfirmSheet(
                    request: request,
                    onCancel: { store.dismissRemoveDownloads() },
                    onConfirm: { Task { await store.confirmRemoveDownloads() } }
                )
            }
            .sheet(item: $store.removeDownloadResult) { result in
                RemoveDownloadResultSheet(
                    result: result,
                    onDone: { store.dismissRemoveDownloadResult() }
                )
            }
            .sheet(item: $store.pendingDuplicateCleanup) { request in
                DuplicateCleanupSheet(
                    request: request,
                    onCancel: { store.dismissDuplicateCleanup() },
                    onConfirm: { keepers in Task { await store.confirmDuplicateCleanup(keeperByGroupID: keepers) } }
                )
            }
            .sheet(item: $store.uninstallPlan) { plan in
                UninstallReviewSheet(
                    plan: plan,
                    onCancel: { store.dismissUninstallPlan() },
                    onConfirm: { edited in Task { await store.confirmUninstallPlan(edited) } },
                    onOpenUninstaller: { store.openSuiteUninstaller(at: $0) }
                )
            }
            .sheet(item: $store.orphanCleanupPlan) { plan in
                OrphanReviewSheet(
                    plan: plan,
                    onCancel: { store.cancelOrphanCleanup() },
                    onConfirm: { edited in Task { await store.confirmOrphanCleanup(edited) } }
                )
            }
            .sheet(item: $store.commandLineToolRemovalPlan) { plan in
                CommandLineToolReviewSheet(
                    plan: plan,
                    onClose: { store.closeCommandLineToolRemoval() },
                    onConfirm: { Task { await store.confirmCommandLineToolRemoval() } },
                    onQuit: { store.askToFreeCommandLineTools($0) }
                )
            }
            .sheet(item: $store.removedAppLeftoverPlan) { plan in
                RemovedAppLeftoverSheet(
                    plan: plan,
                    onCancel: { store.cancelRemovedAppLeftovers() },
                    onConfirm: { edited in Task { await store.confirmRemovedAppLeftovers(edited) } }
                )
            }
            .sheet(item: $store.scheduledCleanPreview) { preview in
                ScheduledCleanPreviewSheet(
                    preview: preview,
                    onNotNow: { store.closeScheduledCleanPreview() },
                    onClean: { store.confirmScheduledCleanPreview(reduceMotion: reduceMotion) }
                )
            }
            .sheet(item: $store.selfUninstall) { model in
                SelfUninstallSheet(store: store, model: model, hadFullDiskAccess: store.hasFullDiskAccess)
            }
    }

    /// Hairline between the flush sidebar and the detail column, matching the
    /// separator NavigationSplitView used to draw.
    private var sidebarDivider: some View {
        Rectangle()
            .fill(AppColors.borderSubtle)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
            .id(appearanceModeRaw)
    }

    private var detailColumn: some View {
        tabContent
            .frame(minWidth: 600, minHeight: 400)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .detailColumnCompactTop()
    }

    private func scanIfNeeded() async {
        guard isLifecycleActive, !isRunningPreview else { return }
        // A grant that came with macOS's "Quit & Reopen" is only visible here, on
        // the first launch after it. Land on the Overview so the unlocked figures
        // fill in where the user can see them.
        let accessJustGranted = store.consumeFullDiskAccessGrant()
        if accessJustGranted {
            store.selectedTab = .overview
        }
        // One step at a time: App Caches and Dev Tools, then Large Files, apps and
        // leftovers. A scan the menu bar already started is waited on, not restarted,
        // and steps that already have results in this session are skipped.
        store.startScansOnOpen(accessJustGranted: accessJustGranted)
    }

    /// Runs any past-due scheduled clean before the first scan so the UI reflects
    /// the post-clean state. The app's activation handler may have started that
    /// clean first; this call then waits for it to end before the scans start.
    private func runStartupMaintenance() async {
        guard isLifecycleActive, !isRunningPreview, !isRunningAsTestHost else { return }
        await ScheduledCleaningRegistrar.shared.runGracefulActivationSweepIfPastDue()
        await scanIfNeeded()
    }

    private func completeInteractiveSafeCleanupCelebration() {
        if reduceMotion {
            store.dismissInteractiveSafeCleanupCelebration()
            diskStore.refresh()
            return
        }

        withAnimation(.easeInOut(duration: 0.35)) {
            store.dismissInteractiveSafeCleanupCelebration()
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            diskStore.refresh(animation: .easeInOut(duration: 0.6))
        }
    }

    private func completeDeletionSummary() {
        if reduceMotion {
            store.dismissManualDeletionSession()
            store.lastDeletionReport = nil
            diskStore.refresh()
            return
        }

        withAnimation(.easeInOut(duration: 0.35)) {
            store.dismissManualDeletionSession()
            store.lastDeletionReport = nil
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            diskStore.refresh(animation: .easeInOut(duration: 0.6))
        }
    }

    private func completeOnboardingCelebration() {
        pendingOnboardingCelebration = false
        store.onboardingCelebrationMovedToTrashBytes = nil
        diskStore.refresh()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                AppBrandMark()
                    .padding(.top, SidebarLayout.topContentInset)
                    .padding(.bottom, recapInSidebar == nil ? AppStyle.Spacing.large : AppStyle.Spacing.small)

                // The year recap's file, while the year turns (see YearRecapSidebar).
                if let recap = recapInSidebar {
                    YearRecapSidebarCard(
                        recap: recap,
                        action: { recapStore.open(recap) },
                        onDismiss: {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                recapStore.dismissFromSidebar(recap)
                            }
                        }
                    )
                        .padding(.bottom, AppStyle.Spacing.small)
                }

                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    navRow(.overview)
                    sidebarSectionLabel("Clean")
                    ForEach(PurgeStore.Tab.cleanTabs) { navRow($0) }
                    sidebarSectionLabel("Review")
                    ForEach(PurgeStore.Tab.reviewTabs) { navRow($0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppStyle.Spacing.small)

            Spacer(minLength: AppStyle.Spacing.medium)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                ForEach(PurgeStore.Tab.utilityTabs) { navRow($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppStyle.Spacing.small)
            .padding(.bottom, AppStyle.Spacing.xSmall)

            SidebarSummaryView()
        }
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .frame(width: SidebarLayout.width)
        .background(alignment: .top) {
            if let recap = recapInSidebar {
                YearRecapSidebarWash(recap: recap)
            }
        }
        .background(AppColors.surfaceCard)
        .sidebarCompactTop()
        .task {
            await recapStore.refresh()
            // The recap the sidebar offers is made ready now, so opening it
            // later has nothing left to set up.
            if let recap = recapStore.seasonalRecap(), !isRunningPreview, !isRunningAsTestHost {
                await YearRecapWarmUp.run(recap, diskBytes: diskStore.totalDiskBytes)
            }
        }
    }

    private var recapInSidebar: YearRecap? { recapStore.seasonalRecap() }

    private func navRow(_ tab: PurgeStore.Tab) -> some View {
        AppNavRow(
            title: tab.displayName,
            systemImage: tab.icon,
            isSelected: store.selectedTab == tab,
            accessory: navAccessory(for: tab),
            action: { store.selectedTab = tab }
        )
    }

    /// Groups the scan tabs by what Purge may do with what they find.
    private func sidebarSectionLabel(_ title: String) -> some View {
        Text(LocalizedStringKey(title))
            .font(AppStyle.Typography.metadata.weight(.semibold))
            .foregroundStyle(AppColors.textTertiary)
            .padding(.horizontal, SidebarLayout.navRowInnerPadding)
            .padding(.top, AppStyle.Spacing.small)
            .padding(.bottom, AppStyle.Spacing.xxxSmall)
            .accessibilityAddTraits(.isHeader)
    }

    /// The same figure the Overview shows for the tab, or a spinner while its scan runs,
    /// so the scan queue's progress is visible from any tab.
    private func navAccessory(for tab: PurgeStore.Tab) -> AppNavRow.Accessory {
        let categories: [OverviewCategory]
        switch tab {
        case .appCaches: categories = [.appCaches]
        case .devTools: categories = [.devTools]
        case .largeFiles: categories = [.largeFiles]
        case .uninstaller: categories = [.apps, .leftovers]
        case .overview, .settings, .about: return .none
        }
        let phases = categories.map(store.overviewPhase(for:))
        // The Uninstaller covers two scans. Once one is redone and the other still
        // waits, the tab is mid-rescan, not finished with half a figure.
        let isMidRescan = phases.contains(.waiting) && phases.contains { $0 != .waiting }
        if phases.contains(.scanning) || isMidRescan {
            return .progress
        }
        let breakdown = store.overviewBreakdown(
            totalBytes: diskStore.totalDiskBytes,
            freeBytes: diskStore.freeDiskBytes
        )
        let bytes = categories.reduce(Int64(0)) { $0 + breakdown.bytes(for: $1) }
        guard bytes > 0 else { return .none }
        let isDimmed = categories.contains(where: store.isShowingRecordedFigure(for:))
        return .value(formatStorageBytes(bytes), isDimmed: isDimmed)
    }

    /// Shared overlaid header so `AnimatedPageTitle` stays mounted across tab switches.
    /// About reserves matching space in its `safeAreaBar` (invisible) so cards still blur.
    private var tabContent: some View {
        ZStack(alignment: .top) {
            ZStack {
                AppColors.surfaceBase
                    .ignoresSafeArea()

                tabBody
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            selectedPageHeader
        }
        .background(AppColors.surfaceBase)
    }

    // Deliberately a plain `switch`, i.e. the incoming tab is built fresh. Keeping
    // visited tabs mounted in a ZStack and toggling opacity was tried and measured: it
    // helped the first few switches but was a net regression (p95 33ms → 50ms with all
    // tabs mounted, 41ms with just the two scan tabs), because a mounted tab still
    // re-evaluates its body on every store publish. Don't re-propose it without new
    // measurements.
    @ViewBuilder
    private var tabBody: some View {
        switch store.selectedTab {
        case .overview:
            overviewTabBody
        case .about:
            aboutTabBody
        // App Caches and Dev Tools work without Full Disk Access (limited scans). Large Files
        // and the uninstaller need it and show `LockedFeatureView` until it is granted.
        case .appCaches:
            appCachesTabBody
        case .devTools:
            devToolsTabBody
        case .largeFiles:
            largeFilesTabBody
        case .uninstaller:
            uninstallerTabBody
        case .settings:
            settingsTabBody
        }
    }

    @ViewBuilder
    private var uninstallerTabBody: some View {
        Group {
            if store.hasFullDiskAccess {
                UninstallView()
            } else {
                LockedFeatureView(feature: .uninstaller)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .underDetailPageHeader(includesSubtitle: store.hasFullDiskAccess)
    }

    @ViewBuilder
    private var settingsTabBody: some View {
        Group {
            if #available(macOS 26.0, *) {
                settingsScrollView
                    .detailPageScrollEdge(title: String(localized: "Settings"))
            } else {
                settingsScrollView
                    .underDetailPageHeader(includesSubtitle: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var settingsScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                SettingsView(showsPageHeader: false, usesExternalScrollContainer: true)
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.surfaceBase)
            // A row another tab sent the user to (#530) comes to the middle.
            // The wait lets the page lay out first, or the scroll lands short.
            .task(id: store.settingsSpotlight) {
                guard let row = store.settingsSpotlight else { return }
                try? await Task.sleep(for: .milliseconds(80))
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                    proxy.scrollTo(row, anchor: .center)
                }
            }
        }
    }

    /// On macOS 26 the scan tabs scroll under the page header's soft edge, so they
    /// hand their scrolling to it.
    private var tabsUseExternalScrollContainer: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    private var appCachesTabBody: some View {
        AppCachesView(
            items: $store.cacheItems,
            isLoading: store.isScanningGeneral || store.isScanningAll || store.isScanQueued(.cachesAndDevTools),
            scanPhase: store.scanPhase,
            usesExternalScrollContainer: tabsUseExternalScrollContainer
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .underDetailPageHeader(includesSubtitle: true)
        .task(id: isLifecycleActive) { scanOpenedCacheTab() }
    }

    private func scanOpenedCacheTab() {
        guard isLifecycleActive, !isRunningPreview else { return }
        store.requestCacheScanForOpenedTab()
    }

    private var devToolsTabBody: some View {
        DevToolsView(
            isLoading: store.isScanningDeveloper || store.isScanningAll,
            scanPhase: store.scanPhase,
            usesExternalScrollContainer: tabsUseExternalScrollContainer
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .underDetailPageHeader(includesSubtitle: true)
        .task(id: isLifecycleActive) { scanOpenedCacheTab() }
    }

    @ViewBuilder
    private var largeFilesTabBody: some View {
        Group {
            if !store.hasFullDiskAccess {
                LockedFeatureView(feature: .largeFiles)
            } else {
                LargeFilesView(
                    isLoading: store.isScanningLargeFiles,
                    onScan: { store.requestScan(.largeFiles) },
                    searchQuery: $largeFilesSearchQuery
                )
            }
        }
        .underDetailPageHeader(includesSubtitle: store.hasFullDiskAccess)
        // Keyed on access so granting it while this tab is open starts the scan.
        // Goes through the queue, so it runs next rather than beside another scan.
        .task(id: store.hasFullDiskAccess) {
            guard !isRunningPreview else { return }
            store.requestScanIfNeeded(.largeFiles)
        }
    }

    @ViewBuilder
    private var overviewTabBody: some View {
        Group {
            if #available(macOS 26.0, *) {
                overviewScrollView
                    .detailPageScrollEdge(title: overviewPageTitle, includesSubtitle: !isOnEverythingElsePage)
            } else {
                overviewScrollView
                    .underDetailPageHeader(includesSubtitle: !isOnEverythingElsePage)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The Overview tab is two pages: the summary, and Everything else opened (#220).
    private var overviewScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                switch store.overviewPage {
                case .summary:
                    OverviewView()
                case .everythingElse:
                    EverythingElseView()
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.surfaceBase)
            // A row the finished screen sent the user to (#608) comes to the
            // middle, once the page is laid out, as in Settings.
            .task(id: store.overviewSpotlight) {
                guard let row = store.overviewSpotlight else { return }
                try? await Task.sleep(for: .milliseconds(80))
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                    proxy.scrollTo(row, anchor: .center)
                }
            }
        }
    }

    private var isOnEverythingElsePage: Bool {
        store.selectedTab == .overview && store.overviewPage == .everythingElse
    }

    private var overviewPageTitle: String {
        isOnEverythingElsePage ? String(localized: "Everything else") : String(localized: "Overview")
    }

    @ViewBuilder
    private var aboutTabBody: some View {
        Group {
            if #available(macOS 26.0, *) {
                aboutScrollView
                    .detailPageScrollEdge(title: String(localized: "About"))
            } else {
                aboutScrollView
                    .underDetailPageHeader(includesSubtitle: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var aboutScrollView: some View {
        ScrollView {
            AboutView(showsPageHeader: false, usesExternalScrollContainer: true)
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.surfaceBase)
    }

    private var selectedPageHeader: some View {
        // Periodic so "Scanned 5m ago" on the Overview moves without a store change.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            pageHeader(now: context.date)
        }
    }

    /// Everything else has no title of its own (#159): its header is the way
    /// back on the left and Measure again on the right.
    @ViewBuilder
    private func pageHeader(now: Date) -> some View {
        if isOnEverythingElsePage {
            EverythingElseHeaderBar(now: now)
        } else {
            sectionPageHeader(now: now)
        }
    }

    private func sectionPageHeader(now: Date) -> some View {
        // With the folders link, the line reads "31 apps from 3 folders · 53.4 GB":
        // the link follows the count and the part that changes comes last.
        let folders = appFoldersHeaderLink
        let parts = folders == nil ? nil : installedAppsSubtitleParts
        return AppSectionPageHeader(
            title: store.selectedTab.displayName,
            subtitle: parts?.lead ?? selectedPageSubtitle(now: now),
            subtitleAccessory: parts == nil ? nil : folders,
            subtitleTail: parts.map { String(localized: "· \($0.tail)") }
        ) {
            PageHeaderActionBar(
                tab: store.selectedTab,
                scanSelection: store.scanSelection,
                largeFileSelection: store.largeFileSelection
            )
        }
    }

    /// Only on the apps list, and only when an app comes from a drive or an
    /// added folder (#99). Everyone else sees the subtitle as it always was.
    private var appFoldersHeaderLink: AnyView? {
        guard store.selectedTab == .uninstaller,
              store.uninstallSection == .installedApps,
              !store.installedApps.isEmpty else { return nil }
        let summary = store.appFolderSummary
        guard summary.isWorthShowing else { return nil }
        return AnyView(AppFoldersHeaderLink(summary: summary))
    }

    private func selectedPageSubtitle(now: Date) -> String? {
        switch store.selectedTab {
        case .overview:
            return overviewPageSubtitle(now: now)
        case .appCaches:
            if let saved = lastScanSubtitle(
                showing: [.appCaches],
                step: .cachesAndDevTools,
                isScanning: store.isScanningGeneral || store.isScanningAll,
                now: now
            ) {
                return saved
            }
            return pageSubtitle(count: appCachesSubtitleItemCount, bytes: appCachesSubtitleTotalSize)
        case .devTools:
            if let saved = lastScanSubtitle(
                showing: [.devTools, .simulators, .runtimes, .xcodeComponents, .projects],
                step: .cachesAndDevTools,
                isScanning: store.isScanningDeveloper || store.isScanningProjects || store.isScanningAll,
                now: now
            ) {
                return saved
            }
            if store.isAwaitingFirstDevToolsScan {
                let isScanning = store.isScanningDeveloper || store.isScanningAll
                return ScanStatusPlaceholder.subtitle(
                    for: store.scanWaitStatus(for: .cachesAndDevTools, isScanning: isScanning),
                    copy: .devTools
                )
            }
            return pageSubtitle(count: devToolsSubtitleItemCount, bytes: devToolsSubtitleTotalSize)
        case .largeFiles:
            guard store.hasFullDiskAccess else { return nil }
            if let lastScan = store.largeFilesLastScan {
                return lastScanSubtitle(savedAt: lastScan.scannedAt, step: .largeFiles, isScanning: store.isScanningLargeFiles, now: now)
            }
            return largeFilesPageSubtitle
        case .uninstaller:
            guard store.hasFullDiskAccess else { return nil }
            let saved: String?
            switch store.uninstallSection {
            case .installedApps:
                saved = lastScanSubtitle(showing: [.apps], step: .apps, isScanning: store.isScanningInstalledApps, now: now)
            case .leftovers:
                saved = lastScanSubtitle(showing: [.leftovers], step: .leftovers, isScanning: store.isScanningOrphans, now: now)
            case .commandLineTools:
                saved = lastScanSubtitle(
                    showing: [.commandLineTools],
                    step: .commandLineTools,
                    isScanning: store.isScanningCommandLineTools,
                    now: now
                )
            }
            return saved ?? uninstallerPageSubtitle
        case .settings:
            return nil
        case .about:
            return nil
        }
    }

    /// While a tab still shows rows from the last scan (#283), its subtitle dates them
    /// in place of a count of what this scan has found so far.
    private func lastScanSubtitle(
        showing sections: [LastScanSection],
        step: ScanStep,
        isScanning: Bool,
        now: Date
    ) -> String? {
        guard let savedAt = store.lastScanRows.oldestSavedAt(showing: sections) else { return nil }
        return lastScanSubtitle(savedAt: savedAt, step: step, isScanning: isScanning, now: now)
    }

    private func lastScanSubtitle(savedAt: Date, step: ScanStep, isScanning: Bool, now: Date) -> String {
        let age = compactAgoText(from: savedAt, to: now)
        switch store.scanWaitStatus(for: step, isScanning: isScanning) {
        case .scanning, .waiting:
            return String(localized: "From the last scan, \(age) · Checking again…")
        case .notScanned:
            return String(localized: "From the last scan, \(age)")
        }
    }

    /// What the scan queue is doing, or when the Overview's figures were last scanned.
    /// Kept to the active step so it stays one line: each row already says whether
    /// it is up next, and a saved figure's tooltip says when it was measured.
    private func overviewPageSubtitle(now: Date) -> String? {
        if let active = store.scanQueue.active {
            return String(localized: "Scanning \(active.displayName)…")
        }
        if store.isScanningAll {
            return String(localized: "Scanning \(ScanStep.cachesAndDevTools.displayName)…")
        }
        guard let latest = store.scanRecords.values.map(\.completedAt).max() else { return nil }
        return String(localized: "Scanned \(compactAgoText(from: latest, to: now))")
    }

    private func pageSubtitle(count: Int, bytes: Int64) -> String {
        String(localized: "\(count) items · \(formatBytes(bytes)) recoverable")
    }

    /// Mirrors the filtering `LargeFilesView` applies to its list, so the subtitle
    /// counts the rows the user can actually see. The category predicate is shared
    /// through `LargeFileCategoryFilter` rather than restated, because restating it
    /// is how the header once ended up advertising a different list than the one on
    /// screen.
    private var largeFilesVisibleForSubtitle: [LargeFile] {
        let files = store.largeFiles
        return LargeFileCategoryFilter.visibleIndices(
            in: files,
            rawValue: store.largeFileCategoryFilter,
            query: largeFilesSearchQuery,
            duplicates: largeFilesDuplicateIndex,
            installerMinBytes: store.installerSizeFilter.bytes
        ).map { files[$0] }
    }

    private var largeFilesPageSubtitle: String {
        if store.isAwaitingFirstLargeFileScan {
            return ScanStatusPlaceholder.subtitle(
                for: store.scanWaitStatus(for: .largeFiles, isScanning: store.isScanningLargeFiles),
                copy: .largeFiles
            )
        }
        // An empty result after a finished scan is a statement, not a count of
        // zero: the empty state under it says what the scan found instead (#230).
        if !store.hasLargeFileRowsToShow, !store.isScanningLargeFiles, let summary = store.largeFileScanSummary {
            return summary.unreadableRoots.isEmpty
                ? String(localized: "Nothing to review")
                : String(localized: "Scan incomplete")
        }
        let files = largeFilesVisibleForSubtitle
        let bytes = files.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return String(localized: "\(files.count) files · \(formatBytes(bytes)) to review")
    }

    /// Follows the active segment, with one shared shape so the two read the same:
    /// "N units · total size" at rest, and "N units · M selected · selected size"
    /// once anything is ticked.
    private var uninstallerPageSubtitle: String? {
        if store.uninstallSection == .leftovers {
            let items = store.orphanLeftovers
            guard !items.isEmpty else { return nil }
            return uninstallSubtitle(
                count: items.count,
                counted: { String(localized: "\($0) items") },
                totalBytes: items.reduce(Int64(0)) { $0 + $1.sizeBytes },
                selectedCount: store.selectedOrphanCount,
                selectedBytes: store.selectedOrphanBytes,
                measuring: false
            )
        }
        if store.uninstallSection == .commandLineTools {
            let tools = store.commandLineTools
            guard !tools.isEmpty else { return nil }
            return uninstallSubtitle(
                count: tools.standalone.count + tools.managed.count,
                counted: { String(localized: "\($0) tools") },
                totalBytes: tools.totalBytes,
                selectedCount: store.selectedCommandLineToolCount,
                selectedBytes: store.selectedCommandLineToolBytes,
                measuring: false
            )
        }

        if store.installedApps.isEmpty, !store.hasCompletedInstalledAppsScan {
            return ScanStatusPlaceholder.subtitle(
                for: store.scanWaitStatus(for: .apps, isScanning: store.isScanningInstalledApps),
                copy: .apps
            )
        }
        guard let parts = installedAppsSubtitleParts else { return nil }
        return String(localized: "\(parts.lead) · \(parts.tail)")
    }

    private func uninstallSubtitle(
        count: Int,
        counted: (Int) -> String,
        totalBytes: Int64,
        selectedCount: Int,
        selectedBytes: Int64,
        measuring: Bool
    ) -> String {
        let parts = uninstallSubtitleParts(
            count: count,
            counted: counted,
            totalBytes: totalBytes,
            selectedCount: selectedCount,
            selectedBytes: selectedBytes,
            measuring: measuring
        )
        return String(localized: "\(parts.lead) · \(parts.tail)")
    }

    /// The count, and what follows it, kept apart so the App Uninstaller can
    /// put "from 3 folders" between them (#99).
    private func uninstallSubtitleParts(
        count: Int,
        counted: (Int) -> String,
        totalBytes: Int64,
        selectedCount: Int,
        selectedBytes: Int64,
        measuring: Bool
    ) -> (lead: String, tail: String) {
        let lead = counted(count)
        if selectedCount > 0 {
            return (lead, String(localized: "\(selectedCount) selected · \(formatBytes(selectedBytes))"))
        }
        if measuring {
            return (lead, String(localized: "Measuring space\u{2026}"))
        }
        return (lead, formatBytes(totalBytes))
    }

    /// The installed apps' subtitle in two parts, for when the folders link
    /// sits between them.
    private var installedAppsSubtitleParts: (lead: String, tail: String)? {
        guard !store.installedApps.isEmpty else { return nil }
        return uninstallSubtitleParts(
            count: store.installedApps.count,
            counted: { String(localized: "\($0) apps") },
            totalBytes: store.installedApps.reduce(Int64(0)) { $0 + store.removableBytes(for: $1) },
            selectedCount: store.selectedAppIDs.count,
            selectedBytes: store.selectedAppsRemovableBytes,
            // App totals fill in on a background pass; say so rather than show a
            // size that is still climbing.
            measuring: !store.hasMeasuredAllRemovableTotals
        )
    }

    private var appCachesSafetyFilter: SafetyFilter {
        store.safetyFilter(for: .appCaches, saved: SafetyFilter(rawValue: appCachesFilterRaw) ?? .all)
    }

    private var appCachesVisibleItems: [CacheItem] {
        let filter = appCachesSafetyFilter
        return store.cacheItems.filter { store.showsRow($0, under: filter) }
    }

    // With no filter the subtitle quotes the shared totals the sidebar and Overview use.
    private var appCachesSubtitleItemCount: Int {
        appCachesSafetyFilter == .all ? store.appCachesTotals.count : appCachesVisibleItems.count
    }

    private var appCachesSubtitleTotalSize: Int64 {
        appCachesSafetyFilter == .all
            ? store.appCachesTotals.bytes
            : appCachesVisibleItems.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    private var devToolsSafetyFilter: SafetyFilter {
        store.safetyFilter(for: .devTools, saved: SafetyFilter(rawValue: devToolsFilterRaw) ?? .all)
    }

    private var devToolsSubtitleItemCount: Int {
        devToolsSafetyFilter == .all ? store.devToolsTotals.count : devToolsVisibleItemCount
    }

    private var devToolsSubtitleTotalSize: Int64 {
        devToolsSafetyFilter == .all ? store.devToolsTotals.bytes : devToolsVisibleByteSize
    }

    private var devToolsVisibleItemCount: Int {
        let tools = store.devTools.filter(devToolVisible).count
        let sims = store.simulatorDevices.filter { devToolsSafetyFilter.matches($0.safetyInfo) }.count
        let runtimes = store.simulatorRuntimes.filter { devToolsSafetyFilter.matches($0.safetyInfo) }.count
        let components = store.xcodeComponents.filter { devToolsSafetyFilter.matches($0.safetyInfo) }.count
        let artifacts = store.projectGroups.reduce(0) { sum, group in
            sum + group.artifacts.filter(projectArtifactVisible).count
        }
        return tools + sims + runtimes + components + artifacts
    }

    private var devToolsVisibleByteSize: Int64 {
        let tools = store.devTools
            .filter(devToolVisible)
            .reduce(Int64(0)) { $0 + $1.sizeBytes }
        let sims = store.simulatorDevices
            .filter { devToolsSafetyFilter.matches($0.safetyInfo) }
            .reduce(Int64(0)) { $0 + ($1.sizeOnDisk ?? 0) }
        let runtimes = store.simulatorRuntimes
            .filter { devToolsSafetyFilter.matches($0.safetyInfo) }
            .reduce(Int64(0)) { $0 + $1.sizeBytes }
        let components = store.xcodeComponents
            .filter { devToolsSafetyFilter.matches($0.safetyInfo) }
            .reduce(Int64(0)) { $0 + $1.sizeBytes }
        let artifacts = store.projectGroups.reduce(Int64(0)) { sum, group in
            sum + group.artifacts
                .filter(projectArtifactVisible)
                .reduce(Int64(0)) { $0 + $1.sizeBytes }
        }
        return tools + sims + runtimes + components + artifacts
    }

    private func devToolVisible(_ tool: DevTool) -> Bool {
        store.showsRow(tool, under: devToolsSafetyFilter)
    }

    private func projectArtifactVisible(_ artifact: ProjectCacheArtifact) -> Bool {
        store.showsRow(artifact, under: devToolsSafetyFilter)
    }

}

private struct DiskSummaryRefreshModifier: ViewModifier {
    @EnvironmentObject private var store: PurgeStore
    @EnvironmentObject private var diskStore: DiskSummaryStore
    @EnvironmentObject private var trashStore: TrashStore

    func body(content: Content) -> some View {
        content
            .onAppear {
                diskStore.refresh()
                // This view mounts once Full Disk Access is granted, which may be long after
                // TrashStore's first pass ran blind against a trash it could not read.
                Task { await trashStore.refresh(trigger: "content-appear") }
            }
            // The user empties the trash in Finder, comes back, and the numbers update on
            // their own. Purge confirms the outcome without performing it.
            //
            // `scenePhase` is useless for this on macOS: it reports `.active` once at
            // launch and never transitions when another app takes focus (probe-proven),
            // so the app-level notifications are the only signal that actually fires.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                diskStore.markBackgrounded()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task {
                    await trashStore.refresh(trigger: "foreground-return")
                    await diskStore.refreshAfterForegroundReturn()
                    // A Trash figure can come back the same after one folder went in
                    // and another came out. After the reads, so the map takes the
                    // tiles and the new Trash figure together.
                    store.lookForTrashedEverythingElseTiles()
                }
            }
            // An open Everything else folder that changed on disk while the window
            // was closed or minimized is sized again when it shows.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in
                store.everythingElseVisibilityChanged()
            }
            // The trash total moving is the signal that Purge (or Finder) just changed
            // what is on the volume, so the chart is re-read from the same event rather
            // than from each clean path remembering to ask. A folder on the Everything
            // else map that went to the Trash leaves the map from the same event, so
            // its bytes aren't counted in its tile and in the Trash's, and one put
            // back comes back (#527).
            .onChange(of: trashStore.trashBytes) { _ in
                diskStore.refresh()
                store.lookForTrashedEverythingElseTiles()
            }
            .onChange(of: store.isScanningGeneral) { scanning in
                if !scanning { diskStore.refresh() }
            }
            .onChange(of: store.isScanningDeveloper) { scanning in
                if !scanning { diskStore.refresh() }
            }
            .onChange(of: store.isScanningLargeFiles) { scanning in
                if !scanning { diskStore.refresh() }
            }
            // Everything else took new figures: a walk landed, or a folder was
            // sized again because something in it changed (#527). System Data is
            // what the used space leaves after them, so the used space is read
            // again too. Otherwise a folder deleted outright moves its tile down
            // and System Data up by the same amount.
            // The map holds the new figures until this read is back, so it is
            // told which landing the read was for, even when the used space did
            // not move or the read failed.
            .onChange(of: store.everythingElseRefreshLandedCount) { landed in
                Task {
                    await diskStore.refreshAndWait()
                    store.everythingElseVolumeReadFor = max(store.everythingElseVolumeReadFor, landed)
                }
            }
            // After a clean the chart barely moves, which is the point: the bytes are
            // in the trash, still on the volume. The trash total is what changed.
            .onChange(of: store.lastDeletionReport?.id) { _ in
                if let report = store.lastDeletionReport {
                    TrashDebugLog.log(
                        "clean finished: movedToTrash=\(report.bytesMovedToTrash) "
                        + "removedDirectly=\(report.bytesRemovedDirectly) "
                        + "deleted=\(report.deletedItems.count) failed=\(report.failedItems.count)"
                    )
                }
                diskStore.refresh()
            }
    }
}

struct SidebarSummaryView: View {
    @EnvironmentObject var store: PurgeStore
    @EnvironmentObject var trashStore: TrashStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let font = AppStyle.Typography.callout.weight(.medium)

    var body: some View {
        VStack(spacing: AppStyle.Spacing.small) {
            DeletedAppsWatcherNotice()
            if !store.hasFullDiskAccess {
                LimitedScanNotice()
            }
            trashCard
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.bottom, AppStyle.Spacing.small)
    }

    /// What is already in the Trash, as one sentence on its own card. Cleaning moves
    /// files there, so this is the figure that changes after a clean, on every tab; the
    /// Overview covers used and free space. A sentence on a card, not a label and a
    /// value in a row, so it never reads as another tab. Emptying the Trash is the
    /// user's call in Finder, so the card carries no action.
    private var trashCard: some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            Image(systemName: "trash")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppColors.textSecondary)
                .accessibilityHidden(true)
            trashSentence
            Spacer(minLength: 0)
        }
        .font(Self.font)
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.fillSecondary)
        )
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var trashSentence: some View {
        switch trashStore.access {
        case .measuring:
            // The spinner holds the number's place, so the sentence does not jump.
            HStack(spacing: AppStyle.Spacing.xxSmall) {
                trashLoadingIndicator
                Text("in Trash").foregroundStyle(AppColors.textSecondary)
            }
            .accessibilityLabel("Measuring the Trash")
        case .unreadable:
            // No Full Disk Access: the size is genuinely unknown, and a zero would
            // read as an empty Trash.
            Text("Trash size unavailable").foregroundStyle(AppColors.textSecondary)
        case .readable where trashStore.trashBytes <= 0:
            Text("Trash is empty").foregroundStyle(AppColors.textSecondary)
        case .readable:
            (Text(formatBytes(trashStore.trashBytes)).foregroundColor(AppColors.textPrimary).font(AppStyle.Typography.callout.weight(.semibold).numbers)
                + Text(" in Trash").foregroundColor(AppColors.textSecondary))
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: trashStore.trashBytes)
        }
    }

    @ViewBuilder
    private var trashLoadingIndicator: some View {
        if reduceMotion {
            Image(systemName: "clock")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppColors.textSecondary)
                .frame(width: 16, height: 16)
        } else {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.62)
                .frame(width: 16, height: 16)
                .tint(AppColors.textSecondary)
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(makePreviewStore())
        .environmentObject(DiskSummaryStore())
        .environmentObject(TrashStore())
}

private func makePreviewStore() -> PurgeStore {
    let store = PurgeStore()
    store.hasFullDiskAccess = true
    store.cacheItems = [
        CacheItem(
            definitionKey: "safari",
            location: CacheLocation(
                path: URL(fileURLWithPath: "/Users/preview/Library/Caches/com.apple.Safari"),
                sizeBytes: 845_000_000,
                lastModified: Date(),
                folderName: "com.apple.Safari"
            ),
            appName: "Safari",
            safetyInfo: SafetyInfo(
                level: .safe,
                headline: String(localized: "Application caches are safe to remove"),
                explanation: String(localized: "Apps recreate cache files automatically after relaunch."),
                recoverySteps: String(localized: "Reopen the app and continue using it."),
                reinstallCommand: nil
            )
        )
    ]
    return store
}

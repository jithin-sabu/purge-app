import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: PurgeStore
    @EnvironmentObject private var updater: PurgeUpdater
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var prefs = ScheduledCleaningPreferenceStore.shared
    @ObservedObject private var startup = StartupPreferenceStore.shared
    @ObservedObject private var helper = PrivilegedHelperPreferenceStore.shared
    @ObservedObject private var registrar = ScheduledCleaningRegistrar.shared
    @ObservedObject private var history = CleanupHistoryStore.shared
    @ObservedObject private var removedApps = RemovedAppMonitor.shared
    @ObservedObject private var finderService = FinderServicePreference.shared
    @ObservedObject private var language = AppLanguagePreference.shared
    @AppStorage(DevToolsStalenessOption.userDefaultsKey)
    private var devToolsStalenessThresholdRaw = DevToolsStalenessOption.defaultOption.rawValue
    @AppStorage(GitHubPullRequests.userDefaultsKey)
    private var showsPullRequestsFromGitHub = false
    @AppStorage(PermanentDeletionOffer.userDefaultsKey)
    private var offersPermanentDeletion = false
    @AppStorage(ScanOnOpenPreference.userDefaultsKey)
    private var scansOnOpen = true
    /// The flash on a row another tab sent the user to (#530).
    @State private var spotlightLevel = SpotlightLevel.off
    @AppStorage(AppearanceMode.userDefaultsKey)
    private var appearanceModeRaw = AppearanceMode.system.rawValue
    @AppStorage(DeveloperMode.userDefaultsKey)
    private var developerModeEnabled = false
    var showsPageHeader = true
    /// When true, the parent owns scrolling and the macOS 26 progressive scroll-edge blur.
    var usesExternalScrollContainer = false

    @State private var loginItemFailure: LoginItemFailure?
    @State private var isRunningScheduledCleanNow = false
    @State private var scheduledCleanNowMessage: String?
    @State private var showExcludedFoldersSheet = false
    @State private var showAppFoldersSheet = false
    /// Read off the main thread when Settings appears and after each change.
    @State private var appFolders = AppFolderListing()
    @State private var appFolderMessage: String?
    /// Adding and removing share the alert; each says which one failed.
    @State private var appFolderAlertTitle = AppFolderAdding.refusalTitle
    @State private var showScanFoldersSheet = false
    /// The folders Large Files and Developer Projects also walk (#318), read off the
    /// main thread when Settings appears and after each change.
    @State private var scanFolders: [ScanFolders.Entry] = []
    @State private var scanFolderMessage: String?
    @State private var scanFolderAlertTitle = AppFolderAdding.refusalTitle
    @State private var showCleaningHistorySheet = false
    /// Dev Projects' folders and how much of each Spotlight indexed (#560).
    @State private var showSpotlightSheet = false
    @State private var spotlightFolders: [SpotlightIndexCount.Folder] = []
    /// Nil inside: `mdfind` didn't answer. No entry: still counting.
    @State private var spotlightCounts: [String: Int?] = [:]
    @State private var hasListedSpotlightFolders = false
    /// Uninstall… turns red under the pointer.
    @State private var isHoveringUninstall = false
    @State private var showCustomIntervalSheet = false
    /// Session cache of on-disk sizes for excluded paths, keyed by path. No entry
    /// means the size is still loading.
    @State private var excludedPathSizes: [String: ExcludedPathSize] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: showsPageHeader ? AppStyle.Spacing.xLarge : 0) {
                if showsPageHeader {
                    Text("Settings")
                        .font(AppStyle.Typography.pageTitle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Five groups, one line per setting. The longer explanations sit
                // behind an info button beside each title, and the two lists
                // (exclusions, history) open in a sheet.
                VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
                    generalGroup
                    cleaningGroup
                    searchAndBackupsGroup
                    uninstallingGroup
                    updatesAndHistoryGroup
                    uninstallGroup
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        }
        .padding(.horizontal, settingsHorizontalContentInset)
        .padding(.top, contentTopPadding)
        .padding(.bottom, contentBottomPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(maxHeight: usesExternalScrollContainer ? nil : .infinity, alignment: .topLeading)
        .background(AppColors.surfaceBase)
        .onAppear {
            startup.refreshLoginItemStatus()
            helper.refresh()
            // Changed in System Settings while another page was open (#465).
            language.refresh()
            store.buildFolderBackup.refresh()
        }
        // The user can turn the login item off in System Settings without telling
        // us; re-read on the way back in so the switch isn't stale. The privileged
        // helper is enabled in that same pane, so re-read it here too.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            startup.refreshLoginItemStatus()
            clearLoginItemFailureIfResolved()
            helper.refresh()
            // The language can be changed in System Settings too (#465).
            language.refresh()
        }
        .sheet(isPresented: $showExcludedFoldersSheet) {
            excludedFoldersSheet
        }
        .sheet(isPresented: $showAppFoldersSheet) {
            appFoldersSheet
        }
        .task { await reloadAppFolders() }
        .sheet(isPresented: $showScanFoldersSheet) {
            scanFoldersSheet
        }
        .task { await reloadScanFolders() }
        // Again when the added folders change, which Dev Projects walks too.
        .task(id: scanFolders.map(\.path)) { await reloadSpotlightCounts() }
        .sheet(isPresented: $showSpotlightSheet) {
            spotlightSheet
        }
        .sheet(isPresented: $showCleaningHistorySheet) {
            cleaningHistorySheet
        }
        .onChange(of: devToolsStalenessThresholdRaw) { _ in
            // Through the queue, so it waits its turn behind a running scan.
            store.requestScan(.cachesAndDevTools)
        }
        .onChange(of: showsPullRequestsFromGitHub) { isOn in
            // The scan below may have to wait its turn.
            if !isOn { store.stopAwaitingPullRequests() }
            // The git worktrees card regroups by what GitHub says, or stops.
            store.requestScan(.cachesAndDevTools)
        }
        .alert(
            "Scheduled clean",
            isPresented: Binding(
                get: { scheduledCleanNowMessage != nil },
                set: { if !$0 { scheduledCleanNowMessage = nil } }
            )
        ) {
            Button("OK") { scheduledCleanNowMessage = nil }
        } message: {
            Text(scheduledCleanNowMessage ?? "")
        }
    }

    /// The four states the secure-removal helper can be in. Held as one value so the
    /// status line's icon, tint, message and action stay in lockstep, and so the
    /// layout can animate on a single `Equatable` key as the state changes.
    private enum HelperPhase: Equatable {
        case on
        case awaitingApproval
        case failed
        case off
    }

    private var helperPhase: HelperPhase {
        if helper.isEnabled { return .on }
        if helper.needsApproval { return .awaitingApproval }
        if helper.lastRegistrationFailed { return .failed }
        return .off
    }

    // MARK: - General

    private var generalGroup: some View {
        settingsGroup("General") {
            settingsToggleRow(
                title: String(localized: "Keep Purge in the menu bar"),
                caption: menuBarModeCaption,
                captionAnimatesTextChanges: true,
                isOn: Binding(
                    get: { startup.showsMenuBarIcon },
                    set: { shown in
                        // A failed switch leaves the menu bar mode on and the login
                        // row showing, so the warning lands under the row at fault.
                        loginItemFailure = startup.setShowsMenuBarIcon(shown) ? nil : .disable
                    }
                )
            )

            // Both only make sense with an icon to click, so they are not offered
            // without one. Leaving the menu bar turns them off (`setShowsMenuBarIcon`).
            if startup.showsMenuBarIcon {
                Group {
                    settingsSectionDivider

                    settingsToggleRow(
                        title: String(localized: "Launch Purge at login"),
                        caption: String(localized: "Starts quietly in the menu bar."),
                        warning: loginItemFailure?.message,
                        isOn: launchAtLoginBinding
                    )

                    if !startup.statusItemIsHidden {
                        settingsSectionDivider

                        settingsToggleRow(
                            title: String(localized: "Hide Dock icon"),
                            // Only true while the icon is hidden: with it shown, the app
                            // menu is back and ⌘Q quits.
                            caption: startup.hidesDockIcon
                                ? String(localized: "Quit from the menu bar, since ⌘Q won't work.")
                                : nil,
                            info: String(localized: """
                                Purge runs from the menu bar only. Click the menu bar icon to open \
                                this window again. The app menu is gone while the Dock icon is \
                                hidden, so ⌘Q won't quit. Use Quit in the menu bar dropdown.
                                """),
                            captionAnimatesTextChanges: true,
                            isOn: hideDockIconBinding
                        )
                    }
                }
                .transition(.opacity)
            }

            settingsSectionDivider

            settingsToggleRow(
                title: String(localized: "Scan when Purge opens"),
                caption: scansOnOpen ? nil : String(localized: "Each category scans when you open its tab."),
                info: String(localized: """
                    When this is off, Purge opens with the results of your last scan. The menu bar \
                    icon scans when you click it, and Scan Everything still scans every category. \
                    Scheduled cleans don't change.
                    """),
                captionAnimatesTextChanges: true,
                isOn: $scansOnOpen
            )

            settingsSectionDivider

            settingsControlRow(title: String(localized: "Appearance")) {
                HStack(alignment: .top, spacing: AppStyle.Spacing.medium) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        AppearanceOptionButton(
                            mode: mode,
                            isSelected: currentAppearanceMode == mode
                        ) {
                            appearanceModeRaw = mode.rawValue
                        }
                    }
                }
            }

            settingsSectionDivider

            // No caption: the text on screen already shows the language (#465).
            settingsPickerRow(
                title: String(localized: "Language"),
                info: String(localized: """
                    Changes the language of Purge only. It's the same setting as Purge's \
                    entry under Language & Region > Applications in System Settings. \
                    Purge's layout runs right to left for Arabic only when your Mac itself uses Arabic.
                    """),
                status: languageStatus,
                selection: Binding(
                    get: { language.choice },
                    set: { language.select($0) }
                ),
                options: language.options,
                optionLabel: language.label(for:)
            )
        }
        .animation(scheduleLayoutAnimation, value: startup.showsMenuBarIcon)
    }

    /// Shows from picking a language until Purge relaunches in it. Relaunch Now
    /// waits while a scan, clean, review or uninstall is running.
    private var languageStatus: SettingsRowStatus? {
        guard language.needsRelaunch else { return nil }
        let name = AppLanguagePreference.nativeName(of: language.resolvedLanguage)
        return SettingsRowStatus(
            text: String(localized: "Relaunch Purge to switch to \(name)."),
            tint: AppColors.statusCheckText,
            actionTitle: String(localized: "Relaunch Now"),
            isActionDisabled: store.isReviewingOrCleaning || store.isAnyScanRunning,
            action: { AppRelauncher.relaunch() }
        )
    }

    private var menuBarModeCaption: String {
        startup.showsMenuBarIcon
            ? String(localized: "Keeps running after you close the window.")
            : String(localized: "Quits when you close the window.")
    }

    // MARK: - Cleaning

    private var cleaningGroup: some View {
        settingsGroup("Cleaning") {
            TimelineView(.periodic(from: Date(), by: 60)) { context in
                settingsControlRow(
                    title: String(localized: "Clean automatically"),
                    caption: autoCleanCaption(referenceDate: context.date),
                    info: scheduleSummary,
                    animatesCaptionChanges: true
                ) {
                    HStack(spacing: AppStyle.Spacing.small) {
                        SettingsMenuPicker(
                            selection: frequencySelectionBinding,
                            options: ScheduledCleaningFrequency.allCases,
                            optionLabel: \.displayName,
                            accessibilityTitle: String(localized: "How often")
                        )
                        .disabled(!prefs.isEnabled)

                        Toggle(String(localized: "Clean automatically"), isOn: autoCleanEnabledBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(AppColors.statusSafeText)
                    }
                }
            }
            .sheet(isPresented: $showCustomIntervalSheet) {
                CustomCleaningIntervalSheet(
                    initialAmount: prefs.customIntervalAmount,
                    initialUnit: prefs.customIntervalUnit,
                    onCancel: { showCustomIntervalSheet = false },
                    onConfirm: { amount, unit in
                        prefs.customIntervalAmount = amount
                        prefs.customIntervalUnit = unit
                        prefs.frequency = .custom
                        showCustomIntervalSheet = false
                    }
                )
            }

            if prefs.isEnabled && developerModeEnabled {
                settingsSectionDivider

                runScheduledCleanNowRow
            }

            settingsSectionDivider

            // Off by default (#368). Only the finished screen of a clean the
            // user starts offers it. Scheduled cleans never do.
            settingsToggleRow(
                title: String(localized: "Offer to delete cleaned items permanently"),
                caption: String(
                    localized: "After a clean you start, the finished screen can delete only what that clean moved to the Trash. Needs Full Disk Access."
                ),
                warning: offersPermanentDeletion ? String(localized: "Items deleted this way can't be put back.") : nil,
                isOn: $offersPermanentDeletion
            )

            settingsSectionDivider

            settingsPickerRow(
                title: String(localized: "Projects count as stale after"),
                info: currentDevToolsStalenessOption.description,
                selection: devToolsStalenessSelectionBinding,
                options: DevToolsStalenessOption.allCases,
                optionLabel: \.label
            )

            // Off by default: turning it on sends GitHub the names of the
            // user's repositories (#530). Shown only where `gh` is installed.
            if GitHubPullRequests.isInstalled {
                settingsSectionDivider

                settingsToggleRow(
                    title: String(localized: "Show pull requests from GitHub"),
                    caption: String(
                        localized: "Marks each git worktree merged, closed or still open. Purge asks GitHub with your GitHub CLI (gh), which sends GitHub the names of your repositories."
                    ),
                    isOn: $showsPullRequestsFromGitHub
                )
                .background {
                    RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous)
                        .fill(AppColors.statusSafeText.opacity(Self.spotlightOpacity(spotlightLevel)))
                        .accessibilityHidden(true)
                }
                .id(SettingsSpotlight.pullRequestsFromGitHub)
                .task(id: store.settingsSpotlight) {
                    guard store.settingsSpotlight == .pullRequestsFromGitHub else { return }
                    await flashSpotlight()
                }
            }

            settingsSectionDivider

            settingsLinkRow(
                title: String(localized: "Excluded folders"),
                value: excludedFoldersSummary
            ) {
                showExcludedFoldersSheet = true
            }

            settingsSectionDivider

            // Named for what it answers, like the uninstaller's row (#318).
            settingsLinkRow(
                title: String(localized: "Other folders to scan"),
                caption: String(localized: "Home folders are always scanned. Add a drive or folder."),
                value: scanFoldersSummary
            ) {
                showScanFoldersSheet = true
            }
        }
    }

    /// One line: what it does, and when it next runs.
    private func autoCleanCaption(referenceDate: Date) -> String {
        guard prefs.isEnabled else {
            guard prefs.firstCleanApproved else {
                return String(localized: "Moves Safe items to the Trash on a schedule. The first time, Purge lists them and waits for you.")
            }
            return String(localized: "Moves Safe items to the Trash on a schedule.")
        }
        let next = nextCleanDisplay(referenceDate: referenceDate).primary
        guard prefs.firstCleanApproved else {
            return String(localized: "Moves Safe items to the Trash. Next: \(next). The first time, Purge lists them and waits for you.")
        }
        return String(localized: "Moves Safe items to the Trash. Next: \(next).")
    }

    private var excludedFoldersSummary: String {
        var parts: [String] = []
        let folders = excludedEntries.count
        switch folders {
        case 0: break
        case 1: parts.append(String(localized: "1 folder"))
        default: parts.append(String(localized: "\(folders) folders"))
        }
        // Runtimes have a list of their own, so a runtime alone doesn't read as None (#178).
        let runtimes = store.excludedSimulatorRuntimes.count
        switch runtimes {
        case 0: break
        case 1: parts.append(String(localized: "1 runtime"))
        default: parts.append(String(localized: "\(runtimes) runtimes"))
        }
        return parts.isEmpty ? String(localized: "None") : ListFormatter.localizedString(byJoining: parts)
    }

    // MARK: - Search and backups (#560)

    /// Spotlight and Time Machine in project folders. Purge marks build folders
    /// for Time Machine itself; for Spotlight it can only show the way.
    private var searchAndBackupsGroup: some View {
        settingsGroup("Search and Backups") {
            ObservedBackupController(controller: store.buildFolderBackup) { backup in
                settingsToggleRow(
                    title: String(localized: "Skip build folders in Time Machine"),
                    caption: buildFolderBackupCaption(backup),
                    info: String(localized: """
                        Purge marks the build folders it finds in your projects, like node_modules, \
                        .next and target, so Time Machine skips them. They rebuild from your project \
                        files. While this is on, new ones are marked after each scan. Turning it off \
                        removes only the marks Purge added. Local snapshots still hold the whole \
                        disk, so this doesn't make them smaller.
                        """),
                    warning: buildFolderBackupWarning(backup),
                    captionAnimatesTextChanges: true,
                    isToggleDisabled: backup.isApplying,
                    isOn: Binding(
                        get: { backup.isOn },
                        set: { backup.setOn($0, artifacts: store.projectGroups.flatMap(\.artifacts)) }
                    )
                )
            }

            settingsSectionDivider

            settingsLinkRow(
                title: String(localized: "Spotlight in project folders"),
                caption: String(localized: "Spotlight indexes every change coding tools make."),
                value: spotlightSummary,
                valueIsFigure: true
            ) {
                showSpotlightSheet = true
            }
        }
    }

    private func buildFolderBackupCaption(_ backup: BuildFolderBackupController) -> String {
        guard backup.isOn, let count = backup.listedCount, count > 0 else {
            return String(localized: "Leaves node_modules, target and other build folders out of backups.")
        }
        return String(localized: "\(count) build folders left out of backups.")
    }

    private func buildFolderBackupWarning(_ backup: BuildFolderBackupController) -> String? {
        if let problem = backup.listProblem {
            switch problem {
            case .unreadable:
                return String(localized: "Purge can’t read its list of marked folders, so it leaves every mark as it is.")
            case .notSaved:
                return String(localized: "Purge couldn’t save its list of marked folders. Check that your disk has free space.")
            }
        }
        guard backup.failedToClearCount > 0 else { return nil }
        return String(localized: "Some folders kept their mark. Purge tries again the next time you turn this off.")
    }

    /// "1 file" or "N files", as Cleanup History and Large Files spell them.
    private func fileCountText(_ count: Int) -> String {
        count == 1 ? String(localized: "1 file") : String(localized: "\(count) files")
    }

    private var spotlightSummary: String {
        guard hasListedSpotlightFolders else { return String(localized: "Counting\u{2026}") }
        guard !spotlightFolders.isEmpty else { return String(localized: "No folders") }
        guard spotlightFolders.allSatisfy({ spotlightCounts[$0.path] != nil }) else {
            return String(localized: "Counting\u{2026}")
        }
        // A total missing one folder would read as complete, so any folder
        // Spotlight didn't answer for makes the whole figure unknown. The sheet
        // shows which one.
        let counts = spotlightFolders.compactMap { spotlightCounts[$0.path] ?? nil }
        guard counts.count == spotlightFolders.count else { return String(localized: "Can’t count") }
        return fileCountText(counts.reduce(0, +))
    }

    /// Lists the folders again, then counts each one at the same time. `mdfind`
    /// takes about a second for a folder of 80,000 files.
    private func reloadSpotlightCounts() async {
        let added = scanFolders
        let folders = await Task.detached(priority: .utility) {
            SpotlightIndexCount.projectFolders(added: added)
        }.value
        // A newer load replaced this one while it listed: publish nothing, so
        // an older list can't land after the newer one.
        guard !Task.isCancelled else { return }
        spotlightFolders = folders
        hasListedSpotlightFolders = true
        spotlightCounts = spotlightCounts.filter { path, _ in folders.contains { $0.path == path } }
        await withTaskGroup(of: (String, Int?).self) { group in
            for folder in folders {
                group.addTask { (folder.path, await SpotlightIndexCount.count(in: folder.url)) }
            }
            for await (path, count) in group {
                guard !Task.isCancelled else { break }
                spotlightCounts[path] = .some(count)
            }
        }
    }

    /// Each project folder with its count, and a button that opens Spotlight's
    /// settings with the folder shown in Finder.
    var spotlightSheet: some View {
        spotlightSheet(folders: spotlightFolders, counts: spotlightCounts)
    }

    /// The sheet for `folders`. A render of it in the test host passes its own.
    func spotlightSheet(folders: [SpotlightIndexCount.Folder], counts: [String: Int?]) -> some View {
        settingsSheet(
            title: String(localized: "Spotlight in project folders"),
            caption: String(localized: """
                Spotlight indexes every file in these folders, and coding tools rewrite them all day. \
                Purge can\u{2019}t change Spotlight\u{2019}s settings for you. Click Open Search Privacy, \
                click Search Privacy in System Settings, then drag the folder from Finder into the list.
                """),
            onDone: { showSpotlightSheet = false }
        ) {
            EmptyView()
        } content: {
            InsetCard {
                if folders.isEmpty {
                    Text("No project folders found.")
                        .font(scheduleStatusSecondaryFont)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(AppStyle.Spacing.medium)
                } else {
                    ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                        if index > 0 {
                            settingsSectionDivider
                        }
                        spotlightFolderRow(folder, count: counts[folder.path])
                    }
                }
            }
        }
    }

    private func spotlightFolderRow(_ folder: SpotlightIndexCount.Folder, count: Int??) -> some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                Text(folder.name)
                    .font(scheduleStatusPrimaryFont)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)

                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .font(AppStyle.Typography.micro.weight(.regular).monospaced())
                    .foregroundStyle(AppColors.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: AppStyle.Spacing.small)

            switch count {
            case .some(.some(let files)):
                excludedSizeText(files == 0 ? String(localized: "Not indexed") : fileCountText(files))
            case .some(.none):
                excludedSizeText(String(localized: "Can\u{2019}t count"))
                    .help(String(localized: "Spotlight didn\u{2019}t answer for this folder."))
            case .none:
                SkeletonBar(width: 56, height: 12)
                    .shimmering()
            }

            Button {
                SpotlightIndexCount.openSearchPrivacy(showing: folder.url)
            } label: {
                Text("Open Search Privacy")
            }
            .buttonStyle(.purge(.secondary, size: .small))
            // The count beside it gives way first.
            .fixedSize()
            .help(String(localized: "Shows \(folder.name) in Finder and opens Spotlight in System Settings."))
        }
        .padding(AppStyle.Spacing.medium)
    }

    // MARK: - Uninstalling

    private var uninstallingGroup: some View {
        settingsGroup("Uninstalling") {
            settingsToggleRow(
                title: String(localized: "Uninstall from Finder's right-click menu"),
                info: finderServiceCaption,
                warning: finderService.flushFailed ? finderServiceFlushWarning : nil,
                isToggleDisabled: finderService.isApplying,
                isOn: Binding(
                    get: { finderService.isEnabled },
                    set: { enabled in Task { await finderService.setEnabled(enabled) } }
                )
            )
            // The same switch lives in System Settings, so read it again each time
            // this page comes into view.
            .onAppear { finderService.refresh() }

            settingsSectionDivider

            // Named for what it answers, so nobody has to open it to learn what
            // it is for (#99).
            settingsLinkRow(
                title: String(localized: "Where Purge looks for apps"),
                caption: String(localized: "Applications, drives you plug in, and folders you add."),
                value: appFoldersSummary
            ) {
                showAppFoldersSheet = true
            }

            settingsSectionDivider

            // A watcher macOS blocked or that stopped misses every removal in
            // silence, so its state shows under the title, with the one fix.
            settingsToggleRow(
                title: String(localized: "Review leftovers when an app is deleted"),
                info: deletedAppsCaption,
                status: deletedAppsStatus,
                isOn: Binding(
                    get: { removedApps.isEnabled },
                    set: { removedApps.setEnabled($0) }
                )
            )
            .onAppear { removedApps.refreshAgentStatus() }

            settingsSectionDivider

            // A switch, like every other setting, so the control never changes shape
            // between states. Turning it on registers the helper (which then waits on
            // approval in System Settings); turning it off unregisters it.
            settingsToggleRow(
                title: Self.accountIsAdministrator
                    ? String(localized: "Remove admin-locked apps without a password")
                    : String(localized: "Remove admin-locked apps"),
                info: helperCaption,
                status: helperStatus,
                isOn: helperEnabledBinding
            )
        }
    }

    private var deletedAppsStatus: SettingsRowStatus? {
        // The switch already says on or off; a line only appears when the
        // watcher needs a fix.
        let health = removedApps.watcherHealth
        switch health {
        case .off, .checking, .running:
            return nil
        case .needsApproval, .notRunning, .failedToStart:
            return SettingsRowStatus(
                text: deletedAppsStatusMessage(health),
                tint: AppColors.statusCheckText,
                showsProgress: removedApps.isRestartingWatcher,
                actionTitle: health.fixTitle.map { removedApps.isRestartingWatcher ? String(localized: "Restarting…") : $0 },
                isActionDisabled: removedApps.isRestartingWatcher,
                action: { removedApps.fixWatcher() }
            )
        }
    }

    private var helperStatus: SettingsRowStatus? {
        // As for the watcher: no line while all is well.
        switch helperPhase {
        case .off, .on:
            return nil
        case .awaitingApproval:
            return SettingsRowStatus(
                text: helperStatusMessage,
                tint: AppColors.statusCheckText,
                actionTitle: String(localized: "Open System Settings"),
                action: { helper.openApprovalSettings() }
            )
        case .failed:
            return SettingsRowStatus(text: helperStatusMessage, tint: AppColors.statusCheckText)
        }
    }

    // MARK: - Uninstall

    /// Uninstall Purge (#330), last, under everything it would turn off. A plain
    /// card and a secondary button like the rest of Settings; the red button is
    /// in the sheet it opens, which asks before anything happens.
    private var uninstallGroup: some View {
        settingsGroup("Uninstall") {
            settingsControlRow(
                title: String(localized: "Uninstall Purge"),
                caption: String(localized: "Turns off background items and moves Purge to the Trash.")
            ) {
                Button {
                    store.presentSelfUninstall()
                } label: {
                    Label(String(localized: "Uninstall…"), systemImage: "trash")
                }
                .buttonStyle(.purge(isHoveringUninstall ? .destructive : .secondary))
                .onHover { isHoveringUninstall = $0 }
            }
        }
    }

    // MARK: - Updates and history

    private var updatesAndHistoryGroup: some View {
        settingsGroup("Updates and History") {
            settingsToggleRow(
                title: String(localized: "Check for updates automatically"),
                info: updatesSummary,
                isOn: automaticUpdateChecksBinding
            )

            settingsSectionDivider

            settingsToggleRow(
                title: String(localized: "Install updates automatically"),
                info: automaticInstallSummary,
                isToggleDisabled: !updater.allowsAutomaticUpdates,
                isOn: automaticUpdateDownloadsBinding
            )

            settingsSectionDivider

            // Ticks each minute so "Today" turns into "Yesterday" past midnight.
            TimelineView(.periodic(from: Date(), by: 60)) { context in
                settingsLinkRow(
                    title: String(localized: "Cleaning history"),
                    value: lastCleanSummary(referenceDate: context.date),
                    valueIsFigure: true
                ) {
                    showCleaningHistorySheet = true
                }
            }
        }
    }

    /// The same figure the History sheet shows for the entry: trashed plus
    /// permanently deleted bytes, the measured gain for the Apple Intelligence
    /// models, or what removed iCloud downloads freed. The last two move nothing
    /// to the Trash.
    private func lastCleanSummary(referenceDate: Date) -> String {
        guard let latest = history.archive.entries.first else {
            return String(localized: "None yet")
        }
        let relative = relativeDateText(for: latest.date, referenceDate: referenceDate)
        let removedNothing: Bool
        switch latest.kind {
        case nil:
            removedNothing = latest.bytesMovedToTrash + latest.bytesDeletedPermanently == 0
        case .appleIntelligenceModels?, .iCloudDownloadsRemoved?:
            removedNothing = false
        case .movedToAnotherDrive?:
            removedNothing = latest.deletedItems.isEmpty
        }
        guard !removedNothing else {
            return String(localized: "Last: nothing moved, \(relative)")
        }
        let figure = CleanupHistorySummaryRow(entry: latest).primaryFigure
        return String(localized: "Last: \(figure), \(relative)")
    }

    /// Verification affordance: runs the real scheduled-clean pipeline now (same
    /// safe rules and staleness thresholds) so users don't have to wait out a full
    /// interval to confirm automatic cleaning works.
    private var runScheduledCleanNowRow: some View {
        settingsControlRow(
            title: String(localized: "Test the schedule"),
            caption: String(localized: "Runs a scheduled clean now. It counts as this period's clean.")
        ) {
            runScheduledCleanNowButton
        }
    }

    private var runScheduledCleanNowButton: some View {
        Button(action: runScheduledCleanNow) {
            HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                if isRunningScheduledCleanNow {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(isRunningScheduledCleanNow ? LocalizedStringKey("Cleaning…") : LocalizedStringKey("Run now"))
            }
        }
        .buttonStyle(.purge(.secondary))
        .disabled(isRunningScheduledCleanNow || store.isDeleting)
    }

    private func runScheduledCleanNow() {
        guard !isRunningScheduledCleanNow else { return }
        isRunningScheduledCleanNow = true
        Task {
            let summary = await ScheduledCleaningRegistrar.shared.runScheduledCleanNow()
            isRunningScheduledCleanNow = false
            // The first clean's list is on screen and says what happens next.
            guard summary?.awaitsApproval != true else { return }
            scheduledCleanNowMessage = Self.scheduledCleanNowMessage(for: summary)
        }
    }

    /// What the Run now alert says. Each way a run can end with nothing moved has
    /// its own line, so "nothing matched" is only said when that is what happened (#173).
    static func scheduledCleanNowMessage(
        for summary: PurgeStore.ScheduledCleaningSummary?
    ) -> String {
        guard let summary else {
            return String(localized: "Auto-clean is off, so nothing ran. Turn it on and try again.")
        }
        if summary.skippedForAnotherClean {
            return String(localized: "Purge is already cleaning, or a review is open. Wait for it to finish, then try again.")
        }
        if summary.failed {
            return String(localized: "The clean couldn't finish, so nothing was moved. Try again in a moment.")
        }
        if summary.movedNothingWithCacheInUse {
            return String(localized: "Nothing moved. Something safe to clean was in use, or Purge couldn't check it.")
        }
        if summary.deletedCount == 0 {
            return String(localized: """
            Nothing matched your safe settings right now — the schedule is working, there just \
            wasn't anything safe to clean yet.
            """)
        }
        return String(localized: "Moved \(summary.deletedCount) items to Trash, about \(formatBytes(summary.bytesMovedToTrash)). Empty the trash to reclaim the space.")
    }

    // MARK: - Sheets

    /// Scans skip these folders and everything inside them. Purely subtractive:
    /// un-excluding only restores eligibility when the path still passes the normal
    /// allowlist gate.
    var excludedFoldersSheet: some View {
        settingsSheet(
            title: String(localized: "Excluded folders"),
            caption: String(localized: "Scans skip these folders and everything inside them. You can also right-click a scan result and choose Exclude from scans."),
            onDone: { showExcludedFoldersSheet = false }
        ) {
            Button(action: chooseFoldersToExclude) {
                Label("Add folder\u{2026}", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.purge(.secondary))
        } content: {
            let entries = excludedEntries
            let runtimes = store.excludedSimulatorRuntimes
            InsetCard {
                if entries.isEmpty && runtimes.isEmpty {
                    Text("Nothing excluded")
                        .font(scheduleStatusPrimaryFont)
                        .foregroundStyle(AppColors.textSecondary)
                        .padding(AppStyle.Spacing.medium)
                } else {
                    ForEach(Array(entries.enumerated()), id: \.element.path) { index, entry in
                        if index > 0 {
                            settingsSectionDivider
                        }
                        excludedPathRow(entry: entry)
                    }

                    // Runtimes have no fixed path, so they are listed by name and
                    // build after the folders (#178).
                    ForEach(Array(runtimes.enumerated()), id: \.element.imageID) { index, runtime in
                        if index > 0 || !entries.isEmpty {
                            settingsSectionDivider
                        }
                        excludedRuntimeRow(runtime)
                    }

                    settingsSectionDivider

                    excludedTotalRow(entries: entries, runtimes: runtimes)
                }
            }
        }
    }

    /// Where the uninstaller lists apps from (#99): the two Applications folders,
    /// each drive's, and folders the user adds.
    var appFoldersSheet: some View {
        appFoldersSheet(listing: appFolders)
    }

    /// The sheet for `listing`. A render of it in the test host passes its own,
    /// since a sheet's state can't be set from outside.
    func appFoldersSheet(listing: AppFolderListing) -> some View {
        settingsSheet(
            title: String(localized: "Where Purge looks for apps"),
            caption: String(localized: "Purge lists apps from these folders. When you plug in a drive, the Applications folder at its top is added for as long as the drive stays connected."),
            onDone: { showAppFoldersSheet = false }
        ) {
            Button(action: chooseAppFolder) {
                Label("Add folder\u{2026}", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.purge(.secondary))
        } content: {
            InsetCard {
                ForEach(Array(listing.rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        settingsSectionDivider
                    }
                    appFolderRow(row)
                }
            }
        }
        .alert(
            appFolderAlertTitle,
            isPresented: Binding(
                get: { appFolderMessage != nil },
                set: { if !$0 { appFolderMessage = nil } }
            )
        ) {
            Button("OK") { appFolderMessage = nil }
        } message: {
            Text(appFolderMessage ?? "")
        }
        // A drive may have come or gone since Settings opened.
        .task { await reloadAppFolders() }
    }

    /// The folders Large Files and Developer Projects walk besides the home folders
    /// (#318).
    var scanFoldersSheet: some View {
        scanFoldersSheet(entries: scanFolders)
    }

    /// The sheet for `entries`. A render of it in the test host passes its own.
    func scanFoldersSheet(entries: [ScanFolders.Entry]) -> some View {
        settingsSheet(
            title: String(localized: "Other folders to scan"),
            caption: String(localized: "Purge already scans your home folders. Add an external drive or another folder to scan it too."),
            onDone: { showScanFoldersSheet = false }
        ) {
            Button(action: chooseScanFolder) {
                Label("Add folder\u{2026}", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.purge(.secondary))
        } content: {
            InsetCard {
                if entries.isEmpty {
                    Text("No folders added.")
                        .font(scheduleStatusSecondaryFont)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(AppStyle.Spacing.medium)
                } else {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 {
                            settingsSectionDivider
                        }
                        folderRow(
                            name: entry.name,
                            path: entry.path,
                            status: scanFolderStatus(entry),
                            isAvailable: entry.isAvailable,
                            statusHelp: entry.refusal.map { ScanFolderAdding.message(for: $0) },
                            remove: (
                                label: String(localized: "Remove \(entry.name) from the list"),
                                help: String(localized: "Stop looking in \(entry.name)."),
                                action: { removeScanFolder(entry) }
                            )
                        )
                    }
                }
            }
        }
        .alert(
            scanFolderAlertTitle,
            isPresented: Binding(
                get: { scanFolderMessage != nil },
                set: { if !$0 { scanFolderMessage = nil } }
            )
        ) {
            Button("OK") { scanFolderMessage = nil }
        } message: {
            Text(scanFolderMessage ?? "")
        }
        // A drive may have come or gone since Settings opened.
        .task { await reloadScanFolders() }
    }

    /// Recent cleanup activity, so scheduled cleans are visible in the app instead
    /// of only in a passing notification. A clean's details open inside the same
    /// sheet (#507).
    var cleaningHistorySheet: some View {
        CleanupHistorySheet(
            onDone: { showCleaningHistorySheet = false },
            onClear: {
                history.clear()
                CleanupLedgerStore.shared.clear(
                    keepingTotal: store.totalMovedToTrashBytes,
                    firstSeenAt: UserDefaults.standard.object(forKey: FirstRunGate.firstSeenAtKey) as? Date
                )
                // The recaps are read from the ledger, so they go with it,
                // at once and not when the next read gets round to it.
                YearRecapStore.shared.forget()
                Task { await YearRecapStore.shared.refresh() }
            },
            onOpenRecap: { recap in
                // One sheet at a time: History closes, then the recap opens.
                showCleaningHistorySheet = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    YearRecapStore.shared.open(recap)
                }
            }
        )
    }

    /// A titled sheet with a scrolling list, an action at the top, and Done.
    private func settingsSheet<Action: View, Content: View>(
        title: String,
        caption: String?,
        onDone: @escaping () -> Void,
        @ViewBuilder action: () -> Action,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
                HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
                    Text(LocalizedStringKey(title))
                        .font(AppStyle.Typography.sectionTitle)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    action()
                }

                // Full width under the title row, so it isn't squeezed beside
                // the button.
                if let caption {
                    Text(LocalizedStringKey(caption))
                        .settingsCaption()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            ScrollView {
                content()
            }

            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .buttonStyle(.purge(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 560, height: 480)
        .background(AppColors.surfaceBase)
    }

    /// Read once: an account's admin membership doesn't change while Settings is
    /// open, and the lookup reads the directory service.
    private static let accountIsAdministrator = AdministratorMembership.currentUserIsAdministrator()

    private var helperCaption: String {
        let caption = String(localized: """
        Some apps are installed under an administrator and can't be moved to the Trash on their \
        own, and neither can the files a finished macOS update leaves behind. Purge asks you to \
        enable its secure removal helper only when something needs it. Items still go to the \
        Trash, and you can turn it off here at any time.
        """)
        // A standard account is asked for an administrator's password on every
        // removal, so the switch can't promise "without a password" (#314).
        guard !Self.accountIsAdministrator else { return caption }
        return caption + " " + String(localized: "Your account isn't an administrator, so Purge asks for an administrator's name and password each time.")
    }

    /// The switch reads on for both `.on` and `.awaitingApproval`: once the user asks
    /// for the helper, its intent stays on while System Settings approval is pending,
    /// and turning the switch back off during that wait cancels the request.
    private var helperEnabledBinding: Binding<Bool> {
        Binding(
            get: { helper.isEnabled || helper.needsApproval },
            set: { helper.setEnabled($0) }
        )
    }

    private var helperStatusMessage: String {
        switch helperPhase {
        case .on:
            return String(localized: "On. Admin-locked apps can be moved to the Trash without a password.")
        case .awaitingApproval:
            return String(localized: "Approval is still needed in System Settings.")
        case .failed:
            return String(localized: "Setup didn't complete. Turn it on again to retry.")
        case .off:
            return String(localized: "Off. Purge will ask for approval the first time an app needs it.")
        }
    }

    private var currentAppearanceMode: AppearanceMode {
        AppearanceMode(rawValue: appearanceModeRaw) ?? .system
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { startup.launchesAtLogin },
            set: { newValue in
                loginItemFailure = startup.setLaunchesAtLogin(newValue)
                    ? nil
                    : (newValue ? .enable : .disable)
            }
        )
    }

    /// The warning outlives the attempt that caused it, so it has to go once the
    /// user has fixed things in System Settings, or it sits under a switch that
    /// now shows the state they asked for.
    private func clearLoginItemFailureIfResolved() {
        switch loginItemFailure {
        case .enable where startup.launchesAtLogin, .disable where !startup.launchesAtLogin:
            loginItemFailure = nil
        case .enable, .disable, nil:
            break
        }
    }

    private var hideDockIconBinding: Binding<Bool> {
        Binding(
            get: { startup.hidesDockIcon },
            set: { startup.setHidesDockIcon($0) }
        )
    }

    /// The setting is saved, but Finder reads it through a cache Purge could
    /// not clear, so the menu lags until macOS rebuilds it at login.
    private var finderServiceFlushWarning: String {
        String(localized: "Saved, but Finder may keep showing the old state until you log out and back in.")
    }

    private var finderServiceCaption: String {
        String(localized: """
        Right-click an app in Finder and choose Uninstall with Purge. Purge opens \
        with that app and everything it left behind, ready to review. macOS keeps \
        this off until you turn it on here, or under System Settings > Keyboard > \
        Keyboard Shortcuts > Services. Dropping an app on Purge's Dock icon does \
        the same and needs no setup.
        """)
    }

    private var deletedAppsCaption: String {
        String(localized: """
        When an app leaves one of its folders, like dragging it to the Trash in Finder, \
        Purge opens with the files it left behind, even if Purge was quit. Nothing \
        moves until you confirm. A small background watcher stays on while this is \
        enabled; you can turn it off here at any time.
        """)
    }

    private func deletedAppsStatusMessage(_ health: WatcherHealth) -> String {
        switch health {
        case .off:
            return String(localized: "Off. Apps deleted outside Purge are not noticed.")
        case .checking:
            return String(localized: "Checking the background watcher.")
        case .running:
            return String(localized: "On. Purge is watching for deleted apps.")
        case .notRunning:
            // A restart that does not stick means something outside Purge stops
            // the watcher, so point at the switch macOS keeps for it.
            return (health.problemMessage ?? "")
                + String(localized: " If it stops again, check that Purge is switched on under Login Items in System Settings.")
        case .needsApproval, .failedToStart:
            return health.problemMessage ?? ""
        }
    }

    private var updatesSummary: String {
        String(localized: """
        Purge checks once a day. When automatic installs are off, a new version opens the \
        update window. Every download is signature-checked.
        """)
    }

    private var automaticInstallSummary: String {
        String(localized: """
        New versions download in the background and install when Purge quits, or right away \
        with Restart to Update in the Purge menu. When this is off, nothing is installed \
        without your confirmation.
        """)
    }

    private var automaticUpdateChecksBinding: Binding<Bool> {
        Binding(
            get: { updater.automaticallyChecksForUpdates },
            set: { updater.setAutomaticallyChecksForUpdates($0) }
        )
    }

    /// Shows off while checks are off, since Sparkle won't download then even
    /// if the setting underneath is still on.
    private var automaticUpdateDownloadsBinding: Binding<Bool> {
        Binding(
            get: { updater.allowsAutomaticUpdates && updater.automaticallyDownloadsUpdates },
            set: { updater.setAutomaticallyDownloadsUpdates($0) }
        )
    }

    private var excludedEntries: [ExcludedPathEntry] {
        ExcludedPathsStore.allEntries()
    }

    private func excludedPathRow(entry: ExcludedPathEntry) -> some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                Text(Bundle.main.localizedString(forKey: CacheHeadline.localized(entry.displayName, cacheFolder: (entry.path as NSString).lastPathComponent, appFolder: CacheHeadline.applicationSupportAppFolder(of: entry.path)), value: nil, table: "Explanations"))
                    .font(scheduleStatusPrimaryFont)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)

                Text(entry.path)
                    .font(AppStyle.Typography.micro.weight(.regular).monospaced())
                    .foregroundStyle(AppColors.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: AppStyle.Spacing.small)

            excludedSizeLabel(forPath: entry.path)

            Button {
                removeExclusion(entry: entry)
            } label: {
                Label("Remove \(entry.displayName) from exclusions", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .imageScale(.small)
            }
            .buttonStyle(.purge(.secondary, size: .small, width: .square))
            .help("Remove from exclusions. \(entry.displayName) is scanned again next time.")
        }
        .padding(AppStyle.Spacing.medium)
        .task(id: entry.path) {
            await loadExcludedSizeIfNeeded(forPath: entry.path)
        }
    }

    private func appFolderRow(_ row: AppFolderListing.Row) -> some View {
        folderRow(
            name: row.name,
            path: row.path,
            status: appFolderStatus(row),
            isAvailable: row.isAvailable,
            remove: row.kind == .added
                ? (
                    label: String(localized: "Remove \(row.name) from the list"),
                    help: String(localized: "Stop listing apps from \(row.name)."),
                    action: { removeAppFolder(row) }
                )
                : nil
        )
    }

    /// A folder's name, path and status, with a Remove button for one the
    /// user added. Shared by the app folders and the scan folders (#318).
    private func folderRow(
        name: String,
        path: String,
        status: String,
        isAvailable: Bool,
        statusHelp: String? = nil,
        remove: (label: String, help: String, action: () -> Void)?
    ) -> some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                Text(name)
                    .font(scheduleStatusPrimaryFont)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)

                Text((path as NSString).abbreviatingWithTildeInPath)
                    .font(AppStyle.Typography.micro.weight(.regular).monospaced())
                    .foregroundStyle(AppColors.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: AppStyle.Spacing.small)

            Text(status)
                .font(scheduleStatusSecondaryFont)
                .foregroundStyle(isAvailable ? AppColors.textSecondary : AppColors.statusCheckText)
                .lineLimit(1)
                .help(statusHelp ?? "")

            if let remove {
                Button(action: remove.action) {
                    Label(remove.label, systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .imageScale(.small)
                }
                .buttonStyle(.purge(.secondary, size: .small, width: .square))
                .help(remove.help)
            }
        }
        .padding(AppStyle.Spacing.medium)
    }

    private func appFolderStatus(_ row: AppFolderListing.Row) -> String {
        switch row.kind {
        case .builtIn:
            String(localized: "Built in")
        case .drive:
            String(localized: "Drive")
        case .added:
            row.isAvailable ? String(localized: "Added") : String(localized: "Not connected")
        }
    }

    private var appFoldersSummary: String {
        // Before the first read, the two built-in folders are what there is.
        String(localized: "\(max(appFolders.rows.count, 2)) folders")
    }

    private func reloadAppFolders() async {
        appFolders = await Task.detached(priority: .userInitiated) { AppFolderListing.load() }.value
    }

    private func chooseAppFolder() {
        AppFolderAdding.chooseFolder { folder in
            Task {
                appFolderAlertTitle = AppFolderAdding.refusalTitle
                appFolderMessage = await AppFolderAdding.add(folder, store: store)
                await reloadAppFolders()
            }
        }
    }

    private func removeAppFolder(_ row: AppFolderListing.Row) {
        Task {
            let saved = await Task.detached(priority: .userInitiated) { AppFolders.remove(path: row.path) }.value
            if !saved {
                appFolderAlertTitle = String(localized: "Purge can\u{2019}t remove that folder")
                appFolderMessage = AppFolderAdding.saveFailedMessage
            }
            await reloadAppFolders()
            store.appFoldersChanged()
        }
    }

    private func scanFolderStatus(_ entry: ScanFolders.Entry) -> String {
        if entry.isAvailable { return String(localized: "Added") }
        return entry.isDisconnected ? String(localized: "Not connected") : String(localized: "Not scanned")
    }

    private var scanFoldersSummary: String {
        switch scanFolders.count {
        case 0: String(localized: "None added")
        default: String(localized: "\(scanFolders.count) added")
        }
    }

    private func reloadScanFolders() async {
        scanFolders = await Task.detached(priority: .userInitiated) { ScanFolders.entries() }.value
    }

    private func chooseScanFolder() {
        ScanFolderAdding.chooseFolder { folder in
            Task {
                scanFolderAlertTitle = AppFolderAdding.refusalTitle
                scanFolderMessage = await ScanFolderAdding.add(folder, store: store)
                await reloadScanFolders()
            }
        }
    }

    private func removeScanFolder(_ entry: ScanFolders.Entry) {
        Task {
            let saved = await Task.detached(priority: .userInitiated) { ScanFolders.remove(path: entry.path) }.value
            if !saved {
                scanFolderAlertTitle = String(localized: "Purge can\u{2019}t remove that folder")
                scanFolderMessage = AppFolderAdding.saveFailedMessage
            }
            await reloadScanFolders()
            store.scanFoldersChanged()
        }
    }

    private func excludedRuntimeRow(_ runtime: ExcludedSimulatorRuntimeEntry) -> some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                Text(runtime.displayName)
                    .font(scheduleStatusPrimaryFont)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)

                Text("Build \(runtime.build)")
                    .font(AppStyle.Typography.micro.weight(.regular).monospaced())
                    .foregroundStyle(AppColors.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
            }

            Spacer(minLength: AppStyle.Spacing.small)

            // The size simctl gave when it was excluded. The image may not be
            // mounted now, so there is nothing to measure.
            excludedSizeText(formatBytes(runtime.sizeBytes))

            Button {
                store.removeSimulatorRuntimeExclusion(imageID: runtime.imageID)
            } label: {
                Label("Remove \(runtime.displayName) from exclusions", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .imageScale(.small)
            }
            .buttonStyle(.purge(.secondary, size: .small, width: .square))
            .help("Remove from exclusions. \(runtime.displayName) is scanned again next time.")
        }
        .padding(AppStyle.Spacing.medium)
    }

    @ViewBuilder
    private func excludedSizeLabel(forPath path: String) -> some View {
        switch excludedPathSizes[path] {
        case .measured(let bytes):
            excludedSizeText(formatBytes(bytes))
        case .missing:
            excludedSizeText(String(localized: "Not found"))
        case .unmeasurable:
            excludedSizeText(String(localized: "Can\u{2019}t measure"))
                .help("Purge couldn\u{2019}t read this folder to measure it. It\u{2019}s still excluded.")
        case nil:
            SkeletonBar(width: 56, height: 12)
                .shimmering()
        }
    }

    private func excludedSizeText(_ text: String) -> some View {
        Text(text)
            .font(scheduleStatusSecondaryFont.numbers)
            .foregroundStyle(AppColors.textSecondary)
            .monospacedDigit()
    }

    private func excludedTotalRow(
        entries: [ExcludedPathEntry],
        runtimes: [ExcludedSimulatorRuntimeEntry]
    ) -> some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
            Text("Total")
                .font(scheduleStatusPrimaryFont)
                .foregroundStyle(AppColors.textSecondary)

            Spacer(minLength: AppStyle.Spacing.small)

            let total = ExcludedPathsTotal.compute(
                paths: entries.map(\.path),
                sizes: excludedPathSizes,
                knownBytes: runtimes.reduce(Int64(0)) { $0 + $1.sizeBytes }
            )
            if total.isComplete {
                // A folder `du` couldn't read makes the sum a floor, not a total.
                Text(total.hasUnmeasured ? String(localized: "At least \(formatBytes(total.bytes))") : formatBytes(total.bytes))
                    .font(scheduleStatusPrimaryFont.numbers)
                    .foregroundStyle(AppColors.textPrimary)
                    .monospacedDigit()
            } else {
                // Summing while rows still load would show a number that looks final.
                SkeletonBar(width: 72, height: 14)
                    .shimmering()
            }
        }
        .padding(AppStyle.Spacing.medium)
    }

    private func loadExcludedSizeIfNeeded(forPath path: String) async {
        guard excludedPathSizes[path] == nil else { return }
        let url = URL(fileURLWithPath: path)
        let size = await Task.detached(priority: .utility) { () -> ExcludedPathSize in
            guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
            // Not `directoryByteSize`, which reports a failed reading as 0.
            return FolderSizing.directoryByteSizeIfMeasurable(at: url).map(ExcludedPathSize.measured) ?? .unmeasurable
        }.value
        // Removed while it was measuring: writing the size back would leave a stale
        // figure that a re-add in this session would show instead of measuring again.
        guard store.excludedPaths.contains(path) else { return }
        excludedPathSizes[path] = size
    }

    /// Lets someone exclude a folder before it ever shows up in a scan, which is the
    /// usual case for an archive kept on purpose (#46). A plain panel, not a sheet:
    /// Settings can be embedded in the main window or live in its own.
    private func chooseFoldersToExclude() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.prompt = String(localized: "Exclude")
        panel.message = String(localized: "Purge won\u{2019}t scan or clean anything inside the folders you choose.")
        panel.begin { response in
            guard response == .OK else { return }
            store.excludeFoldersFromScans(panel.urls)
        }
    }

    private func removeExclusion(entry: ExcludedPathEntry) {
        store.removeExclusion(path: URL(fileURLWithPath: entry.path))
        excludedPathSizes.removeValue(forKey: entry.path)
    }

    // MARK: - Shared settings layout
    //
    // Settings is four groups. Each is a small label above a card, and inside the
    // card one row per setting: title (with an info button when there is more to
    // say), at most one short caption or status line, control on the trailing edge.

    private func settingsGroup<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
            Text(LocalizedStringKey(title))
                .font(AppStyle.Typography.metadataEmphasis)
                .foregroundStyle(AppColors.textSecondary)
                .padding(.horizontal, AppStyle.Spacing.xxSmall)
                .accessibilityAddTraits(.isHeader)

            InsetCard(content: content)
        }
    }

    /// Title plus supporting copy, the left half of every settings row.
    private func settingsRowLabel(
        title: String,
        caption: String?,
        info: String? = nil,
        warning: String? = nil,
        status: SettingsRowStatus? = nil,
        animatesCaptionChanges: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
            HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                Text(LocalizedStringKey(title))
                if let info {
                    SettingsInfoButton(text: info, title: title)
                }
            }

            if let caption {
                Text(LocalizedStringKey(caption))
                    .settingsCaption()
                    .contentTransition(animatesCaptionChanges ? scheduleTextTransition : .identity)
                    .animation(animatesCaptionChanges ? scheduleTextAnimation : nil, value: caption)
            }

            if let status {
                SettingsStatusLine(status: status)
            }

            if let warning {
                Text(LocalizedStringKey(warning))
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.statusCheckText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.2), value: status)
    }

    // MARK: - Spotlight (#530)

    enum SpotlightLevel {
        case off, faint, strong
    }

    /// The green of a switch that is on, faint enough to read the row through.
    static func spotlightOpacity(_ level: SpotlightLevel) -> Double {
        switch level {
        case .off: 0
        case .faint: 0.08
        case .strong: 0.22
        }
    }

    /// Flashes the row twice once the scroll has brought it into view, then
    /// fades it and clears the store's spotlight, so Settings opened any other
    /// way doesn't flash. With Reduce Motion on, the row is tinted for a moment
    /// instead, without the pulses.
    private func flashSpotlight() async {
        try? await Task.sleep(for: .milliseconds(450))
        if reduceMotion {
            spotlightLevel = .strong
            try? await Task.sleep(for: .milliseconds(1600))
            spotlightLevel = .off
        } else {
            for _ in 0..<2 {
                withAnimation(.easeOut(duration: 0.2)) { spotlightLevel = .strong }
                try? await Task.sleep(for: .milliseconds(380))
                withAnimation(.easeInOut(duration: 0.3)) { spotlightLevel = .faint }
                try? await Task.sleep(for: .milliseconds(300))
            }
            withAnimation(.easeOut(duration: 0.8)) { spotlightLevel = .off }
        }
        if store.settingsSpotlight == .pullRequestsFromGitHub { store.settingsSpotlight = nil }
    }

    private func settingsToggleRow(
        title: String,
        caption: String? = nil,
        info: String? = nil,
        warning: String? = nil,
        status: SettingsRowStatus? = nil,
        captionAnimatesTextChanges: Bool = false,
        isToggleDisabled: Bool = false,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.medium) {
            settingsRowLabel(
                title: title,
                caption: caption,
                info: info,
                warning: warning,
                status: status,
                animatesCaptionChanges: captionAnimatesTextChanges
            )

            // Only the switch is disabled, so the info button can still explain why.
            Toggle(LocalizedStringKey(title), isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(AppColors.statusSafeText)
                .disabled(isToggleDisabled)
        }
        .padding(.horizontal, AppStyle.Spacing.medium)
        .padding(.vertical, AppStyle.Spacing.small)
    }

    private func settingsControlRow<Control: View>(
        title: String,
        caption: String? = nil,
        info: String? = nil,
        status: SettingsRowStatus? = nil,
        animatesCaptionChanges: Bool = false,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.medium) {
            settingsRowLabel(
                title: title,
                caption: caption,
                info: info,
                status: status,
                animatesCaptionChanges: animatesCaptionChanges
            )

            control()
        }
        .padding(.horizontal, AppStyle.Spacing.medium)
        .padding(.vertical, AppStyle.Spacing.small)
    }

    private func settingsPickerRow<Option: Hashable>(
        title: String,
        caption: String? = nil,
        info: String? = nil,
        status: SettingsRowStatus? = nil,
        selection: Binding<Option>,
        options: [Option],
        optionLabel: @escaping (Option) -> String
    ) -> some View {
        settingsControlRow(title: title, caption: caption, info: info, status: status) {
            SettingsMenuPicker(
                selection: selection,
                options: options,
                optionLabel: optionLabel,
                accessibilityTitle: title
            )
        }
    }

    /// A row that opens a sheet: title, a short summary, and a chevron.
    private func settingsLinkRow(
        title: String,
        caption: String? = nil,
        value: String,
        valueIsFigure: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text(LocalizedStringKey(title))
                    if let caption {
                        Text(LocalizedStringKey(caption))
                            .settingsCaption()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(value)
                    .font(valueIsFigure ? scheduleStatusSecondaryFont.numbers : scheduleStatusSecondaryFont)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
                    .lineLimit(1)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppColors.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, AppStyle.Spacing.medium)
            .padding(.vertical, AppStyle.Spacing.small)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(value)")
    }

    private var settingsHorizontalContentInset: CGFloat { AppDetailPageLayout.horizontalInset }

    private var contentTopPadding: CGFloat {
        if usesExternalScrollContainer {
            // macOS 26 reserves this clearance inside the scroll-edge bar instead, so that
            // rows scrolling up dissolve below the title rather than at its baseline.
            if #available(macOS 26.0, *) { return 0 }
            return AppDetailPageLayout.clearanceBelowHeader
        }
        return showsPageHeader ? AppDetailPageLayout.topContentInset : AppStyle.Spacing.medium
    }

    private var contentBottomPadding: CGFloat {
        if usesExternalScrollContainer {
            return AppStyle.Spacing.large
        }
        return AppDetailPageLayout.verticalPadding
    }

    private var currentDevToolsStalenessOption: DevToolsStalenessOption {
        DevToolsStalenessOption(rawValue: devToolsStalenessThresholdRaw) ?? .defaultOption
    }

    private var devToolsStalenessSelectionBinding: Binding<DevToolsStalenessOption> {
        Binding(
            get: {
                DevToolsStalenessOption(rawValue: devToolsStalenessThresholdRaw) ?? .defaultOption
            },
            set: { newValue in
                devToolsStalenessThresholdRaw = newValue.rawValue
            }
        )
    }

    private var settingsSectionDivider: some View {
        InsetCardDivider()
    }

    private var scheduleSummary: String {
        Self.scheduleSummary(
            every: prefs.frequency.everyPhrase(customAmount: prefs.customIntervalAmount, customUnit: prefs.customIntervalUnit)
        )
    }

    /// Says where the items go and what is left alone. It once promised "your
    /// actual work is never deleted" and never named the Trash (#191).
    static func scheduleSummary(every: String) -> String {
        String(localized: """
        \(every), Purge moves what Clean Safe Items would take to the Trash: Safe caches and \
        Dev Tools items, and build and dependency folders, such as node_modules, in projects you \
        haven't used for a while. It never takes anything marked Check First, and you can put it \
        all back until you empty the Trash.
        """)
    }

    private var nextScheduledCleanDate: Date {
        ScheduledCleaningRegistrar.shared.nextCleanDate()
    }

    private var scheduleStatusPrimaryFont: AppStyle.TextStyle {
        AppStyle.Typography.body
    }

    private var scheduleStatusSecondaryFont: AppStyle.TextStyle {
        AppStyle.Typography.callout
    }

    private var scheduleTextTransition: ContentTransition {
        reduceMotion ? .identity : .numericText()
    }

    private var scheduleTextAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.45)
    }

    private var scheduleLayoutAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.9)
    }

    private var autoCleanEnabledBinding: Binding<Bool> {
        Binding(
            get: { prefs.isEnabled },
            set: { newVal in
                Task { await prefs.setEnabled(newVal, animation: scheduleLayoutAnimation) }
            }
        )
    }

    /// Selecting "Custom" never writes `.custom` directly — it opens the interval
    /// popup, and `.custom` is only committed when the user saves there. Re-selecting
    /// Custom re-opens the popup with the saved values, doubling as the edit path.
    private var frequencySelectionBinding: Binding<ScheduledCleaningFrequency> {
        Binding(
            get: { prefs.frequency },
            set: { newVal in
                if newVal == .custom {
                    showCustomIntervalSheet = true
                } else {
                    prefs.frequency = newVal
                }
            }
        )
    }

    /// Two complementary descriptions of the next-clean date: a prominent line and a
    /// faded supporting line. When the date is a named day (Today/Tomorrow/Yesterday)
    /// the friendly word leads and the exact date supports it; otherwise the exact
    /// date leads and the relative distance supports it. This guarantees the two
    /// lines never read the same, so a clean due today no longer shows "Today" twice.
    private func nextCleanDisplay(referenceDate: Date) -> (primary: String, secondary: String?) {
        let date = nextScheduledCleanDate
        let absolute = formattedDate(date)
        let relative = relativeDateText(for: date, referenceDate: referenceDate)

        if isNamedRelativeDay(date, referenceDate: referenceDate) {
            return (primary: relative, secondary: absolute)
        }
        return (primary: absolute, secondary: relative)
    }

    /// Whether `relativeDateText` would render `date` as Today, Tomorrow, or
    /// Yesterday relative to `referenceDate`. Mirrors that helper's calendar logic.
    private func isNamedRelativeDay(_ date: Date, referenceDate: Date) -> Bool {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: referenceDate) { return true }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: referenceDate),
           calendar.isDate(date, inSameDayAs: tomorrow) { return true }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: referenceDate),
           calendar.isDate(date, inSameDayAs: yesterday) { return true }
        return false
    }

    private func formattedDate(_ date: Date) -> String {
        Self.dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter
    }()
}

struct SettingsMenuPicker<Option: Hashable>: View {
    @Binding var selection: Option
    let options: [Option]
    let optionLabel: (Option) -> String
    let accessibilityTitle: String
    var fillsWidth = false

    private var labelMinWidth: CGFloat { fillsWidth ? 0 : 120 }

    var body: some View {
        AppDropdown(
            options: options,
            selection: selection,
            optionLabel: optionLabel,
            onSelect: { selection = $0 }
        ) {
            HStack(spacing: AppStyle.Spacing.xSmall) {
                Text(figures: optionLabel(selection), style: AppStyle.Typography.body)
                    .lineLimit(1)

                Spacer(minLength: fillsWidth ? AppStyle.Spacing.xSmall : 0)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.textSecondary)
            }
            .frame(minWidth: labelMinWidth)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
        }
        .buttonStyle(SettingsPickerButtonStyle())
        .fixedSize(horizontal: !fillsWidth, vertical: true)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(optionLabel(selection))
    }
}

private struct SettingsPickerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppStyle.Typography.body)
            .foregroundStyle(AppColors.textPrimary)
            .padding(.horizontal, AppStyle.Spacing.small)
            .frame(height: AppStyle.Control.height)
            .background(
                configuration.isPressed ? AppColors.fillSecondary : AppColors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous)
                    .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
            }
            .opacity(isEnabled ? 1 : 0.45)
    }
}

private extension ScheduledCleaningFrequency {
    func everyPhrase(customAmount: Int, customUnit: CustomCleaningIntervalUnit) -> String {
        switch self {
        case .weekly:
            return String(localized: "Every week")
        case .monthly:
            return String(localized: "Every month")
        case .quarterly:
            return String(localized: "Every 3 months")
        case .custom:
            return customUnit.everyPhrase(amount: customAmount)
        }
    }

}

/// Which way a login item change failed, so the warning names the right action.
private enum LoginItemFailure {
    case enable
    case disable

    var message: String {
        switch self {
        case .enable: String(localized: "Couldn't turn this on. Check Login Items in System Settings.")
        case .disable: String(localized: "Couldn't turn this off. Check Login Items in System Settings.")
        }
    }
}

private struct AppearanceOptionButton: View {
    let mode: AppearanceMode
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: AppStyle.Spacing.xSmall) {
                thumbnail
                    .overlay {
                        RoundedRectangle(cornerRadius: AppStyle.Radius.sm, style: .continuous)
                            .strokeBorder(AppColors.borderStrong, lineWidth: 0.5)
                    }
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: AppStyle.Radius.sm, style: .continuous)
                                .inset(by: -3)
                                .strokeBorder(AppColors.textPrimary, lineWidth: 2)
                        }
                    }

                Text(mode.displayName)
                    .font(AppStyle.Typography.metadata.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? AppColors.textPrimary : AppColors.textSecondary)
            }
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isSelected)
        .accessibilityLabel("\(mode.displayName) appearance")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var thumbnail: some View {
        Image(mode.thumbnailAssetName)
            .resizable()
            .scaledToFit()
            .frame(width: 64, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.sm, style: .continuous))
    }
}


/// A row's one status line: what state the feature is in, and the one fix when
/// something is wrong.
struct SettingsRowStatus: Equatable {
    let text: String
    let tint: Color
    var showsProgress = false
    var actionTitle: String?
    var isActionDisabled = false
    var action: (() -> Void)?

    static func == (lhs: SettingsRowStatus, rhs: SettingsRowStatus) -> Bool {
        lhs.text == rhs.text && lhs.tint == rhs.tint && lhs.showsProgress == rhs.showsProgress
            && lhs.actionTitle == rhs.actionTitle && lhs.isActionDisabled == rhs.isActionDisabled
    }
}

struct SettingsStatusLine: View {
    let status: SettingsRowStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.xxSmallPlus) {
            if status.showsProgress {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityHidden(true)
            }
            Text(LocalizedStringKey(status.text))
                .font(AppStyle.Typography.metadata)
                .foregroundStyle(status.tint)
                .fixedSize(horizontal: false, vertical: true)

            if let title = status.actionTitle, let action = status.action {
                Button(LocalizedStringKey(title), action: action)
                    .buttonStyle(.purge(.secondary, size: .small))
                    .disabled(status.isActionDisabled)
            }
        }
    }
}

/// The small (i) beside a setting's title. The full explanation lives here, so
/// the row itself stays one line.
private struct SettingsInfoButton: View {
    let text: String
    let title: String
    @State private var isShowing = false

    var body: some View {
        Button {
            isShowing.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(AppColors.textTertiary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "More about \(title)"))
        .popover(isPresented: $isShowing, arrowEdge: .bottom) {
            SettingsInfoPopover(text: text)
        }
    }
}

struct SettingsInfoPopover: View {
    let text: String

    var body: some View {
        Text(LocalizedStringKey(text))
            .font(AppStyle.Typography.callout)
            .foregroundStyle(AppColors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 300, alignment: .leading)
            .padding(AppStyle.Spacing.medium)
    }
}

/// Lets a Settings row read a controller the store owns, which SwiftUI would
/// not watch through the store.
private struct ObservedBackupController<Content: View>: View {
    @ObservedObject var controller: BuildFolderBackupController
    let content: (BuildFolderBackupController) -> Content

    var body: some View {
        content(controller)
    }
}

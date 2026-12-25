import AppKit
import SwiftUI

// MARK: - Updates List

struct AppUpdatesListSection: View {
    @ObservedObject var updateStore: AppUpdateStore

    private var visible: [UnifiedUpdateItem] { updateStore.filteredUnifiedUpdates }
    private var selectableIDs: [String] { visible.filter { !$0.pinned }.map(\.id) }

    private var selectAllState: SelectAllTriState {
        let ids = selectableIDs
        guard !ids.isEmpty else { return .none }
        let selected = ids.filter { updateStore.selectedUpdateIDs.contains($0) }.count
        if selected == 0 { return .none }
        if selected == ids.count { return .all }
        return .mixed
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Spacing.xxSmall) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppStyle.Spacing.xxSmall) {
                        ForEach(AppUpdateSourceFilter.allCases) { filter in
                            Button { updateStore.updatesSourceFilter = filter } label: {
                                FilterChip(
                                    style: .tab,
                                    label: filter.label,
                                    isSelected: updateStore.updatesSourceFilter == filter
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Spacer(minLength: AppStyle.Spacing.xSmall)
                CapsuleSearchField(
                    query: $updateStore.updatesSearchText,
                    prompt: "Search updates",
                    accessibilityLabel: "Search available updates",
                    width: 190
                )
            }
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)

            HStack(spacing: AppStyle.Spacing.xSmall) {
                TriStateCheckbox(title: String(localized: "Select All"), state: selectAllState) {
                    updateStore.setAllUpdatesSelected(selectAllState != .all, ids: selectableIDs)
                }
                .fixedSize()
                .disabled(selectableIDs.isEmpty || updateStore.isUpgrading)

                Toggle("Include auto-updating casks", isOn: Binding(
                    get: { updateStore.includeGreedyCasks },
                    set: { updateStore.setIncludeGreedyCasks($0) }
                ))
                .toggleStyle(.checkbox)
                .font(AppStyle.Typography.callout)
                .foregroundStyle(AppColors.textSecondary)

                Spacer()

                if !updateStore.ignoredCaskUpdates.isEmpty {
                    Button("Restore ignored") {
                        updateStore.clearIgnoredCaskVersions()
                    }
                    .buttonStyle(.purge(.quiet, size: .small))
                }

                if updateStore.isUpgrading {
                    Button("Cancel All") {
                        updateStore.cancelAllUpgrades()
                    }
                    .buttonStyle(.purge(.secondary, size: .small))
                }
            }
            .scanTabSelectAllRowLayout()

            if updateStore.isRefreshing && !updateStore.hasLoadedOnce {
                loadingState(String(localized: "Checking for updates…"))
            } else if visible.isEmpty {
                emptyState(
                    symbol: "checkmark.circle",
                    title: String(localized: "Everything is up to date"),
                    detail: String(localized: "Purge checks Homebrew casks and formulae, mise runtimes, and Mac App Store apps when mas is installed.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: AppStyle.Spacing.xxSmall) {
                        ForEach(visible) { item in
                            updateRow(item)
                        }
                    }
                    .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                    .padding(.bottom, AppStyle.Spacing.large)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func updateRow(_ item: UnifiedUpdateItem) -> some View {
        let state = updateStore.itemUpgradeStates[item.id]
        let isSelected = updateStore.selectedUpdateIDs.contains(item.id)
        return HStack(spacing: AppStyle.Spacing.small) {
            Toggle(isOn: Binding(get: { isSelected }, set: { _ in updateStore.toggleUpdateSelection(item) })) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(item.pinned || state?.isActive == true)

            leadingIcon(path: item.appPath, fallbackSymbol: "arrow.down.circle")

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                    Text(item.title)
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textPrimary)
                        .lineLimit(1)

                    badgePill(item.badgeText, isCaution: false)

                    if item.pinned {
                        badgePill(String(localized: "Pinned"), isCaution: true)
                    } else if item.autoUpdates {
                        badgePill(String(localized: "Auto-updates"), isCaution: false)
                    }
                }

                if let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                }

                if case .failed(let message, let command) = state {
                    HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                        Text(message)
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.statusDangerText)
                            .lineLimit(2)
                        if let command {
                            Button("Copy command") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(command, forType: .string)
                                updateStore.showNotice(String(localized: "Copied command."))
                            }
                            .buttonStyle(.purge(.quiet, size: .small))
                        }
                    }
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: AppStyle.Spacing.xxxSmall) {
                Text("\(item.currentVersion) → \(item.latestVersion)")
                    .font(AppStyle.Typography.metadataEmphasis.numbers)
                    .monospacedDigit()
                    .foregroundStyle(AppColors.textPrimary)

                if let state, state.isActive {
                    HStack(spacing: AppStyle.Spacing.xxSmall) {
                        ProgressView().controlSize(.small).scaleEffect(0.7)
                        Text(activeLabel(for: state))
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.textSecondary)
                    }
                }
            }

            if let state, state.isActive {
                Button("Cancel") { updateStore.cancelUpgradeItem(id: item.id) }
                    .buttonStyle(.purge(.quiet, size: .small))
            } else {
                if case .brewCask(let token) = item.source {
                    Button("Ignore") {
                        updateStore.ignoreCaskVersion(token: token, version: item.latestVersion)
                    }
                    .buttonStyle(.purge(.quiet, size: .small))
                }
                Button("Upgrade") {
                    updateStore.requestUpgradeSingle(item)
                }
                .buttonStyle(.purge(.secondary, size: .small))
                .disabled(item.pinned || updateStore.isRefreshing)
            }
        }
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.xSmall)
        .frame(minHeight: AppStyle.Row.listRowMinHeight)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private func activeLabel(for state: AppUpgradeItemState) -> String {
        switch state {
        case .queued: return String(localized: "Queued")
        case .fetching: return String(localized: "Downloading…")
        case .waitingAppQuit: return String(localized: "Closing app…")
        case .installing(let stage): return stage ?? String(localized: "Installing…")
        case .failed: return ""
        }
    }
}

// MARK: - Migrate to Brew

struct AppUpdatesMigrateSection: View {
    @ObservedObject var updateStore: AppUpdateStore

    private var visible: [DiscoveredLocalApp] { updateStore.filteredLocalApps }
    private var convertibleIDs: [String] {
        visible.compactMap { if case .convertible = $0.origin { return $0.id }; return nil }
    }

    private var selectAllState: SelectAllTriState {
        let ids = convertibleIDs
        guard !ids.isEmpty else { return .none }
        let selected = ids.filter { updateStore.selectedMigrateAppIDs.contains($0) }.count
        if selected == 0 { return .none }
        if selected == ids.count { return .all }
        return .mixed
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Spacing.xxSmall) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppStyle.Spacing.xxSmall) {
                        ForEach(AppMigrateFilter.allCases) { filter in
                            Button { updateStore.migrateFilter = filter } label: {
                                FilterChip(
                                    style: .tab,
                                    label: filter.label,
                                    isSelected: updateStore.migrateFilter == filter
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Spacer(minLength: AppStyle.Spacing.xSmall)
                CapsuleSearchField(
                    query: $updateStore.migrateSearchText,
                    prompt: "Search apps",
                    accessibilityLabel: "Search installed apps",
                    width: 190
                )
            }
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)

            HStack(spacing: AppStyle.Spacing.xSmall) {
                TriStateCheckbox(title: String(localized: "Select All"), state: selectAllState) {
                    updateStore.setAllConvertibleSelected(selectAllState != .all, ids: convertibleIDs)
                }
                .fixedSize()
                .disabled(convertibleIDs.isEmpty || updateStore.isMigrating)
                Spacer()
                if updateStore.isMigrating {
                    Text(updateStore.migrationProgressText)
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                }
            }
            .scanTabSelectAllRowLayout()

            if visible.isEmpty {
                emptyState(
                    symbol: "shippingbox",
                    title: String(localized: "No apps in this view"),
                    detail: String(localized: "Standalone apps that match a Homebrew Cask can be adopted so Homebrew tracks future updates.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: AppStyle.Spacing.xxSmall) {
                        ForEach(visible) { app in
                            migrateRow(app)
                        }
                    }
                    .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                    .padding(.bottom, AppStyle.Spacing.large)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func migrateRow(_ app: DiscoveredLocalApp) -> some View {
        HStack(spacing: AppStyle.Spacing.small) {
            if case .convertible = app.origin {
                Toggle(isOn: Binding(
                    get: { updateStore.selectedMigrateAppIDs.contains(app.id) },
                    set: { _ in updateStore.toggleMigrateSelection(app) }
                )) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(updateStore.isMigrating)
            }

            leadingIcon(path: app.path, fallbackSymbol: "app")

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                    Text(app.name)
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textPrimary)
                        .lineLimit(1)
                    Text(app.displayVersion)
                        .font(AppStyle.Typography.metadata.numbers)
                        .foregroundStyle(AppColors.textTertiary)
                    originBadge(app.origin)
                }
                Text(app.bundleID)
                    .font(AppStyle.Typography.metadata.monospaced())
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if app.sizeBytes > 0 {
                Text(formatBytes(app.sizeBytes))
                    .font(AppStyle.Typography.metadata.numbers)
                    .monospacedDigit()
                    .foregroundStyle(AppColors.textTertiary)
            }

            if case .convertible(let match) = app.origin {
                Button("Change") {
                    updateStore.manualCaskPickerApp = app
                }
                .buttonStyle(.purge(.quiet, size: .small))
                Button("Convert") {
                    updateStore.requestMigrateSingle(app, match: match)
                }
                .buttonStyle(.purge(.secondary, size: .small))
                .disabled(updateStore.isBusy)
            } else if case .unmatched = app.origin {
                Button("Pick Cask…") {
                    updateStore.manualCaskPickerApp = app
                }
                .buttonStyle(.purge(.quiet, size: .small))
            }
        }
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.xSmall)
        .frame(minHeight: AppStyle.Row.listRowMinHeight)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    @ViewBuilder
    private func originBadge(_ origin: AppInstallOrigin) -> some View {
        switch origin {
        case .convertible(let match):
            badgePill("\(match.entry.token) · \(match.confidence.label)", isCaution: match.confidence == .nameMatch)
        case .brewCask(let token, _, _):
            badgePill("Brew · \(token)", isCaution: false)
        case .appStore:
            badgePill("App Store", isCaution: false)
        case .unmatched:
            badgePill(String(localized: "Unmatched"), isCaution: false)
        }
    }
}

// MARK: - Homebrew Browser

struct AppUpdatesHomebrewSection: View {
    @ObservedObject var updateStore: AppUpdateStore

    private var visible: [BrewInstalledPackage] { updateStore.filteredHomebrewPackages }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Spacing.xxSmall) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppStyle.Spacing.xxSmall) {
                        ForEach(BrewInstalledFilter.allCases) { filter in
                            Button { updateStore.homebrewFilter = filter } label: {
                                FilterChip(
                                    style: .tab,
                                    label: filter.label,
                                    isSelected: updateStore.homebrewFilter == filter
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Spacer(minLength: AppStyle.Spacing.xSmall)
                CapsuleSearchField(
                    query: $updateStore.homebrewSearchText,
                    prompt: "Search Homebrew",
                    accessibilityLabel: "Search installed Homebrew packages",
                    width: 190
                )
            }
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)
            .padding(.bottom, AppStyle.Spacing.xSmall)

            if !updateStore.orphanedBrewCasks.isEmpty {
                HStack {
                    RemovalNotice(
                        tone: .info,
                        lead: String(localized: "Found \(updateStore.orphanedBrewCasks.count) orphaned cask entries whose apps are gone.")
                    ) {
                        Button("Clean Orphaned") {
                            updateStore.pendingCleanAllOrphanedConfirm = true
                        }
                        .buttonStyle(.purge(.secondary, size: .small))
                        .disabled(updateStore.isBusy)
                    }
                }
                .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                .padding(.bottom, AppStyle.Spacing.xSmall)
            }

            if visible.isEmpty {
                emptyState(
                    symbol: "mug",
                    title: String(localized: "No Homebrew packages found"),
                    detail: String(localized: "Install Homebrew or switch filters to inspect casks and formulae.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: AppStyle.Spacing.xxSmall) {
                        ForEach(visible) { pkg in
                            brewRow(pkg)
                        }
                    }
                    .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                    .padding(.bottom, AppStyle.Spacing.large)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func brewRow(_ pkg: BrewInstalledPackage) -> some View {
        HStack(spacing: AppStyle.Spacing.small) {
            leadingIcon(path: pkg.appPaths.first, fallbackSymbol: pkg.kind == .cask ? "macwindow" : "terminal")
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                    Text(pkg.displayName)
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textPrimary)
                        .lineLimit(1)
                    badgePill(pkg.kind.badgeText, isCaution: false)
                    if pkg.pinned { badgePill(String(localized: "Pinned"), isCaution: true) }
                    if pkg.isAppMissing { badgePill(String(localized: "Missing App"), isCaution: true) }
                }
                Text(pkg.desc ?? pkg.name)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(pkg.installedVersion)
                .font(AppStyle.Typography.metadata.numbers)
                .foregroundStyle(AppColors.textTertiary)
            if pkg.kind == .formula {
                Button(pkg.pinned ? "Unpin" : "Pin") {
                    updateStore.togglePinFormula(pkg)
                }
                .buttonStyle(.purge(.quiet, size: .small))
                .disabled(updateStore.isBusy)
            }
            Button("Uninstall") {
                updateStore.requestUninstallBrewPackage(pkg)
            }
            .buttonStyle(.purge(.quiet, size: .small))
            .disabled(updateStore.isBusy)
        }
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.xSmall)
        .frame(minHeight: AppStyle.Row.listRowMinHeight)
        .background(cardBackground)
        .overlay(cardBorder)
    }
}

// MARK: - mise Browser

struct AppUpdatesMiseSection: View {
    @ObservedObject var updateStore: AppUpdateStore

    private var visible: [MiseToolItem] { updateStore.filteredMiseTools }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Spacing.xSmall) {
                Button { updateStore.miseOnlyOutdated.toggle() } label: {
                    FilterChip(
                        style: .tab,
                        label: "Outdated only",
                        isSelected: updateStore.miseOnlyOutdated
                    )
                }
                .buttonStyle(.plain)

                if updateStore.miseAvailability.isAvailable {
                    Button("Prune Unused") {
                        updateStore.runMisePrune()
                    }
                    .buttonStyle(.purge(.quiet, size: .small))
                    .disabled(updateStore.isBusy)
                }

                Spacer(minLength: AppStyle.Spacing.xSmall)
                CapsuleSearchField(
                    query: $updateStore.miseSearchText,
                    prompt: "Search mise tools",
                    accessibilityLabel: "Search installed mise tools",
                    width: 190
                )
            }
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)
            .padding(.bottom, AppStyle.Spacing.xSmall)

            if visible.isEmpty {
                emptyState(
                    symbol: "wrench.and.screwdriver",
                    title: String(localized: "No mise tools found"),
                    detail: String(localized: "Install mise to inspect and update language runtimes and CLI tools here.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: AppStyle.Spacing.xxSmall) {
                        ForEach(visible) { tool in
                            miseRow(tool)
                        }
                    }
                    .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                    .padding(.bottom, AppStyle.Spacing.large)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func miseRow(_ tool: MiseToolItem) -> some View {
        HStack(spacing: AppStyle.Spacing.small) {
            leadingIcon(path: nil, fallbackSymbol: "wrench.and.screwdriver")
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                    Text(tool.name)
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textPrimary)
                    if tool.isOutdated {
                        badgePill(String(localized: "Update available"), isCaution: true)
                    } else if !tool.active {
                        badgePill(String(localized: "Inactive"), isCaution: false)
                    }
                }
                Text(tool.sourceDisplay)
                    .font(AppStyle.Typography.metadata.monospaced())
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            if let latest = tool.latestVersion, tool.isOutdated {
                Text("\(tool.version) → \(latest)")
                    .font(AppStyle.Typography.metadataEmphasis.numbers)
                    .monospacedDigit()
                    .foregroundStyle(AppColors.textPrimary)
            } else {
                Text(tool.version)
                    .font(AppStyle.Typography.metadata.numbers)
                    .monospacedDigit()
                    .foregroundStyle(AppColors.textTertiary)
            }
        }
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.xSmall)
        .frame(minHeight: AppStyle.Row.listRowMinHeight)
        .background(cardBackground)
        .overlay(cardBorder)
    }
}

// MARK: - Log Drawer

struct AppUpdateLogDrawer: View {
    @ObservedObject var logStore: AppUpdateLogStore

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
            HStack {
                Text("Command Output")
                    .font(AppStyle.Typography.metadataEmphasis)
                    .foregroundStyle(AppColors.textSecondary)
                Spacer()
                Button("Copy") { logStore.copy() }
                    .buttonStyle(.purge(.quiet, size: .small))
                Button("Clear") { logStore.clear() }
                    .buttonStyle(.purge(.quiet, size: .small))
            }
            ScrollView {
                Text(logStore.text)
                    .font(AppStyle.Typography.metadata.monospaced())
                    .foregroundStyle(AppColors.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 120)
        }
        .padding(AppStyle.Spacing.small)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay(cardBorder)
    }
}

// MARK: - Shared Helpers

private var cardBackground: some View {
    RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
        .fill(AppColors.surfaceCard)
}

private var cardBorder: some View {
    RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
        .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
}

private func badgePill(_ text: String, isCaution: Bool) -> some View {
    Text(text)
        .font(AppStyle.Typography.micro)
        .foregroundStyle(isCaution ? AppColors.statusCheckText : AppColors.textSecondary)
        .padding(.horizontal, AppStyle.Spacing.xxSmallPlus)
        .padding(.vertical, AppStyle.Spacing.xxxSmall)
        .background(
            Capsule(style: .continuous)
                .fill(isCaution ? AppColors.statusCheckFill : AppColors.fillSecondary)
        )
}

@ViewBuilder
private func leadingIcon(path: String?, fallbackSymbol: String) -> some View {
    if let path, FileManager.default.fileExists(atPath: path) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .scaledToFit()
            .frame(width: AppStyle.IconTile.size, height: AppStyle.IconTile.size)
    } else {
        Image(systemName: fallbackSymbol)
            .font(.system(size: 16))
            .foregroundStyle(AppColors.textSecondary)
            .frame(width: AppStyle.IconTile.size, height: AppStyle.IconTile.size)
            .background(
                AppStyle.IconTile.shape()
                    .fill(AppColors.fillSecondary)
            )
    }
}

private func loadingState(_ title: String) -> some View {
    VStack(spacing: AppStyle.Spacing.small) {
        ProgressView()
        Text(title)
            .font(AppStyle.Typography.callout)
            .foregroundStyle(AppColors.textSecondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
}

private func emptyState(symbol: String, title: String, detail: String) -> some View {
    VStack(spacing: AppStyle.Spacing.xSmall) {
        Image(systemName: symbol)
            .font(.system(size: 32))
            .foregroundStyle(AppColors.textTertiary)
            .accessibilityHidden(true)
        Text(title)
            .font(AppStyle.Typography.sectionTitle)
            .foregroundStyle(AppColors.textPrimary)
        Text(detail)
            .font(AppStyle.Typography.callout)
            .foregroundStyle(AppColors.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(AppStyle.Spacing.large)
}

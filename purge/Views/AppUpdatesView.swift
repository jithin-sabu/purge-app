import AppKit
import SwiftUI

/// Main view for the App Updates tab: unified Homebrew, mise, and App Store updates,
/// Convert-to-Brew migration, and installed package browsers.
struct AppUpdatesView: View {
    @ObservedObject var updateStore: AppUpdateStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sectionNamespace

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
            sectionTabs
                .padding(.horizontal, AppDetailPageLayout.horizontalInset)

            toolchainStrip
                .padding(.horizontal, AppDetailPageLayout.horizontalInset)

            if let notice = updateStore.notice {
                RemovalNotice(
                    tone: updateStore.noticeIsError ? .error : .info,
                    lead: notice
                )
                .padding(.horizontal, AppDetailPageLayout.horizontalInset)
            }

            if updateStore.showLogDrawer && updateStore.logStore.hasLogs {
                AppUpdateLogDrawer(logStore: updateStore.logStore)
                    .padding(.horizontal, AppDetailPageLayout.horizontalInset)
            }

            Group {
                switch updateStore.section {
                case .updates:
                    AppUpdatesListSection(updateStore: updateStore)
                case .migrate:
                    AppUpdatesMigrateSection(updateStore: updateStore)
                case .homebrew:
                    AppUpdatesHomebrewSection(updateStore: updateStore)
                case .mise:
                    AppUpdatesMiseSection(updateStore: updateStore)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppColors.surfaceBase)
        .onAppear {
            updateStore.refreshIfNeeded()
        }
        .sheet(item: $updateStore.pendingRunningAppUpgradeConfirm) { confirm in
            RunningAppUpgradeSheet(
                confirm: confirm,
                onCancel: { updateStore.pendingRunningAppUpgradeConfirm = nil },
                onSkipRunning: { updateStore.confirmRunningAppUpgrade(quitRunning: false, skipRunning: true) },
                onQuitAndUpgrade: { updateStore.confirmRunningAppUpgrade(quitRunning: true, skipRunning: false) }
            )
        }
        .sheet(item: $updateStore.pendingMigrationConfirm) { confirm in
            MigrateToBrewSheet(
                confirm: confirm,
                onCancel: { updateStore.pendingMigrationConfirm = nil },
                onConfirm: { updateStore.confirmSingleMigration() }
            )
        }
        .sheet(item: $updateStore.pendingBrewUninstallConfirm) { confirm in
            BrewUninstallConfirmSheet(
                confirm: confirm,
                onCancel: { updateStore.pendingBrewUninstallConfirm = nil },
                onConfirm: { updateStore.confirmUninstallBrewPackage() }
            )
        }
        .sheet(item: $updateStore.manualCaskPickerApp) { app in
            ManualCaskPickerSheet(
                app: app,
                updateStore: updateStore,
                onCancel: { updateStore.manualCaskPickerApp = nil }
            )
        }
        .sheet(item: $updateStore.lastSummary) { summary in
            AppUpdateSummarySheet(
                summary: summary,
                onDone: { updateStore.lastSummary = nil }
            )
        }
        .alert(
            "Remove orphaned cask entries?",
            isPresented: $updateStore.pendingCleanAllOrphanedConfirm
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { updateStore.confirmCleanAllOrphanedCasks() }
        } message: {
            Text("Removes Homebrew records for desktop apps that are already gone. This does not delete any app files.")
        }
    }

    private var sectionTabs: some View {
        HStack(spacing: AppStyle.Spacing.xxxSmall) {
            ForEach(AppUpdateSection.allCases) { target in
                let isOn = updateStore.section == target
                let count = sectionCount(for: target)
                Button {
                    if reduceMotion {
                        updateStore.section = target
                    } else {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                            updateStore.section = target
                        }
                    }
                } label: {
                    HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                        Image(systemName: target.symbolName)
                            .font(AppStyle.Typography.callout.weight(.medium))
                            .frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                        Text(target.label)
                            .font(AppStyle.Typography.body.weight(.medium))
                        if let count {
                            Text("\(count)")
                                .font(AppStyle.Typography.metadata.numbers)
                                .monospacedDigit()
                                .foregroundStyle(isOn ? AppColors.textSecondary : AppColors.textTertiary)
                        }
                    }
                    .foregroundStyle(isOn ? AppColors.textPrimary : AppColors.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, AppStyle.Spacing.small)
                    .padding(.vertical, AppStyle.Spacing.xxSmallPlus)
                    .background {
                        if isOn {
                            Capsule(style: .continuous)
                                .fill(AppColors.fillSecondaryPressed)
                                .overlay(Capsule(style: .continuous).strokeBorder(AppColors.borderStrong, lineWidth: 1))
                                .matchedGeometryEffect(id: "appUpdatesThumb", in: sectionNamespace)
                        }
                    }
                    .fixedSize()
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(AppStyle.Spacing.xxSmall)
        .background(Capsule(style: .continuous).fill(AppColors.surfaceCard))
        .overlay(Capsule(style: .continuous).strokeBorder(AppColors.borderSubtle, lineWidth: 1))
        .fixedSize()
    }

    private func sectionCount(for target: AppUpdateSection) -> Int? {
        guard updateStore.hasLoadedOnce else { return nil }
        switch target {
        case .updates: return updateStore.unifiedUpdates.count
        case .migrate: return updateStore.convertibleApps.count
        case .homebrew: return updateStore.brewInstalled.count
        case .mise: return updateStore.miseTools.count
        }
    }

    private var toolchainStrip: some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            toolchainBadge(.brew, availability: updateStore.brewAvailability)
            toolchainBadge(.mise, availability: updateStore.miseAvailability)
            toolchainBadge(.mas, availability: updateStore.masAvailability)

            Spacer()

            if updateStore.brewAvailability.isAvailable {
                Button(updateStore.isSyncingBrewIndex ? "Syncing…" : "Sync Index") {
                    updateStore.refreshAll(syncBrewIndex: true, forceRemoteCatalog: true)
                }
                .buttonStyle(.purge(.quiet, size: .small))
                .disabled(updateStore.isBusy)
            }

            if updateStore.logStore.hasLogs {
                Button(updateStore.showLogDrawer ? "Hide Log" : "Show Log") {
                    updateStore.showLogDrawer.toggle()
                }
                .buttonStyle(.purge(.quiet, size: .small))
            }
        }
    }

    private func toolchainBadge(_ kind: AppUpdateToolchainKind, availability: ToolChainAvailability) -> some View {
        HStack(spacing: AppStyle.Spacing.xxSmall) {
            Image(systemName: kind.symbolName)
                .font(AppStyle.Typography.micro)
                .accessibilityHidden(true)
            Text(kind.displayName)
                .font(AppStyle.Typography.metadataEmphasis)
            if let version = availability.versionText {
                Text(version)
                    .font(AppStyle.Typography.metadata.numbers)
                    .opacity(0.85)
            } else {
                Text("Not found")
                    .font(AppStyle.Typography.metadata)
            }
        }
        .foregroundStyle(availability.isAvailable ? AppColors.statusSafeText : AppColors.textTertiary)
        .padding(.horizontal, AppStyle.Spacing.xSmall)
        .padding(.vertical, AppStyle.Spacing.xxSmall)
        .background(
            Capsule(style: .continuous)
                .fill(availability.isAvailable ? AppColors.statusSafeFill : AppColors.fillSecondary)
        )
    }
}

import SwiftUI

struct RunningAppUpgradeSheet: View {
    let confirm: PendingRunningAppUpgradeConfirmation
    let onCancel: () -> Void
    let onSkipRunning: () -> Void
    let onQuitAndUpgrade: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            RemovalSheetHeader(
                title: String(localized: "Quit running apps before upgrading?"),
                intro: String(localized: "The following apps are currently open: \(RemovalNoteNames.list(confirm.runningAppNames)).")
            )

            RemovalNotice(
                tone: .caution,
                lead: String(localized: "Quitting saves you from failed replacements. Purge sends a normal Quit request and never force-quits.")
            )

            HStack(spacing: AppStyle.Spacing.small) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Skip running", action: onSkipRunning)
                    .buttonStyle(.purge(.secondary))
                Button("Quit and Upgrade", action: onQuitAndUpgrade)
                    .buttonStyle(.purge(.primary))
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 480)
        .background(AppColors.surfaceCard)
    }
}

struct MigrateToBrewSheet: View {
    let confirm: PendingMigrationConfirmation
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            RemovalSheetHeader(
                title: String(localized: "Convert \(confirm.app.name) to Homebrew?"),
                intro: String(localized: "Purge downloads cask \(confirm.match.entry.token), moves the current app bundle to the Trash as a backup, and installs the cask with Homebrew.")
            )

            if confirm.isDowngrade {
                RemovalNotice(
                    tone: .caution,
                    lead: String(localized: "Installed version \(confirm.app.displayVersion) appears newer than cask version \(confirm.match.entry.version).")
                )
            } else if confirm.isRunning {
                RemovalNotice(
                    tone: .caution,
                    lead: String(localized: "\(confirm.app.name) is running and will be asked to quit gracefully before replacing.")
                )
            }

            RemovalSheetFooter(
                sizeLine: String(localized: "Cask: \(confirm.match.entry.token)"),
                confirmTitle: String(localized: "Convert to Brew"),
                itemCount: 1,
                returnConfirms: false,
                onCancel: onCancel,
                onConfirm: onConfirm
            )
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 500)
        .background(AppColors.surfaceCard)
    }
}

struct BrewUninstallConfirmSheet: View {
    let confirm: PendingBrewUninstallConfirmation
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            RemovalSheetHeader(
                title: String(localized: "Uninstall \(confirm.package.displayName)?"),
                intro: String(localized: "Runs Homebrew's uninstall command for \(confirm.package.name).")
            )

            RemovalNotice(
                tone: .permanent,
                lead: String(localized: "Homebrew removes packages permanently instead of moving them to the Trash.")
            )

            if !confirm.reverseDependents.isEmpty {
                RemovalNotice(
                    tone: .caution,
                    lead: String(localized: "Used by other installed packages: \(RemovalNoteNames.list(confirm.reverseDependents)).")
                )
            } else if confirm.reverseDepsCheckFailed {
                RemovalNotice(
                    tone: .caution,
                    lead: String(localized: "Could not check whether other packages depend on this formula.")
                )
            }

            RemovalSheetFooter(
                sizeLine: confirm.package.kind.badgeText,
                confirmTitle: String(localized: "Uninstall"),
                itemCount: 1,
                returnConfirms: false,
                onCancel: onCancel,
                onConfirm: onConfirm
            )
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 500)
        .background(AppColors.surfaceCard)
    }
}

struct ManualCaskPickerSheet: View {
    let app: DiscoveredLocalApp
    @ObservedObject var updateStore: AppUpdateStore
    let onCancel: () -> Void
    @State private var query = ""

    private var results: [BrewCaskCatalogEntry] {
        updateStore.searchCatalog(query: query.isEmpty ? app.name : query)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            RemovalSheetHeader(
                title: String(localized: "Choose cask for \(app.name)"),
                intro: String(localized: "Search the Homebrew Cask catalog to link this app manually.")
            )

            CapsuleSearchField(
                query: $query,
                prompt: "Search Homebrew casks",
                accessibilityLabel: "Search Homebrew casks",
                width: 440
            )

            ScrollView {
                LazyVStack(spacing: AppStyle.Spacing.xxSmall) {
                    ForEach(results) { entry in
                        HStack(spacing: AppStyle.Spacing.small) {
                            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                                Text(entry.primaryName)
                                    .font(AppStyle.Typography.rowTitle)
                                    .foregroundStyle(AppColors.textPrimary)
                                Text(entry.token)
                                    .font(AppStyle.Typography.metadata.monospaced())
                                    .foregroundStyle(AppColors.textSecondary)
                            }
                            Spacer()
                            Text(entry.version)
                                .font(AppStyle.Typography.metadata.numbers)
                                .foregroundStyle(AppColors.textTertiary)
                            Button("Select") {
                                updateStore.assignManualCask(for: app, entry: entry)
                            }
                            .buttonStyle(.purge(.secondary, size: .small))
                        }
                        .padding(.horizontal, AppStyle.Spacing.small)
                        .padding(.vertical, AppStyle.Spacing.xSmall)
                        .background(
                            RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous)
                                .fill(AppColors.fillSecondary)
                        )
                    }
                }
            }
            .frame(height: 280)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 500)
        .background(AppColors.surfaceCard)
    }
}

struct AppUpdateSummarySheet: View {
    let summary: AppUpdateRunSummary
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            RemovalSheetHeader(
                title: summary.title,
                intro: summary.wasCancelled
                    ? String(localized: "Stopped early. Completed items remain updated.")
                    : String(localized: "Completed \(summary.succeededCount) items.")
            )

            if !summary.failedItems.isEmpty {
                RemovalNotice(
                    tone: .error,
                    lead: String(localized: "Some items failed"),
                    points: summary.failedItems.map { item in
                        RemovalNotePoint(names: item, outcome: String(localized: "Check command output for details."), sentence: item)
                    }
                )
            }

            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .buttonStyle(.purge(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 480)
        .background(AppColors.surfaceCard)
    }
}

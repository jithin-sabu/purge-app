import AppKit
import SwiftUI

/// Section inside App Uninstaller that lists Universal apps whose Intel slices
/// can be safely stripped on Apple Silicon Macs.
struct AppSlimmingView: View {
    @ObservedObject var slimStore: AppSlimmingStore
    @EnvironmentObject private var diskStore: DiskSummaryStore
    @State private var searchQuery = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var filteredApps: [SlimmableApp] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return slimStore.apps }
        return slimStore.apps.filter {
            $0.name.lowercased().contains(query) || $0.bundleIdentifier.lowercased().contains(query)
        }
    }

    private var selectableApps: [SlimmableApp] {
        filteredApps.filter { !$0.isRunning }
    }

    private var selectAllState: SelectAllTriState {
        let eligible = selectableApps
        guard !eligible.isEmpty else { return .none }
        let count = eligible.filter { slimStore.selectedIDs.contains($0.id) }.count
        if count == 0 { return .none }
        if count == eligible.count { return .all }
        return .mixed
    }

    var body: some View {
        VStack(spacing: 0) {
            if !AppSlimScanPolicy.isAppleSilicon {
                emptyState(
                    symbol: "cpu",
                    title: String(localized: "Apple Silicon required"),
                    detail: String(localized: "App Slimming removes unused Intel code from Universal apps and is only available on Apple Silicon Macs.")
                )
            } else {
                toolbar
                if let progress = slimStore.progress {
                    progressBanner(progress)
                        .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                        .padding(.bottom, AppStyle.Spacing.xSmall)
                }
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppColors.surfaceBase)
        .onAppear {
            slimStore.scanIfNeeded()
            slimStore.refreshRunningStates()
        }
        .sheet(item: $slimStore.pendingPlan) { plan in
            AppSlimmingReviewSheet(
                plan: plan,
                onCancel: { slimStore.dismissPlan() },
                onConfirm: {
                    slimStore.confirmSlimming {
                        diskStore.refresh()
                    }
                }
            )
        }
        .sheet(item: $slimStore.report) { report in
            AppSlimmingReportSheet(
                report: report,
                onDone: { slimStore.dismissReport() }
            )
        }
    }

    private var toolbar: some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            TriStateCheckbox(title: String(localized: "Select All"), state: selectAllState) {
                let ids = selectableApps.map(\.id)
                slimStore.setAllSelected(selectAllState != .all, ids: ids)
            }
            .fixedSize()
            .disabled(selectableApps.isEmpty || slimStore.isSlimming)

            Spacer()

            CapsuleSearchField(
                query: $searchQuery,
                prompt: "Search apps",
                accessibilityLabel: "Search apps by name",
                width: 220
            )
        }
        .scanTabSelectAllRowLayout()
    }

    private func progressBanner(_ progress: AppSlimmingProgress) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
            HStack(spacing: AppStyle.Spacing.xSmall) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text(progress.currentAppName.isEmpty ? String(localized: "Slimming apps…") : progress.currentAppName)
                        .font(AppStyle.Typography.headline)
                        .foregroundStyle(AppColors.textPrimary)
                    Text(progress.stage)
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                }
                Spacer()
                Text("\(progress.completedCount) / \(progress.totalCount)")
                    .font(AppStyle.Typography.metadata.numbers)
                    .monospacedDigit()
                    .foregroundStyle(AppColors.textSecondary)
                Button("Cancel") {
                    slimStore.cancelSlimming()
                }
                .buttonStyle(.purge(.secondary, size: .small))
            }

            ProgressView(
                value: Double(progress.completedCount),
                total: Double(max(1, progress.totalCount))
            )
            .progressViewStyle(.linear)
            .tint(AppColors.actionPrimary)
        }
        .padding(AppStyle.Spacing.small)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var content: some View {
        if slimStore.isScanning && slimStore.apps.isEmpty {
            VStack(spacing: AppStyle.Spacing.small) {
                ProgressView()
                Text("Scanning Universal apps…")
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredApps.isEmpty {
            if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyState(
                    symbol: "magnifyingglass",
                    title: String(localized: "No matching apps"),
                    detail: String(localized: "Try a different search term.")
                )
            } else {
                emptyState(
                    symbol: "checkmark.seal",
                    title: String(localized: "No Universal apps to slim"),
                    detail: String(localized: "Purge skips Apple system apps, App Store apps, read-only bundles, and apps that already run natively on Apple silicon.")
                )
            }
        } else {
            ScrollView {
                LazyVStack(spacing: AppStyle.Spacing.xxSmall) {
                    ForEach(filteredApps) { app in
                        AppSlimmingRow(
                            app: app,
                            isSelected: slimStore.selectedIDs.contains(app.id),
                            isBusy: slimStore.isSlimming,
                            onToggle: { slimStore.toggleSelected(id: app.id) },
                            onQuit: { slimStore.quitApp(app) }
                        )
                    }
                }
                .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                .padding(.top, AppStyle.Spacing.xxxSmall)
                .padding(.bottom, AppStyle.Spacing.large)
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.surfaceBase)
        }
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
}

private struct AppSlimmingRow: View {
    let app: SlimmableApp
    let isSelected: Bool
    let isBusy: Bool
    let onToggle: () -> Void
    let onQuit: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            Toggle(isOn: Binding(get: { isSelected }, set: { _ in onToggle() })) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(app.isRunning || isBusy)

            Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundleURL.path))
                .resizable()
                .scaledToFit()
                .frame(width: AppStyle.Row.listIconFrameSize, height: AppStyle.Row.listIconFrameSize)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                    Text(app.name)
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textPrimary)
                        .lineLimit(1)

                    if !app.version.isEmpty {
                        Text(app.version)
                            .font(AppStyle.Typography.metadata.numbers)
                            .foregroundStyle(AppColors.textTertiary)
                    }

                    if app.isRunning {
                        Text("Running")
                            .font(AppStyle.Typography.micro)
                            .foregroundStyle(AppColors.statusCheckText)
                            .padding(.horizontal, AppStyle.Spacing.xxSmallPlus)
                            .padding(.vertical, AppStyle.Spacing.xxxSmall)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(AppColors.statusCheckFill)
                            )
                    }
                }

                Text(String(localized: "\(app.universalBinaryCount) Universal binaries"))
                    .font(AppStyle.Typography.metadata.numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if app.isRunning {
                Button("Quit") {
                    onQuit()
                }
                .buttonStyle(.purge(.quiet, size: .small))
                .disabled(isBusy)
            }

            VStack(alignment: .trailing, spacing: AppStyle.Spacing.xxxSmall) {
                Text(formatBytes(app.reclaimableBytes))
                    .font(AppStyle.Typography.rowTitle.numbers)
                    .monospacedDigit()
                    .foregroundStyle(AppColors.textPrimary)
                Text(String(localized: "of \(formatBytes(app.bundleSizeBytes))"))
                    .font(AppStyle.Typography.metadata.numbers)
                    .monospacedDigit()
                    .foregroundStyle(AppColors.textTertiary)
            }
        }
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.xSmall)
        .frame(minHeight: AppStyle.Row.listRowMinHeight)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(isHovered ? AppColors.surfaceCardHover : AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous))
        .onTapGesture {
            guard !app.isRunning, !isBusy else { return }
            onToggle()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([app.bundleURL])
            }
        }
    }
}

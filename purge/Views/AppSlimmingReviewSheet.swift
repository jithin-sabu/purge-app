import AppKit
import SwiftUI

/// Confirmation sheet shown before stripping Intel code from selected Universal apps.
struct AppSlimmingReviewSheet: View {
    let plan: AppSlimmingPlan
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            RemovalSheetHeader(
                title: plan.apps.count == 1
                    ? String(localized: "Slim \(plan.apps[0].name)?")
                    : String(localized: "Slim \(plan.apps.count) apps?"),
                intro: String(localized: "Purge removes unused Intel slices from a copy of each app, verifies its signature and Gatekeeper status, and only then replaces the original.")
            )

            RemovalNotice(
                tone: .caution,
                lead: String(localized: "Original apps move to the Trash so you can restore them anytime. Updating an app later may bring Intel code back.")
            )

            ScrollView {
                VStack(spacing: AppStyle.Spacing.xxSmall) {
                    ForEach(plan.apps) { app in
                        HStack(spacing: AppStyle.Spacing.small) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundleURL.path))
                                .resizable()
                                .scaledToFit()
                                .frame(width: AppStyle.IconTile.size, height: AppStyle.IconTile.size)

                            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                                Text(app.name)
                                    .font(AppStyle.Typography.rowTitle)
                                    .foregroundStyle(AppColors.textPrimary)
                                Text(app.bundleURL.path)
                                    .font(AppStyle.Typography.metadata.monospaced())
                                    .foregroundStyle(AppColors.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            Text(formatBytes(app.reclaimableBytes))
                                .font(AppStyle.Typography.metadataEmphasis.numbers)
                                .monospacedDigit()
                                .foregroundStyle(AppColors.textSecondary)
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
            .frame(maxHeight: 280)

            RemovalSheetFooter(
                sizeLine: String(localized: "Saving about \(formatBytes(plan.totalReclaimableBytes))"),
                confirmTitle: String(localized: "Slim Apps"),
                itemCount: plan.apps.count,
                returnConfirms: false,
                onCancel: onCancel,
                onConfirm: onConfirm
            )
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 520)
        .background(AppColors.surfaceCard)
    }
}

/// Summary sheet displayed after a slimming run finishes.
struct AppSlimmingReportSheet: View {
    let report: AppSlimmingReport
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            RemovalSheetHeader(
                title: report.wasCancelled
                    ? String(localized: "App slimming cancelled")
                    : String(localized: "App slimming finished"),
                intro: report.slimmedCount == 0
                    ? String(localized: "No apps were changed.")
                    : String(localized: "Slimmed \(report.slimmedCount) apps and saved about \(formatBytes(report.savedBytes)). Originals are in the Trash.")
            )

            if !report.failedOutcomes.isEmpty {
                RemovalNotice(
                    tone: .error,
                    lead: String(localized: "Some apps were skipped"),
                    points: report.failedOutcomes.map { outcome in
                        let reason = outcome.errorMessage ?? String(localized: "Skipped")
                        return RemovalNotePoint(
                            names: outcome.appName,
                            outcome: reason,
                            sentence: "\(outcome.appName): \(reason)"
                        )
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

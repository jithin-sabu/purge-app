import SwiftUI

struct CleanupHistorySummaryRow: View {
    let entry: CleanupHistoryEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.small) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text(Self.title(for: entry))
                    .font(scheduleStatusPrimaryFont)
                    .foregroundStyle(AppColors.textPrimary)

                Text(Self.historyDateFormatter.string(from: entry.date))
                    .font(scheduleStatusTertiaryFont)
                    .foregroundStyle(AppColors.textTertiary)
            }

            Spacer(minLength: AppStyle.Spacing.small)

            VStack(alignment: .trailing, spacing: AppStyle.Spacing.xxxSmall) {
                // Sizes are SF Rounded; "Not measured" and the words around a
                // figure stay in Onest (#504).
                Text(figures: primaryFigure, style: AppStyle.Typography.rowTitle)
                    .foregroundStyle(AppColors.textPrimary)

                // Should a translation still wrap, its lines line up on the
                // trailing edge with the figure (#506).
                styledDetail
                    .foregroundStyle(AppColors.textTertiary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func title(for entry: CleanupHistoryEntry) -> LocalizedStringKey {
        switch entry.kind {
        case .appleIntelligenceModels?:
            return LocalizedStringKey("Apple Intelligence models removed")
        case .iCloudDownloadsRemoved?:
            return LocalizedStringKey("Kept only in iCloud")
        case .movedToAnotherDrive?:
            return LocalizedStringKey("Moved to another drive")
        case nil:
            switch entry.trigger {
            case .manual: return LocalizedStringKey("Manual clean")
            case .scheduled: return LocalizedStringKey("Automatic clean")
            case .agent: return LocalizedStringKey("Agent clean")
            }
        }
    }

    /// Moved bytes for a clean, plus what it deleted permanently. For the Apple
    /// Intelligence models nothing was moved, so the measured gain leads, or says
    /// it was not measured. Removed iCloud downloads show what they freed here.
    var primaryFigure: String {
        switch entry.kind {
        case nil:
            return formatBytes(entry.bytesMovedToTrash + entry.bytesDeletedPermanently)
        case .appleIntelligenceModels?:
            guard let reclaimed = entry.bytesReclaimedOnVolume else { return String(localized: "Not measured") }
            return formatBytes(reclaimed)
        case .iCloudDownloadsRemoved?:
            return formatBytes(entry.bytesFreedByRemovedDownloads)
        case .movedToAnotherDrive?:
            return formatBytes(entry.deletedItems.reduce(Int64(0)) { $0 + $1.sizeBytes })
        }
    }

    /// One short count, so the row reads like a list and not a sentence (#506).
    /// What the count leaves out is in the detail sheet: which items went to the
    /// Trash and which were deleted permanently (#170), each failure and why
    /// (#303), the space reclaimed, and what Apple counted for the model sets.
    /// The title says removed iCloud downloads are still in iCloud (#106).
    var detailText: String {
        switch entry.kind {
        case .appleIntelligenceModels?:
            let count = entry.deletedItems.count
            return count == 1 ? String(localized: "1 model set") : String(localized: "\(count) model sets")
        case .iCloudDownloadsRemoved?, .movedToAnotherDrive?:
            let count = entry.deletedItems.count
            return count == 1 ? String(localized: "1 file") : String(localized: "\(count) files")
        case nil:
            break
        }
        let removed = String(localized: "\(entry.trashedItems.count + entry.permanentlyDeletedItems.count) items")
        guard let failures = failureCount else { return removed }
        // A clean where everything failed doesn't read "0 items" (#303).
        if entry.trashedItems.isEmpty && entry.permanentlyDeletedItems.isEmpty { return failures }
        return String(localized: "\(removed), \(failures)")
    }

    /// "2 not removed", or nil when nothing failed.
    private var failureCount: String? {
        let failed = entry.failedItems.count
        return failed == 0 ? nil : String(localized: "\(failed) not removed")
    }

    /// The detail with its counts in SF Rounded (#504), and what failed in the
    /// Check First colour so it stands out from the count beside it.
    private var styledDetail: Text {
        let detail = detailText
        let style = scheduleStatusTertiaryFont
        guard let failures = failureCount, let range = detail.range(of: failures) else {
            return Text(figures: detail, style: style)
        }
        return Text(figures: String(detail[..<range.lowerBound]), style: style)
            + Text(figures: failures, style: style).foregroundColor(AppColors.statusCheckText)
            + Text(figures: String(detail[range.upperBound...]), style: style)
    }

    static let historyDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private var scheduleStatusPrimaryFont: AppStyle.TextStyle {
        AppStyle.Typography.body
    }

    private var scheduleStatusTertiaryFont: AppStyle.TextStyle {
        AppStyle.Typography.metadata
    }
}

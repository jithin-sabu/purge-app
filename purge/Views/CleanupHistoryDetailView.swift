import SwiftUI

/// A clean's items, shown inside the Cleaning history sheet in place of the list
/// (#507). The sheet draws the title, the way back and Done.
struct CleanupHistoryDetailView: View {
    let entry: CleanupHistoryEntry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
                summarySection
                switch entry.kind {
                case .appleIntelligenceModels?:
                    itemsSection(String(localized: "Released"), items: entry.deletedItems)
                case .iCloudDownloadsRemoved?:
                    // Not "Moved to Trash": the files are where they were, as
                    // cloud placeholders, and the Trash has nothing of them (#106).
                    itemsSection(String(localized: "Removed from this Mac, still in iCloud Drive"), items: entry.deletedItems)
                case .movedToAnotherDrive?:
                    // The originals are in the Trash and the copies on the
                    // drive, so the list says both (#434).
                    if !entry.deletedItems.isEmpty {
                        itemsSection(String(localized: "Copied to the drive, originals moved to Trash"), items: entry.deletedItems)
                    }
                case nil:
                    // Simulators and runtimes never reach the Trash, so they get
                    // their own list instead of sitting under "Moved to Trash" (#170).
                    let permanent = entry.permanentlyDeletedItems
                    let trashed = entry.trashedItems
                    if !permanent.isEmpty {
                        itemsSection(String(localized: "Deleted permanently"), items: permanent)
                    }
                    // A clean where everything failed or was skipped lists only
                    // that, not an empty "Moved to Trash" card (#303).
                    if !trashed.isEmpty || (permanent.isEmpty && entry.failedItems.isEmpty && entry.skippedItems.isEmpty) {
                        itemsSection(String(localized: "Moved to Trash"), items: trashed)
                    }
                }
                if !entry.failedItems.isEmpty {
                    failedSection
                }
                if !entry.skippedItems.isEmpty {
                    skippedSection
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
    }

    private var summarySection: some View {
        InsetCard {
            CleanupHistorySummaryRow(entry: entry)
                .padding(.horizontal, AppStyle.Spacing.medium)
                .padding(.vertical, AppStyle.Spacing.small)

            // The row shows only a count (#506), so the measured figures it
            // used to carry are here.
            ForEach(summaryFacts, id: \.label) { fact in
                InsetCardDivider()
                factRow(fact)
                    .padding(.horizontal, AppStyle.Spacing.medium)
                    .padding(.vertical, AppStyle.Spacing.small)
            }

            if let snapshotNote {
                InsetCardDivider()
                Text(snapshotNote)
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppStyle.Spacing.medium)
                    .padding(.vertical, AppStyle.Spacing.small)
            }
        }
    }

    /// Why the disk gave back less than this clean deleted (#608). The snapshots
    /// may be gone by now, so it is told as past.
    var snapshotNote: String? {
        guard entry.snapshotsHeldSpace == true else { return nil }
        return String(localized: "The disk gave back less than was deleted. Time Machine snapshots may have held the rest.")
    }

    struct SummaryFact: Equatable {
        let label: String
        let value: String
    }

    /// Space a clean reclaimed, when it was measured, and the sizes Apple's
    /// records gave the model sets. A model removal's measured gain is already
    /// the row's figure, so it isn't repeated.
    var summaryFacts: [SummaryFact] {
        switch entry.kind {
        case .appleIntelligenceModels?:
            let apple = entry.deletedItems.reduce(Int64(0)) { $0 + $1.sizeBytes }
            return [SummaryFact(label: String(localized: "Apple counted"), value: formatBytes(apple))]
        case .iCloudDownloadsRemoved?:
            return []
        case .movedToAnotherDrive?:
            guard let destination = entry.destination else { return [] }
            return [SummaryFact(
                label: String(localized: "Copies are in"),
                value: displayDirectoryPath(for: URL(fileURLWithPath: destination, isDirectory: true))
            )]
        case nil:
            guard let reclaimed = entry.bytesReclaimedOnVolume else { return [] }
            return [SummaryFact(label: String(localized: "Reclaimed on disk"), value: formatBytes(reclaimed))]
        }
    }

    private func factRow(_ fact: SummaryFact) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.small) {
            Text(fact.label)
                .font(AppStyle.Typography.body)
                .foregroundStyle(AppColors.textSecondary)

            Spacer(minLength: AppStyle.Spacing.small)

            Text(fact.value)
                .font(AppStyle.Typography.rowTitle.numbers)
                .foregroundStyle(AppColors.textSecondary)
        }
    }

    private func itemsSection(_ title: String, items: [CleanupHistoryDeletedItemDTO]) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
            sectionLabel(title)

            InsetCard {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        InsetCardDivider()
                    }
                    deletedItemRow(item)
                        .padding(.horizontal, AppStyle.Spacing.medium)
                        .padding(.vertical, AppStyle.Spacing.small)
                }
            }
        }
    }

    /// What the clean tried and couldn't remove, each with why (#303). As of that
    /// clean: a later Retry doesn't change the entry.
    private var failedSection: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
            sectionLabel(String(localized: "Not removed"))

            InsetCard {
                ForEach(Array(entry.failedItems.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        InsetCardDivider()
                    }
                    failedItemRow(item)
                        .padding(.horizontal, AppStyle.Spacing.medium)
                        .padding(.vertical, AppStyle.Spacing.small)
                }
            }
        }
    }

    private var skippedSection: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
            sectionLabel(String(localized: "Skipped"))

            InsetCard {
                ForEach(Array(entry.skippedItems.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        InsetCardDivider()
                    }
                    skippedItemRow(item)
                        .padding(.horizontal, AppStyle.Spacing.medium)
                        .padding(.vertical, AppStyle.Spacing.small)
                }
            }
        }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(AppStyle.Typography.metadata.weight(.semibold))
            .foregroundStyle(AppColors.textSecondary)
            .textCase(.uppercase)
    }

    private func deletedItemRow(_ item: CleanupHistoryDeletedItemDTO) -> some View {
        // An Apple Intelligence entry's items are model sets by name, not files.
        let isModelSet = entry.kind == .appleIntelligenceModels
        let fileURL = URL(fileURLWithPath: item.path).standardizedFileURL

        return HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.small) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text(isModelSet ? item.path : itemName(fileURL))
                    .font(AppStyle.Typography.body)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)

                if !isModelSet {
                    Text(locationText(for: fileURL))
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textTertiary)
                        .lineLimit(1)
                }

                // A copy that took another name, so the user can find it (#434).
                if let copyPath = item.copyPath,
                   URL(fileURLWithPath: copyPath).lastPathComponent != fileURL.lastPathComponent {
                    Text(String(localized: "Copy: \(URL(fileURLWithPath: copyPath).lastPathComponent)"))
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: AppStyle.Spacing.small)

            if item.sizeBytes > 0 {
                Text(formatBytes(item.sizeBytes))
                    .font(AppStyle.Typography.rowTitle.numbers)
                    .foregroundStyle(AppColors.textSecondary)
            }
        }
    }

    private func skippedItemRow(_ item: CleanupHistorySkippedItemDTO) -> some View {
        let fileURL = URL(fileURLWithPath: item.path).standardizedFileURL

        return HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.small) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text(itemName(fileURL))
                    .font(AppStyle.Typography.body)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)

                Text(Bundle.main.localizedString(forKey: item.reason, value: item.reason, table: nil))
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                // The copy Move to… left on the drive, so the user can find it (#434).
                if let copyPath = item.copyPath {
                    Text(String(localized: "Copy: \(URL(fileURLWithPath: copyPath).lastPathComponent)"))
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Text(locationText(for: fileURL))
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    private func failedItemRow(_ item: CleanupHistoryFailedItemDTO) -> some View {
        let fileURL = URL(fileURLWithPath: item.path).standardizedFileURL

        return HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.small) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text(itemName(fileURL))
                    .font(AppStyle.Typography.body)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)

                Text(item.failureReason.explanation)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(locationText(for: fileURL))
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: AppStyle.Spacing.small)

            if item.sizeBytes > 0 {
                Text(formatBytes(item.sizeBytes))
                    .font(AppStyle.Typography.rowTitle.numbers)
                    .foregroundStyle(AppColors.textSecondary)
            }
        }
    }

    /// The file or folder's name. An Xcode component's asset folder is named by
    /// a hash, so it shows as the component instead (#132).
    private func itemName(_ fileURL: URL) -> String {
        XcodeComponent.Kind(assetFolder: fileURL)?.displayName
            ?? VNProjectScanPolicy.historyTitle(path: fileURL.path)
            ?? ClaudeCodeSessionScanPolicy.historyTitle(path: fileURL.path)
            ?? fileURL.lastPathComponent
    }

    /// The item's folder, with iCloud Drive's own folder named as Finder names it.
    private func locationText(for fileURL: URL) -> String {
        let folder = fileURL.deletingLastPathComponent()
        return LargeFile.iCloudDriveLocation(for: folder) ?? displayDirectoryPath(for: folder)
    }
}

import SwiftUI

/// The whole disk at a glance: how much of it each thing Purge finds takes up, and
/// the rest. Used, free and total come from the volume, so they match System Settings.
/// The header's Clean button moves the safe part of App Caches and Dev Tools in one
/// go; everything else is cleaned by hand on its tab.
struct OverviewView: View {
    @EnvironmentObject private var store: PurgeStore
    @EnvironmentObject private var diskStore: DiskSummaryStore
    @EnvironmentObject private var trashStore: TrashStore
    @ObservedObject private var schedule = ScheduledCleaningPreferenceStore.shared
    @ObservedObject private var snapshotStore = LocalSnapshotStore.shared
    @ObservedObject private var appleIntelligenceStore = AppleIntelligenceModelStore.shared
    @ObservedObject private var recapStore = YearRecapStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The bar segment under the pointer. Its row lifts and the others fade.
    @State private var highlightedID: String?
    /// The snapshot and Apple Intelligence readings run `diskutil`, `dscl` and the
    /// asset worker. In the unit-test host those have nothing to read and can
    /// sit on their timeouts, holding threads every async test needs (#206), so
    /// the host never starts them.
    private let isRunningAsTestHost = TestHost.isActive()

    var body: some View {
        // Relative times ("Scanned 3h ago") move on their own.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(now: context.date)
        }
        .task { await refreshReadings() }
        .task(id: store.overviewSpotlight) { await showSpotlight() }
        // A clean adds to the year, so the recap is read again after one.
        .onChange(of: store.totalMovedToTrashBytes) { _ in
            Task { await recapStore.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshReadings() }
        }
    }

    private func refreshReadings() async {
        guard !isRunningAsTestHost else { return }
        async let snapshots: Void = snapshotStore.refresh()
        async let models: Void = appleIntelligenceStore.refresh()
        async let recaps: Void = recapStore.refresh()
        _ = await (snapshots, models, recaps)
    }

    /// Lifts the row the finished screen sent the user to (#608), the way pointing
    /// at its bar segment does, once that screen has faded.
    private func showSpotlight() async {
        guard store.overviewSpotlight == .timeMachineSnapshots else { return }
        // Also when the user leaves the page early, so a later visit lifts nothing.
        defer { store.overviewSpotlight = nil }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        highlightedID = OverviewSnapshotRow.id
        // The list on the page can be from before the clean. Not waited for: a slow
        // read would keep the request alive after the user has left the page.
        if !isRunningAsTestHost { Task { await snapshotStore.refresh() } }
        try? await Task.sleep(for: .milliseconds(1600))
        if highlightedID == OverviewSnapshotRow.id { highlightedID = nil }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let breakdown = store.overviewBreakdown(
            totalBytes: diskStore.totalDiskBytes,
            freeBytes: diskStore.freeDiskBytes
        )
        let freeSpace = OverviewFreeSpace(breakdown: breakdown, split: diskStore.freeSpaceSplit)
        VStack(alignment: .leading, spacing: AppStyle.Spacing.large) {
            if breakdown.totalBytes > 0 {
                VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
                    diskSummary(breakdown, freeSpace: freeSpace)
                    OverviewDiskBar(
                        segments: barSegments(breakdown, freeSpace: freeSpace),
                        highlightedID: highlightedID,
                        onHover: { highlightedID = $0 }
                    )
                }
            }

            categoriesCard(breakdown, now: now)

            if breakdown.totalBytes > 0 {
                restOfDiskCard(breakdown, freeSpace: freeSpace)
                systemDataCard(now: now)
            }

            footnotes(now: now)
        }
        .padding(.horizontal, AppDetailPageLayout.horizontalInset)
        .padding(.bottom, AppStyle.Spacing.large)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: highlightedID)
    }

    private func linkedRowState(_ id: String) -> OverviewLinkedRowState {
        guard let highlightedID else { return .normal }
        return highlightedID == id ? .emphasized : .dimmed
    }

    // MARK: Disk summary

    /// Used and free as System Settings shows them: purgeable space counts as used
    /// (#243), so the two still add up to the total.
    private func diskSummary(_ breakdown: OverviewBreakdown, freeSpace: OverviewFreeSpace) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.xSmall) {
            // One line, ahead of the smaller figures: Russian puts the word first
            // ("Занято 372.7 GB"), and a narrow window broke it after the word (#342).
            Text("\(formatStorageBytes(freeSpace.usedBytes)) used")
                .font(AppStyle.Typography.title.weight(.bold).numbers)
                .lineLimit(1)
                .layoutPriority(1)
                .overviewNumberTransition(freeSpace.usedBytes, reduceMotion: reduceMotion)
            Text("of \(formatStorageBytes(breakdown.totalBytes))")
                .font(AppStyle.Typography.rowTitle.numbers)
                .foregroundStyle(AppColors.textSecondary)
                .overviewNumberTransition(breakdown.totalBytes, reduceMotion: reduceMotion)
            Spacer(minLength: AppStyle.Spacing.small)
            // Right end, above the free part of the bar.
            Text("\(formatStorageBytes(freeSpace.emptyBytes)) free")
                .font(AppStyle.Typography.rowTitle.numbers)
                .foregroundStyle(AppColors.textSecondary)
                .overviewNumberTransition(freeSpace.emptyBytes, reduceMotion: reduceMotion)
        }
        .accessibilityElement(children: .combine)
    }

    private func barSegments(_ breakdown: OverviewBreakdown, freeSpace: OverviewFreeSpace) -> [OverviewDiskBar.Segment] {
        var segments = OverviewCategory.allCases.map { category in
            OverviewDiskBar.Segment(
                id: category.rawValue,
                label: OverviewCategoryStyle.name(category),
                bytes: breakdown.bytes(for: category),
                color: OverviewCategoryStyle.color(category)
            )
        }
        segments.append(OverviewDiskBar.Segment(
            id: OverviewDiskBar.everythingElseID,
            label: String(localized: "Everything else"),
            bytes: breakdown.everythingElseBytes,
            color: AppColors.Chart.everythingElse
        ))
        // Between used and free, since it is both: macOS counts it as used and
        // frees it by itself. Zero wide when there is too little to show.
        segments.append(OverviewDiskBar.Segment(
            id: OverviewDiskBar.purgeableID,
            label: String(localized: "Purgeable"),
            bytes: freeSpace.purgeableBytes,
            color: AppColors.Chart.freeSpace,
            isStriped: true
        ))
        segments.append(OverviewDiskBar.Segment(
            id: OverviewDiskBar.freeID,
            label: String(localized: "Free"),
            bytes: freeSpace.emptyBytes,
            color: AppColors.Chart.freeSpace
        ))
        return segments
    }

    // MARK: Categories

    private func categoriesCard(_ breakdown: OverviewBreakdown, now: Date) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(OverviewCategory.allCases.enumerated()), id: \.element) { index, category in
                if index > 0 {
                    InsetCardDivider()
                }
                OverviewCategoryRow(
                    category: category,
                    bytes: breakdown.bytes(for: category),
                    share: breakdown.share(of: breakdown.bytes(for: category)),
                    now: now,
                    linkedState: linkedRowState(category.rawValue)
                )
            }
        }
        .overviewCard()
    }

    private func restOfDiskCard(_ breakdown: OverviewBreakdown, freeSpace: OverviewFreeSpace) -> some View {
        VStack(spacing: 0) {
            OverviewEverythingElseRow(
                breakdown: breakdown,
                linkedState: linkedRowState(OverviewDiskBar.everythingElseID)
            )
            if freeSpace.purgeableBytes > 0 {
                InsetCardDivider()
                OverviewPlainRow(
                    color: AppColors.Chart.freeSpace,
                    isStriped: true,
                    title: String(localized: "Purgeable"),
                    detail: String(localized: "macOS frees this by itself when it needs room"),
                    info: OverviewPlainRow.Info(
                        text: Self.purgeableInfo,
                        help: String(localized: "What is purgeable space?"),
                        accessibilityLabel: String(localized: "About purgeable space")
                    ),
                    bytes: freeSpace.purgeableBytes,
                    share: breakdown.share(of: freeSpace.purgeableBytes),
                    linkedState: linkedRowState(OverviewDiskBar.purgeableID)
                )
            }
            InsetCardDivider()
            OverviewPlainRow(
                color: AppColors.Chart.freeSpace,
                title: String(localized: "Free"),
                detail: String(localized: "Available for new files"),
                bytes: freeSpace.emptyBytes,
                share: breakdown.share(of: freeSpace.emptyBytes),
                linkedState: linkedRowState(OverviewDiskBar.freeID)
            )
        }
        .overviewCard()
    }

    /// What purgeable space is, for the many people who have never seen the word.
    private static let purgeableInfo = String(localized: "Space macOS can take back by itself when something needs room: local Time Machine snapshots, iCloud files kept on this Mac, and caches macOS manages. System Settings counts it as used. Removing old Time Machine snapshots below frees part of it now.")

    /// The snapshots row lights up with the purgeable segment when there are
    /// snapshots, since they are usually most of it and the one part Purge removes.
    private var snapshotLinkedState: OverviewLinkedRowState {
        if highlightedID == OverviewDiskBar.purgeableID, (snapshotStore.snapshots?.count ?? 0) > 0 {
            return .emphasized
        }
        return linkedRowState(OverviewSnapshotRow.id)
    }

    /// Things inside System Data that Purge can remove. They are part of the used
    /// space above but have no place in the bar, so they get a card of their own
    /// where every row ends in its action and any size goes in the line under the
    /// title, instead of a figure that would read like the bar's.
    private func systemDataCard(now: Date) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
            Text("Hidden in System Data")
                .font(AppStyle.Typography.headline)
                .foregroundStyle(AppColors.textSecondary)
                .padding(.horizontal, AppStyle.Spacing.xxSmall)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                // No tool says how much these take, so the row has no size.
                // Always shown, even with none, so people learn these exist and where
                // to find them when they do.
                OverviewSnapshotRow(
                    snapshotStore: snapshotStore,
                    now: now,
                    linkedState: snapshotLinkedState
                )
                .id(OverviewSpotlight.timeMachineSnapshots)
                // Apple Intelligence's models, macOS 27 only, and only when there is
                // something on the Mac, a block in place, or a removal to report (#133).
                if appleIntelligenceStore.isRelevant {
                    InsetCardDivider()
                    OverviewAppleIntelligenceRow(
                        store: appleIntelligenceStore,
                        linkedState: linkedRowState(OverviewAppleIntelligenceRow.id)
                    )
                }
            }
            .overviewCard()
        }
    }

    // MARK: Footnotes

    @ViewBuilder
    private func footnotes(now: Date) -> some View {
        let trashNote = trashNote
        let scheduleNote = scheduleNote(now: now)
        if trashNote != nil || scheduleNote != nil {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                // The Trash size is SF Rounded; the clock time is not a size (#504).
                if let trashNote {
                    Text(figures: trashNote, style: AppStyle.Typography.metadata)
                }
                if let scheduleNote {
                    Text(scheduleNote)
                        .font(AppStyle.Typography.metadata)
                }
            }
            .foregroundStyle(AppColors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    static let trashNoteThresholdBytes: Int64 = 1_000_000_000

    /// Trash is plural (iCloud Drive keeps its own), and emptying it is the user's
    /// call in Finder, so this only says where the space is. Below a gigabyte,
    /// emptying it would not change anything the page shows.
    private var trashNote: String? {
        guard trashStore.access == .readable, trashStore.trashBytes >= Self.trashNoteThresholdBytes else { return nil }
        return String(localized: "\(formatBytes(trashStore.trashBytes)) of the used space is already in the Trash, including iCloud Drive. Emptying it in Finder frees it.")
    }

    private func scheduleNote(now: Date) -> String? {
        guard schedule.isEnabled else { return nil }
        let next = ScheduledCleaningRegistrar.shared.nextCleanDate(referenceDate: now)
        let day = relativeDateText(for: next, referenceDate: now)
        let time = next.formatted(date: .omitted, time: .shortened)
        return String(localized: "Next scheduled clean: \(day) at \(time)")
    }
}

// MARK: - Category row

private struct OverviewCategoryRow: View {
    let category: OverviewCategory
    let bytes: Int64
    let share: Double
    let now: Date
    let linkedState: OverviewLinkedRowState

    @EnvironmentObject private var store: PurgeStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var phase: OverviewCategoryPhase { store.overviewPhase(for: category) }
    private var record: ScanRecord? { store.applicableRecord(for: category) }
    private var isRecorded: Bool { store.isShowingRecordedFigure(for: category) }

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            OverviewIconTile(
                symbol: OverviewCategoryStyle.symbol(category),
                color: OverviewCategoryStyle.tileColor(category)
            )

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                    Text(OverviewCategoryStyle.name(category))
                        .font(AppStyle.Typography.headline)
                    if OverviewCategoryStyle.isReview(category), showsFigure, !isEmptyLargeFiles {
                        AppBadge(text: String(localized: "Review first"), tone: .warning)
                    }
                }
                statusLine
            }

            Spacer(minLength: AppStyle.Spacing.small)

            trailing
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: phase)
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.small)
        .overviewLinked(linkedState)
        .background(isHovering || linkedState == .emphasized ? AppColors.fillSecondary.opacity(0.5) : .clear)
        .contentShape(Rectangle())
        // When the figure was measured. Only on hover: App Caches and Dev Tools rescan
        // every launch, so a time on every row would mostly say "just now".
        .help(scanTimeHelp)
        // No chevron: the hover fill and the pointing hand say the row opens its tab.
        .onHover(perform: setHovering)
        .onDisappear { setHovering(false) }
        .onTapGesture { open() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
    }

    /// Pushes the pointing hand once per hover and always pops it, so a row that
    /// goes away under the pointer cannot leave the cursor stuck.
    private func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        if hovering {
            NSCursor.pointingHand.push()
        } else {
            NSCursor.pop()
        }
    }

    private var scanTimeHelp: String {
        guard phase == .ready || isRecorded, let record else { return "" }
        return String(localized: "Scanned \(compactAgoText(from: record.completedAt, to: now))")
    }

    private var showsFigure: Bool {
        phase == .ready || phase == .scanning || isRecorded
    }

    /// A finished Large Files scan, live or saved, that found nothing under the
    /// current filters. There is nothing to review and no size to show, so the row
    /// explains the filters instead and offers to change them (#279).
    private var isEmptyLargeFiles: Bool {
        guard category == .largeFiles else { return false }
        if phase == .ready { return store.totals(for: category).count == 0 }
        // A saved zero that is waiting or being rescanned keeps its place in the
        // queue; "Change filter" only makes sense once nothing is coming.
        if phase == .notScanned, isRecorded, let record { return record.count == 0 }
        return false
    }

    /// While scanning, the text itself shimmers; a spinner beside it would come and
    /// go with every pass of the scan.
    private var statusLine: some View {
        Text(figures: statusText, style: AppStyle.Typography.callout)
            .lineLimit(1)
            .foregroundStyle(AppColors.textSecondary)
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : OverviewMotion.number, value: statusText)
            .shimmeringText(phase == .scanning)
    }

    @ViewBuilder
    private var trailing: some View {
        switch phase {
        case .needsAccess:
            // The header's Look deeper and the sidebar notice already ask; a button on
            // every locked row would repeat the same ask three times.
            Image(systemName: "lock")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppColors.textTertiary)
                .padding(.trailing, AppStyle.Spacing.xxxSmall)
        case .notScanned where !isRecorded:
            Button("Scan") { store.requestScan(category.step) }
                .buttonStyle(.purge(.secondary))
        case .waiting where !isRecorded:
            // Nothing saved to show until its scan lands.
            EmptyView()
        case .ready where isEmptyLargeFiles, .notScanned where isEmptyLargeFiles:
            // "0%  0 bytes" gives the user nothing to act on. The filters do.
            Button(String(localized: "Change filter")) { store.selectedTab = .largeFiles }
                .buttonStyle(.purge(.secondary))
        case .scanning, .waiting, .ready, .notScanned:
            HStack(spacing: AppStyle.Spacing.small) {
                Text(OverviewCategoryStyle.shareText(share))
                    .font(AppStyle.Typography.metadata.numbers)
                    .foregroundStyle(AppColors.textTertiary)
                    .overviewNumberTransition(share, reduceMotion: reduceMotion)
                Text(formatStorageBytes(bytes))
                    .font(AppStyle.Typography.sectionTitle.numbers)
                    .overviewNumberTransition(bytes, reduceMotion: reduceMotion)
                    .foregroundStyle(isRecorded ? AppColors.textSecondary : AppColors.textPrimary)
                    .frame(minWidth: 64, alignment: .trailing)
            }
        }
    }

    private var statusText: String {
        switch phase {
        case .needsAccess:
            return String(localized: "Needs Full Disk Access")
        case .scanning:
            if category == .apps, !store.isScanningInstalledApps {
                return String(localized: "Measuring each app and its files…")
            }
            return String(localized: "Scanning…")
        case .waiting:
            return String(localized: "Up next")
        case .notScanned:
            if let record, isRecorded {
                return recordedDetail(record)
            }
            return String(localized: "Not scanned yet")
        case .ready:
            return liveDetail
        }
    }

    /// One fact per row, the one worth acting on. Item counts live on each tab.
    private var liveDetail: String {
        let totals = store.totals(for: category)
        switch category {
        case .appCaches, .devTools:
            return cacheDetail(safeBytes: store.safeCleanupBytes(for: category) ?? 0)
        case .largeFiles:
            return largeFilesDetail(count: totals.count)
        case .apps:
            let unused = store.installedApps.filter { app in
                guard let opened = app.lastOpened else { return false }
                return now.timeIntervalSince(opened) > 90 * 24 * 60 * 60
            }.count
            return unused > 0
                ? String(localized: "\(unused) not opened in 90 days")
                : String(localized: "\(totals.count) apps")
        case .leftovers:
            guard totals.count > 0 else { return String(localized: "Nothing left behind") }
            return String(localized: "\(totals.count) items")
        }
    }

    private func largeFilesDetail(count: Int) -> String {
        OverviewLargeFilesLine.text(count: count, filter: store.largeFileFilter)
    }

    private func cacheDetail(safeBytes: Int64) -> String {
        safeBytes > 0 ? String(localized: "\(formatBytes(safeBytes)) safe to clean") : String(localized: "Nothing safe to clean")
    }

    /// The same fact as the live line, where the record holds it.
    private func recordedDetail(_ record: ScanRecord) -> String {
        switch category {
        case .appCaches, .devTools:
            if let safeBytes = record.safeBytes {
                return cacheDetail(safeBytes: safeBytes)
            }
            return String(localized: "\(record.count) items")
        case .leftovers:
            guard record.count > 0 else { return String(localized: "Nothing left behind") }
            return String(localized: "\(record.count) items")
        case .largeFiles:
            return largeFilesDetail(count: record.count)
        case .apps:
            return String(localized: "\(record.count) apps")
        }
    }

    private func open() {
        if phase == .needsAccess {
            store.isLookDeeperPresented = true
            return
        }
        switch category {
        case .appCaches, .devTools:
            // The row's line is the safe-to-clean figure, so the tab opens on that
            // list with it selected, for this visit only.
            store.openFromOverview(category)
        case .largeFiles:
            store.selectedTab = .largeFiles
        case .apps:
            store.uninstallSection = .installedApps
            store.selectedTab = .uninstaller
        case .leftovers:
            store.uninstallSection = store.overviewLeftoversSection
            store.selectedTab = .uninstaller
        }
    }
}

/// A System Settings style tile: the category color with a soft top-to-bottom
/// gradient, a hairline rim, and a white filled glyph. Leave `symbol` out for an
/// empty tile, which is how free space is drawn. `imageName` shows an icon
/// from the asset catalog as the whole tile instead, for Apple's own Apple
/// Intelligence mark. `appPath` shows that app's own icon, the one Finder and the
/// Dock draw, for Time Machine. Every tile uses the same continuous outline;
/// image icons keep their own artwork without an added rim.
struct OverviewIconTile: View {
    var symbol: String?
    let color: Color
    /// Purgeable space: the bar segment's stripes, filling the tile.
    var isStriped = false
    var imageName: String? = nil
    var appPath: String? = nil

    static let size = AppStyle.IconTile.size
    private static let shape = AppStyle.IconTile.shape()
    /// An app icon fills about 82% of its canvas and leaves the rest clear, where a
    /// catalog mark fills the whole tile. Drawing the icon this much larger than the
    /// slot makes its body the same size as the tiles around it before clipping.
    private static let appIconScale: CGFloat = 1 / 0.82

    private var tileBackground: some View {
        Self.shape
            .fill(color)
            // Lighter at the top, a touch darker at the bottom.
            .overlay(Self.shape.fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0)], startPoint: .top, endPoint: .bottom)))
            .overlay(Self.shape.fill(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.12)], startPoint: .top, endPoint: .bottom)))
    }

    private var rim: some View {
        Self.shape.strokeBorder(
            LinearGradient(colors: [.white.opacity(0.35), .black.opacity(0.12)], startPoint: .top, endPoint: .bottom),
            lineWidth: 0.5
        )
    }

    var body: some View {
        Group {
            if let imageName {
                Image(imageName)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: Self.size, height: Self.size)
            } else if let appPath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: appPath))
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: Self.size * Self.appIconScale, height: Self.size * Self.appIconScale)
                    .frame(width: Self.size, height: Self.size)
            } else if isStriped {
                PurgeableStripes()
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.18), radius: 0.5, y: 0.5)
                    .frame(width: Self.size, height: Self.size)
                    .background { tileBackground }
                    .overlay { rim }
            } else {
                // Free space: an empty tile, outlined in the bar's free color.
                Self.shape
                    .strokeBorder(color, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5]))
                    .frame(width: Self.size, height: Self.size)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(Self.shape)
        .accessibilityHidden(true)
    }
}

struct OverviewPlainRow: View {
    /// What an info button beside the title opens.
    struct Info {
        let text: String
        let help: String
        let accessibilityLabel: String
    }

    var symbol: String?
    let color: Color
    var isStriped = false
    let title: String
    let detail: String
    var info: Info?
    let bytes: Int64
    let share: Double
    let linkedState: OverviewLinkedRowState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShowingInfo = false

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            OverviewIconTile(symbol: symbol, color: color, isStriped: isStriped)
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xxSmall) {
                    Text(LocalizedStringKey(title))
                        .font(AppStyle.Typography.headline)
                    if let info {
                        infoButton(info)
                    }
                }
                Text(figures: detail, style: AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: AppStyle.Spacing.small)
            Text(OverviewCategoryStyle.shareText(share))
                .font(AppStyle.Typography.metadata.numbers)
                .foregroundStyle(AppColors.textTertiary)
                .overviewNumberTransition(share, reduceMotion: reduceMotion)
            Text(formatStorageBytes(bytes))
                .font(AppStyle.Typography.sectionTitle.numbers)
                .overviewNumberTransition(bytes, reduceMotion: reduceMotion)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.small)
        .overviewLinked(linkedState)
        .background(linkedState == .emphasized ? AppColors.fillSecondary.opacity(0.5) : .clear)
        .accessibilityElement(children: info == nil ? .combine : .contain)
    }

    /// The same button and popover as the snapshots row's.
    private func infoButton(_ info: Info) -> some View {
        Button {
            isShowingInfo = true
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(AppColors.textTertiary)
        }
        .buttonStyle(.plain)
        .help(info.help)
        .accessibilityLabel(info.accessibilityLabel)
        .popover(isPresented: $isShowingInfo, arrowEdge: .bottom) {
            Text(info.text)
                .font(AppStyle.Typography.callout)
                .foregroundStyle(AppColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(AppStyle.Spacing.medium)
                .frame(width: 320)
        }
    }
}

// MARK: - Time Machine snapshots

/// Local Time Machine snapshots: Finder never shows them and macOS counts them as
/// System Data. A count and a date, since nothing reports their size. Remove deletes
/// all but the ones Time Machine may still need, with no password; after that the row
/// says what went.
private struct OverviewSnapshotRow: View {
    @ObservedObject var snapshotStore: LocalSnapshotStore
    let now: Date
    let linkedState: OverviewLinkedRowState

    @EnvironmentObject private var diskStore: DiskSummaryStore
    /// The snapshots the open confirmation names, nil while it's closed. Fixed when it
    /// opens, so the list changing underneath can't change what the click deletes. It
    /// drives the popover itself: a separate flag would show the popover built from
    /// the value before the click.
    @State private var plan: SnapshotRemovalPlan?
    @State private var isShowingInfo = false

    /// What the row is about, for the many people who have never heard of snapshots.
    private static let info = String(localized: "Time Machine saves a snapshot every hour so you can get files back without your backup disk. Old ones keep deleted files around and count as System Data. Remove keeps the newest snapshot, every one kept from a backup, and any that is in use or that macOS protects. Time Machine may still need those.")

    /// Not a bar segment of its own. The purgeable segment lifts it, since snapshots
    /// are usually most of that space; any other segment fades it with the rest.
    static let id = "timeMachineSnapshots"

    private var snapshots: LocalSnapshots? { snapshotStore.snapshots }
    private var removable: [LocalSnapshot] { snapshots?.removable ?? [] }

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            OverviewIconTile(symbol: nil, color: AppColors.Chart.everythingElse, appPath: "/System/Applications/Time Machine.app")
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xxSmall) {
                    Text("Time Machine snapshots")
                        .font(AppStyle.Typography.headline)
                    infoButton
                }
                Text(figures: detail, style: AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: AppStyle.Spacing.small)
            trailing
        }
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.small)
        .overviewLinked(linkedState)
        .background(linkedState == .emphasized ? AppColors.fillSecondary.opacity(0.5) : .clear)
        .accessibilityElement(children: .contain)
    }

    private var infoButton: some View {
        Button {
            isShowingInfo = true
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(AppColors.textTertiary)
        }
        .buttonStyle(.plain)
        .help("What are Time Machine snapshots?")
        .accessibilityLabel("About Time Machine snapshots")
        .popover(isPresented: $isShowingInfo, arrowEdge: .bottom) {
            Text(Self.info)
                .font(AppStyle.Typography.callout)
                .foregroundStyle(AppColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(AppStyle.Spacing.medium)
                .frame(width: 320)
        }
    }

    /// Remove whenever there is something to remove, including after a removal that
    /// failed or couldn't be checked, so it can always be tried again. Otherwise Disk
    /// Utility, when the kept ones may be stuck or a removal left some behind.
    @ViewBuilder
    private var trailing: some View {
        if !removable.isEmpty || snapshotStore.isRemoving {
            removeButton
        } else if showsDiskUtility {
            Button("Open Disk Utility") { Self.openDiskUtility() }
                .buttonStyle(.purge(.secondary, size: .small))
                .help(String(localized: "Purge keeps the newest snapshot, every one kept from a backup, and any that is in use or that macOS protects. Time Machine may still need those. To delete them too, choose View > Show APFS Snapshots in Disk Utility."))
        }
    }

    private var showsDiskUtility: Bool {
        switch snapshotStore.currentRemovalOutcome {
        case .someLeft, .noneRemoved: return true
        case .removed, .unverified, .backupRunning, .notChecked, .stoppedUnchecked, nil: return snapshots?.newestIsOld(now: now) ?? false
        }
    }

    private var removeButton: some View {
        Button {
            plan = SnapshotRemovalPlan(snapshots: removable)
        } label: {
            CleaningButtonLabel(
                title: snapshotStore.isRemoving ? "Removing..." : "Remove",
                systemImage: nil,
                isCleaning: snapshotStore.isRemoving
            )
        }
        .buttonStyle(.purge(.secondary, size: .small))
        .disabled(snapshotStore.isRemoving)
        .help("Remove the snapshots Time Machine no longer needs")
        .popover(item: $plan, arrowEdge: .bottom) { plan in
            OverviewSnapshotConfirmation(
                snapshots: plan.snapshots,
                now: now,
                onCancel: { self.plan = nil },
                onOpenDiskUtility: {
                    self.plan = nil
                    Self.openDiskUtility()
                },
                onConfirm: {
                    self.plan = nil
                    Task {
                        await snapshotStore.remove(plan.snapshots)
                        diskStore.refresh()
                    }
                }
            )
        }
    }

    private var detail: String {
        switch snapshotStore.currentRemovalOutcome {
        case .removed(let removed, let freedBytes):
            var text = removed == 1 ? String(localized: "Removed 1") : String(localized: "Removed \(removed)")
            if let freedBytes { text += String(localized: " and freed \(formatBytes(freedBytes))") }
            return text + String(localized: ", kept the newest")
        case .someLeft(let removed, let left):
            return String(localized: "Removed \(removed), but \(left) couldn't be removed")
        case .noneRemoved:
            return String(localized: "These couldn't be removed. Try again, or use Disk Utility.")
        case .unverified:
            return String(localized: "Couldn't check what was removed. Try again in a moment.")
        case .backupRunning:
            return String(localized: "Time Machine is backing up. Try again when it's done.")
        case .notChecked:
            return String(localized: "Couldn't check the snapshots, so nothing was removed.")
        case .stoppedUnchecked(let removed):
            let text = removed == 1 ? String(localized: "Removed 1") : String(localized: "Removed \(removed)")
            return text + String(localized: ", then couldn't check Time Machine. Try again in a moment.")
        case nil:
            break
        }
        guard let snapshots else {
            return snapshotStore.hasTriedReading ? String(localized: "Couldn't check right now") : String(localized: "Checking...")
        }
        guard let oldest = snapshots.oldest else {
            return String(localized: "None on this Mac right now")
        }
        let when = Self.dayText(oldest, now: now)
        if snapshots.count == 1 {
            return String(localized: "1 on this Mac, from \(when), kept for the next backup")
        }
        return String(localized: "\(snapshots.count) on this Mac, the oldest from \(when)")
    }

    /// "today", "yesterday", or a short date.
    static func dayText(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "yesterday")
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func openDiskUtility() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.DiskUtility") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// The snapshots a confirmation lists, a group for each day they were taken on.
///
/// For showing only. They are put in order of the time in their names, which is
/// what the list shows, so one day is never split in two after the clock went back.
/// What Remove deletes is the plan's own array, in its own order.
nonisolated struct SnapshotDayGroup: Equatable {
    /// "Today", "Yesterday", or a short date.
    let day: String
    let snapshots: [LocalSnapshot]

    static func groups(
        of snapshots: [LocalSnapshot],
        now: Date,
        calendar: Calendar = .current
    ) -> [SnapshotDayGroup] {
        let ordered = snapshots.sorted { $0.date != $1.date ? $0.date < $1.date : $0.name < $1.name }
        var days: [(start: Date, snapshots: [LocalSnapshot])] = []
        for snapshot in ordered {
            let start = calendar.startOfDay(for: snapshot.date)
            if days.last?.start == start {
                days[days.count - 1].snapshots.append(snapshot)
            } else {
                days.append((start, [snapshot]))
            }
        }
        return days.map { SnapshotDayGroup(day: dayLabel($0.start, now: now, calendar: calendar), snapshots: $0.snapshots) }
    }

    static func dayLabel(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "Yesterday")
        }
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}

/// What one open confirmation lists and Remove deletes. The confirmation shows these
/// snapshots and Remove is handed the same array, so the two can't differ (#331).
struct SnapshotRemovalPlan: Identifiable {
    let id = UUID()
    let snapshots: [LocalSnapshot]
}

/// Snapshots can't be put back, so removing them asks first, says what they hold
/// (most people have never heard of them), and lists each one that will go.
private struct OverviewSnapshotConfirmation: View {
    let snapshots: [LocalSnapshot]
    let now: Date
    let onCancel: () -> Void
    let onOpenDiskUtility: () -> Void
    let onConfirm: () -> Void

    private var count: Int { snapshots.count }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                Text(count == 1 ? LocalizedStringKey("Remove 1 Time Machine snapshot?") : LocalizedStringKey("Remove \(count) Time Machine snapshots?"))
                    .font(AppStyle.Typography.sectionTitle)
                    .foregroundStyle(AppColors.textPrimary)
                Text("Purge keeps the newest snapshot, every one kept from a backup, and any that is in use or that macOS protects. Time Machine may still need those. Backups on your backup disk aren't touched.")
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            RemovalNotice(
                tone: .permanent,
                lead: String(localized: "Removed snapshots can't be put back"),
                detail: String(localized: "They may hold the only copy of files you changed or deleted since your last backup.")
            )

            snapshotList

            HStack(spacing: AppStyle.Spacing.xSmall) {
                Button("Open Disk Utility", action: onOpenDiskUtility)
                    .buttonStyle(.purge(.quiet, size: .small))
                    .help("In Disk Utility, choose View > Show APFS Snapshots to pick which ones to delete.")
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Remove Snapshots", action: onConfirm)
                    .buttonStyle(.purge(.destructive))
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 460)
    }

    /// Each snapshot that will go, oldest first. The day is named once, on its first
    /// row, with each time on the right, and a hairline sits between days. Scrolls
    /// past about eight rows, since a day of hourly snapshots is 24.
    private var snapshotList: some View {
        let groups = SnapshotDayGroup.groups(of: snapshots, now: now)
        return ScrollView {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    if index > 0 {
                        InsetCardDivider(horizontalInset: 0)
                    }
                    VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                        ForEach(Array(group.snapshots.enumerated()), id: \.element.uuid) { row, snapshot in
                            snapshotRow(day: group.day, showsDay: row == 0, snapshot: snapshot)
                        }
                    }
                }
            }
            .padding(.horizontal, AppStyle.Spacing.small)
            .padding(.vertical, AppStyle.Spacing.xSmall)
        }
        .frame(maxHeight: 168)
        .fixedSize(horizontal: false, vertical: true)
        .background(AppColors.fillSecondary, in: RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Snapshots to remove"))
    }

    /// One snapshot: its day, drawn only on the day's first row, and its time. Read
    /// aloud with the day on every row.
    private func snapshotRow(day: String, showsDay: Bool, snapshot: LocalSnapshot) -> some View {
        let time = snapshot.date.formatted(date: .omitted, time: .shortened)
        return HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.small) {
            Text(verbatim: day)
                .font(AppStyle.Typography.callout)
                .foregroundStyle(AppColors.textPrimary)
                .opacity(showsDay ? 1 : 0)
            Spacer(minLength: AppStyle.Spacing.small)
            Text(verbatim: time)
                .font(AppStyle.Typography.callout.numbers)
                .foregroundStyle(AppColors.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(day), \(time)"))
    }
}

// MARK: - Bar and row highlight

/// How a row looks while the pointer is on the bar: the matching row lifts, the
/// others lose their color and fade, so the eye goes straight to the one that
/// matches. It only runs this way: hovering a row leaves the bar alone.
enum OverviewLinkedRowState: Equatable {
    case normal
    case emphasized
    case dimmed
}

extension View {
    func overviewLinked(_ state: OverviewLinkedRowState) -> some View {
        self
            .saturation(state == .dimmed ? 0 : 1)
            .opacity(state == .dimmed ? 0.4 : 1)
    }
}

// MARK: - Card

extension View {
    /// The card surface. Rows are clipped to its rounded shape so a row's hover fill
    /// stays inside the corners, and the border is drawn over them so the fill
    /// can't cover it.
    func overviewCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
        return self
            .background(shape.fill(AppColors.surfaceCard))
            .clipShape(shape)
            .overlay(shape.strokeBorder(AppColors.borderSubtle))
    }
}

// MARK: - Number transitions

extension View {
    /// Rolls a size or share to its new value the way figures do elsewhere in the
    /// app, instead of snapping on each scan update.
    func overviewNumberTransition<V: Equatable>(_ value: V, reduceMotion: Bool) -> some View {
        self
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : OverviewMotion.number, value: value)
    }
}

enum OverviewMotion {
    /// The app's number roll (see the page header subtitle).
    static let number = Animation.easeInOut(duration: 0.45)
    /// The disk bar's segments. A little longer than the scan's publish beat, so each
    /// update picks up from the last one mid-glide and the bar fills without steps.
    static let bar = Animation.easeOut(duration: 0.6)
}

// MARK: - Large Files line

/// The Large Files row's line. It names both filters the scan ran under, so a
/// zero says what was looked for: "No files over 1 GB not used in a year" (#279).
nonisolated enum OverviewLargeFilesLine {
    static func text(count: Int, filter: LargeFileFilterSnapshot) -> String {
        let size = filter.size.label
        if let span = filter.age.rowSpan {
            return count == 0
                ? String(localized: "No files over \(size) not used in \(span)")
                : String(localized: "\(count) files over \(size) not used in \(span)")
        }
        return count == 0
            ? String(localized: "No files over \(size)")
            : String(localized: "\(count) files over \(size)")
    }
}

// MARK: - Styling shared with the sidebar

enum OverviewCategoryStyle {
    static func name(_ category: OverviewCategory) -> String {
        switch category {
        case .appCaches: return String(localized: "App Caches")
        case .devTools: return String(localized: "Dev Tools")
        case .largeFiles: return String(localized: "Large Files")
        // "Installed apps", not "Apps": System Settings has an Applications row that
        // counts only the apps themselves, and this total includes their files.
        case .apps: return String(localized: "Installed apps")
        case .leftovers: return String(localized: "Leftovers from deleted apps")
        }
    }

    static func symbol(_ category: OverviewCategory) -> String {
        switch category {
        case .appCaches: return "internaldrive.fill"
        case .devTools: return "hammer.fill"
        case .largeFiles: return "doc.fill"
        case .apps: return "square.grid.2x2.fill"
        case .leftovers: return "shippingbox.fill"
        }
    }

    /// The icon tile's color: the bar color, deepened where white would not show or
    /// the two blues would run together.
    static func tileColor(_ category: OverviewCategory) -> Color {
        switch category {
        case .appCaches: return AppColors.Chart.appCachesTile
        case .devTools: return AppColors.Chart.devToolsTile
        case .leftovers: return AppColors.Chart.leftoversTile
        case .largeFiles, .apps: return color(category)
        }
    }

    static func color(_ category: OverviewCategory) -> Color {
        switch category {
        case .appCaches: return AppColors.Chart.appCaches
        case .devTools: return AppColors.Chart.devTools
        case .largeFiles: return AppColors.Chart.largeFiles
        case .apps: return AppColors.Chart.apps
        case .leftovers: return AppColors.Chart.leftovers
        }
    }

    /// The user's own files and apps: Purge never cleans these on its own.
    static func isReview(_ category: OverviewCategory) -> Bool {
        switch category {
        case .appCaches, .devTools: return false
        case .largeFiles, .apps, .leftovers: return true
        }
    }

    /// The share of the disk, written the way the Mac's language writes a percentage:
    /// "7.8%" in English and "7,8 %" in Russian, beside sizes that already read "5,04 ГБ".
    /// `locale` is injected so the tests can check both without touching the process's own.
    static func shareText(_ share: Double, locale: Locale = .current) -> String {
        if share <= 0 { return (0.0).formatted(.percent.precision(.fractionLength(0)).locale(locale)) }
        let oneDecimal = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(1)).locale(locale)
        if share < 0.001 { return "<" + (0.001).formatted(oneDecimal) }
        return share.formatted(oneDecimal)
    }
}

// MARK: - Disk bar

/// One bar for the whole disk. Small segments get a minimum width so a 3 GB cache
/// folder on a 500 GB disk is still visible; the space comes out of the largest one.
struct OverviewDiskBar: View {
    struct Segment: Identifiable {
        let id: String
        let label: String
        let bytes: Int64
        let color: Color
        /// Drawn as `PurgeableStripes` instead of `color`.
        var isStriped = false
    }

    let segments: [Segment]
    /// The segment to keep at full strength; the rest fade. Nil shows them all.
    var highlightedID: String?
    /// The segment under the pointer, or nil when it leaves the bar.
    var onHover: (String?) -> Void = { _ in }

    static let everythingElseID = "everythingElse"
    static let freeID = "free"
    static let purgeableID = "purgeable"

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let height: CGFloat = 14
    private static let fadedOpacity: Double = 0.3
    private nonisolated static let gap: CGFloat = AppStyle.Spacing.xxxSmall
    private nonisolated static let minimumWidth: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            let layout = Self.layout(for: segments.map(\.bytes), in: geometry.size.width)
            // Every segment stays in the bar, empty ones at zero width, so a category
            // that turns up mid-scan grows out of its neighbour instead of popping in,
            // and the widths animate as one. The capsule clip rounds whichever
            // segments happen to sit at the ends.
            ZStack(alignment: .leading) {
                ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                    Group {
                        if segment.isStriped {
                            PurgeableStripes()
                        } else {
                            Rectangle().fill(segment.color)
                        }
                    }
                    .opacity(highlightedID == nil || highlightedID == segment.id ? 1 : Self.fadedOpacity)
                    .frame(width: layout[index].width)
                    .offset(x: layout[index].x)
                }
            }
            .frame(width: geometry.size.width, height: Self.height, alignment: .leading)
            .clipShape(Capsule(style: .continuous))
            .animation(reduceMotion ? nil : OverviewMotion.bar, value: layout)
            // One hover for the whole bar, read by position: the 2 pt gaps between
            // segments then belong to the nearest one instead of flickering to nothing.
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    onHover(Self.segmentIndex(at: location.x, in: layout).map { segments[$0].id })
                case .ended:
                    onHover(nil)
                }
            }
        }
        .frame(height: Self.height)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
    }

    /// The visible segment under `x`, or the nearest one when `x` falls in a gap.
    nonisolated static func segmentIndex(at x: CGFloat, in layout: [Placement]) -> Int? {
        let visible = layout.indices.filter { layout[$0].width > 0 }
        if let hit = visible.first(where: { x >= layout[$0].x && x <= layout[$0].x + layout[$0].width }) {
            return hit
        }
        return visible.min { distance(x, to: layout[$0]) < distance(x, to: layout[$1]) }
    }

    private nonisolated static func distance(_ x: CGFloat, to placement: Placement) -> CGFloat {
        x < placement.x ? placement.x - x : x - (placement.x + placement.width)
    }

    nonisolated struct Placement: Equatable, Sendable {
        let x: CGFloat
        let width: CGFloat
    }

    /// Where each segment sits, empty ones included at zero width. The gap goes
    /// before every visible segment but the first.
    nonisolated static func layout(for bytes: [Int64], in totalWidth: CGFloat) -> [Placement] {
        let visibleIndices = bytes.indices.filter { bytes[$0] > 0 }
        let visibleWidths = widths(for: visibleIndices.map { bytes[$0] }, in: totalWidth)
        var placements = [Placement]()
        placements.reserveCapacity(bytes.count)
        var x: CGFloat = 0
        var visibleIndex = 0
        for index in bytes.indices {
            guard bytes[index] > 0 else {
                placements.append(Placement(x: x, width: 0))
                continue
            }
            if visibleIndex > 0 { x += gap }
            let width = visibleWidths[visibleIndex]
            placements.append(Placement(x: x, width: width))
            x += width
            visibleIndex += 1
        }
        return placements
    }

    private var accessibilityText: String {
        segments
            .filter { $0.bytes > 0 }
            .map { String(localized: "\($0.label) \(formatStorageBytes($0.bytes))") }
            .joined(separator: ", ")
    }

    nonisolated static func widths(for bytes: [Int64], in totalWidth: CGFloat) -> [CGFloat] {
        guard !bytes.isEmpty else { return [] }
        let available = max(0, totalWidth - gap * CGFloat(bytes.count - 1))
        let sum = bytes.reduce(0, +)
        guard sum > 0 else { return bytes.map { _ in 0 } }
        var widths = bytes.map { max(minimumWidth, available * CGFloat($0) / CGFloat(sum)) }
        let overflow = widths.reduce(0, +) - available
        if overflow > 0, let largest = widths.indices.max(by: { widths[$0] < widths[$1] }) {
            widths[largest] = max(minimumWidth, widths[largest] - overflow)
        }
        return widths
    }
}

// MARK: - Purgeable stripes

/// Purgeable space: free space's grey crossed with diagonal stripes, on the bar
/// and on its row's tile. It reads as free space that isn't empty yet.
struct PurgeableStripes: View {
    /// Distance between stripes along the bar, and each stripe's width.
    private static let pitch: CGFloat = 5
    private static let lineWidth: CGFloat = 2

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(AppColors.Chart.freeSpace))
            var stripes = Path()
            var x = -size.height
            while x < size.width {
                stripes.move(to: CGPoint(x: x, y: size.height))
                stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += Self.pitch
            }
            context.stroke(stripes, with: .color(AppColors.Chart.purgeableStripe), lineWidth: Self.lineWidth)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Scan step names

extension ScanStep {
    /// How the Overview and the scan tabs name a step in "Scanning …" text.
    var displayName: String {
        switch self {
        case .cachesAndDevTools: return String(localized: "App Caches and Dev Tools")
        case .largeFiles: return String(localized: "Large Files")
        case .apps: return String(localized: "installed apps")
        case .leftovers: return String(localized: "leftovers from deleted apps")
        case .everythingElse: return String(localized: "Everything else")
        case .commandLineTools: return String(localized: "command-line tools")
        }
    }
}

// MARK: - Clean safe items

/// What Clean Safe Items (in `PageHeaderActionBar`) will move, by tab, with a way to look first. Review opens
/// the tab on its Safe list with exactly these items selected.
struct OverviewCleanSafeConfirmation: View {
    @EnvironmentObject private var store: PurgeStore
    /// The Overview's own figures, so each "of" total matches its row.
    let breakdown: OverviewBreakdown
    let onCancel: () -> Void
    let onConfirm: () -> Void
    let onReview: (OverviewCategory) -> Void

    private static let categories: [OverviewCategory] = [.appCaches, .devTools]

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                Text("Move \(formatBytes(store.safeRecoverableBytes)) to the Trash?")
                    .font(AppStyle.Typography.sectionTitle.numbers)
                    .foregroundStyle(AppColors.textPrimary)
                Text("Only items marked Safe. They rebuild when needed, and you can put anything back from the Trash.")
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: AppStyle.Spacing.xSmall) {
                ForEach(Self.categories, id: \.self) { category in
                    let bytes = store.safeCleanupBytes(for: category) ?? 0
                    if bytes > 0 {
                        row(category, bytes: bytes)
                    }
                }
            }

            HStack(spacing: AppStyle.Spacing.xSmall) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Move to Trash", action: onConfirm)
                    .buttonStyle(.purge(.destructive))
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 400)
    }

    private func row(_ category: OverviewCategory, bytes: Int64) -> some View {
        HStack(spacing: AppStyle.Spacing.small) {
            OverviewIconTile(
                symbol: OverviewCategoryStyle.symbol(category),
                color: OverviewCategoryStyle.tileColor(category)
            )
            Text(OverviewCategoryStyle.name(category))
                .font(AppStyle.Typography.headline)
                .foregroundStyle(AppColors.textPrimary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: AppStyle.Spacing.small)
            (Text(formatBytes(bytes)).foregroundColor(AppColors.textPrimary)
                + Text(" of \(formatStorageBytes(breakdown.bytes(for: category)))"))
                .font(AppStyle.Typography.body.numbers)
                .foregroundStyle(AppColors.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
            Button("Review") { onReview(category) }
                .buttonStyle(.purge(.quiet, size: .small))
        }
        .accessibilityElement(children: .contain)
    }
}

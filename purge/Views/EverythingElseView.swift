import AppKit
import SwiftUI

// MARK: - Style

/// Names, explanations and colours for the Everything else page (#159). The
/// groups say where the space is; the buckets say what you can do about it, and
/// the colours follow the buckets.
enum EverythingElseStyle {
    static func name(_ group: EverythingElseGroup) -> String {
        switch group {
        case .otherApps: return String(localized: "Other Apps")
        case .mediaLibraries: return String(localized: "Media Libraries")
        case .mailAndMessages: return String(localized: "Mail & Messages")
        case .protectedCaches: return String(localized: "Protected Caches")
        case .developer: return String(localized: "Developer")
        case .appData: return String(localized: "App Data")
        case .documents: return String(localized: "Documents")
        case .otherUsers: return String(localized: "Other Users")
        case .trash: return String(localized: "Trash")
        case .macOS: return String(localized: "macOS")
        case .systemData: return String(localized: "System Data")
        }
    }

    /// What kinds of files the group holds. Shown on hover.
    static func detail(_ group: EverythingElseGroup) -> String {
        switch group {
        case .otherApps:
            return String(localized: "Apps and games that Steam, Epic, itch or JetBrains Toolbox installed.")
        case .mediaLibraries:
            return String(localized: "The libraries Photos, Music, TV, iMovie and GarageBand keep, and the sounds Logic Pro and GarageBand download.")
        case .mailAndMessages:
            return String(localized: "Mail's messages and attachments, and the photos and videos people send you in Messages.")
        case .protectedCaches:
            return String(localized: "Cache folders that aren't on Purge's list of caches known to rebuild themselves, so Purge leaves them alone.")
        case .developer:
            return String(localized: "Code projects, Xcode's other data, and the toolchains, packages and AI agent data that developer tools keep in hidden folders in your home folder.")
        case .appData:
            return String(localized: "Application Support, Containers and the rest of your Library that no installed app claims.")
        case .documents:
            return String(localized: "Your files in Documents, Desktop, Downloads, Movies, Music, Pictures and your other home folders, apart from what Large Files lists.")
        case .otherUsers:
            return String(localized: "Other accounts on this Mac, and the Shared folder.")
        case .trash:
            return String(localized: "Files you moved to the Trash. They take up space until you empty it.")
        case .macOS:
            return String(localized: "The operating system, on its own read-only volume. It can't be changed or removed.")
        case .systemData:
            return String(localized: "Snapshots, virtual memory, logs and other space macOS manages itself, plus anything Purge couldn't read.")
        }
    }

    /// The answer to "Why isn't this cleanable?" for a folder in the group.
    static func whyNotCleanable(_ group: EverythingElseGroup) -> String {
        switch group {
        case .otherApps:
            return String(localized: "This is an installed app or game. The store that installed it knows how to remove it, so Purge leaves that to it.")
        case .mediaLibraries, .mailAndMessages:
            return String(localized: "An app manages this library and expects every file in it. Removing parts of it from outside the app can corrupt the library, so Purge only ever shows it.")
        case .protectedCaches:
            return String(localized: "Purge cleans a cache only when it is on the list of caches known to rebuild themselves. This folder isn't on that list, so it could hold things the app can't get back.")
        case .appData:
            return String(localized: "App data holds settings, documents, databases and offline downloads. Only the cache folders inside it are known to be safe, and App Caches already lists those.")
        case .documents:
            return String(localized: "These are your own files. Purge never cleans them on its own; Large Files lists the biggest so you can decide one by one.")
        case .developer:
            return String(localized: "Projects and tool folders mix caches with source code, installed packages, keys and settings. Dev Tools lists the parts that are safe to clean; the rest stays.")
        case .otherUsers:
            return String(localized: "This belongs to another user on this Mac. Only that user, or an administrator in System Settings, can remove it.")
        case .trash, .macOS, .systemData:
            return detail(group)
        }
    }

    static func name(_ bucket: EverythingElseBucket) -> String {
        switch bucket {
        case .managedInApps: return String(localized: "Managed in Apps")
        case .yourFiles: return String(localized: "Your Files")
        case .leftAlone: return String(localized: "Left Alone")
        case .managedByMacOS: return String(localized: "Managed by macOS")
        }
    }

    static func explanation(_ bucket: EverythingElseBucket) -> String {
        switch bucket {
        case .managedInApps:
            return String(localized: "Free this space from inside the app that keeps it.")
        case .yourFiles:
            return String(localized: "Yours to keep or remove. Purge shows where they are and doesn't decide.")
        case .leftAlone:
            return String(localized: "Purge doesn't consider these safe to delete, so it never touches them.")
        case .managedByMacOS:
            return String(localized: "macOS creates and frees this space itself. There is nothing to do here.")
        }
    }

    static func color(_ bucket: EverythingElseBucket) -> Color {
        switch bucket {
        case .managedInApps: return AppColors.Chart.managedInApps
        case .yourFiles: return AppColors.Chart.yourFiles
        case .leftAlone: return AppColors.Chart.leftAlone
        case .managedByMacOS: return AppColors.Chart.managedByMacOS
        }
    }

    static func labelColor(_ bucket: EverythingElseBucket) -> Color {
        switch bucket {
        case .managedInApps, .yourFiles, .leftAlone: return AppColors.Chart.bucketLabel
        case .managedByMacOS: return AppColors.Chart.managedByMacOSLabel
        }
    }

    /// "41 smaller folders", or "Loose files" when there were none.
    static func smallerTitle(count: Int) -> String {
        switch count {
        case 0: return String(localized: "Loose files")
        case 1: return String(localized: "1 smaller folder")
        default: return String(localized: "\(count) smaller folders")
        }
    }

    static func actionTitle(_ action: EverythingElseFolderHint.Action) -> String {
        switch action {
        case .openApp(_, let title): return title
        case .openURL(_, let title): return title
        case .showInLargeFiles: return String(localized: "Show in Large Files")
        case .showInDevTools: return String(localized: "Show in Dev Tools")
        case .showInCommandLineTools: return String(localized: "Show in Uninstaller")
        }
    }
}

// MARK: - Overview row

/// The Everything else row (#159). Clicking it opens Everything else as its own
/// page, the map above the list; the Overview itself stays as it is. Like the
/// category rows, the hover fill and the pointing hand say it opens. Read only:
/// nothing here is selectable.
struct OverviewEverythingElseRow: View {
    let breakdown: OverviewBreakdown
    let linkedState: OverviewLinkedRowState

    @EnvironmentObject private var store: PurgeStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var phase: EverythingElsePhase { store.everythingElsePhase }

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            OverviewIconTile(symbol: "ellipsis", color: AppColors.Chart.everythingElse)
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text("Everything else")
                    .font(AppStyle.Typography.headline)
                Text(detail)
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .shimmeringText(isWalking)
            }
            Spacer(minLength: AppStyle.Spacing.small)
            Text(OverviewCategoryStyle.shareText(breakdown.share(of: breakdown.everythingElseBytes)))
                .font(AppStyle.Typography.metadata.numbers)
                .foregroundStyle(AppColors.textTertiary)
                .overviewNumberTransition(breakdown.everythingElseBytes, reduceMotion: reduceMotion)
            Text(formatStorageBytes(breakdown.everythingElseBytes))
                .font(AppStyle.Typography.sectionTitle.numbers)
                .overviewNumberTransition(breakdown.everythingElseBytes, reduceMotion: reduceMotion)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.small)
        .overviewLinked(linkedState)
        .background(isHovering || linkedState == .emphasized ? AppColors.fillSecondary.opacity(0.5) : .clear)
        .contentShape(Rectangle())
        .help("See what Everything else holds")
        .onHover(perform: setHovering)
        .onDisappear { setHovering(false) }
        .onTapGesture { store.showEverythingElsePage() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens what Everything else holds")
        .accessibilityAction { store.showEverythingElsePage() }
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

    /// A walk is running now, behind a finished map or not.
    private var isWalking: Bool {
        store.scanQueue.active == .everythingElse || store.isMeasuringEverythingElse
    }

    /// The row reads the same while a walk runs behind a finished map as it
    /// does on a first walk: the page still shows the last map meanwhile.
    private var detail: String {
        switch phase {
        case .waiting, .measuring, .refreshing:
            return String(localized: "Measuring what it holds…")
        case .notMeasured, .ready:
            return String(localized: "macOS, your documents and photos, and files Purge doesn't sort")
        }
    }
}

// MARK: - Page

/// Everything else as its own page (#159): what you can do about the space, in
/// four figures, over a map of the space itself. The map starts as one tile for
/// the whole of Everything else and divides as the walk measures each group,
/// under frosted glass with one capsule that says which group is being
/// measured; the glass clears once when the walk is done, and the map is
/// already there. Each group is a frame with its biggest folders drawn inside,
/// sized by space and coloured by what you can do. Pointing at a tile names it;
/// clicking it opens what it is and its one action. Read only: no checkbox, no
/// count toward cleaning, and no way to `FileDeleter` from here.
struct EverythingElseView: View {
    @EnvironmentObject private var store: PurgeStore
    @EnvironmentObject private var diskStore: DiskSummaryStore
    @EnvironmentObject private var trashStore: TrashStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var highlightedBucket: EverythingElseBucket?

    static let mapHeight: CGFloat = 460

    var body: some View {
        content
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)
            .padding(.bottom, AppStyle.Spacing.large)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: highlightedBucket)
    }

    /// The Trash's figure. Nil only when it can't be read, so the map says it
    /// needs access; while the first count runs it is zero.
    private var trashBytes: Int64? {
        switch trashStore.access {
        case .readable: return trashStore.trashBytes
        case .measuring: return 0
        case .unreadable: return nil
        }
    }

    private var phase: EverythingElsePhase { store.everythingElsePhase }

    @ViewBuilder
    private var content: some View {
        let breakdown = store.everythingElseBreakdown(
            totalBytes: diskStore.totalDiskBytes,
            freeBytes: diskStore.freeDiskBytes,
            trashBytes: trashBytes
        )
        // A walk that Stop ended leaves no figures: the map goes back to one tile.
        let shown = phase == .notMeasured ? nil : breakdown
        let openFolders = shown == nil ? [] : store.everythingElseOpenFolders
        let level = openFolders.isEmpty ? nil : store.everythingElseOpenLevel()
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            // The heading sits under the way back, in the page itself. The walk's
            // one line of status is at the right of it: why it has not started,
            // or which group it is on. Plain text that changes in place. With a
            // folder open (#437) the heading is the way back up, and the right
            // side says what the open folder holds.
            HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.small) {
                if openFolders.isEmpty {
                    Text("Everything else")
                        .font(AppStyle.Typography.pageTitle)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    // A blank in the title's size keeps the row as tall as it
                    // is on the whole map, so the map doesn't move up a few
                    // points on the way in.
                    ZStack(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
                        Text(verbatim: " ")
                            .font(AppStyle.Typography.pageTitle)
                            .accessibilityHidden(true)
                        EverythingElseBreadcrumb(openFolders: openFolders, passedThrough: store.everythingElsePassedThroughFolders()) { count in
                            store.closeEverythingElseFolders(keeping: count)
                        }
                    }
                }
                Spacer(minLength: AppStyle.Spacing.medium)
                if let level {
                    Text(formatStorageBytes(level.bytes))
                        .font(AppStyle.Typography.callout.numbers)
                        .foregroundStyle(AppColors.textSecondary)
                        .monospacedDigit()
                        .fixedSize()
                } else {
                    EverythingElseStatusLine(
                        phase: phase,
                        measurement: store.everythingElseMeasurement,
                        refresh: store.everythingElseRefreshProgress
                    )
                }
            }
            bucketFigures(shown)
            EverythingElseNestedMap(
                breakdown: shown,
                phase: phase,
                measurement: store.everythingElseMeasurement,
                runningStep: store.scanQueue.active,
                highlightedBucket: highlightedBucket,
                openFolders: openFolders,
                level: level,
                // The glass is for the open folder only: one still waiting to
                // show is measured with the map left as it is.
                folderSizing: store.everythingElseFolderSizing.flatMap { sizing in
                    openFolders.last.map { OverviewSizedItem.normalized($0.path) } == sizing.path ? sizing : nil
                },
                onMeasure: { store.measureEverythingElseAgain() }
            )
            if let shown {
                footnote(shown)
            }
        }
    }

    // MARK: Headline

    /// The page's headline: how much of the space each kind of action reaches.
    private func bucketFigures(_ breakdown: EverythingElseBreakdown?) -> some View {
        HStack(spacing: AppStyle.Spacing.small) {
            ForEach(EverythingElseBucket.allCases, id: \.self) { bucket in
                let bytes = breakdown.flatMap { bucketBytes(bucket, in: $0) }
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                    HStack(spacing: AppStyle.Spacing.xxSmall) {
                        RoundedRectangle(cornerRadius: AppStyle.Radius.xs, style: .continuous)
                            .fill(EverythingElseStyle.color(bucket))
                            .frame(width: 10, height: 10)
                        Text(EverythingElseStyle.name(bucket))
                            .font(AppStyle.Typography.callout)
                            .foregroundStyle(AppColors.textSecondary)
                            .lineLimit(1)
                    }
                    Text(bytes.map(formatStorageBytes) ?? "—")
                        .font(AppStyle.Typography.pageTitle.numbers)
                        .foregroundStyle(bytes == nil ? AppColors.textTertiary : AppColors.textPrimary)
                        .monospacedDigit()
                        .overviewNumberTransition(bytes ?? 0, reduceMotion: reduceMotion)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AppStyle.Spacing.small)
                .overviewCard()
                .opacity(highlightedBucket == nil || highlightedBucket == bucket ? 1 : 0.5)
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering {
                        highlightedBucket = bucket
                    } else if highlightedBucket == bucket {
                        highlightedBucket = nil
                    }
                }
                .help(EverythingElseStyle.explanation(bucket))
                .accessibilityElement(children: .combine)
                .accessibilityHint(EverythingElseStyle.explanation(bucket))
            }
        }
    }

    /// While the walk runs, a bucket's figure is what has landed so far, and
    /// nothing at all until one of its groups has: "0 bytes" would say the
    /// space is empty when it has not been measured yet. The unmeasured
    /// remainder is not System Data yet, so macOS's figure leaves it out until
    /// the walk is done.
    private func bucketBytes(_ bucket: EverythingElseBucket, in breakdown: EverythingElseBreakdown) -> Int64? {
        guard !breakdown.isComplete else { return breakdown.bytes(for: bucket) }
        guard bucket.groups.contains(where: { hasLanded($0, in: breakdown) }) else { return nil }
        guard bucket == .managedByMacOS else { return breakdown.bytes(for: bucket) }
        return breakdown.bytes(for: bucket) - breakdown.systemDataBytes
    }

    /// Whether a group's figure is in while the walk runs.
    private func hasLanded(_ group: EverythingElseGroup, in breakdown: EverythingElseBreakdown) -> Bool {
        switch group {
        case .macOS: return breakdown.macOSBytes != nil
        case .trash: return breakdown.trashBytes != nil
        case .systemData: return breakdown.isComplete
        case .otherApps, .mediaLibraries, .mailAndMessages, .protectedCaches,
             .developer, .appData, .documents, .otherUsers:
            return breakdown[group]?.isFinished == true
        }
    }

    // MARK: Footnote

    private func footnote(_ breakdown: EverythingElseBreakdown) -> some View {
        HStack(spacing: AppStyle.Spacing.xxSmall) {
            Text(breakdown.isApproximate
                ? String(localized: "Sizes are as counted on disk. Some categories show totals from an earlier scan, so these are close, not exact.")
                : String(localized: "Sizes are as counted on disk."))
            Image(systemName: "info.circle")
                .font(.system(size: 11))
                .help("Clones and purgeable files can make a folder read larger than what removing it would free. Hard links are counted once within each folder.")
                .accessibilityLabel("Clones and purgeable files can make a folder read larger than what removing it would free. Hard links are counted once within each folder.")
        }
        .font(AppStyle.Typography.metadata)
        .foregroundStyle(AppColors.textTertiary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Breadcrumb

/// The heading while a folder is open on the map (#437): the way back up, one
/// step per folder. Each step above the open folder goes back to it; the open
/// folder itself is the heading. A folder that was passed through shares a
/// step with the folder it holds, as `Metadata / CoreSpotlight`: its own level
/// would be one tile filling the map. The whole path shows while it fits; one
/// too long for the row keeps the first step and the last two, then the last
/// one only, with an ellipsis between that lists the steps it stands for.
/// "Everything else" and the steps above the open folder never shrink, a
/// long step name is cut to `parentStepLength` characters, and the open
/// folder's name gives way instead, so the way back is always there. Command–Up Arrow goes up one step, as in Finder.
private struct EverythingElseBreadcrumb: View {
    let openFolders: [EverythingElseFolder]
    /// Normalized paths of the open folders that were passed through.
    let passedThrough: Set<String>
    /// How many folders stay open: 0 is the whole map.
    let onClose: (Int) -> Void

    /// Steps after the first that stay shown when the path is too long to fit.
    private static let trailingSteps = 2
    /// The most characters a step above the open folder shows. A longer name
    /// is cut in the middle; its tooltip has it in full.
    private static let parentStepLength = 28

    /// `name` cut in the middle to `limit` characters, with an ellipsis.
    static func shortened(_ name: String, to limit: Int) -> String {
        guard name.count > limit else { return name }
        let side = (limit - 1) / 2
        return String(name.prefix(side)) + "…" + String(name.suffix(side))
    }
    /// A size down from the page title: on the whole map "Everything else" is
    /// the heading, inside a folder the path is, and a path is longer.
    private static let font = AppStyle.Typography.sectionTitle

    /// One step on the path: a folder, with any folders passed through to it.
    private struct Step {
        let folders: ArraySlice<EverythingElseFolder>
        /// How many folders stay open when this step is clicked.
        let keeping: Int

        var id: String { folders.last?.path ?? "" }
        var name: String { folders.map(\.displayName).joined(separator: " / ") }
    }

    private var steps: [Step] {
        var steps: [Step] = []
        var first = 0
        for (index, folder) in openFolders.enumerated()
        where index == openFolders.count - 1 || !passedThrough.contains(OverviewSizedItem.normalized(folder.path)) {
            steps.append(Step(folders: openFolders[first...index], keeping: index + 1))
            first = index + 1
        }
        return steps
    }

    var body: some View {
        let steps = steps
        ViewThatFits(in: .horizontal) {
            path(steps, hiding: 0)
            path(steps, hiding: max(0, steps.count - Self.trailingSteps))
            // Taken whenever nothing fits, so it must work at any width.
            path(steps, hiding: max(0, steps.count - 1))
        }
        // On the path as a whole, not on the step above the open folder,
        // which the narrowest path keeps under the ellipsis.
        .background { upKeys(keeping: steps.count >= 2 ? steps[steps.count - 2].keeping : 0) }
    }

    /// Command–Up Arrow, as in Finder, and Command–[, as a browser's Back
    /// does, go up one step. The buttons are never seen.
    private func upKeys(keeping count: Int) -> some View {
        ZStack {
            Button(String(localized: "Goes back up to here")) { onClose(count) }
                .keyboardShortcut(.upArrow, modifiers: [.command])
            Button(String(localized: "Goes back up to here")) { onClose(count) }
                .keyboardShortcut("[", modifiers: [.command])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The path with the first `hidden` steps under an ellipsis.
    private func path(_ steps: [Step], hiding hidden: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.xxSmallPlus) {
            step(String(localized: "Everything else"), keeping: 0)
                .fixedSize()
            if hidden > 0 {
                separator
                EverythingElseHiddenSteps(
                    steps: steps.prefix(hidden).map { (name: $0.name, keeping: $0.keeping) },
                    font: Self.font,
                    onClose: onClose
                )
                .fixedSize()
            }
            ForEach(Array(steps.enumerated()).dropFirst(hidden), id: \.element.id) { index, item in
                separator
                if index == steps.count - 1 {
                    Text(item.name)
                        .font(Self.font)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.folders.last.map { displayDirectoryPath(for: $0.url) } ?? item.name)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    step(item.name, keeping: item.keeping)
                        .fixedSize()
                }
            }
        }
    }

    private var separator: some View {
        Image(systemName: "chevron.right")
            .fixedSize()
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(AppColors.textTertiary)
            .accessibilityHidden(true)
    }

    /// A step above the open folder.
    private func step(_ title: String, keeping count: Int) -> some View {
        Button {
            onClose(count)
        } label: {
            Text(Self.shortened(title, to: Self.parentStepLength))
                .font(Self.font)
                .foregroundStyle(AppColors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(count == 0 ? String(localized: "Back to the whole map") : String(localized: "Back to \(title)"))
        .accessibilityLabel(Text(title))
        .accessibilityHint("Goes back up to here")
    }
}

/// The ellipsis in a long path: a click lists the steps it stands for,
/// outermost first, and each goes back up to its folder.
private struct EverythingElseHiddenSteps: View {
    let steps: [(name: String, keeping: Int)]
    let font: AppStyle.TextStyle
    let onClose: (Int) -> Void

    @State private var isShown = false

    /// The most characters a name in the list shows before it is cut in the middle.
    private static let nameLength = 44

    var body: some View {
        Button {
            isShown = true
        } label: {
            Text(verbatim: "…")
                .font(font)
                .foregroundStyle(AppColors.textSecondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Go back to a folder further up"))
        .accessibilityLabel(Text("Folders further up"))
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
                ForEach(steps, id: \.keeping) { step in
                    Button {
                        isShown = false
                        onClose(step.keeping)
                    } label: {
                        Text(EverythingElseBreadcrumb.shortened(step.name, to: Self.nameLength))
                            .font(AppStyle.Typography.body)
                            .foregroundStyle(AppColors.textPrimary)
                            .lineLimit(1)
                            .fixedSize()
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Back to \(step.name)"))
                    .accessibilityLabel(Text(step.name))
                }
            }
            .padding(AppStyle.Spacing.small)
        }
    }
}

// MARK: - Motion

/// The page's motions. The tiles divide on `curve` under the glass while the
/// walk runs; the glass clears on `fade` once, when it is done.
enum EverythingElseMotion {
    static let curve = Animation.timingCurve(0.7, 0, 0.3, 1, duration: 0.7)
    /// How long the figures must hold still before the glass lifts. The
    /// Trash's count lands a second or two after the walk, once `du` is no
    /// longer starved by it, and it is taken under the glass.
    static let driftDelay: TimeInterval = 1.5
    /// The longest new figures wait for the volume read they started before
    /// the map takes them anyway (#527). The read itself takes milliseconds.
    static let volumeReadDelay: TimeInterval = 2
    static let fade = Animation.easeInOut(duration: 0.4)
    /// How long `curve` takes, so the glass over an opened folder waits for it.
    static let zoomDuration: TimeInterval = 0.7
    /// Going in, the level being left fades as it moves out, so it is half
    /// gone when it is half off the map.
    static let leavingFadeIn = curve
    /// Going back up, it holds until it has nearly shrunk into its tile and
    /// fades at the end. Inside a folder every tile has the same colour, so a
    /// level that fades early reads as a fade, not as a step back out.
    static let leavingFadeUp = Animation.easeOut(duration: 0.2).delay(0.5)
    /// The folder's own tile comes in under it first, so the two are never
    /// both see-through at once, which muddies the colour.
    static let revealUp = Animation.easeIn(duration: 0.2).delay(0.3)
    /// Its names go first either way, so they never sit over the names of
    /// the level coming in.
    static let leavingLabelFade = Animation.easeOut(duration: 0.3)
    /// The capsule's width following its text, the way the Clean button's does.
    static let capsuleWidth = Animation.spring(response: 0.38, dampingFraction: 0.92, blendDuration: 0.12)
    static let capsuleText = Animation.easeInOut(duration: 0.45)
}

// MARK: - Status line

/// "4 of 8 groups" at the right of the heading while the walk runs. Plain
/// text that changes in place; the capsule on the map says which group. While
/// a new walk runs behind a finished map there is no capsule, so the line says
/// the map is being updated, and how far the new walk is.
private struct EverythingElseStatusLine: View {
    let phase: EverythingElsePhase
    let measurement: EverythingElseMeasurement?
    let refresh: EverythingElseRefreshProgress?

    var body: some View {
        switch phase {
        case .measuring:
            if let measurement, !measurement.plannedGroups.isEmpty {
                line(Text("\(measurement.finishedGroupCount) of \(measurement.plannedGroups.count) groups"))
            }
        case .refreshing:
            if let refresh, refresh.plannedGroups > 0 {
                line(Text("Updating, \(refresh.finishedGroups) of \(refresh.plannedGroups) groups"))
                    .shimmeringText(true)
            } else {
                line(Text("Updating…"))
                    .shimmeringText(true)
            }
        case .notMeasured, .waiting, .ready:
            EmptyView()
        }
    }

    private func line(_ text: Text) -> some View {
        text
            .font(AppStyle.Typography.callout.numbers)
            .foregroundStyle(AppColors.textSecondary)
            .monospacedDigit()
    }
}

// MARK: - Detail

/// What a clicked tile or group is: its size, what it holds, what you can do about
/// it, and the one action that does it. A folder also has "Why isn't this
/// cleanable?". There is no Move to Trash here, by design (#159).
struct EverythingElseDetail: View {
    let breakdown: EverythingElseBreakdown
    let group: EverythingElseGroup
    let item: EverythingElseItem?
    /// The tile is inside an opened folder (#437), so its loose files are that
    /// one folder's.
    var isInsideFolder = false
    /// Folders inside the open folder excluded from scans, in its loose files.
    var excludedInside = 0

    @EnvironmentObject private var store: PurgeStore
    @EnvironmentObject private var trashStore: TrashStore
    @State private var isShowingWhy = false

    private var title: String {
        item.map { EverythingElseMapLabel.title($0, excludedFolders: excludedInside) } ?? EverythingElseStyle.name(group)
    }

    private var bytes: Int64 {
        item?.bytes ?? breakdown.bytes(for: group)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
            HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.xSmall) {
                RoundedRectangle(cornerRadius: AppStyle.Radius.xs, style: .continuous)
                    .fill(EverythingElseStyle.color(group.bucket))
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text(title)
                    .font(AppStyle.Typography.sectionTitle)
                    .lineLimit(2)
                Spacer(minLength: AppStyle.Spacing.small)
                Text(formatStorageBytes(bytes))
                    .font(AppStyle.Typography.headline.numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
            }
            if item != nil, title != EverythingElseStyle.name(group) {
                AppBadge(text: EverythingElseStyle.name(group), tone: .neutral)
                    .help(EverythingElseStyle.detail(group))
            }
            Text(note)
                .font(AppStyle.Typography.callout)
                .foregroundStyle(AppColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            (Text(EverythingElseStyle.name(group.bucket)).fontWeight(.semibold)
                + Text(verbatim: " · ")
                + Text(EverythingElseStyle.explanation(group.bucket)).foregroundColor(AppColors.textSecondary))
                .font(AppStyle.Typography.callout)
                .fixedSize(horizontal: false, vertical: true)
            actions
        }
        .padding(AppStyle.Spacing.medium)
        .frame(width: 380, alignment: .leading)
        // The popover stays glass at its edge and arrow; the text sits on a
        // mostly solid surface so it stays readable over bright tiles.
        .background(AppColors.surfaceRaised.opacity(0.88))
    }

    private var note: String {
        guard let item else { return EverythingElseStyle.detail(group) }
        switch item.kind {
        case .folder(let folder):
            let path = displayDirectoryPath(for: folder.url)
            if let hint = store.everythingElseFolderHint(for: folder) {
                return hint.steps + "\n" + path
            }
            return path
        case .smaller(let count, let biggest):
            if count == 0 {
                guard isInsideFolder else {
                    return String(localized: "Files that sit directly in these folders rather than in a folder of their own.")
                }
                return excludedInside > 0
                    ? String(localized: "Files that sit directly in this folder, and the folders inside it you excluded from scans.")
                    : String(localized: "Files that sit directly in this folder rather than in a folder inside it.")
            }
            return biggest.isEmpty
                ? String(localized: "Each is too small to show on the map by itself.")
                : String(localized: "Each is too small to show on the map by itself. These are the biggest.")
        case .locked:
            return String(localized: "Needs Full Disk Access")
        case .system:
            return EverythingElseStyle.detail(group)
        }
    }

    /// Shown by name in a smaller-folders popover, before "and N more".
    private static let listedFolderCount = 6

    @ViewBuilder
    private var actions: some View {
        if let item {
            switch item.kind {
            case .folder(let folder):
                // "Why" gets its own row, so the buttons below never have to
                // share the width with it and nothing is cut off.
                Button {
                    isShowingWhy.toggle()
                } label: {
                    HStack(spacing: AppStyle.Spacing.xxSmall) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(isShowingWhy ? 90 : 0))
                            .accessibilityHidden(true)
                        Text("Why isn't this cleanable?")
                            .font(AppStyle.Typography.callout)
                    }
                    .foregroundStyle(AppColors.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if isShowingWhy {
                    Text(EverythingElseStyle.whyNotCleanable(folder.group))
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: AppStyle.Spacing.xSmall) {
                    Spacer(minLength: 0)
                    Button("Show in Finder") { FinderReveal.show(folder.url) }
                        .buttonStyle(.purge(.secondary, size: .small))
                        .fixedSize()
                    let hint = store.everythingElseFolderHint(for: folder)?.action
                    // Look Inside is the way further into the map (#437). An
                    // app's own action, when there is one, stays the main button.
                    if store.everythingElseCanOpen(folder) {
                        Button("Look Inside") { store.openEverythingElseFolder(folder) }
                            .buttonStyle(.purge(hint == nil ? .primary : .secondary, size: .small))
                            .fixedSize()
                            .help("Show the folders inside, by size")
                    }
                    if let hint {
                        Button(EverythingElseStyle.actionTitle(hint)) { store.performEverythingElseHint(hint) }
                            .buttonStyle(.purge(.primary, size: .small))
                            .fixedSize()
                    }
                }
            case .smaller(let count, let biggest):
                smallerList(count: count, biggest: biggest)
            case .system where item.group == .trash:
                HStack {
                    Spacer(minLength: 0)
                    Button("Open Trash") { trashStore.openTrashInFinder() }
                        .buttonStyle(.purge(.secondary, size: .small))
                }
            case .system, .locked:
                EmptyView()
            }
        }
    }

    /// The biggest of the folders the tile stands for, each with Show in Finder,
    /// and how many more there are.
    @ViewBuilder
    private func smallerList(count: Int, biggest: [EverythingElseFolder]) -> some View {
        let listed = Array(biggest.prefix(Self.listedFolderCount))
        if !listed.isEmpty {
            VStack(spacing: 0) {
                ForEach(listed) { folder in
                    HStack(spacing: AppStyle.Spacing.xSmall) {
                        Text(folder.displayName)
                            .font(AppStyle.Typography.rowTitle)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: AppStyle.Spacing.small)
                        Text(formatStorageBytes(folder.bytes))
                            .font(AppStyle.Typography.metadata.numbers)
                            .foregroundStyle(AppColors.textSecondary)
                            .monospacedDigit()
                        Button {
                            FinderReveal.show(folder.url)
                        } label: {
                            Label("Show in Finder", systemImage: "folder")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.purge(.quiet, size: .small, width: .square))
                        .help("Show in Finder")
                    }
                    .padding(.vertical, AppStyle.Spacing.xxxSmall)
                    .help(displayDirectoryPath(for: folder.url))
                }
                if count > listed.count {
                    Text("and \(count - listed.count) more")
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, AppStyle.Spacing.xxSmall)
                }
            }
        }
    }
}

// MARK: - Header

/// The page's header, in the band where other pages put their title: the way
/// back to the Overview on the far left, and Measure again or Stop on the right.
/// When the last walk finished shows on hover over Measure again.
struct EverythingElseHeaderBar: View {
    let now: Date

    @EnvironmentObject private var store: PurgeStore

    private var isBusy: Bool {
        switch store.everythingElsePhase {
        case .waiting, .measuring, .refreshing: return true
        case .notMeasured, .ready: return false
        }
    }

    private var measuredHelp: String {
        if isBusy { return String(localized: "Stop measuring") }
        guard let completedAt = store.everythingElseMeasurement?.completedAt else {
            return String(localized: "Walk the unsorted folders again")
        }
        return String(localized: "Measured \(compactAgoText(from: completedAt, to: now))")
    }

    var body: some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            Button {
                store.showOverviewSummary()
            } label: {
                Label("Overview", systemImage: "chevron.left")
            }
            // A light fill without an outline: lighter than Measure again, with an
            // edge that lines up with the heading below it.
            .buttonStyle(.purge(.soft))
            // Inside a folder, Command–[ goes back up a step instead: the
            // breadcrumb's step above the open folder takes it.
            .keyboardShortcut(store.everythingElseOpenFolders.isEmpty ? KeyboardShortcut("[", modifiers: [.command]) : nil)
            .help("Back to the Overview")

            Spacer(minLength: AppStyle.Spacing.medium)

            Button {
                if isBusy {
                    store.stopEverythingElse()
                } else {
                    store.measureEverythingElseAgain()
                }
            } label: {
                CleaningButtonLabel(
                    title: isBusy ? String(localized: "Stop") : String(localized: "Measure again"),
                    systemImage: isBusy ? "stop.fill" : "arrow.clockwise",
                    isCleaning: false
                )
            }
            .buttonStyle(.purge(.secondary))
            .help(measuredHelp)
        }
        .padding(.horizontal, AppDetailPageLayout.horizontalInset)
        .padding(.top, AppDetailPageLayout.topContentInset)
        .padding(.bottom, AppStyle.Spacing.small)
    }
}

import SwiftUI

/// Shared copy for manual reviews where the whole selection has one destination.
enum ManualRemoval {
    static func title(_ count: Int, permanently: Bool) -> String {
        permanently ? String(localized: "Delete \(count) Permanently") : String(localized: "Move \(count) to Trash")
    }

    static func size(_ bytes: Int64, permanently: Bool) -> String {
        permanently ? RemovalSizeLine.text(toTrash: nil, permanently: bytes) : RemovalSizeLine.text(toTrash: bytes)
    }

    static var warning: String { String(localized: "Permanent deletion cannot be undone.") }
    static var helperNotice: String { String(localized: "Selected items are deleted permanently. Items requiring the administrator helper go to the Trash.") }
}

struct DeletionConfirmSheet: View {
    let candidates: [PurgeStore.DeletionCandidate]
    /// Ids of the picks the engine deletes permanently instead of moving to the
    /// Trash, from `PurgeStore.permanentlyDeletedCandidateIDs(in:)`.
    let permanentIDs: Set<String>
    let onCancel: () -> Void
    let onConfirm: () -> Void

    /// Only the simulators and runtimes are freed straight away. The rest waits
    /// in the Trash until it is emptied (#191).
    var sizeLine: String {
        RemovalSizeLine.text(
            toTrash: RemovalSizeLine.total(trashCandidates, \.sizeBytes),
            permanently: RemovalSizeLine.total(permanentCandidates, \.sizeBytes)
        )
    }

    /// Simulators and runtimes. `simctl` deletes them, so they never reach the
    /// Trash and are listed apart from everything that does (#170).
    var permanentCandidates: [PurgeStore.DeletionCandidate] {
        candidates.filter { permanentIDs.contains($0.id) }.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private var trashCandidates: [PurgeStore.DeletionCandidate] {
        candidates.filter { !permanentIDs.contains($0.id) }
    }

    var unknownCandidates: [PurgeStore.DeletionCandidate] {
        candidates.filter { $0.safetyInfo.level == .unknown }.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Safe + Check First only (shown as lower-risk additions in the elevated layout).
    private var benignCandidates: [PurgeStore.DeletionCandidate] {
        trashCandidates.filter { $0.safetyInfo.level == .safe || $0.safetyInfo.level == .medium }
            .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// A git worktree (#483, #530), whose git entry goes to the Trash with it
    /// while its branch stays.
    static func isFinishedWorktree(_ item: PurgeStore.DeletionCandidate) -> Bool {
        FinishedWorktreeScanPolicy.facts(ofWorktree: item.path.standardizedFileURL.path) != nil
    }

    static let finishedWorktreeRowNote = String(
        localized: "Its branch stays. Its entry in the repository's .git folder goes too. Put both back to restore it."
    )

    var showsElevatedRiskLayout: Bool {
        candidates.contains { $0.safetyInfo.level == .unknown }
    }

    /// The standard layout's title, explanation and button follow where the picks
    /// go: all to the Trash, some deleted permanently, or all deleted permanently.
    var title: String {
        if permanentCandidates.isEmpty { return String(localized: "Move selected items to Trash?") }
        if trashCandidates.isEmpty { return String(localized: "Delete selected items permanently?") }
        return String(localized: "Clean selected items?")
    }

    /// Only when everything goes to the Trash. Otherwise the permanent note
    /// says where things go, and an intro would say it twice (#508).
    var message: String? {
        permanentCandidates.isEmpty
            ? String(localized: "You can put anything back if you change your mind.")
            : nil
    }

    // MARK: - Notes (#508)

    /// What the permanent note lists: the items that can't come back, then the
    /// Xcode components Xcode can download again. Always rows, even with one
    /// point, under the "Deleted permanently" heading.
    static func permanentPoints(_ permanent: [PurgeStore.DeletionCandidate]) -> [RemovalNotePoint] {
        let components = RemovalNoteNames.unique(permanent.filter { $0.xcodeComponent != nil }.map(\.title))
        let others = permanent.filter { $0.xcodeComponent == nil }.map(\.title)
        var points: [RemovalNotePoint] = []
        if !others.isEmpty {
            let outcome = String(localized: "Can't be put back")
            points.append(RemovalNotePoint(names: RemovalNoteNames.list(others), outcome: outcome, sentence: outcome))
        }
        if !components.isEmpty {
            let outcome = components.count == 1
                ? String(localized: "Xcode can download it again")
                : String(localized: "Xcode can download them again")
            points.append(RemovalNotePoint(names: RemovalNoteNames.list(components), outcome: outcome, sentence: outcome))
        }
        return points
    }

    /// Every point the caution note makes, in order: Check First picks, projects
    /// with changes not committed to git, folders with no lockfile. The last two
    /// were alerts after the sheet; they are read here now, once (#508).
    /// `includesCheckFirst` is off in the Not Sure layout, which has its own
    /// header for what to check.
    static func cautionPoints(
        trash: [PurgeStore.DeletionCandidate],
        includesCheckFirst: Bool = true
    ) -> [RemovalNotePoint] {
        var points: [RemovalNotePoint] = []
        let checkFirst = RemovalNoteNames.unique(trash.filter { $0.safetyInfo.level == .medium }.map(\.title))
        if includesCheckFirst, !checkFirst.isEmpty {
            let names = RemovalNoteNames.list(checkFirst)
            points.append(checkFirst.count == 1
                ? RemovalNotePoint(
                    names: names,
                    outcome: String(localized: "May hold something you'd miss. If you're unsure, cancel and untick it."),
                    sentence: String(localized: "\(names) may hold something you'd miss. If you're unsure, cancel and untick it.")
                )
                : RemovalNotePoint(
                    names: names,
                    outcome: String(localized: "May hold something you'd miss. If you're unsure about one, cancel and untick it."),
                    sentence: String(localized: "\(names) may hold something you'd miss. If you're unsure about one, cancel and untick it.")
                ))
        }
        let unsaved = trash.filter(\.needsUncommittedGitFriction).map(gitRepositoryName)
        if !unsaved.isEmpty {
            let names = RemovalNoteNames.list(unsaved)
            points.append(RemovalNotePoint(
                names: names,
                outcome: String(localized: "Changes aren't committed to git. Back up your work first."),
                sentence: String(localized: "Changes in \(names) aren't committed to git. Back up your work first.")
            ))
        }
        let noLockfile = trash.filter(\.needsReinstallFriction).map(\.title)
        if !noLockfile.isEmpty {
            let names = RemovalNoteNames.list(noLockfile)
            points.append(RemovalNotePoint(
                names: names,
                outcome: String(localized: "No lockfile, so reinstalling may get slightly different versions."),
                sentence: String(localized: "No lockfile found for \(names), so reinstalling may get slightly different versions.")
            ))
        }
        return points
    }

    /// The git check only flags a folder whose parent is the repository root
    /// (`GitStatusChecker.cleanupStatuses`), so the parent names the project.
    static func gitRepositoryName(_ item: PurgeStore.DeletionCandidate) -> String {
        item.path.standardizedFileURL.deletingLastPathComponent().lastPathComponent
    }

    @ViewBuilder
    private var permanentNotice: some View {
        if !permanentCandidates.isEmpty {
            RemovalNotice(
                tone: .permanent,
                lead: String(localized: "Deleted permanently, not moved to the Trash"),
                points: Self.permanentPoints(permanentCandidates)
            )
        }
    }

    @ViewBuilder
    private func cautionNotice(includesCheckFirst: Bool) -> some View {
        if let notice = RemovalNotice(
            tone: .caution,
            heading: String(localized: "Check these before you clean"),
            points: Self.cautionPoints(trash: candidates, includesCheckFirst: includesCheckFirst)
        ) {
            notice
        }
    }

    var primaryButtonTitle: String {
        if permanentCandidates.isEmpty { return String(localized: "Move \(candidates.count) to Trash") }
        if trashCandidates.isEmpty { return String(localized: "Delete \(candidates.count) Permanently") }
        return String(localized: "Clean \(candidates.count) Items")
    }

    /// Check First leads, so a pick the user may not have meant is the first thing read.
    private static let groupedSectionOrder: [SafetyLevel] = [.medium, .safe]

    private var groupedBenign: [(SafetyLevel, [PurgeStore.DeletionCandidate])] {
        let grouped = Dictionary(grouping: benignCandidates, by: { $0.safetyInfo.level })
        return Self.groupedSectionOrder.compactMap { level in
            guard let values = grouped[level], !values.isEmpty else { return nil }
            return (level, values.sorted { $0.sizeBytes > $1.sizeBytes })
        }
    }

    var body: some View {
        Group {
            if showsElevatedRiskLayout {
                elevatedRiskLayout
            } else {
                standardLayout
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(minWidth: 580, minHeight: showsElevatedRiskLayout ? 520 : 500)
        .background(AppColors.surfaceBase)
    }

    private func locationLabel(for item: PurgeStore.DeletionCandidate) -> String {
        item.subtitle ?? item.path.lastPathComponent
    }

    // MARK: - Standard layout

    private var standardLayout: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            RemovalSheetHeader(title: title, intro: message)
            permanentNotice
            cautionNotice(includesCheckFirst: true)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
                    permanentSection
                    ForEach(groupedBenign, id: \.0) { level, items in
                        sectionHeader(level.displayName)
                        ForEach(items) { item in
                            candidateCard(item)
                        }
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 260)

            footer(primaryTitle: primaryButtonTitle)
        }
    }

    /// The cards the permanent note is about. Each card keeps its own safety tag.
    @ViewBuilder
    private var permanentSection: some View {
        let items = permanentCandidates.filter { $0.safetyInfo.level != .unknown }
        if !items.isEmpty {
            sectionHeader(String(localized: "Deleted permanently"))
            ForEach(items) { item in
                candidateCard(item)
            }
        }
    }

    // MARK: - Elevated (unknown present) layout

    private var elevatedRiskLayout: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            RemovalSheetHeader(
                title: String(localized: "Some of these aren't identified"),
                intro: String(localized: "Only continue if you know what they hold. You'll confirm once more before anything moves."),
                symbol: "questionmark.circle.fill"
            )
            permanentNotice
            cautionNotice(includesCheckFirst: !permanentCandidates.isEmpty)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
                    if !unknownCandidates.isEmpty {
                        sectionHeader(SafetyLevel.unknown.displayName)
                        ForEach(unknownCandidates) { item in
                            candidateCard(item, showsExplanation: true)
                        }
                    }

                    permanentSection

                    if !benignCandidates.isEmpty {
                        sectionHeader(String(localized: "Also in this cleanup"))
                        ForEach(benignCandidates) { item in
                            candidateCard(item)
                        }
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 260)

            footer(primaryTitle: String(localized: "Continue"))
        }
    }

    // MARK: - Shared pieces

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(AppStyle.Typography.metadataEmphasis)
            .foregroundStyle(AppColors.textTertiary)
            .textCase(.uppercase)
            .padding(.top, AppStyle.Spacing.xSmall)
    }

    /// One deletion candidate as a card: its name, folder, and size, plus a safety
    /// tag and the reinstall hint when there is one. `showsExplanation` adds the
    /// safety explanation, used for the unknown items in the elevated layout.
    private func candidateCard(
        _ item: PurgeStore.DeletionCandidate,
        showsExplanation: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
            HStack(spacing: AppStyle.Spacing.small) {
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text(item.title)
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(locationLabel(for: item))
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let command = item.reinstallCommand, !command.isEmpty {
                        Text(command)
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    ForEach(Self.rowNotes(for: item, permanently: permanentIDs.contains(item.id)), id: \.self) { note in
                        RemovalRowNote(note)
                    }
                }

                Spacer(minLength: AppStyle.Spacing.xSmall)

                VStack(alignment: .trailing, spacing: AppStyle.Spacing.xxSmall) {
                    Text(item.formattedSize)
                        .font(AppStyle.Typography.metadataEmphasis.numbers)
                        .foregroundStyle(AppColors.textSecondary)
                        .monospacedDigit()
                    AppBadge(level: item.safetyInfo.level)
                }
            }

            if showsExplanation, !item.safetyInfo.explanation.isEmpty {
                Text(item.safetyInfo.explanation)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 1)
        )
    }

    /// The facts about one card, on the card: a worktree's .git entry, changes
    /// not committed to git, no lockfile.
    static func rowNotes(for item: PurgeStore.DeletionCandidate, permanently: Bool = false) -> [String] {
        var notes: [String] = []
        if isFinishedWorktree(item) {
            notes.append(permanently
                ? String(localized: "Its branch stays. Its entry in the repository's .git folder is deleted permanently too.")
                : finishedWorktreeRowNote)
        }
        if item.needsUncommittedGitFriction { notes.append(String(localized: "Changes not committed to git")) }
        if item.needsReinstallFriction { notes.append(String(localized: "No lockfile")) }
        return notes
    }

    /// Return confirms only a plain clean. Not when anything is deleted
    /// permanently (#508), and not when a pick has changes not committed to git
    /// or no lockfile: those took a second click in an alert before, so they
    /// keep a deliberate click on the button (#508 review).
    static func returnConfirms(permanent: [PurgeStore.DeletionCandidate], trash: [PurgeStore.DeletionCandidate]) -> Bool {
        permanent.isEmpty && !trash.contains { $0.needsUncommittedGitFriction || $0.needsReinstallFriction }
    }

    private func footer(primaryTitle: String) -> some View {
        RemovalSheetFooter(
            sizeLine: sizeLine,
            confirmTitle: primaryTitle,
            itemCount: candidates.count,
            returnConfirms: Self.returnConfirms(permanent: permanentCandidates, trash: trashCandidates),
            onCancel: onCancel,
            onConfirm: onConfirm
        )
    }
}

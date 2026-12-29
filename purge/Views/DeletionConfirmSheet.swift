import SwiftUI

struct DeletionConfirmSheet: View {
    let candidates: [PurgeStore.DeletionCandidate]
    /// Ids of the picks the engine deletes permanently instead of moving to the
    /// Trash, from `PurgeStore.permanentlyDeletedCandidateIDs(in:)`.
    let permanentIDs: Set<String>
    /// What is using each build cache, by candidate id (#567). Those picks stay
    /// unless the user quits the app or chooses Clean Anyway.
    var inUse: [String: [InUseOwner]] = [:]
    /// The apps and tools asked to quit or stop and not yet gone, by
    /// `InUseOwner.actionKeys`.
    var quittingApps: Set<String> = []
    /// The apps and tools that stayed after they were asked, by the same key.
    var stillOpenApps: Set<String> = []
    var onQuit: (InUseOwner) -> Void = { _ in }
    var onCleanAnyway: () -> Void = {}
    let onCancel: () -> Void
    let onConfirm: () -> Void

    /// What the main button moves: every pick nothing is using.
    var freeCandidates: [PurgeStore.DeletionCandidate] {
        candidates.filter { inUse[$0.id] == nil }
    }

    /// Only the simulators and runtimes are freed straight away. The rest waits
    /// in the Trash until it is emptied (#191).
    ///
    /// It counts what the main button moves. When every pick is in use that
    /// button is gone and Clean Anyway leads, so it counts every pick (#567).
    /// Clean Anyway leaves a VN project that is in use where it is (#591), so it
    /// isn't counted then, and a sheet with nothing else moves nothing yet.
    var sizeLine: String {
        let moving = freeCandidates.isEmpty ? candidates.filter { !Self.isVNProject($0) } : freeCandidates
        return RemovalSizeLine.text(
            toTrash: RemovalSizeLine.total(moving.filter { !permanentIDs.contains($0.id) }, \.sizeBytes),
            permanently: RemovalSizeLine.total(moving.filter { permanentIDs.contains($0.id) }, \.sizeBytes)
        )
    }

    // MARK: - In use (#567)

    /// One thing using a pick, as the in-use note words it.
    struct InUseLine: Equatable {
        let text: String
        /// The app the line's Quit button asks to quit, when there is one.
        var quits: InUseOwner? = nil
        var quitTitle: String? = nil
        /// True while Purge waits for the app to close.
        var isQuitting = false
    }

    static func inUseLines(
        for owners: [InUseOwner],
        quittingApps: Set<String> = [],
        stillOpenApps: Set<String> = []
    ) -> [InUseLine] {
        owners.map { owner in
            switch owner {
            case .app(let name, _, _):
                InUseLine(
                    text: owner.actionKeys.contains(where: stillOpenApps.contains)
                        ? String(localized: "\(name) is still open.")
                        : String(localized: "In use by \(name)."),
                    quits: owner,
                    quitTitle: String(localized: "Quit \(name)"),
                    isQuitting: owner.actionKeys.contains(where: quittingApps.contains)
                )
            case .build:
                InUseLine(text: String(localized: "A build is running. Try again when it finishes."))
            case .tool(let name, let stops):
                // A tool with no processes to stop has no key and no button.
                // One button can end several processes of one name, such as
                // two node servers. The count says so before the click.
                if !stops.isEmpty {
                    InUseLine(
                        text: owner.actionKeys.contains(where: stillOpenApps.contains)
                            ? String(localized: "\(name) is still running.")
                            : String(localized: "In use by \(name)."),
                        quits: owner,
                        quitTitle: stops.count > 1 ? String(localized: "Stop \(name) (\(stops.count))") : String(localized: "Stop \(name)"),
                        isQuitting: owner.actionKeys.contains(where: quittingApps.contains)
                    )
                } else {
                    InUseLine(text: String(localized: "In use by \(name)."))
                }
            }
        }
    }

    /// Shown under the note whenever it holds a Stop button.
    static let stopWarning = String(localized: "Stop ends a tool at once. Work it hasn't saved may be lost.")

    static func stopWarning(for lines: [InUseLine]) -> String? {
        let stops = lines.contains { line in
            if case .tool = line.quits { return true }
            return false
        }
        return stops ? stopWarning : nil
    }

    /// Simulators and runtimes. `simctl` deletes them, so they never reach the
    /// Trash and are listed apart from everything that does (#170).
    var permanentCandidates: [PurgeStore.DeletionCandidate] {
        candidates.filter { permanentIDs.contains($0.id) }.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private var trashCandidates: [PurgeStore.DeletionCandidate] {
        candidates.filter { !permanentIDs.contains($0.id) }
    }

    private var unknownCandidates: [PurgeStore.DeletionCandidate] {
        trashCandidates.filter { $0.safetyInfo.level == .unknown }.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Safe + Check First only (shown as lower-risk additions in the elevated layout).
    private var benignCandidates: [PurgeStore.DeletionCandidate] {
        trashCandidates.filter { $0.safetyInfo.level == .safe || $0.safetyInfo.level == .medium }
            .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// A project in the VN video editor, which holds the user's own clips (#591).
    static func isVNProject(_ item: PurgeStore.DeletionCandidate) -> Bool {
        VNProjectScanPolicy.isProjectPath(item.path.standardizedFileURL.path, home: DeletionSafetyPolicy.cachedHomePath)
    }

    /// A project's Claude Code sessions, which nothing rebuilds (#597).
    static func isClaudeSessions(_ item: PurgeStore.DeletionCandidate) -> Bool {
        ClaudeCodeSessionScanPolicy.isProjectPath(item.path.standardizedFileURL.path, home: DeletionSafetyPolicy.cachedHomePath)
    }

    /// A git worktree (#483, #530), whose git entry goes to the Trash with it
    /// while its branch stays.
    static func isFinishedWorktree(_ item: PurgeStore.DeletionCandidate) -> Bool {
        FinishedWorktreeScanPolicy.facts(ofWorktree: item.path.standardizedFileURL.path) != nil
    }

    static let finishedWorktreeRowNote = String(
        localized: "Its branch stays. Its entry in the repository's .git folder goes too. Put both back to restore it."
    )

    private var showsElevatedRiskLayout: Bool {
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
            points: Self.cautionPoints(trash: trashCandidates, includesCheckFirst: includesCheckFirst)
        ) {
            notice
        }
    }

    /// Counts what the button moves. A pick in use stays, so it is not counted.
    var primaryButtonTitle: String {
        let moving = freeCandidates
        let permanent = moving.filter { permanentIDs.contains($0.id) }
        if permanent.isEmpty { return String(localized: "Move \(moving.count) to Trash") }
        if permanent.count == moving.count { return String(localized: "Delete \(moving.count) Permanently") }
        return String(localized: "Clean \(moving.count) Items")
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
            inUseNotice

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
        if !permanentCandidates.isEmpty {
            sectionHeader(String(localized: "Deleted permanently"))
            ForEach(permanentCandidates) { item in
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
            cautionNotice(includesCheckFirst: false)
            inUseNotice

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
                    ForEach(Self.rowNotes(for: item), id: \.self) { note in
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

    /// The Quit button of each app and the Stop button of each tool on the
    /// sheet, once, in the order the cards name them.
    var quitLines: [InUseLine] {
        var seen = Set<InUseOwner>()
        return busyCandidates
            .flatMap { Self.inUseLines(for: inUse[$0.id] ?? [], quittingApps: quittingApps, stillOpenApps: stillOpenApps) }
            .filter { line in line.quits.map { seen.insert($0).inserted } ?? false }
    }

    /// The picks something is using, largest first, as the list shows them.
    private var busyCandidates: [PurgeStore.DeletionCandidate] {
        candidates.filter { inUse[$0.id] != nil }.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// What the in-use note says. One pick with one user is one sentence. More
    /// are a heading over a row for each set of users: the picks they are
    /// using, then the users.
    static func inUseNote(
        _ busy: [(title: String, owners: [InUseOwner])],
        quittingApps: Set<String> = [],
        stillOpenApps: Set<String> = []
    ) -> (lead: String, points: [RemovalNotePoint])? {
        guard let first = busy.first, let owner = first.owners.first else { return nil }
        if busy.count == 1, first.owners.count == 1 {
            let item = first.title
            switch owner {
            case .app(let name, _, _):
                return (owner.actionKeys.contains(where: stillOpenApps.contains)
                    ? String(localized: "\(name) is still open, so \(item) stays.")
                    : String(localized: "\(name) is using \(item), so it stays."), [])
            case .build:
                return (String(localized: "A build is using \(item), so it stays. Try again when it finishes."), [])
            case .tool(let name, _):
                let stayed = owner.actionKeys.contains(where: stillOpenApps.contains)
                return (stayed
                    ? String(localized: "\(name) is still running, so \(item) stays.")
                    : String(localized: "\(name) is using \(item), so it stays."), [])
            }
        }
        // One row for all the picks the same things are using. With Xcode
        // open, five of its caches are one row, not five, so the note can't
        // push the list and the buttons off a small screen.
        var groups: [(owners: [InUseOwner], titles: [String])] = []
        for pick in busy {
            if let index = groups.firstIndex(where: { $0.owners == pick.owners }) {
                groups[index].titles.append(pick.title)
            } else {
                groups.append((pick.owners, [pick.title]))
            }
        }
        let points = groups.map { group in
            let outcome = inUseLines(for: group.owners, quittingApps: quittingApps, stillOpenApps: stillOpenApps)
                .map(\.text).joined(separator: " ")
            return RemovalNotePoint(names: RemovalNoteNames.list(group.titles), outcome: outcome, sentence: outcome)
        }
        return (String(localized: "Left alone while in use"), points)
    }

    /// Sits under the caution note, above the list, so the cards stay plain.
    /// It names each pick in use and holds the Quit button of each normal app.
    @ViewBuilder
    private var inUseNotice: some View {
        let busy = busyCandidates.map { (title: $0.title, owners: inUse[$0.id] ?? []) }
        if let note = Self.inUseNote(busy, quittingApps: quittingApps, stillOpenApps: stillOpenApps) {
            let quits = quitLines
            RemovalNotice(tone: .info, lead: note.lead, points: note.points, detail: Self.stopWarning(for: quits)) {
                InUseButtons(lines: quits, onQuit: onQuit)
            }
        }
    }

    /// The facts about one card, on the card: a worktree's .git entry, changes
    /// not committed to git, no lockfile.
    static func rowNotes(for item: PurgeStore.DeletionCandidate) -> [String] {
        var notes: [String] = []
        if isFinishedWorktree(item) { notes.append(finishedWorktreeRowNote) }
        if isVNProject(item) { notes.append(String(localized: "The clips in it may be your only copies")) }
        if isClaudeSessions(item) { notes.append(String(localized: "Past conversations. Nothing rebuilds them")) }
        if item.needsUncommittedGitFriction { notes.append(String(localized: "Changes not committed to git")) }
        if item.needsReinstallFriction { notes.append(String(localized: "No lockfile")) }
        return notes
    }

    /// Return confirms only a plain clean. Not when anything is deleted
    /// permanently (#508), and not when a pick has changes not committed to git
    /// or no lockfile: those took a second click in an alert before, so they
    /// keep a deliberate click on the button (#508 review). A VN project is the
    /// user's own work, and Select All ticks it too, so it gets one as well (#591),
    /// and so do past Claude Code sessions (#597).
    static func returnConfirms(permanent: [PurgeStore.DeletionCandidate], trash: [PurgeStore.DeletionCandidate]) -> Bool {
        permanent.isEmpty && !trash.contains {
            $0.needsUncommittedGitFriction || $0.needsReinstallFriction || isVNProject($0) || isClaudeSessions($0)
        }
    }

    /// Clean Anyway moves a build cache that is in use. A VN project never moves
    /// while VN is open (#591), so with nothing else in use the button would do
    /// nothing.
    var offersCleanAnyway: Bool {
        busyCandidates.contains { !Self.isVNProject($0) }
    }

    private func footer(primaryTitle: String) -> some View {
        RemovalSheetFooter(
            sizeLine: sizeLine,
            confirmTitle: primaryTitle,
            itemCount: freeCandidates.count,
            returnConfirms: Self.returnConfirms(permanent: permanentCandidates, trash: trashCandidates),
            alternateTitle: offersCleanAnyway ? String(localized: "Clean Anyway") : nil,
            onAlternate: onCleanAnyway,
            onCancel: onCancel,
            onConfirm: onConfirm
        )
    }
}

/// The Quit and Stop buttons under a note about something in use (#567), on the
/// clean sheet and on the command-line tool removal sheet.
struct InUseButtons: View {
    let lines: [DeletionConfirmSheet.InUseLine]
    let onQuit: (InUseOwner) -> Void

    var body: some View {
        if !lines.isEmpty {
            HStack(spacing: AppStyle.Spacing.xSmall) {
                ForEach(lines, id: \.quits) { line in
                    Button(line.quitTitle ?? "") {
                        if let owner = line.quits { onQuit(owner) }
                    }
                    .buttonStyle(.purge(.secondary, size: .small))
                    .disabled(line.isQuitting)
                }
            }
            .padding(.top, AppStyle.Spacing.xxxSmall)
        }
    }
}

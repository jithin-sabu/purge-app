import SwiftUI

// MARK: - Section

/// The uninstaller's Command-line tools section (#225). Every row is the same
/// two-line card with a checkbox, in one list sorted by size. A row of chips
/// above it filters the list to one way of installing (#578): a script, each
/// package manager, or `go install`. Tools a script or Go installed move to
/// the Trash; tools a package manager installed are removed by that manager.
/// One Remove covers them all, through `CommandLineToolReviewSheet`.
struct CommandLineToolsSection: View {
    @EnvironmentObject private var store: PurgeStore

    /// The keyboard highlight and keys (#96). Held as a plain reference so this
    /// view never observes the highlight; only the rows do.
    @State private var keyboard = ScanListKeyboardController()

    /// The chip that is on, by group id. Empty is All. Kept across launches.
    @AppStorage("uninstaller.toolFilter") private var filterRaw = ""

    private var standalone: [StandaloneCommandLineTool] { store.commandLineTools.standalone }
    private var managed: [PackageManagerTool] { store.commandLineTools.managed }
    private var allIDs: [String] { standalone.map(\.id) + managed.map(\.id) }

    /// Tools from the last scan (#578) this scan has not listed yet. They can be
    /// looked at, previewed and copied, nothing more.
    private var savedTools: [SavedCommandLineTool] {
        let saved = store.lastScanRows.commandLineTools
        guard !saved.isEmpty else { return [] }
        let live = Set(allIDs)
        return saved.filter { !live.contains($0.id) }
    }

    // MARK: Groups

    /// One row as it is drawn, whichever kind of tool it is.
    private struct ToolRow: Identifiable {
        let id: String
        let name: String
        let detail: String
        let symbolName: String
        let sizeBytes: Int64
        let runsInBackground: Bool
        let locations: [ScanRowLocation]
        let isFromLastScan: Bool
    }

    /// The tools installed one way, and the name its chip and rows show.
    private struct ToolGroup: Identifiable {
        let id: String
        let name: String
        let rows: [ToolRow]
    }

    private static let scriptGroupID = "script"
    private static let goGroupID = "go"
    /// A name, like a package manager's, so it is not translated.
    private static let goName = "Go"

    /// The groups that have a tool to show, in a fixed order: scripts, each
    /// package manager, then Go.
    private func groups(saved: [SavedCommandLineTool]) -> [ToolGroup] {
        var result: [ToolGroup] = []
        func add(_ id: String, _ name: String, _ rows: [ToolRow]) {
            if !rows.isEmpty { result.append(ToolGroup(id: id, name: name, rows: rows)) }
        }
        add(
            Self.scriptGroupID,
            String(localized: "Script"),
            standalone.filter { !$0.install.isGoInstall }.map(row)
                + saved.filter { $0.manager == nil && $0.goInstall != true }.map(row)
        )
        for manager in PackageManager.allCases {
            add(
                manager.rawValue,
                manager.displayName,
                managed.filter { $0.manager == manager }.map(row)
                    + saved.filter { $0.packageManager == manager }.map(row)
            )
        }
        add(
            Self.goGroupID,
            Self.goName,
            standalone.filter(\.install.isGoInstall).map(row)
                + saved.filter { $0.goInstall == true }.map(row)
        )
        return result
    }

    private func row(_ tool: StandaloneCommandLineTool) -> ToolRow {
        ToolRow(
            id: tool.id,
            name: tool.name,
            detail: tool.install.isGoInstall
                ? goDetail(note: tool.install.note, file: tool.folder)
                : standaloneDetail(folder: tool.folder, commandCount: tool.install.shims.count),
            symbolName: "terminal",
            sizeBytes: tool.sizeBytes,
            runsInBackground: !tool.install.launchAgents.isEmpty,
            locations: [ScanRowLocation(url: tool.folder, sizeBytes: tool.sizeBytes)],
            isFromLastScan: false
        )
    }

    private func row(_ tool: PackageManagerTool) -> ToolRow {
        ToolRow(
            id: tool.id,
            name: tool.name,
            detail: managedDetail(context: tool.context, locations: tool.locations),
            symbolName: "shippingbox",
            sizeBytes: tool.sizeBytes,
            runsInBackground: false,
            locations: tool.locations.map { ScanRowLocation(url: $0) },
            isFromLastScan: false
        )
    }

    /// A tool from the last scan (#578): dimmed, a clock for the checkbox, and
    /// nothing to tick until the scan lists it again.
    private func row(_ tool: SavedCommandLineTool) -> ToolRow {
        let detail: String
        if tool.manager != nil {
            detail = managedDetail(context: tool.context, locations: tool.locations)
        } else if tool.goInstall == true {
            detail = goDetail(note: tool.note, file: tool.locations[0])
        } else {
            detail = standaloneDetail(folder: tool.locations[0], commandCount: tool.commandCount)
        }
        return ToolRow(
            id: tool.id,
            name: tool.name,
            detail: detail,
            symbolName: tool.manager == nil ? "terminal" : "shippingbox",
            sizeBytes: tool.sizeBytes,
            runsInBackground: tool.runsInBackground,
            locations: tool.locations.map { ScanRowLocation(url: $0) },
            isFromLastScan: true
        )
    }

    /// One row of the list with the name of its group, which its detail line
    /// leads with while every group is shown.
    private struct ListedRow: Identifiable {
        let row: ToolRow
        let groupName: String?
        var id: String { row.id }
        var detail: String { groupName.map { "\($0) · \(row.detail)" } ?? row.detail }
    }

    /// The rows the list shows: every group's, or the picked one's, biggest
    /// first. A filter whose group has gone shows everything.
    private func listedRows(_ groups: [ToolGroup], filter: String?) -> [ListedRow] {
        var listed: [ListedRow] = []
        for group in groups where filter == nil || group.id == filter {
            let groupName: String? = filter == nil ? group.name : nil
            for row in group.rows {
                listed.append(ListedRow(row: row, groupName: groupName))
            }
        }
        return listed.sorted { first, second in
            if first.row.sizeBytes != second.row.sizeBytes { return first.row.sizeBytes > second.row.sizeBytes }
            return first.row.name.localizedCaseInsensitiveCompare(second.row.name) == .orderedAscending
        }
    }

    private func forgetMissingFilter(_ groups: [ToolGroup]) {
        if !filterRaw.isEmpty, !groups.contains(where: { $0.id == filterRaw }) { filterRaw = "" }
    }

    /// Picks a chip. Ticks stay as they are, so tools can be ticked under one
    /// chip after another and removed together: the chips only choose what
    /// the list shows. The header counts every ticked tool, and the review
    /// sheet lists each one before anything is removed.
    private func pick(_ filter: String?) {
        filterRaw = filter ?? ""
    }

    var body: some View {
        let groups = groups(saved: savedTools)
        let filter = groups.contains { $0.id == filterRaw } ? filterRaw : nil
        let rows = listedRows(groups, filter: filter)
        let tickable = rows.filter { !$0.row.isFromLastScan }.map(\.id)
        VStack(spacing: 0) {
            // One group needs no filter.
            if groups.count > 1 {
                chips(groups, filter: filter)
            }
            toolbar(tickable: tickable)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                    ForEach(rows) { listed in
                        let row = listed.row
                        CommandLineToolRow(
                            name: row.name,
                            detail: listed.detail,
                            symbolName: row.symbolName,
                            sizeBytes: row.sizeBytes,
                            runsInBackground: row.runsInBackground,
                            locations: row.locations,
                            isSelected: row.isFromLastScan ? .constant(false) : selection(row.id),
                            isFromLastScan: row.isFromLastScan,
                            onHighlight: { [keyboard] in keyboard.highlight(row.id) }
                        )
                        .scanListRow(row.id, in: keyboard)
                    }
                }
                .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                .padding(.top, AppStyle.Spacing.xxxSmall)
                .padding(.bottom, AppStyle.Spacing.large)
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.surfaceBase)
        }
        // A saved chip whose group has gone is forgotten, so a later scan that
        // finds the group again can't switch the list to it on its own.
        .onAppear { forgetMissingFilter(groups) }
        .onChange(of: groups.map(\.id)) { _ in forgetMissingFilter(groups) }
        // The keys walk the rows that are drawn.
        .scanListKeyboard(
            keyboard,
            rows: rows.map { [$0.id] },
            actions: keyboardActions,
            isBlocked: { [store] in store.isShowingReviewOrCleaning || store.isAnotherSheetOpen }
        )
    }

    /// All, then one chip per group, each with its count. They scroll sideways
    /// when a Mac has more kinds of tool than the window is wide.
    private func chips(_ groups: [ToolGroup], filter: String?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppStyle.Spacing.xxSmall) {
                chip(String(localized: "All"), count: groups.reduce(0) { $0 + $1.rows.count }, isOn: filter == nil) {
                    pick(nil)
                }
                ForEach(groups) { group in
                    chip(group.name, count: group.rows.count, isOn: filter == group.id) {
                        pick(group.id)
                    }
                }
            }
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)
        }
        .padding(.top, AppStyle.Spacing.xSmall)
    }

    private func chip(_ label: String, count: Int, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            FilterChip(style: .tab, label: label, isSelected: isOn, count: count)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "\(label), \(count) items"))
    }

    /// Which install of the manager owns the tool, when it says, then where
    /// the tool is.
    private func managedDetail(context: String?, locations: [URL]) -> String {
        ([context] + [locations.first.map { displayDirectoryPath(for: $0) }])
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// What Go built the tool from, or where it is when that wasn't saved.
    private func goDetail(note: String?, file: URL) -> String {
        note ?? displayDirectoryPath(for: file)
    }

    /// What the keys do to a tool (#96). ⌘⌫ opens the review for one tool a
    /// script or Go installed. A tool a package manager owns beeps: its manager
    /// deletes it permanently, and ⌘⌫ only ever moves things to the Trash.
    private var keyboardActions: ScanListKeyActions<String> {
        let store = store
        let saved = savedTools
        let exists: (String) -> Bool = { id in
            store.commandLineTools.standalone.contains { $0.id == id }
                || store.commandLineTools.managed.contains { $0.id == id }
        }
        let locations: (String) -> [URL] = { id in
            if let tool = store.commandLineTools.standalone.first(where: { $0.id == id }) { return [tool.folder] }
            if let tool = store.commandLineTools.managed.first(where: { $0.id == id }) { return tool.locations }
            return saved.first { $0.id == id }?.locations ?? []
        }
        return ScanListKeyActions(
            toggle: { id in
                guard exists(id) else { return false }
                store.toggleCommandLineToolSelected(id: id)
                return true
            },
            trash: { id in store.requestCommandLineToolRemoval(forToolID: id) },
            previewURL: { id in locations(id).first },
            copyURLs: locations,
            stillExists: { id in exists(id) || saved.contains { $0.id == id } }
        )
    }

    private func selection(_ id: String) -> Binding<Bool> {
        Binding(
            get: { store.commandLineToolSelectedIDs.contains(id) },
            set: { _ in store.toggleCommandLineToolSelected(id: id) }
        )
    }

    /// The folder, then how many commands start the tool.
    private func standaloneDetail(folder: URL, commandCount count: Int) -> String {
        let path = displayDirectoryPath(for: folder)
        let commands: String
        switch count {
        case 0: commands = String(localized: "No commands")
        case 1: commands = String(localized: "1 command")
        default: commands = String(localized: "\(count) commands")
        }
        return "\(path) · \(commands)"
    }

    private func selectAllState(_ ids: [String]) -> SelectAllTriState {
        guard !ids.isEmpty else { return .none }
        let selected = ids.filter { store.commandLineToolSelectedIDs.contains($0) }.count
        if selected == 0 { return .none }
        if selected == ids.count { return .all }
        return .mixed
    }

    /// Select All ticks, or unticks, the tools the list shows. Ticks under
    /// other chips are left alone.
    private func toolbar(tickable: [String]) -> some View {
        let state = selectAllState(tickable)
        return HStack(alignment: .bottom) {
            TriStateCheckbox(title: String(localized: "Select All"), state: state) {
                store.setAllCommandLineToolsSelected(state != .all, ids: tickable)
            }
            .fixedSize()
            // Nothing to tick while the list holds only the last scan's rows (#578).
            .disabled(tickable.isEmpty)
            Spacer()
        }
        .scanTabSelectAllRowLayout()
    }
}

// MARK: - Row

/// One tool: checkbox, icon, name and one detail line, size. The same shape
/// for both kinds, so the list reads as one.
private struct CommandLineToolRow: View {
    let name: String
    let detail: String
    let symbolName: String
    let sizeBytes: Int64
    let runsInBackground: Bool
    let locations: [ScanRowLocation]
    @Binding var isSelected: Bool
    /// A tool from the last scan (#578): dimmed, a clock for the checkbox, and
    /// nothing to tick until the scan lists it again.
    var isFromLastScan = false
    /// Makes the tool the keyboard's current row (#96), on any tap.
    var onHighlight: (() -> Void)?

    @State private var isContextMenuActive = false

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            if isFromLastScan {
                LastScanRowMarker()
            } else {
                Toggle("", isOn: $isSelected)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .tint(AppColors.actionPrimary)
                    .allowsHitTesting(false)
            }

            Image(systemName: symbolName)
                .foregroundStyle(AppColors.textSecondary)
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xSmall) {
                    Text(name)
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if runsInBackground {
                        Text("Runs in background")
                            .font(AppStyle.Typography.micro)
                            .foregroundStyle(AppColors.statusCheckText)
                            .padding(.horizontal, AppStyle.Spacing.xxSmallPlus)
                            .padding(.vertical, AppStyle.Spacing.xxxSmall)
                            .background(Capsule(style: .continuous).fill(AppColors.statusCheckFill))
                            .fixedSize()
                    }
                }
                Text(detail)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: AppStyle.Spacing.xSmall)

            Text(formatBytes(sizeBytes))
                .font(AppStyle.Typography.metadataEmphasis.numbers)
                .foregroundStyle(AppColors.textSecondary)
                .monospacedDigit()
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(isContextMenuActive ? AppColors.surfaceCardHover : AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 1)
        )
        .opacity(isFromLastScan ? 0.55 : 1)
        .help(isFromLastScan ? LastScanRowMarker.help : "")
        .contentShape(Rectangle())
        .onTapGesture {
            onHighlight?()
            if !isFromLastScan { isSelected.toggle() }
        }
        .finderRevealMenu(isMenuActive: $isContextMenuActive) { locations }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isFromLastScan ? [] : isSelected ? [.isButton, .isSelected] : .isButton)
        .animation(.easeOut(duration: 0.12), value: isContextMenuActive)
    }
}

// MARK: - Removal sheet

/// The one confirm for every ticked tool. Script installs list every path
/// that moves to the Trash, the settings that go with each folder, what stays,
/// and the background jobs Purge stops first. Package-manager tools list the
/// exact command each manager runs, and that it deletes permanently. Once the
/// removal runs, each card shows how it went; a refusal before it starts stays
/// in the sheet.
struct CommandLineToolReviewSheet: View {
    let plan: CommandLineToolRemovalPlan
    let onClose: () -> Void
    let onConfirm: () -> Void
    /// Asks an app to quit, or a tool with no app to stop (#567).
    var onQuit: (InUseOwner) -> Void = { _ in }

    static let settingsShown = 8

    /// Script installs wait in the Trash. Only what a package manager removes is
    /// freed straight away (#191).
    static func sizeLine(for plan: CommandLineToolRemovalPlan) -> String {
        RemovalSizeLine.text(
            toTrash: RemovalSizeLine.total(plan.tools, \.sizeBytes),
            permanently: RemovalSizeLine.total(plan.managed, \.sizeBytes)
        )
    }

    private var isBusy: Bool {
        switch plan.phase {
        case .checking, .working: return true
        case .review, .finished: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            header

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
                    if !plan.tools.isEmpty {
                        groupTitle(String(localized: "Moves to the Trash"))
                        ForEach(plan.tools) { tool in
                            toolCard(tool)
                        }
                    }
                    if !plan.managed.isEmpty {
                        groupTitle(String(localized: "Removed by its package manager, permanently"))
                            .padding(.top, plan.tools.isEmpty ? 0 : AppStyle.Spacing.xSmall)
                        ForEach(plan.managed) { tool in
                            managedCard(tool)
                        }
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 240)

            if let refusal = plan.refusal {
                let lines = Self.quitLines(for: plan)
                RemovalNotice(tone: .error, lead: refusal) {
                    if let detail = Self.inUseDetail(for: plan) {
                        Text(detail)
                            .font(AppStyle.Typography.callout)
                            .foregroundStyle(AppColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    InUseButtons(lines: lines, onQuit: onQuit)
                }
            }

            footer
        }
        .padding(AppStyle.Spacing.large)
        .frame(minWidth: 600, minHeight: 520)
        .background(AppColors.surfaceBase)
        .interactiveDismissDisabled(isBusy)
    }

    @ViewBuilder
    private var header: some View {
        RemovalSheetHeader(title: titleText, intro: introText)
        if let lead = Self.permanentLead(for: plan), plan.phase == .review || plan.phase == .checking {
            RemovalNotice(
                tone: .permanent,
                lead: lead,
                detail: String(localized: "The manager runs its own uninstall, with its own checks. Nothing goes to the Trash.")
            )
        }
    }

    /// The Quit button of each app and the Stop button of each tool using the
    /// ticked tools (#567), as the clean sheet words them.
    static func quitLines(for plan: CommandLineToolRemovalPlan) -> [DeletionConfirmSheet.InUseLine] {
        guard let inUse = plan.inUse else { return [] }
        return DeletionConfirmSheet
            .inUseLines(for: inUse.owners, quittingApps: inUse.asked, stillOpenApps: inUse.stayed)
            .filter { $0.quits != nil }
    }

    /// Under the refusal: what stayed after it was asked, then what Stop does.
    static func inUseDetail(for plan: CommandLineToolRemovalPlan) -> String? {
        guard let inUse = plan.inUse else { return nil }
        let lines = quitLines(for: plan)
        let stayed = lines.filter { $0.quits?.actionKeys.contains(where: inUse.stayed.contains) == true }.map(\.text)
        let sentences = stayed + [DeletionConfirmSheet.stopWarning(for: lines)].compactMap { $0 }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// No Return when a package manager deletes anything permanently (#508).
    static func returnConfirms(for plan: CommandLineToolRemovalPlan) -> Bool {
        plan.managed.isEmpty
    }

    /// The permanent note's lead when a package manager removes anything (#508),
    /// naming the tools and, when there is only one, the manager.
    static func permanentLead(for plan: CommandLineToolRemovalPlan) -> String? {
        guard !plan.managed.isEmpty else { return nil }
        let names = RemovalNoteNames.list(plan.managed.map(\.name))
        let managers = plan.managed.map(\.manager.displayName).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if managers.count == 1 {
            return String(localized: "\(managers[0]) deletes \(names) permanently")
        }
        return String(localized: "Their package managers delete \(names) permanently")
    }

    private var titleText: String {
        if plan.phase == .finished {
            return plan.failedCount == 0
                ? String(localized: "Command-line tools removed")
                : String(localized: "Some tools weren't removed")
        }
        if plan.itemCount == 1 {
            let name = plan.tools.first?.name ?? plan.managed.first?.name ?? ""
            return String(localized: "Remove \(name)?")
        }
        return String(localized: "Remove \(plan.itemCount) command-line tools?")
    }

    /// What happens to the tools that go to the Trash. What a package manager
    /// removes is in the permanent note instead (#508).
    private var introText: String? {
        var lines: [String] = []
        if plan.tools.contains(where: { !$0.install.isGoInstall }) {
            lines.append(String(localized: "Each tool's folder and the commands that start it go to the Trash, with the settings, keys and history inside. Purge checks nothing is using them first."))
        }
        // A tool Go installed is one program, with no folder of its own (#578).
        if plan.tools.contains(where: \.install.isGoInstall) {
            lines.append(String(localized: "A tool Go installed is one program file, and only that file goes to the Trash. Purge checks nothing is using it first."))
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(AppStyle.Typography.headline)
            .foregroundStyle(AppColors.textPrimary)
            .padding(.horizontal, AppStyle.Spacing.xxSmall)
            .accessibilityAddTraits(.isHeader)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) { content() }
            .padding(AppStyle.Spacing.small)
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

    private func cardTitle(_ name: String, bytes: Int64, state: CommandLineToolRemovalPlan.ItemState) -> some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            Text(name)
                .font(AppStyle.Typography.rowTitle)
                .foregroundStyle(AppColors.textPrimary)
            Spacer()
            statusView(state)
            Text(formatBytes(bytes))
                .font(AppStyle.Typography.metadataEmphasis.numbers)
                .foregroundStyle(AppColors.textSecondary)
                .monospacedDigit()
        }
    }

    @ViewBuilder
    private func statusView(_ state: CommandLineToolRemovalPlan.ItemState) -> some View {
        switch state {
        case .waiting:
            EmptyView()
        case .running:
            ProgressView().controlSize(.small)
        case .movedToTrash:
            statusLabel(String(localized: "Moved to Trash"), symbol: "checkmark.circle.fill", color: AppColors.statusSafeText)
        case .removedByManager:
            statusLabel(String(localized: "Removed"), symbol: "checkmark.circle.fill", color: AppColors.statusSafeText)
        case .failed:
            statusLabel(String(localized: "Not removed"), symbol: "exclamationmark.triangle.fill", color: AppColors.statusDangerText)
        case .managerMissing:
            statusLabel(String(localized: "Not run"), symbol: "exclamationmark.circle.fill", color: AppColors.statusCheckText)
        }
    }

    private func statusLabel(_ text: String, symbol: String, color: Color) -> some View {
        HStack(spacing: AppStyle.Spacing.xxSmall) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text)
        }
        .font(AppStyle.Typography.metadataEmphasis)
        .foregroundStyle(color)
    }

    private func detailLine(_ text: String, color: Color = AppColors.textSecondary) -> some View {
        Text(text)
            .font(AppStyle.Typography.metadata)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func toolCard(_ tool: StandaloneCommandLineTool) -> some View {
        card {
            cardTitle(tool.name, bytes: tool.sizeBytes, state: plan.state(of: tool.id))
            ForEach(tool.install.removalPaths, id: \.self) { url in
                Text(displayDirectoryPath(for: url))
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let note = tool.install.note {
                detailLine(note)
            }
            if !tool.settingsFiles.isEmpty {
                RemovalRowNote(settingsLine(tool.settingsFiles))
            }
            ForEach(tool.install.launchAgents, id: \.label) { job in
                RemovalRowNote(String(localized: "Purge stops the background job \(job.label) first."))
            }
            if !tool.install.kept.isEmpty {
                let kept = ListFormatter.localizedString(byJoining: tool.install.kept.map { displayDirectoryPath(for: $0) })
                detailLine(String(localized: "Stays: \(kept)"))
            }
            if case .failed(let message) = plan.state(of: tool.id) {
                detailLine(message, color: AppColors.statusDangerText)
            }
        }
    }

    private func managedCard(_ tool: PackageManagerTool) -> some View {
        card {
            cardTitle(tool.name, bytes: tool.sizeBytes, state: plan.state(of: tool.id))
            HStack(spacing: AppStyle.Spacing.xSmall) {
                Text(tool.command)
                    .font(AppStyle.Typography.metadata.monospaced())
                    .foregroundStyle(AppColors.textPrimary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let context = tool.context {
                    Text(context)
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textTertiary)
                }
                Spacer(minLength: 0)
                if !tool.canRun {
                    Button(String(localized: "Copy Command")) { FinderReveal.copyText(tool.command) }
                        .buttonStyle(.purge(.quiet, size: .small))
                }
            }
            if !tool.canRun {
                RemovalRowNote(String(localized: "Purge couldn't find \(tool.manager.displayName) on this Mac. Copy the command and run it in Terminal."))
            }
            if case .failed(let message) = plan.state(of: tool.id) {
                Text(message)
                    .font(AppStyle.Typography.metadata.monospaced())
                    .foregroundStyle(AppColors.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(AppStyle.Spacing.xSmall)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous)
                            .fill(AppColors.statusDangerFill)
                    )
            }
        }
    }

    private func settingsLine(_ files: [String]) -> String {
        let shown = Array(files.prefix(Self.settingsShown))
        let list = ListFormatter.localizedString(byJoining: shown)
        let more = files.count - shown.count
        return more > 0
            ? String(localized: "Your settings go too: \(list) and \(more) more")
            : String(localized: "Your settings go too: \(list)")
    }

    private var footer: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            switch plan.phase {
            case .review, .checking:
                Text(Self.sizeLine(for: plan))
                    .font(AppStyle.Typography.metadataEmphasis.numbers)
                    .foregroundStyle(AppColors.textSecondary)
                Spacer()
                Button("Cancel", action: onClose)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)
                    .disabled(isBusy)
                Button(action: onConfirm) {
                    CleaningButtonLabel(
                        title: plan.phase == .checking
                            ? String(localized: "Checking...")
                            : (plan.refusal == nil
                                ? String(localized: "Remove \(plan.itemCount)")
                                : String(localized: "Try Again")),
                        systemImage: nil,
                        isCleaning: plan.phase == .checking
                    )
                }
                .buttonStyle(.purge(.destructive))
                .keyboardShortcut(Self.returnConfirms(for: plan) ? .defaultAction : nil)
                .disabled(isBusy)
            case .working:
                Text("Removing…")
                    .font(AppStyle.Typography.metadataEmphasis)
                    .foregroundStyle(AppColors.textSecondary)
                Spacer()
                Button("Done", action: onClose)
                    .buttonStyle(.purge(.primary))
                    .disabled(true)
            case .finished:
                Text(plan.failedCount == 0
                     ? String(localized: "All removed")
                     : String(localized: "\(plan.failedCount) not removed"))
                    .font(AppStyle.Typography.metadataEmphasis)
                    .foregroundStyle(AppColors.textSecondary)
                Spacer()
                Button("Done", action: onClose)
                    .buttonStyle(.purge(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

import SwiftUI

/// The git worktrees card in Dev Tools (#483, #530) is drawn like the Xcode
/// build folders card: a header with the card's checkbox, then, open, a row
/// per pull request state with its own checkbox, and under each the
/// worktrees in that state. A worktree with build folders opens on its own,
/// and its folders sit on short lines below it. The worktrees that stay come
/// last, under a header of their own. The elbows follow the same rule as the
/// build folders card: a child's checkbox sits as far to the right of its
/// parent's as it sits below it, centre to centre.
enum FinishedWorktreeTree {
    /// A pull request state's row: one line.
    static let stateHeight: CGFloat = 36
    /// A worktree's row: its name on one line, its branch on the next, with
    /// room around them so 78 rows don't run together.
    static let worktreeHeight: CGFloat = 50
    /// A build folder's line under its worktree.
    static let folderHeight: CGFloat = 28
    /// From the card's checkbox to a state's, centre to centre, both ways.
    static let stateIndent = XcodeBuildFolderTree.headerContentHeight / 2 + stateHeight / 2
    /// From a state's checkbox to a worktree's, centre to centre, both ways.
    static let worktreeIndent = stateHeight / 2 + worktreeHeight / 2
    /// From a worktree's checkbox to its folders' hammers, centre to centre.
    static let folderIndent = worktreeHeight / 2 + folderHeight / 2

    /// The second line of a worktree's row: the branch and what happened to
    /// its work. Shorter than the policy's detail, which the review sheet
    /// shows.
    static func shortDetail(of facts: FinishedWorktreeScanPolicy.Facts) -> String {
        let branch = facts.branch ?? String(localized: "Detached")
        return branch + " · " + FinishedWorktreeScanPolicy.outcome(of: facts, short: true)
    }

    /// A kept worktree's second line: its branch and why it stays.
    static func keptDetail(of kept: FinishedWorktreeScanPolicy.Kept) -> String {
        let branch = kept.facts.branch ?? String(localized: "Detached")
        return branch + " · " + FinishedWorktreeScanPolicy.reasonText(kept.reason, defaultBranch: kept.facts.defaultBranch)
    }

    /// A state's name on its select control and for VoiceOver.
    static func name(of state: FinishedWorktreeScanPolicy.PullRequestState) -> String {
        switch state {
        case .merged: String(localized: "Merged")
        case .closed: String(localized: "Closed")
        case .notMerged: String(localized: "Not merged")
        case .noPullRequest: String(localized: "No pull request")
        case .open: String(localized: "Still open")
        }
    }
}

/// A worktree's pull request state in GitHub's own Octicons (#530, MIT, see
/// `Resources/Octicons-LICENSE.txt`): git-merge for merged,
/// git-pull-request for open, git-pull-request-closed for closed, and
/// git-branch when there is none. Each has its own shape, so the colour is
/// never all that tells them apart.
struct PullRequestStateIcon: View {
    let state: FinishedWorktreeScanPolicy.PullRequestState

    /// Octicons are drawn on a 16-point grid, the checkbox's own width.
    static let size = XcodeBuildFolderTree.checkboxSlot

    private var asset: String {
        switch state {
        case .merged: "OcticonGitMerge"
        case .open: "OcticonGitPullRequest"
        case .closed: "OcticonGitPullRequestClosed"
        case .notMerged, .noPullRequest: "OcticonGitBranch"
        }
    }

    private var color: Color {
        switch state {
        case .merged: AppColors.PullRequest.merged
        case .open: AppColors.PullRequest.open
        case .closed: AppColors.PullRequest.closed
        case .notMerged, .noPullRequest: AppColors.textTertiary
        }
    }

    var body: some View {
        Image(asset)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: Self.size, height: Self.size)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }
}

/// One worktree in the open card: checkbox, the folder's name, then its branch
/// and how its work reached the default branch on a second line, so neither
/// pushes the other out. Its size counts its build folders. A chevron after
/// the name says it has build folders; their count is read out to VoiceOver
/// and seen when it opens. The card's badge already says Check First. A tap
/// ticks it, as on every scan row, except on the name and chevron of a
/// worktree with build folders, which open or close them, as on the build
/// folders card's parts.
struct FinishedWorktreeRow: View {
    let name: String
    let detail: String?
    /// Nil before the scan has recorded the worktree's facts.
    let state: FinishedWorktreeScanPolicy.PullRequestState?
    let formattedSize: String
    let folderCount: Int
    let isSelected: Bool
    let isExpanded: Bool
    let showsElbow: Bool
    let onToggle: () -> Void
    let onToggleExpanded: () -> Void

    private var hasFolders: Bool { folderCount > 0 }

    private var folderCountText: String { String(localized: "\(folderCount) folders") }

    var body: some View {
        HStack(spacing: 0) {
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.stateIndent, showsElbow: false)
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.worktreeIndent, showsElbow: showsElbow)
            HStack(spacing: AppStyle.Spacing.small) {
                // Non-interactive, as on scan rows: the row's tap publishes it.
                Toggle("", isOn: .constant(isSelected))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .tint(AppColors.actionPrimary)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .frame(width: XcodeBuildFolderTree.checkboxSlot)

                if let state {
                    PullRequestStateIcon(state: state)
                }

                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    HStack(spacing: AppStyle.Spacing.xSmall) {
                        Text(name)
                            .font(AppStyle.Typography.rowTitle)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if hasFolders {
                            XcodeBuildFolderChevron(isExpanded: isExpanded)
                        }
                    }
                    // Only the name and chevron open the folders; the branch
                    // line and the space after them tick the row.
                    .modifier(DisclosureTap(isActive: hasFolders, action: onToggleExpanded))
                    if let detail {
                        // The commit is at the end, so cut the middle of a
                        // long branch name rather than the commit.
                        Text(detail)
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(formattedSize)
                    .font(AppStyle.Typography.metadata.weight(.medium).numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, XcodeBuildFolderTree.leading)
        .frame(height: FinishedWorktreeTree.worktreeHeight)
        .overlay {
            if hasFolders && isExpanded {
                XcodeBuildFolderStub(
                    checkboxX: XcodeBuildFolderTree.leading + FinishedWorktreeTree.stateIndent + FinishedWorktreeTree.worktreeIndent
                )
                    .stroke(AppColors.textTertiary, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityText))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onToggle() }
        .modifier(FolderDisclosureAction(isShown: hasFolders, isExpanded: isExpanded, action: onToggleExpanded))
    }

    private var accessibilityText: String {
        [name, state.map(FinishedWorktreeTree.name(of:)), detail, hasFolders ? folderCountText : nil, formattedSize]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// A pull request state's row in the open card (#530): a checkbox that ticks
/// every worktree in that state or clears them, the state's icon and name,
/// how many, and their size. Its worktrees sit under it. A click on the name
/// does what the checkbox does.
struct FinishedWorktreeStateRow: View {
    let state: FinishedWorktreeScanPolicy.PullRequestState
    let count: Int
    let formattedSize: String
    let selection: SelectAllTriState
    let showsElbow: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.stateIndent, showsElbow: showsElbow)
            HStack(spacing: AppStyle.Spacing.small) {
                TriStateCheckbox(title: "", state: selection, action: onToggle)
                    .frame(width: XcodeBuildFolderTree.checkboxSlot)
                    .accessibilityLabel(Text(verbatim: String(
                        localized: "Select all \(FinishedWorktreeTree.name(of: state)) worktrees, \(count)"
                    )))

                HStack(spacing: AppStyle.Spacing.small) {
                    PullRequestStateIcon(state: state)
                    Text(FinishedWorktreeTree.name(of: state))
                        .font(AppStyle.Typography.headline)
                    Text(verbatim: "\(count)")
                        .font(AppStyle.Typography.metadata.numbers)
                        .foregroundStyle(AppColors.textSecondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onToggle)
                .accessibilityHidden(true)

                Text(formattedSize)
                    .font(AppStyle.Typography.metadata.weight(.medium).numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, XcodeBuildFolderTree.leading)
        .frame(height: FinishedWorktreeTree.stateHeight)
        .overlay {
            XcodeBuildFolderStub(checkboxX: XcodeBuildFolderTree.leading + FinishedWorktreeTree.stateIndent)
                .stroke(AppColors.textTertiary, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }
}

/// Under the card's header while Settings' Show pull requests from GitHub is
/// off (#530): says what turning it on adds, with a button to Settings and
/// one to hide the hint. The line from the card's checkbox to the first
/// state runs past it.
struct GitHubPullRequestHintRow: View {
    let onAsk: () -> Void
    let onDismiss: () -> Void

    /// Tall enough for a small button with room around it.
    static let height: CGFloat = 44

    var body: some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: FinishedWorktreeTree.stateIndent)
                .overlay {
                    CardTrunk()
                        .stroke(AppColors.textTertiary, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                }
                .accessibilityHidden(true)
            HStack(spacing: AppStyle.Spacing.small) {
                PullRequestStateIcon(state: .open)
                Text("See which pull requests were closed or are still open")
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: AppStyle.Spacing.xSmall)
                Button(String(localized: "Ask GitHub…"), action: onAsk)
                    .buttonStyle(.purge(.secondary, size: .small))
                Button(action: onDismiss) {
                    Label(String(localized: "Hide"), systemImage: "xmark")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.purge(.quiet, size: .small, width: .square))
                .help(String(localized: "Hide"))
            }
            .padding(.horizontal, AppStyle.Spacing.small)
            .padding(.vertical, AppStyle.Spacing.xxSmall)
            .background(AppColors.fillSecondary, in: RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous))
        }
        .padding(.horizontal, XcodeBuildFolderTree.leading)
        .frame(height: Self.height)
    }
}

/// Straight down under the card's checkbox, through a row between the
/// header and its first child.
private struct CardTrunk: Shape {
    func path(in rect: CGRect) -> Path {
        let x = XcodeBuildFolderTree.checkboxSlot / 2
        var path = Path()
        path.move(to: CGPoint(x: x, y: rect.minY))
        path.addLine(to: CGPoint(x: x, y: rect.maxY))
        return path
    }
}

/// Over the worktrees that stay (#530), at the states' level: a lock where
/// the checkbox goes, since none of them can be ticked.
struct KeptWorktreesHeader: View {
    let count: Int
    /// The card's first child, when no worktree can go (#534).
    var showsElbow = false

    var body: some View {
        HStack(spacing: 0) {
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.stateIndent, showsElbow: showsElbow)
            HStack(spacing: AppStyle.Spacing.small) {
                Image(systemName: "lock")
                    .font(AppStyle.Typography.metadata.weight(.semibold))
                    .foregroundStyle(AppColors.textTertiary)
                    .frame(width: XcodeBuildFolderTree.checkboxSlot)
                    .accessibilityHidden(true)
                Text("Can't go yet")
                    .font(AppStyle.Typography.headline)
                    .foregroundStyle(AppColors.textSecondary)
                Text(verbatim: "\(count)")
                    .font(AppStyle.Typography.metadata.numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, XcodeBuildFolderTree.leading)
        .frame(height: FinishedWorktreeTree.stateHeight)
        .overlay {
            XcodeBuildFolderStub(checkboxX: XcodeBuildFolderTree.leading + FinishedWorktreeTree.stateIndent)
                .stroke(AppColors.textTertiary, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String(localized: "Can't go yet") + ", \(count)"))
    }
}

/// A worktree that stays (#530), under the header of its own at the end: a
/// checkbox that can't be ticked, its state, its name, and its branch with
/// why it stays. A click does nothing: it is not a scan row.
struct KeptWorktreeRow: View {
    let name: String
    let detail: String
    let state: FinishedWorktreeScanPolicy.PullRequestState
    let showsElbow: Bool

    var body: some View {
        HStack(spacing: 0) {
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.stateIndent, showsElbow: false)
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.worktreeIndent, showsElbow: showsElbow)
            HStack(spacing: AppStyle.Spacing.small) {
                Toggle("", isOn: .constant(false))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .disabled(true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .frame(width: XcodeBuildFolderTree.checkboxSlot)

                PullRequestStateIcon(state: state)

                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text(name)
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, XcodeBuildFolderTree.leading)
        .frame(height: FinishedWorktreeTree.worktreeHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [
            name, FinishedWorktreeTree.name(of: state), detail, String(localized: "Can't be selected"),
        ].joined(separator: ", ")))
    }
}

/// The tap that opens or closes a worktree's build folders, on its name and
/// chevron only. Without folders there is no tap here, so a click falls
/// through to the row and ticks it.
private struct DisclosureTap: ViewModifier {
    let isActive: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if isActive {
            content
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
        } else {
            content
        }
    }
}

/// Show folders or Hide folders, for VoiceOver, on a worktree with build folders.
private struct FolderDisclosureAction: ViewModifier {
    let isShown: Bool
    let isExpanded: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if isShown {
            content.accessibilityAction(named: isExpanded ? Text("Hide folders") : Text("Show folders"), action)
        } else {
            content
        }
    }
}

/// A build folder under its worktree. It has no checkbox of its own: it goes
/// with the worktree it was built from. A hammer stands where the checkbox
/// would be, for the elbow to point at.
struct FinishedWorktreeBuildFolderLine: View {
    let name: String
    let detail: String?
    let formattedSize: String?
    let showsElbow: Bool

    var body: some View {
        HStack(spacing: 0) {
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.stateIndent, showsElbow: false)
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.worktreeIndent, showsElbow: false)
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.folderIndent, showsElbow: showsElbow)
            HStack(spacing: AppStyle.Spacing.small) {
                Image(systemName: "hammer")
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .frame(width: XcodeBuildFolderTree.checkboxSlot)
                    .accessibilityHidden(true)

                HStack(spacing: AppStyle.Spacing.xSmall) {
                    Text(name)
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if let detail {
                        Text(detail)
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let formattedSize {
                    Text(formattedSize)
                        .font(AppStyle.Typography.metadata.numbers)
                        .foregroundStyle(AppColors.textTertiary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, XcodeBuildFolderTree.leading)
        .frame(height: FinishedWorktreeTree.folderHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [String(localized: "Xcode build folder"), name, detail, formattedSize].compactMap { $0 }.joined(separator: ", ")))
    }
}

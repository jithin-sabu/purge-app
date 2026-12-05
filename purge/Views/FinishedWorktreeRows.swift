import SwiftUI

/// The finished worktrees card in Dev Tools (#483) is drawn like the Xcode
/// build folders card: a header with the card's checkbox, then, open, one row
/// per worktree. A worktree with build folders opens on its own, and its
/// folders sit on short lines below it. The elbows follow the same rule as the
/// build folders card: a child's checkbox sits as far to the right of its
/// parent's as it sits below it, centre to centre.
enum FinishedWorktreeTree {
    /// A worktree's row: its name on one line, its branch on the next, with
    /// room around them so 78 rows don't run together.
    static let worktreeHeight: CGFloat = 50
    /// A build folder's line under its worktree.
    static let folderHeight: CGFloat = 28
    /// From the card's checkbox to a worktree's, centre to centre, both ways.
    static let worktreeIndent = XcodeBuildFolderTree.headerContentHeight / 2 + worktreeHeight / 2
    /// From a worktree's checkbox to its folders' hammers, centre to centre.
    static let folderIndent = worktreeHeight / 2 + folderHeight / 2

    /// The select bar between the header and the first worktree (#530).
    static let selectBarHeight: CGFloat = 36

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
        case .noPullRequest: String(localized: "No pull request")
        case .open: String(localized: "Still open")
        }
    }
}

/// A worktree's pull request state as GitHub draws it (#530): a merge for
/// merged, a pull request for open, the same with a cross for closed, and a
/// plain branch when there is none. Each has its own shape, so the colour is
/// never all that tells them apart.
struct PullRequestStateIcon: View {
    let state: FinishedWorktreeScanPolicy.PullRequestState

    var body: some View {
        Group {
            switch state {
            case .merged:
                Image(systemName: "arrow.triangle.merge")
                    .foregroundStyle(AppColors.PullRequest.merged)
            case .open:
                Image(systemName: "arrow.triangle.pull")
                    .foregroundStyle(AppColors.PullRequest.open)
            case .closed:
                Image(systemName: "arrow.triangle.pull")
                    .foregroundStyle(AppColors.PullRequest.closed)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "xmark.circle.fill")
                            .font(AppStyle.Typography.micro.weight(.bold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(AppColors.surfaceCard, AppColors.PullRequest.closed)
                            .offset(x: AppStyle.Spacing.xxxSmall, y: AppStyle.Spacing.xxxSmall)
                    }
            case .noPullRequest:
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(AppColors.textTertiary)
            }
        }
        .font(AppStyle.Typography.rowTitle)
        .frame(width: XcodeBuildFolderTree.checkboxSlot)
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
                XcodeBuildFolderStub(checkboxX: XcodeBuildFolderTree.leading + FinishedWorktreeTree.worktreeIndent)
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

/// A worktree that stays (#530), below the ones that can go: a checkbox that
/// can't be ticked, its state, its name, and its branch with why it stays. A
/// click does nothing: it is not a scan row.
struct KeptWorktreeRow: View {
    let name: String
    let detail: String
    let state: FinishedWorktreeScanPolicy.PullRequestState

    var body: some View {
        HStack(spacing: 0) {
            XcodeBuildFolderIndent(width: FinishedWorktreeTree.worktreeIndent, showsElbow: false)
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

/// Under the card's header (#530): a checkbox for each pull request state
/// that has a worktree, which ticks them all or clears them. The card's line
/// from its checkbox to the first worktree runs through it.
struct FinishedWorktreeSelectBar: View {
    struct Item: Identifiable {
        let state: FinishedWorktreeScanPolicy.PullRequestState
        let count: Int
        let selection: SelectAllTriState
        var id: FinishedWorktreeScanPolicy.PullRequestState { state }
    }

    let items: [Item]
    let onToggle: (FinishedWorktreeScanPolicy.PullRequestState) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: FinishedWorktreeTree.worktreeIndent)
                .overlay {
                    // Straight down under the card's checkbox.
                    SelectBarTrunk()
                        .stroke(AppColors.textTertiary, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                }
                .accessibilityHidden(true)
            HStack(spacing: AppStyle.Spacing.medium) {
                ForEach(items) { item in
                    HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                        TriStateCheckbox(title: "", state: item.selection) { onToggle(item.state) }
                            .frame(width: XcodeBuildFolderTree.checkboxSlot)
                            .accessibilityLabel(Text(verbatim: String(
                                localized: "Select all \(FinishedWorktreeTree.name(of: item.state)) worktrees, \(item.count)"
                            )))
                        HStack(spacing: AppStyle.Spacing.xxSmall) {
                            PullRequestStateIcon(state: item.state)
                            Text(FinishedWorktreeTree.name(of: item.state))
                                .font(AppStyle.Typography.callout)
                            Text(verbatim: "\(item.count)")
                                .font(AppStyle.Typography.callout.numbers)
                                .foregroundStyle(AppColors.textSecondary)
                                .monospacedDigit()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { onToggle(item.state) }
                        .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, XcodeBuildFolderTree.leading)
        .frame(height: FinishedWorktreeTree.selectBarHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Select by pull request"))
    }
}

/// The line from the card's checkbox through the select bar, at the same x as
/// the elbows.
private struct SelectBarTrunk: Shape {
    func path(in rect: CGRect) -> Path {
        let x = XcodeBuildFolderTree.checkboxSlot / 2
        var path = Path()
        path.move(to: CGPoint(x: x, y: rect.minY))
        path.addLine(to: CGPoint(x: x, y: rect.maxY))
        return path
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

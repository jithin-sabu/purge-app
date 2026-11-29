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

    /// The second line of a worktree's row: the branch and how its work got
    /// into the default branch. Shorter than the policy's detail, which the
    /// review sheet shows: the card's summary already says the work is in.
    static func shortDetail(of facts: FinishedWorktreeScanPolicy.Facts) -> String {
        let branch = facts.branch ?? String(localized: "Detached")
        let finish: String
        switch facts.finish {
        case .contained:
            finish = String(localized: "already in \(facts.defaultBranch)")
        case .mergedIn(let commit):
            finish = String(localized: "merged in \(String(commit.prefix(7)))")
        }
        return branch + " · " + finish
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
        [name, detail, hasFolders ? folderCountText : nil, formattedSize].compactMap { $0 }.joined(separator: ", ")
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

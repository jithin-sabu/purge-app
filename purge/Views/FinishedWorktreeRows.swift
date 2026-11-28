import SwiftUI

/// The finished worktrees card in Dev Tools (#483) is drawn like the Xcode
/// build folders card: a header with the card's checkbox, then, open, one row
/// per worktree, each with the build folders built from it on lines below it.
/// The worktree rows sit where the build folders card's parts sit, and the
/// build folder lines where its folders sit, so the elbows line up the same.

/// One worktree in the open card: checkbox, the folder's name, its branch and
/// how its work reached the default branch, and its size with its build
/// folders. The card's badge already says Check First. A tap anywhere ticks
/// it, as on every scan row.
struct FinishedWorktreeRow: View {
    let name: String
    let detail: String?
    let formattedSize: String
    let isSelected: Bool
    let showsElbow: Bool
    /// Has build folder lines right below, so the elbow to them starts here.
    let showsStub: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            XcodeBuildFolderIndent(width: XcodeBuildFolderTree.partIndent, showsElbow: showsElbow)
            HStack(spacing: AppStyle.Spacing.small) {
                // Non-interactive, as on scan rows: the row's tap publishes it.
                Toggle("", isOn: .constant(isSelected))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .tint(AppColors.actionPrimary)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .frame(width: XcodeBuildFolderTree.checkboxSlot)

                HStack(spacing: AppStyle.Spacing.xSmall) {
                    Text(name)
                        .font(AppStyle.Typography.rowTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if let detail {
                        Text(detail)
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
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
        .frame(height: XcodeBuildFolderTree.childHeight)
        .overlay {
            if showsStub {
                XcodeBuildFolderStub(checkboxX: XcodeBuildFolderTree.leading + XcodeBuildFolderTree.partIndent)
                    .stroke(AppColors.textTertiary, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [name, detail, formattedSize].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onToggle() }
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
            XcodeBuildFolderIndent(width: XcodeBuildFolderTree.partIndent, showsElbow: false)
            XcodeBuildFolderIndent(width: XcodeBuildFolderTree.folderIndent, showsElbow: showsElbow)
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
        .frame(height: XcodeBuildFolderTree.childHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [String(localized: "Xcode build folder"), name, detail, formattedSize].compactMap { $0 }.joined(separator: ", ")))
    }
}

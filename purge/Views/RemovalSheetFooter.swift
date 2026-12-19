import SwiftUI

/// The size line, Cancel and the destructive confirm button that end each removal
/// sheet. The confirm button is off while nothing is picked, so no sheet offers
/// "Move 0 to Trash" (#185). Return never confirms a removal that skips the
/// Trash (#508), so pass `returnConfirms: false` whenever anything in the sheet is
/// deleted permanently.
struct RemovalSheetFooter: View {
    let sizeLine: String
    var cancelTitle: LocalizedStringKey = "Cancel"
    let confirmTitle: String
    let itemCount: Int
    var returnConfirms: Bool = true
    /// A second way to confirm, such as Clean Anyway (#567). It leads when the
    /// main button has nothing to move, and Return never presses it.
    var alternateTitle: String? = nil
    var onAlternate: () -> Void = {}
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            Text(sizeLine)
                .font(AppStyle.Typography.metadataEmphasis.numbers)
                .foregroundStyle(AppColors.textSecondary)

            Spacer()

            Button(cancelTitle, action: onCancel)
                .buttonStyle(.purge(.secondary))
                .keyboardShortcut(.cancelAction)

            if let alternateTitle {
                Button(alternateTitle, action: onAlternate)
                    .buttonStyle(.purge(itemCount == 0 ? .destructive : .secondary))
            }

            if alternateTitle == nil || itemCount > 0 {
                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(.purge(.destructive))
                    .keyboardShortcut(returnConfirms ? .defaultAction : nil)
                    .disabled(itemCount == 0)
            }
        }
    }
}

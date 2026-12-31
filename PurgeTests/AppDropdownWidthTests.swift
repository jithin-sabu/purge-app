import AppKit
import SwiftUI
import Testing
@testable import Purge

/// The list under a sort or filter button is as wide as its widest row. It was
/// once measured in the system font but drawn in Onest, so the sort menu cut off
/// "サイズ（大きい順）" (#668).
@MainActor
struct AppDropdownWidthTests {
    @Test(arguments: [
        ["サイズ（大きい順）", "サイズ（小さい順）", "変更日（新しい順）", "変更日（古い順）", "名前（A〜Z）"],
        ["大小（从大到小）", "修改日期（从新到旧）"],
        ["Size (largest first)", "Date modified (newest first)"],
        ["5 MB", "100 MB"],
    ])
    func everyLabelFitsInTheMeasuredWidth(labels: [String]) {
        AppFonts.register()
        let measured = AppDropdownRow.widestRowWidth(labels: labels)
        // In a window, where the text is rounded to the screen's own pixels.
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        for label in labels {
            let row = NSHostingView(rootView: AppDropdownRow(label: label, isSelected: true) {})
            window.contentView = row
            #expect(row.fittingSize.width <= measured, "\(label)")
            // The text itself, the checkmark, the two gaps between them and the
            // row's padding, so a row that asks for too little fails as well.
            let text = NSHostingView(rootView: Text(figures: label, style: AppStyle.Typography.body).fixedSize())
            window.contentView = text
            let chrome = 2 * AppStyle.Spacing.xSmall + 2 * AppStyle.Spacing.xxSmallPlus + 11
            #expect(text.fittingSize.width + chrome <= measured, "\(label)")
        }
    }

    /// SwiftUI gives a zero for the parts of a button that report no size. Under
    /// a filter button it came last and replaced the real size, so the list was
    /// 110 points wide under a 183 point button.
    @Test(arguments: [
        [CGSize(width: 183, height: 29), .zero],
        [.zero, CGSize(width: 183, height: 29)],
        [CGSize(width: 183, height: 29), .zero, .zero],
    ])
    func theButtonSizeSurvivesAZero(reported: [CGSize]) {
        var size = AppDropdownSizeKey.defaultValue
        for next in reported {
            AppDropdownSizeKey.reduce(value: &size) { next }
        }
        #expect(size == CGSize(width: 183, height: 29))
    }
}

import SwiftUI

// The year recap's way in, from 1 December to the end of January: its pattern,
// faint, behind the top of the sidebar, and the file as a card above the
// navigation. Both take the sidebar's own colours, so they sit the same way in
// light and dark. It is in sight from every page, and it never opens by itself.

/// The recap's pattern across the top of the sidebar, fading into it, so the
/// brand mark and the first rows stay readable.
struct YearRecapSidebarWash: View {
    let recap: YearRecap

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let veil = AppStyle.Recap.sidebarWashVeil(dark: isDark)
        let pattern = YearRecapPatternView(
            recap: recap,
            pattern: YearRecapPattern(
                seed: recap.patternSeed,
                firstRowHeight: AppStyle.Recap.sidebarFirstRow,
                shiftScale: AppStyle.Recap.sidebarShiftScale
            )
        )
        // Sharp at the top, blurred lower down: a sharp copy that gives way to
        // a blurred one. The two swap over the same stretch, so no hard edge
        // of the sharp copy shows through the blur.
        let sharpUntil = AppStyle.Recap.sidebarWashSharpUntil
        let blurredFrom = AppStyle.Recap.sidebarWashBlurredFrom
        ZStack {
            pattern
                .mask(LinearGradient(
                    stops: [
                        .init(color: .black, location: sharpUntil),
                        .init(color: .clear, location: blurredFrom),
                    ],
                    startPoint: .top, endPoint: .bottom
                ))
            pattern
                .blur(radius: AppStyle.Recap.sidebarWashBlur)
                .mask(LinearGradient(
                    stops: [
                        .init(color: .clear, location: sharpUntil),
                        .init(color: .black, location: blurredFrom),
                    ],
                    startPoint: .top, endPoint: .bottom
                ))
        }
            .opacity(AppStyle.Recap.sidebarWashOpacity(dark: isDark))
            .frame(height: AppStyle.Recap.sidebarWashHeight)
            .overlay(
                LinearGradient(
                    stops: [
                        .init(color: AppColors.surfaceCard.opacity(veil.top), location: 0),
                        .init(color: AppColors.surfaceCard.opacity(veil.middle), location: 0.55),
                        .init(color: AppColors.surfaceCard, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            )
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// What the card is made of. On macOS 26 and later it is Liquid Glass, so the
/// pattern behind it shows through and bends at its edges. Earlier systems get a
/// panel in the sidebar's own colour with a hairline edge.
private struct SidebarCardSurface: ViewModifier {
    let shape: RoundedRectangle

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(AppColors.surfaceCard.opacity(AppStyle.Recap.sidebarCardOpacity), in: shape)
                .overlay(shape.strokeBorder(AppColors.borderStrong, lineWidth: 0.5))
        }
    }
}

/// The file itself: a glass panel over the pattern.
struct YearRecapSidebarCard: View {
    let recap: YearRecap
    let action: () -> Void
    /// Takes the file out of the sidebar. It stays in Cleaning history.
    let onDismiss: () -> Void

    var body: some View {
        openButton
            // Hiding it is a right-click away, so the card stays one clean target.
            .contextMenu {
                Button("Hide from Sidebar", action: onDismiss)
            }
            .accessibilityAction(named: Text("Hide from Sidebar"), onDismiss)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: AppStyle.Recap.sidebarCardRadius, style: .continuous)
    }

    private var openButton: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: AppStyle.Spacing.xSmall) {
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                    Text(verbatim: YearRecapCopy.title(year: recap.year))
                        .font(AppStyle.Recap.sidebarTitle)
                        .foregroundStyle(AppColors.textPrimary)
                        .lineLimit(1)
                    Text(YearRecapCopy.tagline)
                        .font(AppStyle.Typography.metadataEmphasis)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.right")
                    .font(.system(size: AppStyle.Typography.metadata.size, weight: .semibold))
                    .foregroundStyle(AppColors.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, AppStyle.Spacing.small)
            .padding(.vertical, AppStyle.Spacing.xSmall)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(SidebarCardSurface(shape: shape))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Open \(YearRecapCopy.title(year: recap.year)), your year of cleaning"))
    }
}

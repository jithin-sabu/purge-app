import AppKit
import SwiftUI

struct AppBrandMark: View {
    var iconSize: CGFloat = 22

    var body: some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize, height: iconSize)
                .clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.xs, style: .continuous))

            Text("Purge")
                .font(AppStyle.Typography.sectionTitle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Purge")
    }
}

/// Sidebar column insets — brand mark and nav selection share the same leading edge.
enum SidebarLayout {
    static let width: CGFloat = 240
    static let navRowInnerPadding: CGFloat = AppStyle.Spacing.xSmall
    static let selectionCornerRadius: CGFloat = AppStyle.Radius.md
    /// Clears unified title-bar traffic lights with a little breathing room below.
    static let topContentInset: CGFloat = 42 // design-lint: allow, page geometry under the traffic lights
}

/// Shared horizontal inset for Settings-style detail pages (App Caches, Dev Tools, Settings).
enum AppDetailPageLayout {
    static let horizontalInset: CGFloat = AppStyle.Spacing.large
    /// Space below the title bar before page content begins.
    static let topContentInset: CGFloat = 20 // design-lint: allow, page geometry every page header hangs from
    static let verticalPadding: CGFloat = AppStyle.Spacing.small
    /// Remaining clear band below a `safeAreaBar` page header before content begins.
    /// `AppSectionPageHeader` already pads `Spacing.small` under the title, so this tops
    /// that up to `topContentInset` — the gap under the title then matches the one above
    /// it and the band reads centered on the title. On macOS 26 it lives inside the bar
    /// (see `detailPageScrollEdge`) so the scroll edge effect spans it; older systems pad
    /// it onto the scroll content instead.
    static let clearanceBelowHeader: CGFloat = topContentInset - AppStyle.Spacing.small
    /// Clear band under the Select All row so the first card sits a small gap below it.
    static let scanTabSelectAllBottomPadding: CGFloat = AppStyle.Spacing.small
    /// Approximate height of `AppSectionPageHeader` (top inset + title + bottom padding).
    static let pageTitleChromeHeight: CGFloat = topContentInset + 24 + AppStyle.Spacing.small
    /// Extra line when a subtitle is shown (spacing + subheadline).
    static let pageSubtitleChromeHeight: CGFloat = 4 + 16

    static func pageHeaderChromeHeight(includesSubtitle: Bool) -> CGFloat {
        pageTitleChromeHeight + (includesSubtitle ? pageSubtitleChromeHeight : 0)
    }
}

@available(macOS 26.0, *)
extension View {
    /// A page-header sized bar reserves the band the title occupies (the visible animated
    /// title is owned by the persistent parent overlay, so this copy is invisible) and
    /// carries the clearance below it. Its translucent surface is tied to scroll position:
    /// absent at the top so the band is flush with the page background, fading in as
    /// content starts passing underneath. The system scroll edge effect doesn't render on
    /// these pages (the detail column pulls its content up under the hidden title bar), so
    /// the material is driven here instead.
    func detailPageScrollEdge(title: String, includesSubtitle: Bool = false) -> some View {
        modifier(DetailPageScrollEdgeModifier(title: title, includesSubtitle: includesSubtitle))
    }
}

@available(macOS 26.0, *)
private struct DetailPageScrollEdgeModifier: ViewModifier {
    let title: String
    /// Reserves the subtitle line too, for pages whose visible header shows one.
    var includesSubtitle = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0 at rest, 1 once content has scrolled far enough to need a surface behind the title.
    @State private var surfaceProgress: CGFloat = 0

    /// Short ramp: the surface should be there as soon as anything slides under the title.
    private static let rampDistance: CGFloat = 12
    /// Even fully ramped the glass stays partial — enough to separate the title from the
    /// rows behind it without settling into a panel.
    private static let maxSurfaceOpacity: CGFloat = 0.55

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                let target = min(1, max(0, offset / Self.rampDistance))
                guard abs(target - surfaceProgress) > 0.01 else { return }
                if reduceMotion {
                    surfaceProgress = target
                } else {
                    withAnimation(.easeOut(duration: 0.18)) { surfaceProgress = target }
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                AppSectionPageHeader(title: title, subtitle: includesSubtitle ? " " : nil)
                    .padding(.bottom, AppDetailPageLayout.clearanceBelowHeader)
                    // Hidden, not just see-through: `accessibilityHidden` doesn't
                    // reach a `safeAreaBar`, so VoiceOver read the page title twice.
                    .hidden()
                    .allowsHitTesting(false)
                    .frame(maxWidth: .infinity)
                    .background {
                        // Ultra thin, not regular: the band should read as blurred glass with
                        // the rows still legible through it, not as an opaque panel.
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .opacity(surfaceProgress * Self.maxSurfaceOpacity)
                    }
            }
            .scrollEdgeEffectHidden(true, for: .top)
    }
}

extension View {
    /// Keeps tab body content below a page header drawn in a parent `ZStack`.
    func underDetailPageHeader(includesSubtitle: Bool = false) -> some View {
        padding(.top, AppDetailPageLayout.pageHeaderChromeHeight(includesSubtitle: includesSubtitle))
    }
}

/// Page header matching Settings section typography (`.headline` + subtitle).
struct AppSectionPageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    /// Sits after the subtitle on the same line, such as the App Uninstaller's
    /// "from 3 folders" (#99).
    var subtitleAccessory: AnyView?
    /// Text after the accessory, styled like the subtitle, so the accessory can
    /// sit mid-line: "31 apps" [from 3 folders] "· 53.4 GB".
    var subtitleTail: String?
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        title: String,
        subtitle: String? = nil,
        subtitleAccessory: AnyView? = nil,
        subtitleTail: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleAccessory = subtitleAccessory
        self.subtitleTail = subtitleTail
        self.trailing = trailing
    }

    private func subtitleText(_ text: String) -> some View {
        Text(text)
            .font(AppStyle.Typography.metadata.numbers)
            .foregroundStyle(AppColors.textSecondary)
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: text)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        HStack(alignment: .top, spacing: AppStyle.Spacing.medium) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                AnimatedPageTitle(title)

                if let subtitle, !subtitle.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.xxSmall) {
                        subtitleText(subtitle)
                        if let subtitleAccessory {
                            subtitleAccessory
                        }
                        if let subtitleTail, !subtitleTail.isEmpty {
                            subtitleText(subtitleTail)
                        }
                    }
                }
            }
            // The title takes its width first, so long button labels turn to icons
            // instead of wrapping the subtitle a few letters a line (#342).
            .layoutPriority(1)

            Spacer(minLength: AppStyle.Spacing.medium)

            trailing()
        }
        .padding(.horizontal, AppDetailPageLayout.horizontalInset)
        .padding(.top, AppDetailPageLayout.topContentInset)
        .padding(.bottom, AppStyle.Spacing.small)
    }
}

extension View {
    /// Shared inset for the Select All row on scan tabs.
    func scanTabSelectAllRowLayout() -> some View {
        padding(.horizontal, AppDetailPageLayout.horizontalInset)
            .padding(.top, AppStyle.Spacing.xSmall)
            .padding(.bottom, AppDetailPageLayout.scanTabSelectAllBottomPadding)
    }
}

private struct AnimatedPageTitle: View {
    let title: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedTitle: String
    @State private var previousTitle: String?
    @State private var previousTitleVisible = false
    @State private var titleVisible = true
    @State private var animationToken = 0

    init(_ title: String) {
        self.title = title
        _displayedTitle = State(initialValue: title)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if let previousTitle {
                Text(LocalizedStringKey(previousTitle))
                    .font(AppStyle.Typography.pageTitle)
                    .opacity(previousTitleVisible ? 1 : 0)
                    .offset(y: previousTitleVisible ? 0 : -5)
                    .blur(radius: previousTitleVisible ? 0 : 1.5)
            }

            Text(LocalizedStringKey(displayedTitle))
                .font(AppStyle.Typography.pageTitle)
                .opacity(titleVisible || reduceMotion ? 1 : 0)
                .offset(y: titleVisible || reduceMotion ? 0 : 6)
                .blur(radius: titleVisible || reduceMotion ? 0 : 0.8)
                .animation(titleAnimation, value: titleVisible)
                .id(animationToken)
        }
        .fixedSize(horizontal: true, vertical: false)
        // One heading, translated like the text on screen. A plain String label
        // is read as is.
        .accessibilityRepresentation {
            Text(LocalizedStringKey(title))
                .accessibilityAddTraits(.isHeader)
        }
        .onChange(of: title) { newTitle in
            animateTitleChange(to: newTitle)
        }
    }

    private func animateTitleChange(to newTitle: String) {
        guard newTitle != displayedTitle else { return }

        if reduceMotion {
            displayedTitle = newTitle
            previousTitle = nil
            titleVisible = true
            return
        }

        previousTitle = displayedTitle
        previousTitleVisible = true

        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            displayedTitle = newTitle
            animationToken += 1
            titleVisible = false
        }
        let currentToken = animationToken

        withAnimation(.easeOut(duration: 0.16)) {
            previousTitleVisible = false
        }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.78, blendDuration: 0.04)) {
            titleVisible = true
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            guard animationToken == currentToken else { return }
            previousTitle = nil
        }
    }

    private var titleAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return .spring(response: 0.28, dampingFraction: 0.8, blendDuration: 0.04)
    }
}

enum ScanQueueLabels {
    /// A scan button whose scan is waiting behind another one.
    static let queued = String(localized: "Up next...")
}

struct CleaningButtonLabel: View {
    let title: String
    let systemImage: String?
    var isCleaning: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            if isCleaning {
                if reduceMotion {
                    Image(systemName: "clock")
                        .font(.system(size: 12, weight: .semibold))
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.62)
                        .frame(width: 13, height: 13)
                }
            } else if let systemImage {
                Image(systemName: systemImage)
            }

            Text(LocalizedStringKey(title))
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: title)
        }
        .labelStyle(.titleAndIcon)
    }
}

struct AnimatedDeleteActionLabel: View {
    let inactiveTitle: String
    let activeTitle: String
    let selectedCount: Int
    /// When nil, the active label shows no byte suffix (e.g. Uninstall, where the
    /// review sheet owns the exact total).
    var selectedBytes: Int64? = nil
    var systemImage = "trash.fill"

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measuredTextWidth: CGFloat?

    private var hasSelection: Bool {
        selectedCount > 0
    }

    private var widthAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.92, blendDuration: 0.12)
    }

    private var textAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.5)
    }

    private var titleAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.25)
    }

    private var accessibilityTitle: String {
        guard hasSelection else { return inactiveTitle }
        if let selectedBytes {
            return String(localized: "\(activeTitle), \(formatBytes(selectedBytes)) selected")
        }
        return String(localized: "\(activeTitle), \(selectedCount) selected")
    }

    var body: some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)

            ZStack(alignment: .leading) {
                textContent
                    .fixedSize(horizontal: true, vertical: false)

                textContent
                    .fixedSize(horizontal: true, vertical: false)
                    .hidden()
                    .background(AnimatedDeleteActionWidthReader())
                    .accessibilityHidden(true)
            }
            .frame(width: measuredTextWidth, alignment: .leading)
            .clipped()
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .onPreferenceChange(AnimatedDeleteActionWidthKey.self) { width in
            guard width > 0 else { return }
            if reduceMotion {
                measuredTextWidth = width
            } else {
                withAnimation(widthAnimation) {
                    measuredTextWidth = width
                }
            }
        }
    }

    private var textContent: some View {
        HStack(spacing: 0) {
            Text(LocalizedStringKey(hasSelection ? activeTitle : inactiveTitle))
                .contentTransition(reduceMotion ? .identity : .opacity)

            if hasSelection, selectedBytes != nil {
                selectionSuffix
                    .transition(suffixTransition)
            }
        }
        .animation(widthAnimation, value: hasSelection)
        .animation(textAnimation, value: selectedBytes)
        // A new title (Uninstall to Remove in the uninstaller) crossfades
        // while the width reader eases the label to its new size.
        .animation(titleAnimation, value: inactiveTitle)
    }

    @ViewBuilder
    private var selectionSuffix: some View {
        if let selectedBytes {
            HStack(spacing: 0) {
                Text(" (")
                Text(formatBytes(selectedBytes))
                    .font(AppStyle.Typography.headline.numbers)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                Text(")")
            }
        }
    }

    /// The suffix enters by being revealed as the label grows (an opacity fade
    /// reads cleanly there). On exit the label shrinks, which would otherwise
    /// drag the fading suffix leftward over the title — so removal moves it out
    /// toward the trailing edge instead, mirroring the way it came in.
    private var suffixTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .opacity,
            removal: .move(edge: .trailing).combined(with: .opacity)
        )
    }
}

private struct AnimatedDeleteActionWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct AnimatedDeleteActionWidthReader: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: AnimatedDeleteActionWidthKey.self, value: proxy.size.width)
        }
    }
}

struct AppBadge: View {
    enum Tone {
        case neutral
        case accent
        case safe
        case warning
        case danger
    }

    let text: String
    var tone: Tone = .neutral

    var body: some View {
        Text(LocalizedStringKey(text))
            .font(AppStyle.Typography.metadataEmphasis)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, AppStyle.Spacing.xxSmallPlus)
            .padding(.vertical, AppStyle.Spacing.xxxSmall)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: AppStyle.Radius.sm, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AppStyle.Radius.sm, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.5)
            }
    }

    private var foregroundColor: Color {
        switch tone {
        case .accent: return AppColors.textSecondary
        case .neutral: return AppColors.statusUnsureText
        case .safe: return AppColors.statusSafeText
        case .warning: return AppColors.statusCheckText
        case .danger: return AppColors.statusDangerText
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .accent: return AppColors.fillSecondary
        case .neutral: return AppColors.statusUnsureFill
        case .safe: return AppColors.statusSafeFill
        case .warning: return AppColors.statusCheckFill
        case .danger: return AppColors.statusDangerFill
        }
    }

    private var borderColor: Color {
        switch tone {
        case .accent: return AppColors.borderSubtle
        case .neutral: return AppColors.statusUnsureText.opacity(0.22)
        case .safe: return AppColors.statusSafeText.opacity(0.22)
        case .warning: return AppColors.statusCheckText.opacity(0.22)
        case .danger: return AppColors.statusDangerText.opacity(0.22)
        }
    }
}

extension AppBadge {
    /// A safety level's badge. Scan rows, project rows and the delete sheet all
    /// draw it, so a level reads the same wherever it shows (#185).
    init(level: SafetyLevel) {
        self.init(text: level.displayName, tone: Tone(level))
    }
}

extension AppBadge.Tone {
    init(_ level: SafetyLevel) {
        switch level {
        case .safe: self = .safe
        case .medium: self = .warning
        case .unknown: self = .neutral
        }
    }
}

/// Drives the outline→filled swap on the selected sidebar icon. The selected row
/// owns the only animated state change; deselection is applied in a nil transaction
/// so the previous row does not play the same replacement effect in reverse.
private struct AppNavIcon: View {
    let systemImage: String
    let isSelected: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fillProgress: Double?

    var body: some View {
        ZStack {
            Image(systemName: systemImage)
                .opacity(1 - currentFillProgress)

            Image(systemName: filledSystemImage)
                .opacity(currentFillProgress)
                .scaleEffect(0.86 + (0.14 * currentFillProgress))
        }
        .font(AppStyle.Typography.rowTitle)
        .frame(width: 16)
        .foregroundStyle(isSelected ? AppColors.textPrimary : AppColors.textSecondary)
            .onAppear {
                fillProgress = isSelected ? 1 : 0
            }
            .onChange(of: isSelected) { selected in
                updateFillProgress(isSelected: selected)
            }
            .onChange(of: systemImage) { _ in
                setFillProgressWithoutAnimation(isSelected ? 1 : 0)
            }
    }

    private var currentFillProgress: Double {
        fillProgress ?? (isSelected ? 1 : 0)
    }

    private var filledSystemImage: String {
        "\(systemImage).fill"
    }

    private func updateFillProgress(isSelected selected: Bool) {
        guard !reduceMotion else {
            setFillProgressWithoutAnimation(selected ? 1 : 0)
            return
        }

        if selected {
            setFillProgressWithoutAnimation(0)
            withAnimation(.snappy(duration: 0.2)) {
                fillProgress = 1
            }
        } else {
            setFillProgressWithoutAnimation(0)
        }
    }

    private func setFillProgressWithoutAnimation(_ progress: Double) {
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            fillProgress = progress
        }
    }
}

struct AppNavRow: View {
    /// Trailing detail: a category's size, or a spinner while its scan runs.
    enum Accessory: Equatable {
        case none
        case value(String, isDimmed: Bool)
        case progress
    }

    let title: String
    let systemImage: String
    let isSelected: Bool
    var accessory: Accessory = .none
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppStyle.Spacing.xSmall) {
                AppNavIcon(systemImage: systemImage, isSelected: isSelected)
                Text(LocalizedStringKey(title))
                    .font(AppStyle.Typography.body.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: AppStyle.Spacing.xSmall)
                accessoryView
            }
            .foregroundStyle(isSelected ? AppColors.textPrimary : AppColors.textSecondary)
            .padding(.horizontal, SidebarLayout.navRowInnerPadding)
            .padding(.vertical, AppStyle.Spacing.xxSmallPlus)
            .background(navBackground, in: RoundedRectangle(cornerRadius: SidebarLayout.selectionCornerRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var accessoryView: some View {
        switch accessory {
        case .none:
            EmptyView()
        case .value(let text, let isDimmed):
            Text(LocalizedStringKey(text))
                .font(AppStyle.Typography.metadataEmphasis.numbers)
                .monospacedDigit()
                .foregroundStyle(isDimmed ? AppColors.textTertiary.opacity(0.5) : AppColors.textTertiary)
                .lineLimit(1)
        case .progress:
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.5)
                .frame(width: 12, height: 12)
                .accessibilityLabel("Scanning")
        }
    }

    private var navBackground: Color {
        if isSelected {
            return AppColors.fillSecondary
        }
        if isHovering {
            return AppColors.surfaceRaised
        }
        return .clear
    }
}

struct AppSortMenu: View {
    @Binding var selection: SortOption

    var body: some View {
        AppDropdown(
            options: SortOption.allCases,
            selection: selection,
            optionLabel: { $0.displayName },
            onSelect: { selection = $0 }
        ) {
            Label(selection.shortDisplayName, systemImage: "arrow.up.arrow.down")
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.purge(.secondary))
        .fixedSize()
        .accessibilityLabel("Sort by \(selection.displayName)")
    }
}

enum AppWindowLayout {
    static let width: CGFloat = 980
    static let minHeight: CGFloat = 600
    static let defaultHeight: CGFloat = 700
}

private enum FixedWindowWidthStorage {
    static var delegateKey: UInt8 = 0
}

/// Blocks window close and app quit while a cleaning run is mid-flight.
/// `isCleaningActive` is wired to `PurgeStore` once at launch.
@MainActor
enum CleaningQuitGuard {
    static var isCleaningActive: () -> Bool = { false }

    /// Returns `true` when the user chooses to interrupt the clean anyway.
    static func confirmInterruption() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Purge is still cleaning")
        alert.informativeText = String(localized: "Purge is still cleaning. Quitting now may leave some items partially removed.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Quit Anyway"))
        alert.addButton(withTitle: String(localized: "Keep Cleaning"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// The gate for `applicationShouldTerminate`.
    static func shouldAllowTermination() -> Bool {
        guard isCleaningActive() else { return true }
        return confirmInterruption()
    }

    enum WindowCloseDecision: Equatable {
        case close
        /// Keep the window and quit instead, so the quit confirmation asks once.
        case quitThroughTerminate
    }

    /// What closing the window does while a clean may be running. A close that
    /// does not quit Purge leaves the clean running, so it asks nothing. One that
    /// would quit goes through `NSApp.terminate`, which asks once. The window used
    /// to ask too, so on-demand mode asked twice, and the menu bar mode offered
    /// Quit Anyway when nothing quit (#183).
    static func windowCloseDecision(isCleaning: Bool, closeQuitsApp: Bool) -> WindowCloseDecision {
        isCleaning && closeQuitsApp ? .quitThroughTerminate : .close
    }
}

/// Clamps live resize attempts; SwiftUI often overrides `minSize` / `maxSize` alone.
final class FixedWindowWidthDelegate: NSObject, NSWindowDelegate {
    let fixedWidth: CGFloat
    let minHeight: CGFloat
    /// The delegate this one took the window from, normally SwiftUI's own.
    weak var chainedDelegate: NSWindowDelegate?

    init(fixedWidth: CGFloat, minHeight: CGFloat, chainedDelegate: NSWindowDelegate?) {
        self.fixedWidth = fixedWidth
        self.minHeight = minHeight
        self.chainedDelegate = chainedDelegate
    }

    // SwiftUI's delegate answers far more than the two calls below: key and main
    // changes, full screen, occlusion, the undo manager. Taking the window's
    // delegate dropped all of them (#183). Every call this class does not
    // answer itself goes on to the delegate it took over from.
    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || chainedDelegate?.responds(to: aSelector) == true
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let chainedDelegate, chainedDelegate.responds(to: aSelector) {
            return chainedDelegate
        }
        return super.forwardingTarget(for: aSelector)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let clamped = NSSize(
            width: fixedWidth,
            height: max(frameSize.height, minHeight)
        )
        if let chainedDelegate,
           chainedDelegate.responds(to: #selector(NSWindowDelegate.windowWillResize(_:to:))) {
            return chainedDelegate.windowWillResize!(sender, to: clamped)
        }
        return clamped
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let quitsInstead = MainActor.assumeIsolated { () -> Bool in
            let decision = CleaningQuitGuard.windowCloseDecision(
                isCleaning: CleaningQuitGuard.isCleaningActive(),
                closeQuitsApp: WindowCloseQuitter.closeWouldQuit(sender)
            )
            guard decision == .quitThroughTerminate else { return false }
            // Keep Cleaning leaves the window where it was; Quit Anyway quits.
            onNextRunloopTurn { NSApp.terminate(nil) }
            return true
        }
        guard !quitsInstead else { return false }
        if let chainedDelegate,
           chainedDelegate.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))) {
            return chainedDelegate.windowShouldClose!(sender)
        }
        return true
    }
}

private struct FixedWindowWidthConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> ConfiguratorHostingView {
        ConfiguratorHostingView()
    }

    func updateNSView(_ nsView: ConfiguratorHostingView, context: Context) {
        nsView.applyWindowSizePolicy()
    }

    final class ConfiguratorHostingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowSizePolicy()
        }

        func applyWindowSizePolicy() {
            guard let window else { return }
            let width = AppWindowLayout.width
            let minHeight = AppWindowLayout.minHeight

            window.minSize = NSSize(width: width, height: minHeight)
            window.maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)

            if let existing = objc_getAssociatedObject(
                window,
                &FixedWindowWidthStorage.delegateKey
            ) as? FixedWindowWidthDelegate {
                if window.delegate !== existing {
                    // SwiftUI set a delegate of its own again. Pass calls on to
                    // that one now, and assign afresh so AppKit asks
                    // `responds(to:)` again for the new chain.
                    existing.chainedDelegate = window.delegate
                    window.delegate = existing
                }
            } else {
                let delegate = FixedWindowWidthDelegate(
                    fixedWidth: width,
                    minHeight: minHeight,
                    chainedDelegate: window.delegate
                )
                objc_setAssociatedObject(
                    window,
                    &FixedWindowWidthStorage.delegateKey,
                    delegate,
                    .OBJC_ASSOCIATION_RETAIN_NONATOMIC
                )
                window.delegate = delegate
            }

            clampFrameIfNeeded(window, width: width, minHeight: minHeight)
        }

        private func clampFrameIfNeeded(_ window: NSWindow, width: CGFloat, minHeight: CGFloat) {
            var frame = window.frame
            let targetHeight = max(frame.height, minHeight)
            guard abs(frame.width - width) > 0.5 || abs(frame.height - targetHeight) > 0.5 else { return }

            let widthDelta = width - frame.width
            frame.size.width = width
            frame.origin.x -= widthDelta
            if abs(frame.height - targetHeight) > 0.5 {
                frame.origin.y += frame.height - targetHeight
                frame.size.height = targetHeight
            }
            window.setFrame(frame, display: false)
        }
    }
}

/// Fills the detail column and pulls its content up under the hidden title bar
/// so the page header sits flush with the top of the window.
private struct DetailColumnCompactTopModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea(.container, edges: .top)
    }
}

/// Pulls the sidebar header + nav up under the hidden title bar so the brand mark
/// clears the traffic lights without the system reserving a separate strip.
/// Only fills height — the sidebar's width is fixed by an earlier `.frame(width:)`,
/// so expanding width here would let it claim extra space in the parent `HStack`.
private struct SidebarCompactTopModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea(.container, edges: .top)
    }
}

extension View {
    func fixedAppWindowWidth() -> some View {
        background(FixedWindowWidthConfigurator())
    }

    func detailColumnCompactTop() -> some View {
        modifier(DetailColumnCompactTopModifier())
    }

    func sidebarCompactTop() -> some View {
        modifier(SidebarCompactTopModifier())
    }
}

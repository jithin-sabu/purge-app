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

/// Single home for both deletion phases: presented in `.cleaning` when the user
/// confirms deletion, it flips to `.complete` in place when the engine finishes.
/// Sessions created already-`.complete` (safe cleanup, onboarding) render the
/// completion layout immediately, exactly as before.
struct SafeCleanupCelebrationOverlay: View {
    @ObservedObject var session: DeletionSession
    /// Onboarding says "Continue" when another step follows.
    var doneTitle = "Done"
    /// Onboarding passes `false`: that screen is still part of setup.
    var allowsSupportNudge = true
    let onDone: () -> Void

    @EnvironmentObject private var store: PurgeStore
    @ObservedObject private var helperPrefs = PrivilegedHelperPreferenceStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var checkmarkProgress: CGFloat = 0
    @State private var checkmarkScale: CGFloat
    @State private var checkmarkVisible: Bool
    @State private var subtitleShowsComplete: Bool
    @State private var completionLinesVisible: Bool
    @State private var footerVisible: Bool
    @State private var progressGroupVisible: Bool
    @State private var confettiArmed: Bool
    @State private var displayedBytes: Int64
    @State private var displayedFraction: Double
    @State private var showsTimeTagline: Bool
    @State private var appearedAt = Date()
    @State private var didBeginCompletion = false
    @State private var sequenceTask: Task<Void, Never>?
    /// This card's place in the Full Disk Access wait, ended when it closes.
    @State private var fullDiskAccessRequest: FullDiskAccessGuide.Request?
    @State private var retryingFailureIDs: Set<UUID> = []
    /// Rows whose last Retry came back with nothing to show for it. The row says
    /// so, rather than looking exactly as it did before the tap (#162).
    @State private var retryFailedIDs: Set<UUID> = []
    /// `false` while the cleaning header is up. A run that removed nothing swaps
    /// it for the outcome header once the dwell has passed (#162); a run that
    /// removed something keeps the header it has, and this never matters.
    @State private var completionHeaderShown: Bool
    /// `true` once a list sits under the header. The header moves up to make room
    /// and stays there, so a retry that empties a row never shifts it (#162).
    @State private var headerAnchoredToTop: Bool
    @State private var boltFlashToken = 0
    /// Set once per screen when the lifetime total reached a new milestone.
    @State private var supportMilestoneBytes: Int64?
    /// The quiet line under Done, for big cleans between milestones.
    @State private var supportFooterLine: SupportNudge.Line?
    @State private var supportLinkOpened = false

    private static let confettiThresholdBytes = SupportNudge.significantCleanBytes
    private static let minimumCleaningDwell: TimeInterval = 1.2

    private let celebrationAccent = AppColors.textPrimary
    /// Follows the app's appearance, like the window behind it.
    private let sheetBackground = AppColors.surfaceBase

    /// `retryFailedIDs` seeds the "tried again" note; only the test host passes
    /// it, to render that state without a retry.
    init(
        session: DeletionSession,
        doneTitle: String = "Done",
        allowsSupportNudge: Bool = true,
        retryFailedIDs: Set<UUID> = [],
        onDone: @escaping () -> Void
    ) {
        self.session = session
        self.doneTitle = doneTitle
        self.allowsSupportNudge = allowsSupportNudge
        self.onDone = onDone
        _retryFailedIDs = State(initialValue: retryFailedIDs)
        // Sessions created already-complete mount straight into the final layout;
        // live runs mount in the cleaning phase even if the engine has since finished
        // (the completion sequence then runs from onAppear, honoring the dwell).
        let mountsComplete = session.phase == .complete && !session.isLiveRun
        _checkmarkScale = State(initialValue: mountsComplete ? 1 : 0.85)
        _checkmarkVisible = State(initialValue: mountsComplete)
        _subtitleShowsComplete = State(initialValue: mountsComplete)
        _completionLinesVisible = State(initialValue: mountsComplete)
        _footerVisible = State(initialValue: mountsComplete)
        _progressGroupVisible = State(initialValue: !mountsComplete)
        _confettiArmed = State(initialValue: mountsComplete)
        _displayedBytes = State(initialValue: mountsComplete ? session.finalBytesMovedToTrash : 0)
        _displayedFraction = State(initialValue: mountsComplete ? 1 : 0)
        // A run that removed nothing has no figure, so no timing line either.
        let showsFigure = mountsComplete && session.outcome.showsFigure
        _showsTimeTagline = State(initialValue: showsFigure)
        _boltFlashToken = State(initialValue: showsFigure && session.elapsedSeconds < 3 ? 1 : 0)
        _completionHeaderShown = State(initialValue: mountsComplete)
        _headerAnchoredToTop = State(initialValue: mountsComplete && Self.wantsHeaderAtTop(session))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            AppColors.scrim
                .ignoresSafeArea()

            if showsConfetti {
                CleanupCompletionConfettiBurst(color: celebrationAccent)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }

            VStack(spacing: AppStyle.Spacing.large) {
                if !headerAnchoredToTop {
                    Spacer(minLength: 0)
                }

                header

                if headerAnchoredToTop, session.phase == .complete {
                    resultsBlock
                }

                Spacer(minLength: 0)

                VStack(spacing: AppStyle.Spacing.small) {
                    // The header kept its figure and nothing else is listed: the
                    // panel sits here, beneath the number, as it always has. Not
                    // before the outcome is settled: laid out hidden during the
                    // dwell, it would push the cleaning header up.
                    if session.phase == .complete, completionHeaderShown, !headerAnchoredToTop,
                       headerKind == .figure, !administratorFailures.isEmpty {
                        administratorPanel
                    }

                    if session.phase == .complete, let supportMilestoneBytes {
                        SupportNudgeCard(
                            milestoneBytes: supportMilestoneBytes,
                            linkOpened: supportLinkOpened,
                            onOpenLink: openSupportLink
                        )
                        .padding(.bottom, AppStyle.Spacing.xSmall)
                        .transition(.opacity)
                    }

                    // After startup items moved or were paused (#462), the same
                    // line asks for a restart too: empty the Trash, then
                    // restart, one line rather than two stacked.
                    if reservesTrashDisclaimerSpace {
                        HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                            Image(systemName: "trash")
                            Text(trashDisclaimer)
                        }
                        .font(AppStyle.Typography.body.weight(.medium))
                        .foregroundStyle(AppColors.textTertiary)
                        .multilineTextAlignment(.center)
                    }

                    // The helper moved a protected app but could not hand every file
                    // back, so say so plainly rather than implying a spotless Trash.
                    if session.phase == .complete, session.trashOwnershipWarning {
                        HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                            Image(systemName: "key")
                            Text("Emptying the Trash may ask for your password.")
                        }
                        .font(AppStyle.Typography.body.weight(.medium))
                        .foregroundStyle(AppColors.textTertiary)
                        .multilineTextAlignment(.center)
                    }

                    // With no Trash line, the restart gets a line of its own.
                    if session.phase == .complete, !reservesTrashDisclaimerSpace, let restart = session.startupRestart {
                        HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                            Image(systemName: "power")
                            Text(restart.line)
                        }
                        .font(AppStyle.Typography.body.weight(.medium))
                        .foregroundStyle(AppColors.textTertiary)
                        .multilineTextAlignment(.center)
                    }

                    // Homebrew refused a cask app and Purge trashed it instead
                    // (#254), in Homebrew's own last words, or macOS kept a
                    // runtime's download (#165).
                    if session.phase == .complete {
                        ForEach(session.notes, id: \.self) { note in
                            Text(note)
                                .font(AppStyle.Typography.metadata)
                                .foregroundStyle(AppColors.textTertiary)
                                .multilineTextAlignment(.center)
                                .lineLimit(6)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: 420)
                        }
                    }

                    footerButtons

                    if session.phase == .complete, let supportFooterLine {
                        SupportFooterLink(
                            line: supportFooterLine,
                            linkOpened: supportLinkOpened,
                            onOpenLink: openSupportLink
                        )
                            .padding(.top, AppStyle.Spacing.xxSmall)
                            .transition(.opacity)
                    }
                }
                .opacity(footerVisible ? 1 : 0)
            }
            .padding(.horizontal, 52) // design-lint: allow, sheet margins
            .padding(.vertical, 44) // design-lint: allow, sheet margins
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(sheetBackground)
            .accessibilityElement(children: .contain)
        }
        .onAppear {
            handleAppear()
            helperPrefs.refresh()
        }
        // Keep a foreground refresh as a fallback if approval took longer than the
        // short background monitor or the app was reopened later.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            helperPrefs.refresh()
        }
        // Approval happens outside Purge. The preference store watches for macOS to
        // enable the helper; when it does, finish the uninstall the user already
        // confirmed instead of making them press a second removal button.
        .onChange(of: helperPrefs.isEnabled) { isEnabled in
            guard isEnabled else { return }
            retryAdministratorFailures()
        }
        .onChange(of: session.phase) { phase in
            guard phase == .complete else { return }
            beginCompletionSequence()
        }
        .onChange(of: session.bytesMovedToTrash) { newValue in
            mirrorLiveProgress(bytesMovedToTrash: newValue)
        }
        // A retry can turn a failed run into a partial one, or empty the list.
        // The header follows: it shows the figure once there is one, and settles
        // back to the centre once nothing is listed under it.
        .onChange(of: session.failedItems) { _ in
            guard session.phase == .complete, footerVisible else { return }
            reconcileHeaderWithOutcome()
        }
        .onDisappear {
            sequenceTask?.cancel()
            // The card is gone, so its retry must never run. Only its own
            // request ends: another screen's wait goes on.
            if let fullDiskAccessRequest { FullDiskAccessGuide.shared.cancel(fullDiskAccessRequest) }
        }
    }

    /// What stands at the top of the sheet. The figure header serves the cleaning
    /// phase and every run that removed something; a run that removed nothing gets
    /// the outcome it earned instead (#162).
    private enum HeaderKind: Equatable {
        /// Checkmark, figure, wording and timing. Also the cleaning-phase header.
        case figure
        /// Only locked apps stand between the run and its items: the permission
        /// panel is the whole story.
        case administrator
        /// Nothing went and something failed.
        case failed
        /// Nothing went and Purge kept every item on purpose.
        case skipped
        /// Nothing went and nothing is listed: it was all already gone.
        case gone
    }

    private var headerKind: HeaderKind {
        guard session.phase == .complete, completionHeaderShown else { return .figure }
        switch session.outcome {
        case .success, .partial:
            return .figure
        case .failed:
            return administratorFailures.isEmpty ? .failed : .administrator
        case .skippedOnly:
            return .skipped
        case .nothingLeft:
            return .gone
        }
    }

    /// The one row of a failed run is the header itself, so no card repeats it.
    private var failureCardRows: [CleanFailureItem] {
        if headerKind == .failed, otherFailures.count == 1 { return [] }
        return otherFailures
    }

    /// A list under the header moves the header to the top. Static, so `init` can
    /// settle it for a session that mounts complete.
    private static func wantsHeaderAtTop(_ session: DeletionSession) -> Bool {
        guard session.phase == .complete else { return false }
        let administrator = session.failedItems.filter { $0.reason == .needsAdministrator }
        let other = session.failedItems.filter { $0.reason != .needsAdministrator }
        switch session.outcome {
        case .success, .nothingLeft:
            return false
        case .partial, .skippedOnly:
            return !other.isEmpty
        case .failed:
            return administrator.isEmpty ? other.count > 1 : !other.isEmpty
        }
    }

    private var wantsHeaderAtTop: Bool { Self.wantsHeaderAtTop(session) }

    @ViewBuilder
    private var header: some View {
        switch headerKind {
        case .figure:
            figureHeader
                .transition(.opacity)
        case .administrator:
            administratorPanel
                .frame(maxWidth: 460)
                .transition(.opacity)
        case .failed:
            outcomeHeader(
                systemImage: "exclamationmark",
                title: failedTitle,
                subtitle: failedSubtitle,
                note: failedRetryNote
            )
        case .skipped:
            outcomeHeader(
                systemImage: "hand.raised",
                title: String(localized: "Nothing was cleaned"),
                subtitle: skippedSubtitle,
                note: nil
            )
        case .gone:
            outcomeHeader(
                systemImage: "checkmark",
                title: String(localized: "Nothing left to clean"),
                subtitle: String(localized: "Everything you picked was already gone, so there was nothing to move."),
                note: nil
            )
        }
    }

    private var figureHeader: some View {
        VStack(spacing: AppStyle.Spacing.large) {
            CompletionCheckmarkBadge(progress: checkmarkProgress, color: celebrationAccent)
                .frame(width: 88, height: 88)
                .scaleEffect(checkmarkScale)
                .opacity(checkmarkVisible ? 1 : 0)
                .accessibilityHidden(true)

            VStack(spacing: AppStyle.Spacing.small) {
                Text(formatBytes(displayedBytes))
                    .font(AppStyle.Typography.display.numbers)
                    .foregroundStyle(AppColors.textPrimary)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                // "of 13.1 MB" is mostly a figure, so it takes SF Rounded as a
                // whole; the wording that replaces it stays in Onest (#504).
                Text(subtitleText)
                    .font(subtitleShowsComplete ? AppStyle.Typography.sectionTitle : AppStyle.Typography.sectionTitle.numbers)
                    .monospacedDigit()
                    .foregroundStyle(AppColors.textSecondary)
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)

                // The cleaning-phase progress group draws into the slot the
                // completion lines occupy (always laid out, opacity-toggled),
                // so neither phase ever shifts the other's elements.
                ZStack(alignment: .top) {
                    VStack(spacing: AppStyle.Spacing.small) {
                        // Some went and some did not: say how many of each, in
                        // the same breath as the figure (#162).
                        if session.phase == .complete, session.outcome == .partial {
                            Text("\(session.removedCount) of \(session.attemptedCount) items cleaned")
                                .font(AppStyle.Typography.body.weight(.medium))
                                .foregroundStyle(AppColors.textSecondary)
                                .multilineTextAlignment(.center)
                        }

                        if let comparisonItems = OnboardingSizeComparison.items(for: comparisonBytes) {
                            OnboardingSizeComparisonLine(items: comparisonItems)
                                .foregroundStyle(AppColors.textSecondary)
                        }

                        if showsTimeTagline {
                            CompletionTimeTagline(
                                elapsedSeconds: session.elapsedSeconds,
                                boltFlashToken: boltFlashToken
                            )
                            .padding(.top, AppStyle.Spacing.xSmall)
                        }
                    }
                    .opacity(completionLinesVisible ? 1 : 0)

                    progressGroup
                        .frame(height: 0, alignment: .top)
                        .opacity(progressGroupVisible ? 1 : 0)
                }
            }
            .frame(maxWidth: 560)
        }
    }

    /// The header of a run that removed nothing: the same 88pt ring as the
    /// checkmark, with what happened in its place, and under it the one line that
    /// says what to do. One failure names the item; more are counted, and listed.
    private func outcomeHeader(systemImage: String, title: String, subtitle: String, note: String?) -> some View {
        VStack(spacing: AppStyle.Spacing.large) {
            CompletionOutcomeBadge(systemImage: systemImage, color: celebrationAccent)
                .frame(width: 88, height: 88)
                .accessibilityHidden(true)

            VStack(spacing: AppStyle.Spacing.small) {
                Text(title)
                    .font(AppStyle.Typography.title)
                    .foregroundStyle(AppColors.textPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                Text(subtitle)
                    .font(AppStyle.Typography.sectionTitle.weight(.regular))
                    .foregroundStyle(AppColors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if let note {
                    Text(note)
                        .font(AppStyle.Typography.body)
                        .foregroundStyle(AppColors.statusDangerText)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: 560)
        }
        .transition(.opacity)
    }

    private var failedTitle: String {
        if otherFailures.count == 1, let only = otherFailures.first {
            return String(localized: "Couldn't remove \(only.displayName)")
        }
        return String(localized: "Nothing was cleaned")
    }

    private var failedSubtitle: String {
        if otherFailures.count == 1, let only = otherFailures.first {
            return only.reason.explanation
        }
        return String(localized: "\(otherFailures.count) items couldn't be removed")
    }

    /// Under the single failure's reason, once its Retry came back empty-handed.
    private var failedRetryNote: String? {
        guard otherFailures.count == 1, let only = otherFailures.first,
              retryFailedIDs.contains(only.id) else { return nil }
        return String(localized: "Tried again, still couldn't remove it.")
    }

    private var skippedSubtitle: String {
        if otherFailures.count == 1, let only = otherFailures.first {
            return String(localized: "Purge kept \(only.displayName) to stay on the safe side.")
        }
        return String(localized: "Purge kept \(otherFailures.count) items to stay on the safe side.")
    }

    /// What sits under a top-anchored header: the permission panel when locked
    /// apps are part of a run that also lists other rows, then the card.
    @ViewBuilder
    private var resultsBlock: some View {
        if headerKind != .administrator, !administratorFailures.isEmpty {
            administratorPanel
        }

        if !failureCardRows.isEmpty {
            CleanFailureCard(
                failures: failureCardRows,
                // The outcome header already says what the card would: only a
                // figure or the panel above it leaves the count to the card.
                showsHeader: headerKind == .figure || headerKind == .administrator,
                retryingIDs: retryingFailureIDs,
                retryFailedIDs: retryFailedIDs,
                onOpenSettings: openFullDiskAccessForFailures,
                onRetry: retryFailure,
                onRetryAll: retryAllFailures,
                onShowInFinder: showFailureInFinder
            )
            .transition(.opacity)
        }
    }

    /// The action a failed run puts on its primary button: the one row's own
    /// action, or a retry of every row that can be retried. Done steps down to
    /// secondary then; everywhere else Done is the only button.
    private enum FooterAction: Equatable {
        case retry(CleanFailureItem)
        case retryAll(Int)
        case openSettings
        case showInFinder(CleanFailureItem)
    }

    private var footerAction: FooterAction? {
        guard headerKind == .failed else { return nil }
        if otherFailures.count == 1, let only = otherFailures.first {
            if only.reason.showsRetry { return .retry(only) }
            if only.reason.showsOpenSettings { return .openSettings }
            if only.offersFinderRemoval { return .showInFinder(only) }
            return nil
        }
        let retryable = otherFailures.filter(\.reason.showsRetry).count
        return retryable > 1 ? .retryAll(retryable) : nil
    }

    private var footerActionTitle: String {
        switch footerAction {
        case .retry(let item): item.reason.retryTitle
        case .retryAll(let count): String(localized: "Retry \(count) items")
        case .openSettings: String(localized: "Open Settings")
        case .showInFinder: String(localized: "Remove in Finder instead")
        case nil: ""
        }
    }

    private func performFooterAction() {
        switch footerAction {
        case .retry(let item): retryFailure(item)
        case .retryAll: retryAllFailures()
        case .openSettings: openFullDiskAccessForFailures()
        case .showInFinder(let item): showFailureInFinder(item)
        case nil: break
        }
    }

    @ViewBuilder
    private var footerButtons: some View {
        if footerAction != nil {
            Button(action: performFooterAction) {
                if !retryingFailureIDs.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(footerActionTitle)
                }
            }
            .buttonStyle(.purge(.primary, size: .large, width: .fixed(300)))
            .keyboardShortcut(.defaultAction)
            .disabled(!footerVisible || !retryingFailureIDs.isEmpty)

            Button(LocalizedStringKey(doneTitle), action: onDone)
                .buttonStyle(.purge(.secondary, size: .large, width: .fixed(300)))
                .keyboardShortcut(.cancelAction)
                .disabled(!footerVisible)
        } else {
            Button(LocalizedStringKey(doneTitle), action: onDone)
                .buttonStyle(.purge(.primary, size: .large, width: .fixed(300)))
                .keyboardShortcut(.defaultAction)
                .disabled(!footerVisible)
        }
    }


    private var progressGroup: some View {
        VStack(spacing: AppStyle.Spacing.xSmall) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(AppColors.fillSecondaryPressed)
                    Capsule(style: .continuous)
                        .fill(celebrationAccent)
                        .frame(width: max(0, min(1, displayedFraction)) * geo.size.width)
                }
            }
            .frame(height: 4)

            Text(currentItemText)
                .font(AppStyle.Typography.body.weight(.medium))
                .foregroundStyle(AppColors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cleaning, \(formatBytes(displayedBytes)) of \(formatBytes(session.totalBytes))")
    }

    /// The completion line states what happened and what has not happened yet. The
    /// files are in the trash and still on the volume; nothing is reclaimed until the
    /// trash is emptied, so this must never read as an achievement.
    private var subtitleText: String {
        subtitleShowsComplete ? session.removalWording : String(localized: "of \(formatBytes(session.totalBytes))")
    }

    private var currentItemText: String {
        session.currentItemName.map { String(localized: "Cleaning \($0)…") } ?? String(localized: "Cleaning…")
    }

    private func retryFailure(_ item: CleanFailureItem) {
        // A leftover macOS update file never retries alone: all of them go together.
        if item.isMacOSInstallLeftover {
            retryInstallLeftovers(session.failedItems.filter { $0.isMacOSInstallLeftover && $0.reason.showsRetry })
            return
        }
        guard !retryingFailureIDs.contains(item.id) else { return }
        retryFailedIDs.remove(item.id)
        retryingFailureIDs.insert(item.id)
        Task {
            let movedBytes = await store.retryCleanFailure(item, session: session)
            retryingFailureIDs.remove(item.id)
            guard let movedBytes else {
                noteRetryChangedNothing([item])
                return
            }
            if reduceMotion {
                displayedBytes += movedBytes
            } else {
                withAnimation(.easeOut(duration: 0.3)) {
                    displayedBytes += movedBytes
                }
            }
        }
    }

    /// Opens Full Disk Access with the guide beside it. The rows that failed for
    /// lack of access retry once the guide sees it land, so only after the user
    /// clicked here (#450). The guide reads access live, so a stale
    /// `hasFullDiskAccess` never skips System Settings, and access that is
    /// already on retries the rows at the guide's first check.
    private func openFullDiskAccessForFailures() {
        // A second click replaces this card's request. The new one is in
        // before the old one goes, so the wait never stops in between.
        let previous = fullDiskAccessRequest
        fullDiskAccessRequest = FullDiskAccessGuide.shared.open { [store] in
            store.applyFullDiskAccess(true)
            retryFullDiskAccessFailures()
        }
        if let previous { FullDiskAccessGuide.shared.cancel(previous) }
    }

    private func retryFullDiskAccessFailures() {
        for item in PurgeStore.fullDiskAccessRetryTargets(in: session.failedItems) {
            retryFailure(item)
        }
    }

    /// Every row in the card that offers Retry, in one go. Each goes through
    /// `retryFailure`, which keeps the macOS update leftovers together and skips a
    /// row whose retry is already running.
    private func retryAllFailures() {
        for item in otherFailures where item.reason.showsRetry {
            retryFailure(item)
        }
    }

    /// Locked-app failures get the reassuring setup panel; everything else goes in
    /// the failure card. Split so a run that hits both still shows each correctly.
    private var administratorFailures: [CleanFailureItem] {
        session.failedItems.filter { $0.reason == .needsAdministrator }
    }

    private var otherFailures: [CleanFailureItem] {
        session.failedItems.filter { $0.reason != .needsAdministrator }
    }

    /// One button for both jobs: set the helper up the first time, or manually retry
    /// if automatic continuation did not finish. Re-read the live status first so a
    /// tap after approval removes the app instead of reopening System Settings.
    private func handleAdministratorAction() {
        helperPrefs.refresh()
        if helperPrefs.isEnabled {
            retryAdministratorFailures()
        } else {
            helperPrefs.setEnabled(true)
        }
    }

    private func retryAdministratorFailures() {
        let leftovers = administratorFailures.filter(\.isMacOSInstallLeftover)
        for item in administratorFailures where !item.isMacOSInstallLeftover { retryFailure(item) }
        retryInstallLeftovers(leftovers)
    }

    /// Leftover macOS update files go in one request. One at a time, every one after
    /// the first would be refused, because each move changes the folder's date.
    private func retryInstallLeftovers(_ items: [CleanFailureItem]) {
        let ids = Set(items.map(\.id))
        guard !ids.isEmpty, retryingFailureIDs.isDisjoint(with: ids) else { return }
        retryFailedIDs.subtract(ids)
        retryingFailureIDs.formUnion(ids)
        Task {
            let movedBytes = await store.retryInstallLeftoverFailures(items, session: session)
            retryingFailureIDs.subtract(ids)
            guard let movedBytes else {
                noteRetryChangedNothing(items)
                return
            }
            if reduceMotion {
                displayedBytes += movedBytes
            } else {
                withAnimation(.easeOut(duration: 0.3)) {
                    displayedBytes += movedBytes
                }
            }
        }
    }

    /// A retry that came back with nothing to show: the row is still there with
    /// the reason it had. A row whose reason changed already reads differently,
    /// a locked app's tap was the setup step, and a standard account's ends when
    /// the administrator dialog is cancelled (#314), so none of them gets the note.
    private func noteRetryChangedNothing(_ items: [CleanFailureItem]) {
        for item in items where item.reason != .needsAdministrator && item.reason != .needsAdministratorAccount {
            guard let row = session.failedItems.first(where: { $0.id == item.id }),
                  row.reason == item.reason else { continue }
            retryFailedIDs.insert(item.id)
        }
    }

    /// Brings the header in step with the outcome as it stands now: a run that
    /// has a figure shows it, and a header with nothing listed under it settles
    /// back to the centre. Called after a retry, and once more when the
    /// completion sequence ends, for a retry that finished during the dwell.
    private func reconcileHeaderWithOutcome() {
        if session.outcome.showsFigure, !checkmarkVisible {
            showsTimeTagline = true
            checkmarkProgress = 1
            checkmarkScale = 1
            subtitleShowsComplete = true
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                checkmarkVisible = true
                completionLinesVisible = true
            }
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
            headerAnchoredToTop = wantsHeaderAtTop
        }
    }

    /// A held app Purge couldn't move can still go in Finder, the route the user in
    /// #299 took, so its row selects it there.
    private func showFailureInFinder(_ item: CleanFailureItem) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
    }

    private func revealAdministratorItemInFinder() {
        guard let first = administratorFailures.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first.path)])
    }

    private var administratorPanel: some View {
        NeedsAdministratorPanel(
            items: administratorFailures,
            isHelperEnabled: helperPrefs.isEnabled,
            isHelperUnresponsive: helperPrefs.isUnresponsive,
            needsApproval: helperPrefs.needsApproval,
            isWorking: !retryingFailureIDs.isDisjoint(with: Set(administratorFailures.map(\.id))),
            onPrimaryAction: handleAdministratorAction,
            onRevealInFinder: revealAdministratorItemInFinder
        )
    }

    /// Shown in the complete phase only when something actually went to Trash.
    /// During cleaning the (invisible) footer reserves its space so nothing shifts.
    private var reservesTrashDisclaimerSpace: Bool {
        session.phase == .cleaning || session.movedToTrashCount > 0
    }

    /// The Trash line, which also asks for a restart once startup items were
    /// moved or paused (#462). Only at completion, so the line doesn't change
    /// while the clean runs.
    private var trashDisclaimer: String {
        guard session.phase == .complete, session.startupRestart != nil else {
            return String(localized: "Empty your Trash to reclaim this space.")
        }
        return String(localized: "Empty your Trash, then restart your Mac to finish.")
    }

    /// Reserves comparison-line space from the selected total during cleaning;
    /// switches to the exact engine result at completion.
    private var comparisonBytes: Int64 {
        session.phase == .complete ? session.finalBytesMovedToTrash : session.totalBytes
    }

    private var showsConfetti: Bool {
        // Don't celebrate when something still needs the user's attention.
        confettiArmed
            && session.outcome == .success
            && session.finalBytesMovedToTrash >= Self.confettiThresholdBytes
            && !reduceMotion
    }

    private func handleAppear() {
        appearedAt = Date()
        guard session.phase == .complete else { return }
        if session.isLiveRun {
            // Engine finished before the view mounted (tiny cleans): run the
            // full cleaning -> complete choreography, dwell included.
            beginCompletionSequence()
            return
        }
        if reduceMotion {
            checkmarkProgress = 1
        } else {
            withAnimation(.easeInOut(duration: 0.6)) {
                checkmarkProgress = 1
            }
        }
        resolveSupportNudge()
    }

    /// Runs once the run is complete and the store has added it to the lifetime
    /// total. A milestone gets the card; a big clean between milestones may get the
    /// quiet line under Done (see `SupportNudge.showsFooterLink`), never both. Any failure keeps both away: that screen has
    /// other work to do.
    private func resolveSupportNudge() {
        guard allowsSupportNudge, supportMilestoneBytes == nil, supportFooterLine == nil,
              session.failedItems.isEmpty else { return }
        if let milestone = SupportNudge.milestone(
            lifetimeBytes: store.totalMovedToTrashBytes,
            cleanBytes: session.finalBytesMovedToTrash
        ) {
            SupportNudge.recordShown(milestoneBytes: milestone)
            supportMilestoneBytes = milestone
        } else if SupportNudge.showsFooterLink(cleanBytes: session.finalBytesMovedToTrash) {
            supportFooterLine = SupportNudge.selectLine(for: SupportNudge.CleanFacts(
                bytes: session.finalBytesMovedToTrash,
                itemCount: session.movedToTrashCount,
                lifetimeBytes: store.totalMovedToTrashBytes
            ))
        }
    }

    private func openSupportLink() {
        SupportNudge.recordLinkOpened()
        NSWorkspace.shared.open(SupportNudge.url)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            supportLinkOpened = true
        }
    }

    private func mirrorLiveProgress(bytesMovedToTrash: Int64) {
        guard session.phase == .cleaning, !didBeginCompletion else { return }
        let fraction = session.totalBytes > 0
            ? min(1.0, Double(bytesMovedToTrash) / Double(session.totalBytes))
            : 0
        if reduceMotion {
            displayedBytes = bytesMovedToTrash
            displayedFraction = fraction
        } else {
            withAnimation(.easeOut(duration: 0.3)) {
                displayedBytes = bytesMovedToTrash
                displayedFraction = fraction
            }
        }
    }

    private func beginCompletionSequence() {
        guard !didBeginCompletion else { return }
        didBeginCompletion = true

        sequenceTask = Task { @MainActor in
            let finalBytes = session.finalBytesMovedToTrash
            // A run that removed nothing has no figure to settle, draw a
            // checkmark over, or time (#162).
            let showsFigure = session.outcome.showsFigure
            showsTimeTagline = showsFigure

            if reduceMotion {
                displayedBytes = finalBytes
                displayedFraction = 1
                checkmarkProgress = 1
                checkmarkScale = 1
                confettiArmed = true
                resolveSupportNudge()
                withAnimation(.easeInOut(duration: 0.35)) {
                    progressGroupVisible = false
                    subtitleShowsComplete = true
                    checkmarkVisible = true
                    completionLinesVisible = true
                    completionHeaderShown = true
                    headerAnchoredToTop = wantsHeaderAtTop
                    footerVisible = true
                }
                if session.outcome.showsFigure, session.elapsedSeconds < 3 {
                    boltFlashToken += 1
                }
                return
            }

            // Minimum dwell: a KB-scale clean settles the counter and bar over
            // the remaining time so it reads as a moment, not a flash.
            let sinceAppear = Date().timeIntervalSince(appearedAt)
            let settleDuration = sinceAppear < Self.minimumCleaningDwell
                ? Self.minimumCleaningDwell - sinceAppear
                : 0.25
            withAnimation(.easeOut(duration: settleDuration)) {
                displayedBytes = finalBytes
                displayedFraction = 1
            }
            try? await Task.sleep(nanoseconds: UInt64(settleDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }

            withAnimation(.easeOut(duration: 0.3)) {
                progressGroupVisible = false
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }

            // Read again: an automatic retry of a locked app can finish during
            // the dwell and give the run a figure after all.
            if session.outcome.showsFigure {
                showsTimeTagline = true
                withAnimation(.easeInOut(duration: 0.3)) {
                    subtitleShowsComplete = true
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }

                confettiArmed = true
                withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                    checkmarkVisible = true
                    checkmarkScale = 1
                }
                withAnimation(.easeInOut(duration: 0.6)) {
                    checkmarkProgress = 1
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
                withAnimation(.easeInOut(duration: 0.3)) {
                    completionLinesVisible = true
                }
                if session.elapsedSeconds < 3 {
                    boltFlashToken += 1
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            } else {
                // Nothing to count up to: the cleaning header gives way to the
                // outcome in one fade, once the bar has gone.
                withAnimation(.easeInOut(duration: 0.3)) {
                    completionHeaderShown = true
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            guard !Task.isCancelled else { return }
            // Inserted with the footer so the header glides up once, instead of
            // jumping while the counter is still settling.
            withAnimation(.easeInOut(duration: 0.3)) {
                resolveSupportNudge()
                completionHeaderShown = true
                headerAnchoredToTop = wantsHeaderAtTop
                footerVisible = true
            }
            // A retry that finished during the dwell changed the outcome after
            // the branch above was taken; the header catches up here.
            reconcileHeaderWithOutcome()
        }
    }
}

/// The milestone version of the support ask: one pill naming the lifetime total,
/// with the coffee link as a small secondary button. Shown once per milestone (see
/// `SupportNudge`), so it has no dismiss.
private struct SupportNudgeCard: View {
    let milestoneBytes: Int64
    let linkOpened: Bool
    let onOpenLink: () -> Void

    var body: some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            Image(systemName: "rosette")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppColors.textSecondary)
                .accessibilityHidden(true)

            Text("Over \(formatBytes(milestoneBytes)) cleaned up with Purge")
                .font(AppStyle.Typography.rowTitle.numbers)
                .foregroundStyle(AppColors.textPrimary)

            Text("·")
                .font(AppStyle.Typography.rowTitle)
                .foregroundStyle(AppColors.textTertiary)
                .accessibilityHidden(true)

            if linkOpened {
                Text("Thanks, that means a lot.")
                    .font(AppStyle.Typography.rowTitle)
                    .foregroundStyle(AppColors.textSecondary)
                    .padding(.trailing, AppStyle.Spacing.xxSmallPlus)
            } else {
                Button(action: onOpenLink) {
                    Label("Buy me a coffee", systemImage: "cup.and.saucer")
                }
                .buttonStyle(.purge(.secondary, size: .small))
            }
        }
        .lineLimit(1)
        .padding(.leading, AppStyle.Spacing.medium)
        .padding(.trailing, AppStyle.Spacing.xxSmallPlus)
        .padding(.vertical, AppStyle.Spacing.xxSmallPlus)
        .background(Capsule(style: .continuous).fill(AppColors.surfaceCard))
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
    }
}

/// The everyday version of the support ask: one dim line under Done, no dismiss.
/// The line changes with each clean (see `SupportNudge.lines(for:)`); only the
/// coffee part is the link, so it reads as a fact plus an option.
private struct SupportFooterLink: View {
    let line: SupportNudge.Line
    let linkOpened: Bool
    let onOpenLink: () -> Void

    private var text: AttributedString {
        var text = AttributedString(line.prefix)
        var link = AttributedString(line.linkText)
        link.link = SupportNudge.url
        link.foregroundColor = AppColors.textSecondary
        link.underlineStyle = .single
        text.append(link)
        return text
    }

    var body: some View {
        Group {
            if linkOpened {
                Text("Thanks, that means a lot.")
            } else {
                Text(text)
                    .environment(\.openURL, OpenURLAction { _ in
                        onOpenLink()
                        return .handled
                    })
            }
        }
        .font(AppStyle.Typography.callout)
        .foregroundStyle(AppColors.textTertiary)
    }
}

private struct CompletionTimeTagline: View {
    let elapsedSeconds: Double
    let boltFlashToken: Int

    private var isFastClean: Bool {
        elapsedSeconds < 3
    }

    private var timeText: String {
        TimeTagline.timeText(for: elapsedSeconds)
    }

    /// One string with the time as its argument, so a translation can put the
    /// time where its language needs it. It is one run of text, so the space
    /// before the time is an ordinary word space (#505).
    private var taglineText: Text {
        let time = Text(verbatim: timeText)
            .font(AppStyle.Typography.body.numbers.weight(.semibold))
        return Text("done in \(time)")
            .font(AppStyle.Typography.body)
    }

    var body: some View {
        // The icon sits a little more than a word space from the words (#505).
        HStack(spacing: AppStyle.Spacing.xxSmall) {
            if isFastClean {
                CompletionBoltAnchor(flashToken: boltFlashToken)
            } else {
                Image(systemName: "clock")
                    .font(.caption)
                    .foregroundStyle(AppColors.textTertiary)
            }

            taglineText
                .foregroundStyle(AppColors.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .multilineTextAlignment(.center)
    }
}

private struct CompletionBoltAnchor: View {
    let flashToken: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isEnergized = false
    @State private var lastSeenToken = 0
    @State private var echoGeneration = 0
    @State private var chargeTask: Task<Void, Never>?

    private static let flashColor = AppColors.accentCelebrate
    private static let chargeSpring = Animation.spring(response: 0.58, dampingFraction: 0.62)

    var body: some View {
        ZStack {
            if echoGeneration > 0, !reduceMotion {
                CompletionBoltEchoRings(color: Self.flashColor, generation: echoGeneration)
            }

            ZStack {
                Image(systemName: "bolt.fill")
                    .foregroundStyle(AppColors.textTertiary)
                    .opacity(isEnergized ? 0 : 1)
                Image(systemName: "bolt.fill")
                    .foregroundStyle(Self.flashColor)
                    .opacity(isEnergized ? 1 : 0)
            }
            .scaleEffect(isEnergized ? 1.12 : 1)
            .rotationEffect(.degrees(isEnergized ? 14 : -12))
        }
        .font(AppStyle.Typography.metadata)
        .animation(reduceMotion ? nil : Self.chargeSpring, value: isEnergized)
        .onAppear { reactToToken(flashToken) }
        .onChange(of: flashToken) { reactToToken($0) }
        .onDisappear { chargeTask?.cancel() }
    }

    private func reactToToken(_ token: Int) {
        guard token > 0, token != lastSeenToken else { return }
        lastSeenToken = token
        chargeTask?.cancel()

        guard !reduceMotion else {
            isEnergized = true
            return
        }

        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            isEnergized = false
        }

        chargeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 70_000_000)
            guard !Task.isCancelled else { return }
            echoGeneration += 1
            isEnergized = true
        }
    }
}

private struct CompletionBoltEchoRings: View {
    let color: Color
    let generation: Int

    var body: some View {
        ZStack {
            CompletionBoltEchoRing(color: color, delay: 0)
                .id("\(generation)-0")
            CompletionBoltEchoRing(color: color, delay: 0.13)
                .id("\(generation)-1")
        }
    }
}

private struct CompletionBoltEchoRing: View {
    let color: Color
    let delay: Double

    @State private var expanded = false

    var body: some View {
        Image(systemName: "bolt")
            .font(.caption)
            .foregroundStyle(color)
            .scaleEffect(expanded ? 2.15 : 0.9)
            .opacity(expanded ? 0 : 0.62)
            .rotationEffect(.degrees(expanded ? 16 : -12))
            .onAppear {
                expanded = false
                withAnimation(.easeOut(duration: 0.68).delay(delay)) {
                    expanded = true
                }
            }
    }
}

/// The items a finished clean left behind, as one card under the header (#162): a
/// header with the count and, when more than one row can be retried, Retry all;
/// then a row per item with a tinted icon tile, its name, the reason, and its
/// action or status. Open from the start, so nothing hides behind a chevron. Past
/// four rows the list scrolls inside the card, at a fixed height, so the header
/// above never moves. A screen whose own header already gives the count leaves
/// the card's out. Internal, not private, so the test host can render its states
/// for screenshots.
struct CleanFailureCard: View {
    let failures: [CleanFailureItem]
    var showsHeader = true
    let retryingIDs: Set<UUID>
    var retryFailedIDs: Set<UUID> = []
    let onOpenSettings: () -> Void
    let onRetry: (CleanFailureItem) -> Void
    let onRetryAll: () -> Void
    var onShowInFinder: (CleanFailureItem) -> Void = { _ in }

    /// Rows shown before the list scrolls. Four one-line rows fit under the
    /// header at the sheet's usual height; the fifth peeks, so the scroll shows.
    private static let rowsBeforeScroll = 4
    /// One row of a single-line reason: the 28pt tile and 12pt above and below.
    private static let rowHeight: CGFloat = 52
    private static let listHeight: CGFloat = CGFloat(rowsBeforeScroll) * rowHeight + 4

    private var headerText: String {
        failures.count == 1
            ? String(localized: "1 item couldn't be cleaned")
            : String(localized: "\(failures.count) items couldn't be cleaned")
    }

    private var retryableCount: Int {
        failures.filter(\.reason.showsRetry).count
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader {
                HStack(spacing: AppStyle.Spacing.small) {
                    Text(headerText)
                        .font(AppStyle.Typography.headline)
                        .foregroundStyle(AppColors.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if retryableCount > 1 {
                        Button(String(localized: "Retry all"), action: onRetryAll)
                            .buttonStyle(.purge(.quiet, size: .small))
                            .disabled(!retryingIDs.isEmpty)
                    }
                }
                .padding(.horizontal, AppStyle.Spacing.medium)
                .padding(.vertical, AppStyle.Spacing.xSmall)

                hairline
            }

            if failures.count > Self.rowsBeforeScroll {
                ScrollView {
                    rows
                }
                .scrollIndicators(.visible)
                .frame(height: Self.listHeight)
            } else {
                rows
            }
        }
        .background(
            AppColors.surfaceCard,
            in: RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
        }
        .frame(maxWidth: 520)
        .accessibilityElement(children: .contain)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(failures.enumerated()), id: \.element.id) { index, failure in
                if index > 0 {
                    hairline.padding(.horizontal, AppStyle.Spacing.medium)
                }
                CleanFailureCardRow(
                    failure: failure,
                    isRetrying: retryingIDs.contains(failure.id),
                    retryChangedNothing: retryFailedIDs.contains(failure.id),
                    onOpenSettings: onOpenSettings,
                    onRetry: onRetry,
                    onShowInFinder: onShowInFinder
                )
            }
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(AppColors.borderSubtle)
            .frame(height: 0.5)
    }
}

/// How the card colours a failure's icon tile, and what its badge says when the
/// row offers no action. Kept with the view: the model knows no colours.
private extension CleanFailureReason {
    var tileTone: AppBadge.Tone {
        switch self {
        case .safetySkipped, .keptForOtherApp:
            .warning
        case .needsFullDiskAccess, .needsAdministrator, .needsAdministratorAccount, .systemProtected,
             .moveInFinder:
            .neutral
        case .inUse, .xcodeLicenseNotAccepted, .simulatorServiceNeedsRestart, .simulatorToolsMissing, .unknown:
            .danger
        }
    }

    var tileFill: Color {
        switch tileTone {
        case .neutral: AppColors.statusUnsureFill
        case .accent: AppColors.fillSecondary
        case .safe: AppColors.statusSafeFill
        case .warning: AppColors.statusCheckFill
        case .danger: AppColors.statusDangerFill
        }
    }

    var tileForeground: Color {
        switch tileTone {
        case .neutral: AppColors.statusUnsureText
        case .accent: AppColors.textSecondary
        case .safe: AppColors.statusSafeText
        case .warning: AppColors.statusCheckText
        case .danger: AppColors.statusDangerText
        }
    }

    /// The badge on a row with no button. `nil` where the row has a Retry or Open
    /// Settings button instead, or where the explanation already says what to do.
    var statusBadgeTitle: String? {
        switch self {
        case .safetySkipped: String(localized: "Skipped")
        case .keptForOtherApp: String(localized: "Kept")
        case .systemProtected: String(localized: "Protected")
        case .needsFullDiskAccess, .needsAdministrator, .needsAdministratorAccount, .inUse,
             .xcodeLicenseNotAccepted, .simulatorServiceNeedsRestart, .simulatorToolsMissing,
             .moveInFinder, .unknown:
            nil
        }
    }
}

/// The completion-screen treatment for apps that are locked to an administrator.
/// Not an error and not a silent success: it names what's held, says in one line why,
/// reassures in one line that nothing is really deleted, and offers a single action —
/// set the helper up once, or (once set up) remove everything held.
private struct NeedsAdministratorPanel: View {
    let items: [CleanFailureItem]
    let isHelperEnabled: Bool
    /// Enabled but silent even after Purge reloaded it. A restart does not fix the
    /// known cause, a macOS record left pointing at a deleted copy of Purge, so the
    /// panel points to Finder. Saying "Secure removal is on" here would be false.
    let isHelperUnresponsive: Bool
    let needsApproval: Bool
    let isWorking: Bool
    let onPrimaryAction: () -> Void
    let onRevealInFinder: () -> Void

    /// Locked apps, each its own unit.
    private var apps: [CleanFailureItem] { items.filter { !$0.isMacOSInstallLeftover } }

    /// Leftover macOS update files arrive one item per entry but are one row to the
    /// user, so they count and read as a single unit (#127).
    private var hasInstallLeftovers: Bool { items.contains(where: \.isMacOSInstallLeftover) }

    private var unitNames: [String] {
        apps.map(\.displayName) + (hasInstallLeftovers ? [String(localized: "Leftover macOS update files")] : [])
    }

    private var isSingle: Bool { unitNames.count == 1 }

    /// The one unit is a single app, which can also be dragged to the Trash in Finder.
    private var isSingleApp: Bool { isSingle && !hasInstallLeftovers }

    private var title: String {
        String(localized: "macOS needs your permission")
    }

    /// Only when several are held: name them so the count isn't a mystery.
    private var namesLine: String? {
        guard !isSingle else { return nil }
        let names = unitNames
        switch names.count {
        case 2: return String(localized: "\(names[0]) and \(names[1])")
        case 3: return String(localized: "\(names[0]), \(names[1]), and \(names[2])")
        default: return String(localized: "\(names[0]), \(names[1]), and \(names.count - 2) more")
        }
    }

    private var explanation: String {
        if apps.isEmpty {
            return String(localized: "These files belong to macOS, so moving them to the Trash needs secure removal.")
        }
        if hasInstallLeftovers {
            return String(localized: "An administrator or macOS owns them, so macOS needs your permission before they can move to the Trash.")
        }
        return isSingle
            ? String(localized: "An administrator installed \(apps[0].displayName), so macOS needs your permission before it can move to the Trash.")
            : String(localized: "An administrator installed them, so macOS needs your permission before they can move to the Trash.")
    }

    private var trustLine: String {
        isSingleApp
            ? String(localized: "Moved to the Trash, not deleted. Restore it anytime.")
            : String(localized: "Moved to the Trash, not deleted. Restore them anytime.")
    }

    private var primaryTitle: String {
        // Approval pending: the button's job is to reopen Settings, so say so rather
        // than "Set up," which reads as if setup hasn't started.
        if needsApproval { return String(localized: "Open System Settings") }
        if !isHelperEnabled { return String(localized: "Set up secure removal") }
        if isHelperUnresponsive { return String(localized: "Try Again") }
        if isSingleApp { return String(localized: "Remove \(apps[0].displayName)") }
        if apps.isEmpty { return String(localized: "Move to Trash") }
        return hasInstallLeftovers
            ? String(localized: "Remove \(unitNames.count) items")
            : String(localized: "Remove \(apps.count) apps")
    }

    var body: some View {
        VStack(spacing: AppStyle.Spacing.medium) {
            VStack(spacing: AppStyle.Spacing.xSmall) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 30, weight: .regular))
                    .foregroundStyle(AppColors.textSecondary)
                    .accessibilityHidden(true)

                Text(title)
                    .font(AppStyle.Typography.sectionTitle)
                    .foregroundStyle(AppColors.textPrimary)
                    .multilineTextAlignment(.center)

                if let namesLine {
                    Text(namesLine)
                        .font(AppStyle.Typography.sectionTitle.weight(.regular))
                        .foregroundStyle(AppColors.textTertiary)
                        .multilineTextAlignment(.center)
                }

                Text(explanation)
                    .font(AppStyle.Typography.sectionTitle.weight(.regular))
                    .foregroundStyle(AppColors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, AppStyle.Spacing.xxxSmall)
            }

            statusLine

            VStack(spacing: AppStyle.Spacing.small) {
                Button(action: onPrimaryAction) {
                    if isWorking {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(primaryTitle)
                    }
                }
                .buttonStyle(.purge(.primary, size: .large, width: .fill))
                .disabled(isWorking)

                // Not for macOS's own files: Finder would only ask for a password,
                // and the issue rules out any route but the helper.
                if isSingleApp {
                    Button("Remove in Finder instead", action: onRevealInFinder)
                        .buttonStyle(.purge(.secondary, size: .large, width: .fill))
                }

                Text(trustLine)
                    .font(AppStyle.Typography.body)
                    .foregroundStyle(AppColors.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, AppStyle.Spacing.xxxSmall)
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(maxWidth: 400)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.xl, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AppStyle.Radius.xl, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if isHelperEnabled && isHelperUnresponsive && apps.isEmpty {
            Text("Purge's secure removal helper isn't responding. Try again later.")
                .font(AppStyle.Typography.body)
                .foregroundStyle(AppColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } else if isHelperEnabled && isHelperUnresponsive {
            Text("Purge's secure removal helper isn't responding. Move the app to the Trash in Finder instead.")
                .font(AppStyle.Typography.body)
                .foregroundStyle(AppColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } else if isHelperEnabled {
            Label("Secure removal is on", systemImage: "checkmark.seal.fill")
                .font(AppStyle.Typography.rowTitle)
                .foregroundStyle(AppColors.statusSafeText)
        } else if needsApproval {
            Text("In System Settings ▸ Login Items, switch Purge on under \"Background App Activity,\" then come back.")
                .font(AppStyle.Typography.body)
                .foregroundStyle(AppColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One row of `CleanFailureCard`: a 28pt icon tile tinted by what went wrong, the
/// item's name over the reason, and on the right its button or its status badge.
struct CleanFailureCardRow: View {
    let failure: CleanFailureItem
    let isRetrying: Bool
    /// The last Retry left the row as it was, so it says so under the reason.
    var retryChangedNothing = false
    let onOpenSettings: () -> Void
    let onRetry: (CleanFailureItem) -> Void
    var onShowInFinder: (CleanFailureItem) -> Void = { _ in }

    var body: some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
            Image(systemName: failure.reason.systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(failure.reason.tileForeground)
                .frame(width: 28, height: 28)
                .background(
                    failure.reason.tileFill,
                    in: RoundedRectangle(cornerRadius: AppStyle.Radius.sm, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                Text(failure.displayName)
                    .font(AppStyle.Typography.rowTitle)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(LocalizedStringKey(failure.reason.explanation))
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if retryChangedNothing {
                    Text("Tried again, still couldn't remove it.")
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.statusDangerText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if failure.offersFinderRemoval {
                Button("Show in Finder") { onShowInFinder(failure) }
                    .buttonStyle(.purge(.secondary, size: .small))
            }
            if failure.reason.showsOpenSettings {
                Button("Open Settings", action: onOpenSettings)
                    .buttonStyle(.purge(.secondary, size: .small))
            }
            if failure.reason.showsRetry {
                Button {
                    onRetry(failure)
                } label: {
                    if isRetrying {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                    } else {
                        Text(failure.reason.retryTitle)
                    }
                }
                .buttonStyle(.purge(.secondary, size: .small))
                .disabled(isRetrying)
            } else if let title = failure.reason.statusBadgeTitle {
                AppBadge(text: title, tone: failure.reason.tileTone)
            }
        }
        .padding(.horizontal, AppStyle.Spacing.medium)
        .padding(.vertical, AppStyle.Spacing.small)
        .multilineTextAlignment(.leading)
    }
}

private struct CleanupCompletionConfettiBurst: View {
    let color: Color

    @State private var isAnimating = false

    private let particles = CleanupCompletionConfettiParticle.all

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                ForEach(particles) { particle in
                    particleView(for: particle)
                        .foregroundStyle(color.opacity(particle.opacity))
                        .scaleEffect(isAnimating ? particle.endScale : 0.6)
                        .opacity(isAnimating ? 0 : 1)
                        .position(
                            x: proxy.size.width / 2 + particle.xOffset,
                            y: proxy.size.height - 72 + (isAnimating ? particle.rise : 0)
                        )
                        .animation(
                            .easeOut(duration: 1.35).delay(particle.delay),
                            value: isAnimating
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            isAnimating = false
            DispatchQueue.main.async {
                isAnimating = true
            }
        }
    }

    @ViewBuilder
    private func particleView(for particle: CleanupCompletionConfettiParticle) -> some View {
        switch particle.kind {
        case .dot:
            Circle()
                .frame(width: particle.size, height: particle.size)
        case .sparkle:
            Image(systemName: "sparkle")
                .font(.system(size: particle.size, weight: .semibold))
        }
    }
}

private struct CleanupCompletionConfettiParticle: Identifiable {
    enum Kind {
        case dot
        case sparkle
    }

    let id: Int
    let kind: Kind
    let xOffset: CGFloat
    let rise: CGFloat
    let size: CGFloat
    let opacity: Double
    let endScale: CGFloat
    let delay: Double

    static let all: [CleanupCompletionConfettiParticle] = [
        .init(id: 0, kind: .dot, xOffset: -150, rise: -142, size: 6, opacity: 0.72, endScale: 1.2, delay: 0.00),
        .init(id: 1, kind: .sparkle, xOffset: -108, rise: -190, size: 12, opacity: 0.78, endScale: 0.9, delay: 0.06),
        .init(id: 2, kind: .dot, xOffset: -64, rise: -126, size: 5, opacity: 0.66, endScale: 1.1, delay: 0.12),
        .init(id: 3, kind: .dot, xOffset: -24, rise: -218, size: 7, opacity: 0.75, endScale: 1.0, delay: 0.02),
        .init(id: 4, kind: .sparkle, xOffset: 18, rise: -168, size: 10, opacity: 0.82, endScale: 0.95, delay: 0.10),
        .init(id: 5, kind: .dot, xOffset: 58, rise: -230, size: 5, opacity: 0.7, endScale: 1.15, delay: 0.16),
        .init(id: 6, kind: .dot, xOffset: 104, rise: -136, size: 6, opacity: 0.64, endScale: 1.2, delay: 0.04),
        .init(id: 7, kind: .sparkle, xOffset: 148, rise: -200, size: 11, opacity: 0.76, endScale: 0.9, delay: 0.14),
        .init(id: 8, kind: .dot, xOffset: 194, rise: -156, size: 4, opacity: 0.6, endScale: 1.1, delay: 0.08)
    ]
}

private struct CompletionCheckmarkBadge: View {
    let progress: CGFloat
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.92), lineWidth: 5)

            AnimatedCompletionCheckmark(progress: progress, color: color)
                .padding(22) // design-lint: allow, sizes the checkmark inside its ring
        }
    }
}

/// The checkmark's ring with a symbol in it, for a run that removed nothing
/// (#162): an exclamation mark when something failed, a raised hand when Purge
/// kept every item on purpose.
private struct CompletionOutcomeBadge: View {
    let systemImage: String
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.92), lineWidth: 5)

            Image(systemName: systemImage)
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(color)
        }
    }
}

private struct AnimatedCompletionCheckmark: View {
    let progress: CGFloat
    let color: Color

    var body: some View {
        CompletionCheckmarkShape()
            .trim(from: 0, to: progress)
            .stroke(
                color,
                style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
            )
    }
}

private struct CompletionCheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.18, y: rect.minY + rect.height * 0.56))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.42, y: rect.minY + rect.height * 0.78))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.84, y: rect.minY + rect.height * 0.26))
        return path
    }
}

struct SafeCleanupCelebrationBlurModifier: ViewModifier {
    let radius: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: radius)
            .opacity(opacity)
    }
}

extension AnyTransition {
    static var safeCleanupCelebrationBlur: AnyTransition {
        .modifier(
            active: SafeCleanupCelebrationBlurModifier(radius: 18, opacity: 0),
            identity: SafeCleanupCelebrationBlurModifier(radius: 0, opacity: 1)
        )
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

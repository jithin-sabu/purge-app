import AppKit
import SwiftUI

// The overlay that shows a clean in progress and then its outcome, with the
// pieces only it draws: the bolt, the confetti, the badges and the support nudge.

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
    /// Closes the screen and shows the Overview's snapshots row (#608). Nil in
    /// onboarding, where there is no Overview yet: the card has no button then.
    let onShowSnapshots: (() -> Void)?
    let onDone: () -> Void

    @EnvironmentObject private var store: PurgeStore
    @ObservedObject private var helperPrefs = PrivilegedHelperPreferenceStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmsPermanentDeletion = false
    @AppStorage(PermanentDeletionOffer.userDefaultsKey) private var offersPermanentDeletion = false
    /// How far the screen is through Delete Now (#368).
    @State private var deleteNowExit: DeleteNowExit = .idle
    /// The Trash line as it read when the user confirmed, shown until it fades.
    @State private var heldTrashLine = ""
    /// The copies the alert counted when it opened. Only these are deleted.
    @State private var confirmedCopies: [TrashedCopy] = []
    /// The line under the figure as it read when the user confirmed. It holds
    /// while the delete runs, so its change is a step of its own.
    @State private var heldWording: String?
    /// On only while the line under the figure rolls to its new wording. A
    /// numeric-text transition left on draws the line out of place for a few
    /// frames when the layout around it animates, so it goes off again, in a
    /// still moment, before anything moves.
    @State private var wordingRolls = false
    /// Set once that roll has finished: the line has no transition left to run.
    @State private var wordingSettled = false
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
        onShowSnapshots: (() -> Void)? = nil,
        onDone: @escaping () -> Void
    ) {
        self.session = session
        self.doneTitle = doneTitle
        self.allowsSupportNudge = allowsSupportNudge
        self.onShowSnapshots = onShowSnapshots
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

                footerStack
                    .opacity(footerVisible ? 1 : 0)
                    // One alert for Delete Now and for the kept list's Try
                    // Again. Return doesn't confirm it.
                    .alert("Delete these items permanently?", isPresented: $confirmsPermanentDeletion) {
                        Button("Cancel", role: .cancel) {}
                        Button("Delete Permanently", role: .destructive, action: confirmDeleteNow)
                    } message: {
                        Text(permanentDeletionMessage)
                    }
            }
            .padding(.horizontal, 52) // design-lint: allow, sheet margins
            .padding(.vertical, 44) // design-lint: allow, sheet margins
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(sheetBackground)
            .accessibilityElement(children: .contain)
            // Delete Now changes the line under the figure and can list what
            // stayed (#368). Both ease instead of jumping.
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: trashOfferOutcome)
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

    /// Under the results: the notes, the Trash and restart lines, the buttons and
    /// the support link.
    private var footerStack: some View {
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

            // Above the Trash line, which stays right over Done.
            if let note = session.snapshotNote {
                SnapshotSpaceCard(note: note, onShowSnapshots: onShowSnapshots)
                    .disabled(!footerVisible || session.isDeletingTrashedCopies || !retryingFailureIDs.isEmpty)
                    .padding(.bottom, AppStyle.Spacing.xxSmall)
                    .transition(.opacity)
            }

            // After startup items moved or were paused (#462), the same
            // line asks for a restart too: empty the Trash, then
            // restart, one line rather than two stacked.
            // What Delete Now kept takes the Trash line's place, as a list (#368).
            if showsKeptInTrashCard {
                keptInTrashCard
                    .transition(.opacity)
            } else if reservesTrashDisclaimerSpace || deleteNowExit != .idle {
                HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                    Image(systemName: "trash")
                    Text(deleteNowExit == .idle ? trashDisclaimer : heldTrashLine)
                }
                .font(AppStyle.Typography.body.weight(.medium))
                .foregroundStyle(AppColors.textTertiary)
                .multilineTextAlignment(.center)
                // A line that is about to go fades first, and gives up its
                // room only after that.
                .opacity(deleteNowExit == .fading && !reservesTrashDisclaimerSpace ? 0 : 1)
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

            // With no Trash line, or the card in its place, the restart gets a
            // line of its own.
            if session.phase == .complete, !reservesTrashDisclaimerSpace || showsKeptInTrashCard,
               let restart = session.startupRestart {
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

            if session.phase == .complete, session.someTrashedCopiesWereGone {
                trashNote("Some items were no longer in the Trash, so Purge left them alone.")
            }

            footerButtons

            if showsDeleteNowButton {
                deleteNowButton
                    .opacity(deleteNowExit == .fading ? 0 : 1)
            }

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

    private var showsPartialCount: Bool {
        session.phase == .complete && session.outcome == .partial
    }

    private var figureHeader: some View {
        VStack(spacing: AppStyle.Spacing.large) {
            CompletionCheckmarkBadge(progress: checkmarkProgress, color: celebrationAccent)
                .frame(width: 88, height: 88)
                .scaleEffect(checkmarkScale)
                .opacity(checkmarkVisible ? 1 : 0)
                .accessibilityHidden(true)

            VStack(spacing: AppStyle.Spacing.small) {
                // The figure and the line that says what happened to it read as
                // one piece, closer to each other than to the lines around them.
                VStack(spacing: AppStyle.Spacing.xxxSmall) {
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
                        // Once Delete Now has run, the wording rolls the way the
                        // figure does. Before that it cross-fades from "of 13 MB".
                        .contentTransition(wordingTransition)
                        // Its glyphs follow the header as one piece when the layout
                        // moves, not each from where the last transition left it.
                        .movingAsOnePiece()
                }

                // The cleaning-phase progress group draws into the slot the
                // completion lines occupy (always laid out, opacity-toggled),
                // so neither phase ever shifts the other's elements.
                ZStack(alignment: .top) {
                    // The badge, the figure with its line, the comparison and the
                    // time each sit the same gap apart.
                    VStack(spacing: AppStyle.Spacing.large) {
                        // Some went and some did not: say how many of each, in
                        // the same breath as the figure (#162).
                        if showsPartialCount {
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
                        }
                    }
                    // The slot starts a small gap under the figure's line, where
                    // the progress bar and the partial count belong. The other
                    // lines take the rest of the full gap.
                    .padding(.top, showsPartialCount ? 0 : AppStyle.Spacing.large - AppStyle.Spacing.small)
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
            .disabled(session.isDeletingTrashedCopies)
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
                .disabled(!footerVisible || session.isDeletingTrashedCopies)
        }
    }

    /// The steps Delete Now takes off the screen (#368). The button and the
    /// Trash line hold their places while the delete runs, fade, and only then
    /// give up their room, so Done and the header move once and last.
    private enum DeleteNowExit {
        case idle
        /// Deleting: the progress bar is in the button's place and nothing moves.
        case holding
        /// Done: what is leaving fades in place.
        case fading
    }

    private var wordingTransition: ContentTransition {
        if reduceMotion || wordingSettled { return .identity }
        return wordingRolls ? .numericText() : .opacity
    }

    /// What Delete Now changes on the screen besides its own exit: what stayed,
    /// the result line, which rolls like the figure above it, and the line about
    /// snapshots.
    private struct TrashOfferOutcome: Equatable {
        let kept: [KeptInTrash]
        let wording: String
        let snapshotNote: SnapshotSpaceNote?
    }

    private var trashOfferOutcome: TrashOfferOutcome {
        TrashOfferOutcome(
            kept: session.keptInTrash, wording: session.removalWording, snapshotNote: session.snapshotNote)
    }

    /// Whether the list of what stayed takes the Trash line's place.
    private var showsKeptInTrashCard: Bool {
        offersPermanentDeletion && session.phase == .complete && completionHeaderShown
            && !session.keptInTrash.isEmpty && deleteNowExit == .idle
    }

    /// The second button under Done: Settings' switch is on and this clean left
    /// something it may delete (#368). It stays through its own exit.
    private var showsDeleteNowButton: Bool {
        guard offersPermanentDeletion, session.phase == .complete, completionHeaderShown else { return false }
        return deleteNowExit != .idle || (!session.trashedCopies.isEmpty && session.keptInTrash.isEmpty)
    }

    /// Opens the alert on what is offered at this moment. The alert counts
    /// these copies and Delete Permanently deletes these and no others, so a
    /// retry that finishes while the alert is open adds nothing to the delete.
    private func askToDeletePermanently() {
        confirmedCopies = session.trashedCopies
        confirmsPermanentDeletion = true
    }

    private func confirmDeleteNow() {
        let confirmed = Set(confirmedCopies.map(\.url))
        // Try Again from the kept list: the list stays where it is.
        guard session.keptInTrash.isEmpty else {
            Task { await store.deleteTrashedCopies(of: session, confirmed: confirmed) }
            return
        }
        heldTrashLine = trashDisclaimer
        heldWording = session.removalWording
        wordingRolls = true
        wordingSettled = false
        deleteNowExit = .holding
        Task {
            let started = await store.deleteTrashedCopies(of: session, confirmed: confirmed)
            await finishDeleteNow(started: started)
        }
    }

    /// One thing at a time, each finished before the next starts: the line
    /// under the figure rolls to its new wording, then what is leaving fades in
    /// place, and only then does the rest move into the room it left. When the
    /// button stays, because an item can be tried again, only the line changes.
    /// When nothing started, the button is simply back.
    private func finishDeleteNow(started: Bool) async {
        guard started, !reduceMotion else {
            heldWording = nil
            wordingRolls = false
            wordingSettled = true
            deleteNowExit = .idle
            return
        }
        withAnimation(.easeInOut(duration: 0.35)) { heldWording = nil }
        let buttonStays = !session.trashedCopies.isEmpty && session.keptInTrash.isEmpty
        try? await Task.sleep(for: .milliseconds(450))
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            wordingRolls = false
            wordingSettled = true
        }
        try? await Task.sleep(for: .milliseconds(100))
        guard !buttonStays else {
            deleteNowExit = .idle
            return
        }
        withAnimation(.easeOut(duration: 0.25)) { deleteNowExit = .fading }
        try? await Task.sleep(for: .milliseconds(330))
        withAnimation(.easeInOut(duration: 0.4)) { deleteNowExit = .idle }
    }

    private var deleteNowButton: some View {
        Button {
            askToDeletePermanently()
        } label: {
            Text("Delete Now…")
        }
        .buttonStyle(.purge(.secondary, size: .large, width: .fixed(300)))
        .disabled(
            !footerVisible || store.isDeleting || session.isDeletingTrashedCopies || !retryingFailureIDs.isEmpty
                || deleteNowExit != .idle)
        // The button keeps its room under the bar, so nothing on the screen moves.
        .opacity(showsDeleteNowProgress ? 0 : 1)
        .accessibilityHidden(showsDeleteNowProgress)
        .overlay {
            if showsDeleteNowProgress {
                deleteNowProgress
            }
        }
    }

    private var showsDeleteNowProgress: Bool {
        session.isDeletingTrashedCopies || deleteNowExit != .idle
    }

    /// A large folder can take minutes to delete, so the bar moves with the files
    /// inside it and the line under it names the item.
    private var deleteNowProgress: some View {
        let progress = session.trashDeletionProgress
        return VStack(spacing: AppStyle.Spacing.xSmall) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(AppColors.fillSecondaryPressed)
                    Capsule(style: .continuous)
                        .fill(celebrationAccent)
                        .frame(width: progress.fraction * geo.size.width)
                        .animation(reduceMotion ? nil : .linear(duration: 0.15), value: progress.fraction)
                }
            }
            .frame(height: 4)

            HStack(spacing: AppStyle.Spacing.xSmall) {
                Text(deleteNowProgressTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(deleteNowPercent)
                    .font(AppStyle.Typography.callout.numbers)
                    .monospacedDigit()
            }
            .font(AppStyle.Typography.callout)
            .foregroundStyle(AppColors.textSecondary)
            // Nothing is being deleted while the bar leaves the screen.
            .opacity(session.isDeletingTrashedCopies ? 1 : 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(deleteNowProgressTitle)
        .accessibilityValue(deleteNowPercent)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityHidden(!session.isDeletingTrashedCopies)
    }

    private var deleteNowProgressTitle: String {
        session.trashDeletionProgress.itemName.map { String(localized: "Deleting \($0)…") }
            ?? String(localized: "Getting ready…")
    }

    private var deleteNowPercent: String {
        session.trashDeletionProgress.fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// What stayed in the Trash after Delete Now, one row per item with its
    /// reason (#368). Try Again takes the rows a second try can change, and asks
    /// again first, since a retried row may have joined them.
    private var keptInTrashCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Spacing.small) {
                Text("Kept in the Trash")
                    .font(AppStyle.Typography.headline)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)
                // A list that scrolls says how long it is.
                if session.keptInTrash.count > Self.keptRowsBeforeScroll {
                    Text("\(session.keptInTrash.count) items")
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if !session.trashedCopies.isEmpty {
                    Button {
                        askToDeletePermanently()
                    } label: {
                        if session.isDeletingTrashedCopies {
                            Text(deleteNowPercent)
                                .font(AppStyle.Typography.callout.weight(.semibold).numbers)
                                .monospacedDigit()
                        } else {
                            Text("Try Again")
                        }
                    }
                    .buttonStyle(.purge(.soft, size: .small))
                    .disabled(!footerVisible || store.isDeleting || session.isDeletingTrashedCopies || !retryingFailureIDs.isEmpty)
                    .accessibilityLabel(
                        session.isDeletingTrashedCopies ? deleteNowProgressTitle : String(localized: "Try Again"))
                    .accessibilityValue(session.isDeletingTrashedCopies ? deleteNowPercent : "")
                }
            }
            .padding(.horizontal, AppStyle.Spacing.medium)
            .padding(.vertical, AppStyle.Spacing.xSmall)

            Rectangle()
                .fill(AppColors.borderSubtle)
                .frame(height: 0.5)

            if session.keptInTrash.count > Self.keptRowsBeforeScroll {
                ScrollView {
                    keptInTrashRows
                }
                .scrollIndicators(.visible)
                .frame(height: Self.keptListHeight)
            } else {
                keptInTrashRows
            }
        }
        .frame(maxWidth: 440)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.xl, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.xl, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
    }

    /// Three rows show before the list scrolls, and the fourth peeks.
    private static let keptRowsBeforeScroll = 3
    private static let keptListHeight: CGFloat = 156

    private var keptInTrashRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(session.keptInTrash.enumerated()), id: \.element.id) { index, kept in
                if index > 0 {
                    Rectangle()
                        .fill(AppColors.borderSubtle)
                        .frame(height: 0.5)
                        .padding(.horizontal, AppStyle.Spacing.medium)
                }
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text(kept.displayName)
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(Self.explanation(of: kept.reason))
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppStyle.Spacing.medium)
                .padding(.vertical, AppStyle.Spacing.xSmall)
                .help(kept.itemPath)
            }
        }
        .multilineTextAlignment(.leading)
    }

    static func explanation(of reason: TrashedCopyRemover.KeptReason) -> String {
        switch reason {
        case .locked:
            String(localized: "Locked or protected, so it can't be deleted here.")
        case .failed:
            String(localized: "Couldn't be deleted. Try again.")
        case .stranded(let folder):
            String(localized: "Couldn't be deleted. It's in the folder \(folder) in your Trash.")
        case .keptCopyChanged:
            String(localized: "The copy you kept is missing or has changed, so this one stayed in the Trash.")
        }
    }

    private var permanentDeletionMessage: String {
        let count = Set(confirmedCopies.map(\.itemPath)).count
        let bytes = confirmedCopies.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return String(localized: "This deletes the \(count) items (\(formatBytes(bytes))) this clean moved to the Trash. You can't put them back.")
    }

    private func trashNote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(AppStyle.Typography.metadata)
            .foregroundStyle(AppColors.textTertiary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 420)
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
        subtitleShowsComplete
            ? heldWording ?? session.removalWording
            : String(localized: "of \(formatBytes(session.totalBytes))")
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
        guard !session.isDeletingTrashedCopies, !retryingFailureIDs.contains(item.id) else { return }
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
        guard !session.isDeletingTrashedCopies, !ids.isEmpty, retryingFailureIDs.isDisjoint(with: ids) else { return }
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
        .disabled(session.isDeletingTrashedCopies)
    }

    /// Shown in the complete phase only when something actually went to Trash.
    /// During cleaning the (invisible) footer reserves its space so nothing shifts.
    private var reservesTrashDisclaimerSpace: Bool {
        session.phase == .cleaning || session.movedToTrashCount > session.goneFromTrashCount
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

/// Says that Time Machine snapshots may keep the space (#608), and leads to the
/// Overview's row, where they can be removed.
private struct SnapshotSpaceCard: View {
    let note: SnapshotSpaceNote
    let onShowSnapshots: (() -> Void)?

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            HStack(spacing: AppStyle.Spacing.small) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(AppStyle.Typography.body.weight(.medium))
                    .foregroundStyle(AppColors.textSecondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text(note.title)
                        .font(AppStyle.Typography.body.weight(.medium))
                        .foregroundStyle(AppColors.textPrimary)
                    Text(note.detail)
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            if let onShowSnapshots {
                Button("Show", action: onShowSnapshots)
                    .buttonStyle(.purge(.secondary, size: .small))
                    .help("Show snapshots")
                    .accessibilityLabel("Show snapshots")
            }
        }
        .padding(.horizontal, AppStyle.Spacing.medium)
        .padding(.vertical, AppStyle.Spacing.xSmall)
        .frame(maxWidth: 440)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.xl, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.xl, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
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

private extension View {
    /// `geometryGroup()` where macOS has it (14 and later).
    @ViewBuilder
    func movingAsOnePiece() -> some View {
        if #available(macOS 14.0, *) {
            geometryGroup()
        } else {
            self
        }
    }
}

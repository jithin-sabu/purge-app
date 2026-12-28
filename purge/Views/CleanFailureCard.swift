import AppKit
import SwiftUI

// The card that lists what a clean could not move, and the panel that asks
// for an administrator when an item needs one.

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
        case .safetySkipped, .cacheInUse, .cacheNotChecked, .extraCopyKept, .keptForOtherApp:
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
        case .safetySkipped, .cacheInUse, .cacheNotChecked, .extraCopyKept: String(localized: "Skipped")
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
struct NeedsAdministratorPanel: View {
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

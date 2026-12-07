import AppKit
import SwiftUI

// One app in the uninstaller: its list row, its grid tile and the row shown
// while the list is still loading.

// MARK: - App list row

/// What an app row shows for its size.
struct AppRowSize: Equatable {
    let bytes: Int64
    /// No size to show yet (Spotlight and `du` pending).
    let isPending: Bool
    /// The total from the last scan (#283), shown dimmed until this one measures it.
    let isFromLastScan: Bool
}

struct AppListRow: View {
    let app: InstalledApp
    let size: AppRowSize
    /// Set while a date sort is active. Nil for name and size.
    let activityLabel: String?
    let isSelected: Bool
    /// An app from the last scan (#283), shown read only until this scan lists it.
    var isFromLastScan = false
    /// Makes the app the keyboard's current row (#96), on any tap.
    var onHighlight: (() -> Void)?
    let onToggle: () -> Void

    private var totalBytes: Int64 { size.bytes }
    private var isSizePending: Bool { size.isPending }

    @State private var isHovering = false
    @State private var isContextMenuActive = false

    /// The folder, plus who installed it when Homebrew did (#254), so the
    /// review sheet's Homebrew choice is no surprise, or the drive it is on (#99).
    private var locationLine: String {
        let folder = app.bundleURL.deletingLastPathComponent().path
        if app.homebrewCask != nil { return String(localized: "\(folder) · Installed by Homebrew") }
        if let drive = app.volumeName { return String(localized: "\(folder) · On \(drive)") }
        return folder
    }

    // The pieces of the modifiers below, typed here so the compiler doesn't
    // have to work them out inside the body.
    private var sizeLabel: String { isSizePending ? "…" : formatBytes(totalBytes) }

    private var sizeColor: Color { size.isFromLastScan ? AppColors.textTertiary : AppColors.textSecondary }

    private var rowFill: Color {
        isSelected || isHovering || isContextMenuActive ? AppColors.surfaceCardHover : AppColors.surfaceCard
    }

    private var helpText: String { isFromLastScan ? LastScanRowMarker.help : app.name }

    private var spokenSize: String {
        isSizePending ? String(localized: "calculating size") : formatBytes(totalBytes)
    }

    private var spokenActivity: String {
        guard let activityLabel else { return "" }
        return ", \(activityLabel)"
    }

    private var spokenHomebrew: String {
        app.homebrewCask == nil ? "" : ", " + String(localized: "Installed by Homebrew")
    }

    private var selectionValue: LocalizedStringKey {
        if isFromLastScan { return LocalizedStringKey(LastScanRowMarker.help) }
        return isSelected ? LocalizedStringKey("Selected") : LocalizedStringKey("Not selected")
    }

    private var rowTraits: AccessibilityTraits {
        isSelected ? [.isButton, .isSelected] : .isButton
    }

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            // Same pattern as App Caches: a native checkbox for appearance, with
            // selection driven by the whole-row tap so AppKit doesn't steal focus.
            if isFromLastScan {
                LastScanRowMarker()
            } else {
                Toggle("", isOn: .constant(isSelected))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .tint(AppColors.actionPrimary)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            Image(nsImage: BrandIconService.shared.installedAppIcon(standardizedPath: app.id))
                .resizable()
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text(app.name)
                    .font(AppStyle.Typography.rowTitle)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(locationLine)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: AppStyle.Spacing.small)

            if let activityLabel {
                Text(activityLabel)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
            }

            Text(sizeLabel)
                .font(AppStyle.Typography.metadataEmphasis.numbers)
                .foregroundStyle(sizeColor)
                .monospacedDigit()
                .contentTransition(.numericText())
                .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(rowFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 1)
        )
        .opacity(isFromLastScan ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            onHighlight?()
            if !isFromLastScan { onToggle() }
        }
        .onHover { isHovering = $0 && !isFromLastScan }
        .help(helpText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(app.name), \(spokenSize)\(spokenActivity)\(spokenHomebrew)")
        .accessibilityValue(selectionValue)
        .accessibilityAddTraits(rowTraits)
        .accessibilityAction(.default) { if !isFromLastScan { onToggle() } }
        .finderRevealMenu(isMenuActive: $isContextMenuActive, rowID: app.id) {
            [ScanRowLocation(url: app.bundleURL, sizeBytes: app.bundleSizeBytes)]
        }
        .animation(.easeOut(duration: 0.12), value: isContextMenuActive)
    }
}

struct SkeletonAppListRow: View {
    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            RoundedRectangle(cornerRadius: AppStyle.Radius.xs, style: .continuous)
                .stroke(AppColors.textSecondary.opacity(SkeletonOpacity.medium), lineWidth: 1)
                .frame(width: 14, height: 14)

            RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous)
                .fill(AppColors.textSecondary.opacity(SkeletonOpacity.medium))
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                SkeletonBar(width: 120, height: 12, cornerRadius: AppStyle.Radius.xs)
                SkeletonBar(width: 180, height: 9, cornerRadius: AppStyle.Radius.xs)
            }

            Spacer()
            SkeletonBar(width: 54, height: 10, cornerRadius: AppStyle.Radius.xs)
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.small)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 1)
        )
        .shimmering()
        .accessibilityHidden(true)
    }
}

// MARK: - App tile

/// Shared so the real tile and the loading skeleton are the exact same size.
private enum AppTileMetrics {
    /// Height of the content column (icon + name + size), before the card padding.
    static let contentHeight: CGFloat = 96
}

struct AppTile: View {
    let app: InstalledApp
    /// Bundle plus all matched leftovers once measured, bundle size until then.
    let size: AppRowSize
    /// Relative date while a date sort is active. Nil for name and size, so the
    /// tile stays the skeleton height.
    let activityLabel: String?
    let isSelected: Bool
    /// An app from the last scan (#283), shown read only until this scan lists it.
    var isFromLastScan = false
    /// Makes the app the keyboard's current row (#96), on any tap.
    var onHighlight: (() -> Void)?
    let onToggle: () -> Void

    private var totalBytes: Int64 { size.bytes }
    private var isSizePending: Bool { size.isPending }
    private var driveLabel: String? { app.volumeName.map { String(localized: "On \($0)") } }

    // The pieces of the modifiers below, typed here so the compiler doesn't
    // have to work them out inside the body.
    private var helpText: String {
        if isFromLastScan { return LastScanRowMarker.help }
        let parts: [String?] = [app.name, driveLabel, activityLabel]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    private var spokenSize: String {
        isSizePending ? String(localized: "calculating size") : formatBytes(totalBytes)
    }

    private var spokenDrive: String {
        guard let driveLabel else { return "" }
        return ", \(driveLabel)"
    }

    private var spokenActivity: String {
        guard let activityLabel else { return "" }
        return ", \(activityLabel)"
    }

    private var selectionValue: LocalizedStringKey {
        if isFromLastScan { return LocalizedStringKey(LastScanRowMarker.help) }
        return isSelected ? LocalizedStringKey("Selected") : LocalizedStringKey("Not selected")
    }

    private var tileTraits: AccessibilityTraits {
        isSelected ? [.isButton, .isSelected] : .isButton
    }

    @State private var isHovering = false
    @State private var isContextMenuActive = false

    var body: some View {
        VStack(spacing: AppStyle.Spacing.xSmall) {
            Image(nsImage: BrandIconService.shared.installedAppIcon(standardizedPath: app.id))
                .resizable()
                .frame(width: 56, height: 56)
                // An app on a drive keeps the tile's height: the drive shows as a
                // badge, and its name in the tooltip (#99).
                .overlay(alignment: .bottomTrailing) {
                    if app.volumeName != nil {
                        Image(systemName: "externaldrive.fill")
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.textSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity)

            VStack(spacing: AppStyle.Spacing.xxxSmall) {
                Text(app.name)
                    .font(AppStyle.Typography.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(isSizePending ? "…" : formatBytes(totalBytes))
                    .font(AppStyle.Typography.metadata.numbers)
                    .foregroundStyle(size.isFromLastScan ? AppColors.textTertiary : AppColors.textSecondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())

                if let activityLabel {
                    Text(activityLabel)
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: AppTileMetrics.contentHeight)
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.medium)
        .background {
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.fillSecondary)
                .overlay {
                    if isSelected || isHovering || isContextMenuActive {
                        RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                            .fill(AppColors.surfaceRaised)
                    }
                }
        }
        .overlay(alignment: .topLeading) {
            // Always shown, so an untouched tile still reads as selectable: a
            // hollow circle at rest, filled when picked, brighter on hover.
            selectionIndicator
                .padding(AppStyle.Spacing.small)
        }
        .overlay {
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .stroke(
                    isSelected ? AppColors.actionPrimary : AppColors.borderSubtle,
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .opacity(isFromLastScan ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            onHighlight?()
            if !isFromLastScan { onToggle() }
        }
        .onHover { isHovering = $0 && !isFromLastScan }
        // Full name on hover, since the tile truncates longer ones.
        .help(helpText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(app.name), \(spokenSize)\(spokenDrive)\(spokenActivity)")
        .accessibilityValue(selectionValue)
        .accessibilityAddTraits(tileTraits)
        .accessibilityAction(.default) { if !isFromLastScan { onToggle() } }
        .finderRevealMenu(isMenuActive: $isContextMenuActive, rowID: app.id) {
            [ScanRowLocation(url: app.bundleURL, sizeBytes: app.bundleSizeBytes)]
        }
        .animation(.easeOut(duration: 0.12), value: isContextMenuActive)
    }

    @ViewBuilder
    private var selectionIndicator: some View {
        if isFromLastScan {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(AppColors.textTertiary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(AppColors.fillSecondary).padding(1)) // design-lint: allow, sits the fill under the glyph's own circle
                .accessibilityHidden(true)
        } else if isSelected {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(AppColors.actionPrimary)
                .background(Circle().fill(AppColors.fillSecondary).padding(1)) // design-lint: allow, sits the fill under the glyph's own circle
        } else {
            Image(systemName: "circle")
                .font(.system(size: 20))
                .foregroundStyle(isHovering ? AppColors.textSecondary : AppColors.textTertiary)
                .background(Circle().fill(AppColors.fillSecondary).padding(1)) // design-lint: allow, sits the fill under the glyph's own circle
        }
    }
}

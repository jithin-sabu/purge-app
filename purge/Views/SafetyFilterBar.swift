import AppKit
import SwiftUI

// MARK: - Filter & sort

enum SafetyFilter: String, CaseIterable, Identifiable {
    case all
    case safe
    case checkFirst

    /// The defaults keys the scan tabs save their filter under.
    static let appCachesKey = "filter.appCaches"
    static let devToolsKey = "filter.devTools"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all: return String(localized: "All")
        case .safe: return String(localized: "Safe to Clean")
        case .checkFirst: return String(localized: "Check First")
        }
    }

    /// Returns `true` when the item should appear under this filter.
    /// Items tagged `.unknown` are silently excluded from every filter.
    func matches(_ safetyInfo: SafetyInfo) -> Bool {
        if safetyInfo.level == .unknown { return false }
        switch self {
        case .all: return true
        case .safe: return safetyInfo.level == .safe
        case .checkFirst: return safetyInfo.level == .medium
        }
    }

    /// ⌥⌘1 … ⌥⌘3. Plain ⌘1 … ⌘5 switch sidebar tabs.
    var shortcutDigit: Character {
        switch self {
        case .all: return "1"
        case .safe: return "2"
        case .checkFirst: return "3"
        }
    }

    func tooltipHint() -> String {
        switch self {
        case .all: return String(localized: "Show all items (⌥⌘1)")
        case .safe: return String(localized: "Show safe items (⌥⌘2)")
        case .checkFirst: return String(localized: "Show check-first items (⌥⌘3)")
        }
    }

    func chipSymbolName(isSelected: Bool) -> String {
        switch self {
        case .all: return isSelected ? "square.grid.2x2.fill" : "square.grid.2x2"
        case .safe: return SafetyLevel.safe.symbolName(filled: isSelected)
        case .checkFirst: return SafetyLevel.medium.symbolName(filled: isSelected)
        }
    }
}

enum SortOption: String, CaseIterable, Identifiable {
    case sizeDesc
    case sizeAsc
    case dateNewest
    case dateOldest

    /// The defaults keys the scan tabs save their sort under.
    static let appCachesKey = "sort.appCaches"
    static let devToolsKey = "sort.devTools"
    case nameAZ

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .sizeDesc: return String(localized: "Size (largest first)")
        case .sizeAsc: return String(localized: "Size (smallest first)")
        case .dateNewest: return String(localized: "Date modified (newest first)")
        case .dateOldest: return String(localized: "Date modified (oldest first)")
        case .nameAZ: return String(localized: "Name (A to Z)")
        }
    }

    var shortDisplayName: String {
        switch self {
        case .sizeDesc: return String(localized: "Largest")
        case .sizeAsc: return String(localized: "Smallest")
        case .dateNewest: return String(localized: "Newest")
        case .dateOldest: return String(localized: "Oldest")
        case .nameAZ: return String(localized: "Name")
        }
    }
}

// MARK: - Tri-state checkbox (Select All)

enum SelectAllTriState {
    case none
    case mixed
    case all
}

struct TriStateCheckbox: NSViewRepresentable {
    var title: String
    var state: SelectAllTriState
    /// Every title this checkbox can show. It keeps the width of the widest one,
    /// so a title change never resizes it. A resize under an animation shrinks
    /// the AppKit button frame by frame, which truncates the title and then
    /// spells it back out a letter at a time.
    var reservedTitles: [String] = []
    var action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    final class Coordinator: NSObject {
        var action: () -> Void
        /// Measures the reserved titles without touching the visible button.
        lazy var measuringButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        init(action: @escaping () -> Void) { self.action = action }

        @objc func toggled(_ sender: NSButton) {
            action()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: NSLocalizedString(title, comment: "Select all checkbox"), target: context.coordinator, action: #selector(Coordinator.toggled))
        button.allowsMixedState = true
        button.contentTintColor = AppColors.controlAccentNSColor
        button.setContentHuggingPriority(.required, for: .vertical)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .vertical)
        button.wantsLayer = true
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        let newTitle = NSLocalizedString(title, comment: "Select all checkbox")
        if button.title != newTitle {
            // Crossfade the title when the change is animated, such as a filter
            // switch, instead of swapping it in one frame.
            if context.transaction.animation != nil,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
               let layer = button.layer {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.25
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(fade, forKey: "titleFade")
            }
            button.title = newTitle
        }
        button.isEnabled = isEnabled
        button.contentTintColor = AppColors.controlAccentNSColor
        switch state {
        case .none: button.state = .off
        case .mixed: button.state = .mixed
        case .all: button.state = .on
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        var size = nsView.intrinsicContentSize
        guard !reservedTitles.isEmpty else { return size }
        let measure = context.coordinator.measuringButton
        measure.font = nsView.font
        for reserved in reservedTitles {
            measure.title = NSLocalizedString(reserved, comment: "Select all checkbox")
            size.width = max(size.width, measure.intrinsicContentSize.width)
        }
        return size
    }
}

// MARK: - Select All, safe rows first

/// The Select All checkbox for App Caches and Dev Tools, with the link that adds
/// the Check First rows on the All filter. See `SafeFirstSelectAll`.
struct SafeFirstSelectAllControl<Key: Hashable>: View {
    let model: SafeFirstSelectAll<Key>
    let apply: (SafeFirstSelectAll<Key>.Change) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.xSmall) {
            TriStateCheckbox(
                title: model.title,
                state: model.state,
                reservedTitles: SafeFirstSelectAll<Key>.titles
            ) {
                apply(model.toggled())
            }
            .fixedSize()
            .disabled(!model.isEnabled)

            if let link = model.checkFirstLink {
                Button(link.title) {
                    apply(link.change)
                }
                .buttonStyle(.purge(.quiet, size: .small))
                .help("Check First items may hold something you'd miss. Look them over before cleaning.")
                .transition(.opacity)
            }
        }
        // As tall as the link's button, so the checkbox stays put as the link comes and goes.
        .frame(minHeight: 24)
    }
}

// MARK: - Chip row

struct SafetyFilterChipRow: View {
    @Binding var safetyFilter: SafetyFilter

    /// Precomputed counts per chip (updates live with scan).
    let chipCounts: [SafetyFilter: Int]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppStyle.Spacing.xxSmall) {
                ForEach(SafetyFilter.allCases) { filter in
                    safetyChip(filter)
                }
            }
            .padding(.vertical, AppStyle.Spacing.xxxSmall)
        }
        .disableScrollClippingWhenAvailable()
        .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34, alignment: .leading)
    }

    private func safetyChip(_ filter: SafetyFilter) -> some View {
        let count = chipCounts[filter] ?? 0
        let isOn = safetyFilter == filter

        return Button {
            select(filter)
        } label: {
            FilterChip(
                style: .tab,
                label: filter.displayName,
                isSelected: isOn,
                tier: filter.chipTier,
                leadingSystemImage: filter.chipSymbolName(isSelected: isOn),
                count: count
            )
            .opacity(count == 0 && !isOn ? 0.45 : 1.0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(filter.displayName), \(count) items")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(filter.tooltipHint())
        .keyboardShortcut(KeyEquivalent(filter.shortcutDigit), modifiers: [.command, .option])
    }

    private func select(_ filter: SafetyFilter) {
        if reduceMotion {
            safetyFilter = filter
        } else {
            withAnimation(.easeInOut(duration: 0.5)) {
                safetyFilter = filter

            }
        }
    }
}

private extension View {
    @ViewBuilder
    func disableScrollClippingWhenAvailable() -> some View {
        if #available(macOS 14.0, *) {
            scrollClipDisabled()
        } else {
            self
        }
    }
}

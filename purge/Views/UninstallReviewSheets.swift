import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The sheets that review what an uninstall, a leftovers clean or a removed
// app's leftovers will move to the Trash before anything moves.

// MARK: - Review sheet

struct UninstallReviewSheet: View {
    let deletePermanently: Bool
    @State private var plan: UninstallPlan
    let onCancel: () -> Void
    let onConfirm: (UninstallPlan) -> Void
    /// Opens a suite's own uninstaller from the partial-suite warning (#155).
    let onOpenUninstaller: (URL) -> Void

    init(
        deletePermanently: Bool = false,
        plan: UninstallPlan,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (UninstallPlan) -> Void,
        onOpenUninstaller: @escaping (URL) -> Void = { _ in }
    ) {
        _plan = State(initialValue: plan)
        self.deletePermanently = deletePermanently
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        self.onOpenUninstaller = onOpenUninstaller
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            header

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
                    ForEach($plan.apps) { $appPlan in
                        appSection($appPlan)
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 280)

            footer
        }
        .padding(AppStyle.Spacing.large)
        .frame(minWidth: 600, minHeight: 540)
        .background(AppColors.surfaceBase)
    }

    /// Header, then the permanent note when Homebrew would remove a cask app,
    /// then one caution note for every partial suite (#508).
    @ViewBuilder
    private var header: some View {
        RemovalSheetHeader(title: titleText, intro: Self.introText(for: plan, deletePermanently: deletePermanently))
        if deletePermanently { RemovalNotice(tone: .permanent, lead: ManualRemoval.warning) }
        if let homebrew = Self.homebrewNotice(for: plan, deletePermanently: deletePermanently) {
            RemovalNotice(tone: .permanent, lead: homebrew.lead, points: homebrew.points)
        }

        let suites = plan.partialSuites
        if !suites.isEmpty {
            RemovalNotice(
                tone: .caution,
                lead: suites.count == 1 ? Self.suiteText(suites[0]) : String(localized: "Check these before you uninstall"),
                points: suites.count == 1 ? [] : suites.map {
                    RemovalNotePoint(names: $0.groupName, outcome: Self.suiteText($0), sentence: Self.suiteText($0))
                }
            ) {
                HStack(spacing: AppStyle.Spacing.xSmall) {
                    ForEach(suites, id: \.self) { suite in
                        Button(String(localized: "Open \(suite.uninstallerName)")) { onOpenUninstaller(suite.uninstallerURL) }
                            .buttonStyle(.purge(.secondary, size: .small))
                            .fixedSize()
                    }
                }
            }
        }
    }

    /// Why taking only part of a suite matters (#155).
    static func suiteText(_ suite: PartialSuite) -> String {
        switch suite.kind {
        case .uninstallerRemoved:
            return String(localized: "\(suite.uninstallerName) is the uninstaller that came with \(suite.groupName). Open it first, so it can remove the parts it installed outside this folder.")
        case .someParts:
            return String(localized: "You picked \(suite.pickedCount) of \(suite.totalCount) apps in \(suite.groupName). Removing only some can stop its uninstaller from removing the rest.")
        }
    }

    private var titleText: String {
        let count = plan.apps.count
        if count == 1 { return String(localized: "Uninstall \(plan.apps[0].app.name)?") }
        return String(localized: "Uninstall \(count) apps?")
    }

    /// Which apps in the plan Homebrew could remove (#254): cask apps whose
    /// bundle is ticked. They decide whether the sheet offers the two buttons.
    static func homebrewCandidates(in plan: UninstallPlan) -> [UninstallAppPlan] {
        plan.apps.filter { $0.app.homebrewCask != nil && $0.bundleItem?.isSelected == true }
    }

    /// The intro follows where the ticked items go. With a cask app in the plan
    /// the permanent note explains the two buttons, because that choice is the
    /// one place the permanent removal is decided, so the intro only says what
    /// both buttons share (#508).
    static func introText(for plan: UninstallPlan, deletePermanently: Bool = false) -> String {
        if deletePermanently { return ManualRemoval.helperNotice }
        if homebrewCandidates(in: plan).isEmpty {
            return String(localized: "Purge moves each app and the items you keep ticked to the Trash. Nothing is deleted permanently, so you can put anything back if you change your mind.")
        }
        return String(localized: "Ticked leftovers that are still there afterwards go to the Trash either way.")
    }

    /// The permanent note when a cask app's bundle is ticked (#254): what Remove
    /// with Homebrew does that the Trash can't undo, and what Move All to Trash
    /// keeps.
    static func homebrewNotice(for plan: UninstallPlan, deletePermanently: Bool = false) -> (lead: String, points: [RemovalNotePoint])? {
        let candidates = homebrewCandidates(in: plan)
        guard !candidates.isEmpty else { return nil }
        let names = RemovalNoteNames.list(candidates.map(\.app.name))
        let lead = String(localized: "Remove with Homebrew deletes \(names) permanently")
        let homebrew = candidates.count == 1
            ? String(localized: "Runs the cask's own uninstall and Homebrew forgets the app. It can also stop background services and permanently delete helper tools and installer files.")
            : String(localized: "Runs each cask's own uninstall and Homebrew forgets those apps. It can also stop background services and permanently delete helper tools and installer files.")
        let trash = deletePermanently ? String(localized: "Deletes the app but leaves it listed in Homebrew.") : candidates.count == 1
            ? String(localized: "Keeps \(names) recoverable, but Homebrew still lists it.")
            : String(localized: "Keeps them recoverable, but Homebrew still lists them.")
        return (lead, [
            RemovalNotePoint(names: String(localized: "Remove with Homebrew"), outcome: homebrew, sentence: homebrew),
            RemovalNotePoint(names: deletePermanently ? String(localized: "Delete All Permanently") : String(localized: "Move All to Trash"), outcome: trash, sentence: trash),
        ])
    }

    /// With no cask app there is one button, as before. With one, the choice
    /// is the button: Remove with Homebrew, or Move All to Trash beside it.
    static func primaryButtonTitle(for plan: UninstallPlan, deletePermanently: Bool = false) -> String {
        if homebrewCandidates(in: plan).isEmpty {
            return ManualRemoval.title(plan.totalSelectedItems, permanently: deletePermanently)
        }
        return String(localized: "Remove with Homebrew")
    }

    static func secondaryButtonTitle(for plan: UninstallPlan, deletePermanently: Bool = false) -> String? {
        homebrewCandidates(in: plan).isEmpty ? nil : (deletePermanently ? String(localized: "Delete All Permanently") : String(localized: "Move All to Trash"))
    }

    /// The plan a button hands back: every cask app set to Homebrew, or every
    /// one set to the Trash. An app that is not a cask ignores the flag.
    static func plan(_ plan: UninstallPlan, removingThroughHomebrew: Bool) -> UninstallPlan {
        var plan = plan
        for index in plan.apps.indices { plan.apps[index].removesThroughHomebrew = removingThroughHomebrew }
        return plan
    }

    private func appSection(_ appPlan: Binding<UninstallAppPlan>) -> some View {
        let app = appPlan.wrappedValue.app
        return VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
            HStack(spacing: AppStyle.Spacing.small) {
                TriStateCheckbox(
                    title: "",
                    state: selectAllState(appPlan.wrappedValue),
                    action: { toggleAll(appPlan) }
                )
                .fixedSize()
                .accessibilityLabel("Select all \(app.name) items")

                Image(nsImage: BrandIconService.shared.installedAppIcon(at: app.bundleURL))
                    .resizable()
                    .frame(width: 24, height: 24)
                Text(app.name)
                    .font(AppStyle.Typography.rowTitle)
                if app.homebrewCask != nil {
                    Text("Installed by Homebrew")
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                }
                Spacer()
                Text(formatBytes(appPlan.wrappedValue.selectedBytes))
                    .font(AppStyle.Typography.metadataEmphasis.numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
            }
            // The same inset as the cards' contents, so the header's checkbox
            // sits over the rows' checkboxes and its size over their sizes.
            .padding(.horizontal, AppStyle.Spacing.small)

            if appPlan.wrappedValue.quitsAppFirst {
                RemovalRowNote(String(localized: "Purge quits \(app.name) first."))
                    .padding(.horizontal, AppStyle.Spacing.small)
            }

            ForEach(appPlan.items) { $item in
                UninstallItemRow(
                    item: item,
                    isSelected: $item.isSelected,
                    // Locked off: while the other app is installed, the deletion
                    // pass holds this file back regardless, so the tick must not
                    // imply otherwise.
                    isToggleDisabled: item.isKeptForOtherApp
                )
            }
        }
    }

    /// Tri-state over the rows the header ticks. Items kept for a surviving
    /// app are locked off, and a catalog dot folder (#228) is ticked only on its
    /// own row, so neither counts toward "all". The rule lives on the plan, in
    /// `UninstallAppPlan.headerSelection`, where the tests reach it.
    private func selectAllState(_ appPlan: UninstallAppPlan) -> SelectAllTriState {
        switch appPlan.headerSelection {
        case .none: return .none
        case .mixed: return .mixed
        case .all: return .all
        }
    }

    private func toggleAll(_ appPlan: Binding<UninstallAppPlan>) {
        appPlan.wrappedValue.toggleAllFromHeader()
    }

    /// One button, or three when a cask app's bundle is ticked (#254). The
    /// choice is made here, not in a toggle, so each button hands back the
    /// plan with every app set the way it says. With three, the size line keeps
    /// the left, and Cancel sits with the two real choices on the right.
    @ViewBuilder
    private var footer: some View {
        if let secondary = Self.secondaryButtonTitle(for: plan, deletePermanently: deletePermanently) {
            HStack(spacing: AppStyle.Spacing.small) {
                // Not "Moving … to Trash" or "Freeing …": which one is true
                // depends on the button (#191).
                Text(deletePermanently ? ManualRemoval.size(plan.totalSelectedBytes, permanently: true) : String(localized: "\(formatBytes(plan.totalSelectedBytes)) selected"))
                    .font(AppStyle.Typography.metadataEmphasis.numbers)
                    .foregroundStyle(AppColors.textSecondary)

                Spacer()

                Button("Cancel", action: onCancel)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)

                Button(secondary) {
                    onConfirm(Self.plan(plan, removingThroughHomebrew: false))
                }
                .buttonStyle(.purge(.secondary))
                .disabled(plan.totalSelectedItems == 0)

                // No Return: this one deletes permanently (#508).
                Button(Self.primaryButtonTitle(for: plan)) {
                    onConfirm(Self.plan(plan, removingThroughHomebrew: true))
                }
                .buttonStyle(.purge(.destructive))
                .disabled(plan.totalSelectedItems == 0)
            }
        } else {
            RemovalSheetFooter(
                sizeLine: ManualRemoval.size(plan.totalSelectedBytes, permanently: deletePermanently),
                confirmTitle: Self.primaryButtonTitle(for: plan, deletePermanently: deletePermanently),
                itemCount: plan.totalSelectedItems,
                returnConfirms: !deletePermanently,
                onCancel: onCancel,
                onConfirm: { onConfirm(Self.plan(plan, removingThroughHomebrew: true)) }
            )
        }
    }
}

// MARK: - Orphan review sheet

struct OrphanReviewSheet: View {
    let deletePermanently: Bool
    @State private var plan: OrphanCleanupPlan
    let onCancel: () -> Void
    let onConfirm: (OrphanCleanupPlan) -> Void

    init(
        deletePermanently: Bool = false,
        plan: OrphanCleanupPlan,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (OrphanCleanupPlan) -> Void
    ) {
        _plan = State(initialValue: plan)
        self.deletePermanently = deletePermanently
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            header

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                    ForEach($plan.items) { $item in
                        UninstallItemRow(
                            item: item,
                            isSelected: $item.isSelected,
                            evidenceNote: item.matchReason.rowNote,
                            evidenceIsCaution: item.matchReason == .appName
                        )
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 260)

            footer
        }
        .padding(AppStyle.Spacing.large)
        .frame(minWidth: 600, minHeight: 520)
        .background(AppColors.surfaceBase)
    }

    @ViewBuilder
    private var header: some View {
        RemovalSheetHeader(
            title: String(localized: "Remove leftovers from removed apps?"),
            intro: deletePermanently ? ManualRemoval.helperNotice : String(localized: "This is app data, not a cache, so it won't come back on its own. You can put it back from the Trash until you empty it.")
        )
        if deletePermanently { RemovalNotice(tone: .permanent, lead: ManualRemoval.warning) }
        let nameOnly = plan.items.filter { $0.matchReason == .appName }.map(\.safetyInfo.headline)
        if !nameOnly.isEmpty {
            RemovalNotice(
                tone: .caution,
                lead: String(localized: "\(RemovalNoteNames.list(nameOnly)) matched by name only. Check each belongs to the app.")
            )
        }
    }

    private var footer: some View {
        RemovalSheetFooter(
            sizeLine: ManualRemoval.size(plan.totalSelectedBytes, permanently: deletePermanently),
            confirmTitle: ManualRemoval.title(plan.totalSelectedItems, permanently: deletePermanently),
            itemCount: plan.totalSelectedItems,
            returnConfirms: !deletePermanently,
            onCancel: onCancel,
            onConfirm: { onConfirm(plan) }
        )
    }
}

// MARK: - Removed app review sheet

/// Shown unprompted when an app leaves the Applications folders outside Purge
/// (issue #65), so it says which app and why Purge appeared before anything else.
struct RemovedAppLeftoverSheet: View {
    let deletePermanently: Bool
    @State private var plan: RemovedAppLeftoverPlan
    let onCancel: () -> Void
    let onConfirm: (RemovedAppLeftoverPlan) -> Void

    init(
        deletePermanently: Bool = false,
        plan: RemovedAppLeftoverPlan,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (RemovedAppLeftoverPlan) -> Void
    ) {
        _plan = State(initialValue: plan)
        self.deletePermanently = deletePermanently
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            header
            if deletePermanently { RemovalNotice(tone: .permanent, lead: ManualRemoval.warning) }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                    ForEach($plan.items) { $item in
                        UninstallItemRow(
                            item: item,
                            isSelected: $item.isSelected
                        )
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 220)

            footer
        }
        .padding(AppStyle.Spacing.large)
        .frame(minWidth: 600, minHeight: 460)
        .background(AppColors.surfaceBase)
    }

    private var appIcon: NSImage {
        if let trashed = plan.trashedBundleURL {
            return BrandIconService.shared.installedAppIcon(at: trashed)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: AppStyle.Spacing.medium) {
            Image(nsImage: appIcon)
                .resizable()
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
                Text("\(plan.app.name) left files behind")
                    .font(AppStyle.Typography.pageTitle)
                    .foregroundStyle(AppColors.textPrimary)
                Text(deletePermanently ? ManualRemoval.helperNotice : String(localized: "\(plan.app.name) was removed, but these files are still on your Mac. Anything you keep ticked moves to the Trash, so you can put it back until you empty it."))
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        RemovalSheetFooter(
            sizeLine: ManualRemoval.size(plan.totalSelectedBytes, permanently: deletePermanently),
            cancelTitle: "Keep Files",
            confirmTitle: ManualRemoval.title(plan.totalSelectedItems, permanently: deletePermanently),
            itemCount: plan.totalSelectedItems,
            returnConfirms: !deletePermanently,
            onCancel: onCancel,
            onConfirm: { onConfirm(plan) }
        )
    }
}

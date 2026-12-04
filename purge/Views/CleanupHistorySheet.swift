import SwiftUI

/// Settings' Cleaning history: the list of cleans, and a clean's details shown in
/// the same sheet (#507). A row used to open the details as a second sheet on top
/// of this one, with its own Done.
///
/// Keys: Return is Done at both levels. Esc goes back from the details and closes
/// the sheet from the list. Command-[ goes back, as on the Everything else page.
struct CleanupHistorySheet: View {
    @ObservedObject private var history = CleanupHistoryStore.shared
    @ObservedObject private var recapStore = YearRecapStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let onDone: () -> Void
    /// Runs after the user confirms Clear history.
    let onClear: () -> Void
    /// Opens a year's recap. The recaps sit above the list of cleans, one file
    /// per year, long after they have left Overview.
    var onOpenRecap: (YearRecap) -> Void = { _ in }

    /// The clean whose details show in place of the list. `nil` shows the list.
    @State private var openEntry: CleanupHistoryEntry?
    @State private var showClearConfirmation = false
    /// The row a press of Back returns keyboard focus to.
    @FocusState private var focusedRow: CleanupHistoryEntry.ID?
    @AccessibilityFocusState private var voiceOverRow: CleanupHistoryEntry.ID?
    @AccessibilityFocusState private var voiceOverTitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            header

            // The list stays in place under the details, so going back keeps its
            // scroll position.
            ZStack(alignment: .topLeading) {
                historyList
                    .opacity(openEntry == nil ? 1 : 0)
                    .disabled(openEntry != nil)
                    .accessibilityHidden(openEntry != nil)

                if let entry = openEntry {
                    CleanupHistoryDetailView(entry: entry)
                        .transition(.opacity.combined(with: .offset(x: AppStyle.Spacing.xLarge)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .buttonStyle(.purge(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 560, height: 480)
        .background(AppColors.surfaceBase)
        .background { escapeButton }
        .task { await recapStore.refresh() }
        .confirmationDialog(
            "Clear cleaning history?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear history", role: .destructive, action: onClear)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all saved cleanup records from this Mac. It cannot be undone.")
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        if let entry = openEntry {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
                Button(action: goBack) {
                    Label("Cleaning history", systemImage: "chevron.left")
                }
                // The same light pill that leads back from Everything else.
                .buttonStyle(.purge(.soft))
                .keyboardShortcut("[", modifiers: [.command])
                .help("Back to Cleaning history")
                .accessibilityLabel("Back to Cleaning history")

                Text(CleanupHistorySummaryRow.title(for: entry))
                    .font(AppStyle.Typography.sectionTitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($voiceOverTitle)
            }
        } else {
            HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
                Text("Cleaning history")
                    .font(AppStyle.Typography.sectionTitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)

                // Quiet: it asks for confirmation before anything happens, so it
                // shouldn't pull the eye from Done.
                Button("Clear history") {
                    showClearConfirmation = true
                }
                .buttonStyle(.purge(.quiet, size: .small))
                .disabled(history.archive.entries.isEmpty)
            }
        }
    }

    // MARK: - List

    private var historyList: some View {
        ScrollView {
            if !recapStore.allRecaps.isEmpty {
                InsetCard {
                    ForEach(Array(recapStore.allRecaps.enumerated()), id: \.element.id) { index, recap in
                        if index > 0 {
                            InsetCardDivider()
                        }
                        YearRecapFileRow(recap: recap) { onOpenRecap(recap) }
                    }
                }
                .padding(.bottom, AppStyle.Spacing.xSmall)
            }

            InsetCard {
                if history.archive.entries.isEmpty {
                    Text("No cleans recorded yet. Automatic and manual cleans will show up here.")
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(AppStyle.Spacing.medium)
                } else {
                    ForEach(Array(history.archive.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 {
                            InsetCardDivider()
                        }
                        historyRow(entry)
                    }
                }
            }
        }
    }

    private func historyRow(_ entry: CleanupHistoryEntry) -> some View {
        Button {
            open(entry)
        } label: {
            HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
                CleanupHistorySummaryRow(entry: entry)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppColors.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, AppStyle.Spacing.medium)
            .padding(.vertical, AppStyle.Spacing.small)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedRow, equals: entry.id)
        .accessibilityFocused($voiceOverRow, equals: entry.id)
    }

    // MARK: - Moving between list and details

    /// Esc goes back from the details and closes the sheet from the list. Done
    /// keeps Return, and a button takes only one shortcut, so Esc has its own
    /// button that draws nothing.
    private var escapeButton: some View {
        Button(action: escape) {
            EmptyView()
        }
        .keyboardShortcut(.cancelAction)
        .buttonStyle(.plain)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func escape() {
        if openEntry != nil {
            goBack()
        } else {
            onDone()
        }
    }

    private func open(_ entry: CleanupHistoryEntry) {
        withAnimation(transitionAnimation) {
            openEntry = entry
        }
        // VoiceOver lands on the clean's title, so the move is announced.
        Task { @MainActor in
            voiceOverTitle = true
        }
    }

    private func goBack() {
        guard let entry = openEntry else { return }
        withAnimation(transitionAnimation) {
            openEntry = nil
        }
        // The list is enabled again only after this update, so focus moves to the
        // row on the next turn.
        Task { @MainActor in
            focusedRow = entry.id
            voiceOverRow = entry.id
        }
    }

    private var transitionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.22)
    }
}

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Apple Intelligence models

/// Apple Intelligence's on-device models: gigabytes System Settings files under
/// System Data, with no switch on macOS 27 to remove them. Remove releases them
/// through Apple's asset service and blocks the downloads with a profile the
/// user approves once; Download Again lifts the block and asks for them back.
/// Shown only on macOS 27 and only when there is something to say.
struct OverviewAppleIntelligenceRow: View {
    @ObservedObject var store: AppleIntelligenceModelStore
    let linkedState: OverviewLinkedRowState

    @EnvironmentObject private var diskStore: DiskSummaryStore
    /// Set when the confirmation is open. It drives the popover itself, and
    /// Remove acts on its sets, so what the click removes is fixed when the
    /// confirmation opens (#179).
    @State private var plan: AppleIntelligenceRemovalPlan?
    @State private var isShowingInfo = false
    @State private var isShowingDetails = false

    /// Not a bar segment, so the bar never highlights it; it only fades with the rest.
    static let id = "appleIntelligenceModels"

    private static let info = String(localized: "These are the on-device models Apple Intelligence uses. macOS counts them as System Data. Remove has you install a profile that stops them downloading again, then asks macOS to delete them. Download Again has you remove the profile, then asks macOS to download them again. The size is Apple's number. You'll usually get back less than that.")

    /// An earlier version's profile stalls a macOS update (#570). A download
    /// already stuck on it keeps the old address, even across a restart, until
    /// Software Update gives up after about 2 hours of the Mac being awake, as
    /// RemoveMacAI's users found (its issue 109). Removing the profile and
    /// restarting ends it at once, but the update downloads again.
    static let outdatedNoteLead = String(localized: "This profile can make a macOS update get stuck.")
    static let outdatedNoteDetail = String(localized: "Update Profile replaces it with one macOS doesn't keep retrying. Do it a few hours before you update macOS. An update that's already stuck goes on by itself after about 2 hours with your Mac awake. Removing the profile and restarting is faster, but the update downloads again.")
    /// For a current profile too: the new address is measured on downloads,
    /// not on a whole macOS update, so the way out stays in reach (#570).
    static let stuckUpdateLead = String(localized: "If a macOS update gets stuck")
    static let stuckUpdateDetail = String(localized: "It goes on by itself after about 2 hours with your Mac awake. To go faster, remove this profile in System Settings > General > Device Management and restart your Mac.")

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            // Apple's own mark for the feature, as an icon image with its own
            // corners: the loop in blue and gold on a white tile.
            OverviewIconTile(symbol: nil, color: AppColors.Chart.everythingElse, imageName: "AppleIntelligenceMark")
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                HStack(spacing: AppStyle.Spacing.xxSmall) {
                    Text("Apple Intelligence models")
                        .font(AppStyle.Typography.headline)
                    infoButton
                }
                Text(figures: detail, style: AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    // A failure gets a second line: its reason is the one thing
                    // the row must not cut off (#343).
                    .lineLimit(showsFailure ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(detail)
                // A Remove that replaced an outdated profile says what Update
                // Profile says once it's done (#570).
                if store.replacedOutdatedProfile, store.phase == .idle, store.lastOutcome != .profileUpdated {
                    Text("Profile updated. A stuck macOS update goes on within about 2 hours")
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // On its own line rather than beside the row's other buttons,
                // where a third one cut off the size and Download Again (#570).
                if store.showsProfileUpdate {
                    HStack(spacing: AppStyle.Spacing.xSmall) {
                        Text("This profile can make macOS updates get stuck")
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        updateProfileButton
                    }
                }
            }
            Spacer(minLength: AppStyle.Spacing.small)
            trailing
        }
        .padding(.horizontal, AppStyle.Row.scanCardHorizontalPadding)
        .padding(.vertical, AppStyle.Spacing.small)
        .overviewLinked(linkedState)
        .accessibilityElement(children: .contain)
        .task { await store.refreshAccounts() }
        // Models arriving after Download Again: re-read so the row shows them landing.
        .task(id: store.arrivalPollInterval) {
            guard let interval = store.arrivalPollInterval else { return }
            while !Task.isCancelled, store.arrivalPollInterval == interval {
                try? await Task.sleep(for: .seconds(interval))
                await store.refresh()
            }
        }
    }

    /// The last action failed and the row is saying why.
    private var showsFailure: Bool {
        guard store.phase == .idle else { return false }
        switch store.lastOutcome {
        case .someLeft, .notReady, .downloadRequestFailed:
            return true
        case .removed, .stopped, .profileNotInstalled, .profileNotUpdated, .profileUpdated, .downloadRequested,
             .downloadNotStarted, .profileStillInstalled, nil:
            return false
        }
    }

    /// Everything macOS answered when the last action failed, when there is
    /// more than the row's line says.
    private var failureDetails: String? {
        store.phase == .idle ? store.lastOutcome?.details : nil
    }

    private var detailsButton: some View {
        Button("Details") { isShowingDetails = true }
            .buttonStyle(.purge(.quiet, size: .small))
            .help("Show what to try and everything macOS answered")
            .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
                AppleIntelligenceFailureDetails(nextSteps: store.nextSteps, details: failureDetails, store: store)
            }
    }

    private var infoButton: some View {
        Button {
            isShowingInfo = true
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(AppColors.textTertiary)
        }
        .buttonStyle(.plain)
        .help("What are the Apple Intelligence models?")
        .accessibilityLabel("About the Apple Intelligence models")
        .popover(isPresented: $isShowingInfo, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
                AppleIntelligenceBreakdown(reading: store.reading)
                if store.isProfileOutdated {
                    RemovalNotice(tone: .caution, lead: Self.outdatedNoteLead, detail: Self.outdatedNoteDetail)
                } else if store.isProfileInstalled {
                    RemovalNotice(tone: .info, lead: Self.stuckUpdateLead, detail: Self.stuckUpdateDetail)
                }
                Text(Self.info)
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                // Always here, not only after a failure, so a report can say
                // what a new macOS changed before anything breaks (#387).
                HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.small) {
                    Text("If Remove or Download Again doesn't work, attach a report to your bug report.")
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    AppleIntelligenceReportButton(store: store)
                }
            }
            .padding(AppStyle.Spacing.medium)
            .frame(width: 400)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if store.isWaitingInSettings {
            Button("Cancel") { store.cancelWaiting() }
                .buttonStyle(.purge(.quiet, size: .small))
        } else if store.canStop {
            Button(store.isStopping ? "Stopping..." : "Stop") { store.stop() }
                .buttonStyle(.purge(.quiet, size: .small))
                .disabled(store.isStopping)
                .help("Stop before Purge asks macOS to release the next set")
        } else if store.isBusy {
            Button {} label: {
                CleaningButtonLabel(title: "Working...", systemImage: nil, isCleaning: true)
            }
            .buttonStyle(.purge(.secondary, size: .small))
            .disabled(true)
        } else {
            HStack(spacing: AppStyle.Spacing.xSmall) {
                if failureDetails != nil || !store.nextSteps.isEmpty {
                    detailsButton
                }
                if store.offersDownloadAgain {
                    downloadButton
                }
                if store.offersRemove {
                    removeButton
                }
            }
        }
    }

    private var removeButton: some View {
        Button {
            plan = AppleIntelligenceRemovalPlan(
                bytes: store.reading?.latestBytes,
                sets: store.reading?.present.map(\.set) ?? [],
                otherAccounts: store.otherAccounts,
                reading: store.reading
            )
        } label: {
            CleaningButtonLabel(title: "Remove", systemImage: nil, isCleaning: false)
        }
        .buttonStyle(.purge(.secondary, size: .small))
        .help("Remove the models and stop macOS downloading them again")
        .popover(item: $plan, arrowEdge: .bottom) { plan in
            OverviewAppleIntelligenceConfirmation(
                plan: plan,
                downloadAgainCheck: { await store.downloadAgainLooksAvailable(for: plan.sets) },
                onCancel: { self.plan = nil },
                onConfirm: {
                    self.plan = nil
                    Task {
                        await store.remove(sets: plan.sets)
                        diskStore.refresh()
                    }
                }
            )
        }
    }

    /// Replaces an earlier version's profile, whose address stalls macOS updates (#570).
    private var updateProfileButton: some View {
        Button("Update Profile") {
            Task { await store.updateProfile() }
        }
        .buttonStyle(.purge(.soft, size: .small))
        .help("Replace the profile with one macOS doesn't keep retrying")
    }

    /// Download Again, or Remove Profile when there is nothing of Purge's to
    /// bring back and lifting the block is all the click does.
    private var downloadButton: some View {
        Button(store.undoTitle) {
            Task {
                await store.downloadAgain()
                diskStore.refresh()
            }
        }
        .buttonStyle(.purge(.secondary, size: .small))
        .help(store.undoOnlyLiftsBlock
            ? String(localized: "Remove the profile so macOS can download and update the models again")
            : String(localized: "Remove the profile and ask macOS to download the models again"))
    }

    private var detail: String {
        switch store.phase {
        case .checking:
            return store.isStopping ? String(localized: "Stopping...") : String(localized: "Checking...")
        case .waitingForProfileInstall:
            return String(localized: "Install the profile in System Settings to continue")
        case .waitingForProfileRemoval:
            return String(localized: "Remove the Purge profile in System Settings to continue")
        case .releasing:
            return store.isStopping
                ? String(localized: "Stopping after this set...")
                : String(localized: "Asking macOS to release the models...")
        case .measuring:
            return String(localized: "Checking...")
        case .requestingDownload:
            return String(localized: "Asking macOS to download them again...")
        case .idle:
            break
        }
        switch store.lastOutcome {
        case .removed(_, let shown, let raw):
            // Two honest figures: what System Settings now shows as more available,
            // and what the disk itself gave back. They differ because macOS already
            // counted part of the models as available (purgeable) before.
            if let shown, let raw, raw > shown {
                return String(localized: "Removed: Settings shows \(formatBytes(shown)) more, \(formatBytes(raw)) freed on the disk")
            }
            if let shown { return String(localized: "Removed, freed \(formatBytes(shown))") }
            if let raw { return String(localized: "Removed, \(formatBytes(raw)) freed on the disk that macOS already counted as available") }
            return String(localized: "Removed")
        case .someLeft(let removed, let left, let reason, _):
            return String(localized: "Removed \(removed), but \(left) stayed: \(reason)")
        case .stopped(let removed, let left):
            return String(localized: "Stopped: removed \(removed), \(left) left on this Mac")
        case .profileNotInstalled:
            return String(localized: "The profile wasn't installed, so nothing was removed")
        case .profileNotUpdated:
            return String(localized: "The profile wasn't updated")
        case .profileUpdated:
            return String(localized: "Profile updated. A stuck macOS update goes on within about 2 hours")
        case .notReady(let reason, _):
            return reason
        case .downloadRequested:
            if store.isDownloading {
                if let bytes = store.reading?.latestBytes, bytes > 0 {
                    return String(localized: "Downloading in the background, \(formatStorageBytes(bytes)) so far")
                }
                return String(localized: "Downloading in the background")
            }
            return String(localized: "Download requested")
        case .downloadNotStarted:
            return String(localized: "Download requested, but nothing has arrived yet")
        case .profileStillInstalled:
            return String(localized: "The profile is still installed, so downloads stay blocked")
        case .downloadRequestFailed(let reason, _):
            return String(localized: "macOS didn't accept the download request: \(reason)")
        case nil:
            break
        }
        guard let reading = store.reading else {
            return store.hasTriedReading ? String(localized: "Couldn't check right now") : String(localized: "Checking...")
        }
        if reading.isAnythingPresent {
            let blocked = store.isProfileInstalled ? String(localized: ", downloads blocked") : ""
            // Apple's figure goes here rather than at the row's end, so it isn't
            // read as what removing them gives back.
            if let bytes = reading.latestBytes {
                return String(localized: "About \(formatStorageBytes(bytes)) (Apple's number)") + blocked
            }
            return String(localized: "On this Mac, size unknown") + blocked
        }
        if store.isProfileInstalled {
            return String(localized: "Removed earlier, downloads blocked")
        }
        return String(localized: "None on this Mac right now")
    }
}

/// What one open confirmation will remove.
struct AppleIntelligenceRemovalPlan: Identifiable {
    let id = UUID()
    let bytes: Int64?
    /// The sets on the Mac when the confirmation opened: all Remove acts on.
    let sets: [AppleIntelligenceModelSet]
    let otherAccounts: [AppleIntelligenceAccount]
    let reading: AppleIntelligenceReading?
}

/// Each set with Apple's figure for it, and the total: what the row's single
/// number is made of.
struct AppleIntelligenceBreakdown: View {
    let reading: AppleIntelligenceReading?

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
            Text("Models on disk")
                .font(AppStyle.Typography.headline)
                .foregroundStyle(AppColors.textPrimary)
            VStack(spacing: 0) {
                ForEach(Array(AppleIntelligenceCatalog.sets.enumerated()), id: \.element.id) { index, set in
                    if index > 0 { InsetCardDivider() }
                    line(set.title, size(for: set), emphasized: false)
                }
                InsetCardDivider()
                line(String(localized: "Total"), total, emphasized: true)
            }
            .background(AppColors.fillSecondary, in: RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous))
        }
    }

    private func line(_ title: String, _ value: String, emphasized: Bool) -> some View {
        HStack(spacing: AppStyle.Spacing.small) {
            Text(title)
                .font(AppStyle.Typography.callout)
                .foregroundStyle(AppColors.textPrimary)
            Spacer(minLength: AppStyle.Spacing.small)
            Text(value)
                .font((emphasized ? AppStyle.Typography.callout.weight(.semibold) : AppStyle.Typography.callout).numbers)
                .foregroundStyle(emphasized ? AppColors.textPrimary : AppColors.textSecondary)
                .monospacedDigit()
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.xSmall)
    }

    private func size(for set: AppleIntelligenceModelSet) -> String {
        guard let item = reading?.sets.first(where: { $0.set.name == set.name }) else { return String(localized: "Checking...") }
        guard item.isPresent else { return String(localized: "None") }
        guard let bytes = item.latestBytes else { return String(localized: "Unknown") }
        return formatBytes(bytes)
    }

    private var total: String {
        guard let reading else { return String(localized: "Checking...") }
        guard reading.isAnythingPresent else { return String(localized: "None") }
        guard let bytes = reading.latestBytes else { return String(localized: "Unknown") }
        return formatBytes(bytes)
    }
}

/// Removing the models switches off features and installs a profile, so the
/// confirmation says both, and names the other accounts that share the models.
struct OverviewAppleIntelligenceConfirmation: View {
    let plan: AppleIntelligenceRemovalPlan
    /// Whether this macOS would accept Download Again for the plan's sets.
    /// Checked when the confirmation opens; it sends nothing (#387).
    var downloadAgainCheck: (() async -> Bool)?
    let onCancel: () -> Void
    let onConfirm: () -> Void

    /// Set once the check says Download Again may fail. A note, never a block.
    @State private var downloadAgainMayFail = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            Text("Remove the Apple Intelligence models?")
                .font(AppStyle.Typography.sectionTitle)
                .foregroundStyle(AppColors.textPrimary)

            // Removed permanently, like simulators and snapshots, so the permanent
            // note leads (CLAUDE.md, #508).
            RemovalNotice(
                tone: .permanent,
                lead: String(localized: "macOS deletes the models permanently. They don't go to the Trash."),
                detail: String(localized: "Download Again gets them back from Apple.")
            )

            // The caution note follows the permanent one (#508).
            if downloadAgainMayFail {
                RemovalNotice(
                    tone: .caution,
                    lead: String(localized: "Download Again may not work on this macOS yet. Removing the profile lets macOS download the models itself.")
                )
            }

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
                AppleIntelligenceBreakdown(reading: plan.reading)
                Text(sizeLine)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                Text("Until you download them again, these stop working:")
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textPrimary)
                ForEach(AppleIntelligenceCatalog.consequences, id: \.self) { line in
                    Text("• " + line)
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !plan.otherAccounts.isEmpty {
                RemovalRowNote(accountsLine)
            }

            RemovalNotice(
                tone: .info,
                lead: String(localized: "macOS asks you to install a profile that stops them downloading again. It's in System Settings > General > Device Management.")
            )

            HStack(spacing: AppStyle.Spacing.xSmall) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Remove Models", action: onConfirm)
                    .buttonStyle(.purge(.destructive))
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(width: 480)
        .task {
            guard let downloadAgainCheck else { return }
            downloadAgainMayFail = !(await downloadAgainCheck())
        }
    }

    /// Under the breakdown, which shows Apple's figure.
    private var sizeLine: String {
        guard plan.bytes != nil else {
            return String(localized: "Apple doesn't say how much space these take. Purge will show what you got back after removing them.")
        }
        return String(localized: "Apple's figure. You'll likely get back less, because macOS already counts some of it as free space. Purge shows what you actually got back.")
    }

    private var accountsLine: String {
        let names = plan.otherAccounts.map { account -> String in
            switch account.usage {
            case .usesAppleIntelligence: return String(localized: "\(account.name) (uses Apple Intelligence)")
            case .off: return account.name
            case .unknown: return String(localized: "\(account.name) (can't tell)")
            }
        }
        return String(localized: "Every account on this Mac shares them: \(names.joined(separator: ", ")).")
    }
}

/// What to try after a removal or a download request failed, then everything
/// macOS answered, with a button that copies it. The row has room for the
/// short reason only, and a report with half an error code can't be acted on
/// (#343).
struct AppleIntelligenceFailureDetails: View {
    let nextSteps: [String]
    /// The Purge and macOS versions, then one line per failed request, as the
    /// service worded them, then what the service logged. Nil when macOS
    /// accepted every request and simply hasn't finished.
    let details: String?
    /// Offers Save Report beside Copy when set (#387).
    var store: AppleIntelligenceModelStore?

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
            if !nextSteps.isEmpty {
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmall) {
                    Text("What you can try")
                        .font(AppStyle.Typography.headline)
                        .foregroundStyle(AppColors.textPrimary)
                    ForEach(Array(nextSteps.enumerated()), id: \.offset) { index, step in
                        Text(verbatim: "\(index + 1). \(step)")
                            .font(AppStyle.Typography.callout)
                            .foregroundStyle(AppColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let details {
                Text("This is everything macOS answered. If you report the problem, copy it into the report.")
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(verbatim: details)
                        .font(AppStyle.Typography.metadata.monospaced())
                        .foregroundStyle(AppColors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
                HStack {
                    Spacer()
                    if let store {
                        AppleIntelligenceReportButton(store: store)
                    }
                    Button(copied ? String(localized: "Copied") : String(localized: "Copy")) {
                        FinderReveal.copyText(details)
                        copied = true
                    }
                    .buttonStyle(.purge(.secondary, size: .small))
                }
            }
        }
        .padding(AppStyle.Spacing.medium)
        .frame(width: 440)
    }
}

/// Saves the fingerprint of this Mac's Apple Intelligence setup as a file to
/// attach to a bug report (#387). It is about 200 KB, too big to paste into an
/// issue. Building it sends nothing to Apple's asset service.
struct AppleIntelligenceReportButton: View {
    @ObservedObject var store: AppleIntelligenceModelStore
    @State private var isPreparing = false

    var body: some View {
        Button(isPreparing ? String(localized: "Preparing...") : String(localized: "Save Report...")) {
            isPreparing = true
            Task { @MainActor in
                let report = await store.makeReport()
                isPreparing = false
                save(report)
            }
        }
        .buttonStyle(.purge(.secondary, size: .small))
        .disabled(isPreparing || store.isBusy)
        .help("Save a file that describes this Mac's Apple Intelligence setup")
    }

    private func save(_ report: AppleIntelligenceFingerprint) {
        let data: Data
        do {
            data = try report.encoded()
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = String(localized: "Apple Intelligence report \(report.fileName)")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            // A folder that can't be written to, or a full disk.
            NSAlert(error: error).runModal()
        }
    }
}

import AppKit
import Combine
import Foundation

/// Owns state and execution for the App Slimming section inside App Uninstaller.
/// Kept as its own observable so scan and thinning progress ticks never re-render
/// unrelated tabs.
@MainActor
final class AppSlimmingStore: ObservableObject {
    @Published var apps: [SlimmableApp] = []
    @Published var selectedIDs: Set<String> = []
    @Published var isScanning = false
    @Published var hasScanned = false
    @Published var isSlimming = false
    @Published var progress: AppSlimmingProgress?
    @Published var pendingPlan: AppSlimmingPlan?
    @Published var report: AppSlimmingReport?

    private var scanTask: Task<Void, Never>?
    private var slimTask: Task<Void, Never>?

    var selectedApps: [SlimmableApp] {
        apps.filter { selectedIDs.contains($0.id) && !$0.isRunning }
    }

    var selectedBytes: Int64 {
        selectedApps.reduce(Int64(0)) { $0 + max(0, $1.reclaimableBytes) }
    }

    var totalReclaimableBytes: Int64 {
        apps.reduce(Int64(0)) { $0 + max(0, $1.reclaimableBytes) }
    }

    func scanIfNeeded() {
        guard AppSlimScanPolicy.isAppleSilicon, !hasScanned, !isScanning, !TestHost.isActive() else { return }
        scan()
    }

    func scan() {
        guard AppSlimScanPolicy.isAppleSilicon, !isSlimming else { return }
        scanTask?.cancel()
        isScanning = true
        scanTask = Task { @MainActor [weak self] in
            let found = await AppSlimScanner.scan()
            guard let self, !Task.isCancelled else { return }
            self.apps = found
            let validIDs = Set(found.filter { !$0.isRunning }.map(\.id))
            self.selectedIDs.formIntersection(validIDs)
            self.hasScanned = true
            self.isScanning = false
        }
    }

    func refreshRunningStates() {
        guard !apps.isEmpty else { return }
        var updated = apps
        var changed = false
        for index in updated.indices {
            let running = AppSlimScanPolicy.isApplicationRunning(at: updated[index].bundleURL)
            if updated[index].isRunning != running {
                updated[index].isRunning = running
                changed = true
                if running {
                    selectedIDs.remove(updated[index].id)
                }
            }
        }
        if changed { apps = updated }
    }

    func toggleSelected(id: String) {
        guard let app = apps.first(where: { $0.id == id }), !app.isRunning else { return }
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    func setAllSelected(_ selected: Bool, ids: [String]) {
        if selected {
            let eligible = ids.filter { id in
                apps.first(where: { $0.id == id })?.isRunning == false
            }
            selectedIDs.formUnion(eligible)
        } else {
            selectedIDs.subtract(ids)
        }
    }

    func quitApp(_ app: SlimmableApp) {
        let targetPath = app.bundleURL.standardizedFileURL.path
        let targetID = app.bundleIdentifier.lowercased()
        for running in NSWorkspace.shared.runningApplications where !running.isTerminated {
            let pathMatch = running.bundleURL?.standardizedFileURL.path == targetPath
            let idMatch = !targetID.isEmpty && running.bundleIdentifier?.lowercased() == targetID
            if pathMatch || idMatch {
                running.terminate()
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            self?.refreshRunningStates()
        }
    }

    func requestSlimming() {
        refreshRunningStates()
        let picked = selectedApps
        guard !picked.isEmpty else { return }
        pendingPlan = AppSlimmingPlan(apps: picked)
    }

    func dismissPlan() {
        pendingPlan = nil
    }

    func confirmSlimming(onComplete: @escaping () -> Void = {}) {
        guard let plan = pendingPlan, !isSlimming else { return }
        pendingPlan = nil
        isSlimming = true
        let targets = plan.apps
        progress = AppSlimmingProgress(
            currentAppName: targets.first?.name ?? "",
            stage: String(localized: "Preparing…"),
            completedCount: 0,
            totalCount: targets.count,
            savedBytes: 0
        )

        slimTask = Task { @MainActor [weak self] in
            let result = await AppSlimmer.slimApps(targets) { [weak self] step in
                Task { @MainActor [weak self] in
                    self?.progress = step
                }
            }
            guard let self else { return }
            let succeededPaths = Set(result.outcomes.filter(\.succeeded).map(\.appPath))
            self.apps.removeAll { succeededPaths.contains($0.id) }
            self.selectedIDs.subtract(succeededPaths)
            self.progress = nil
            self.isSlimming = false
            self.report = result
            onComplete()
        }
    }

    func cancelSlimming() {
        slimTask?.cancel()
    }

    func dismissReport() {
        report = nil
    }
}

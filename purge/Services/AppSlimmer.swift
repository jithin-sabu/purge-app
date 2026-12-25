import Foundation

/// Safely strips Intel slices from Universal app bundles inside a staged copy,
/// verifies code signature and Gatekeeper assessment, moves the original bundle
/// to Trash, and swaps the verified copy into place with rollback on failure.
/// Never invoked by Clean Safe Items or scheduled cleans.
nonisolated enum AppSlimmer {
    static func slimApps(
        _ apps: [SlimmableApp],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        allowedRoots: [URL]? = nil,
        onProgress: @escaping @Sendable (AppSlimmingProgress) -> Void = { _ in }
    ) async -> AppSlimmingReport {
        await Task.detached(priority: .userInitiated) {
            var outcomes: [AppSlimmingOutcome] = []
            var totalSaved: Int64 = 0
            var wasCancelled = false
            let total = apps.count

            for (index, app) in apps.enumerated() {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }
                let appName = app.name
                let savedBefore = totalSaved
                onProgress(AppSlimmingProgress(
                    currentAppName: appName,
                    stage: String(localized: "Preparing…"),
                    completedCount: index,
                    totalCount: total,
                    savedBytes: savedBefore
                ))

                let outcome = slimApp(
                    at: app.bundleURL,
                    appName: appName,
                    home: home,
                    allowedRoots: allowedRoots
                ) { stage in
                    onProgress(AppSlimmingProgress(
                        currentAppName: appName,
                        stage: stage,
                        completedCount: index,
                        totalCount: total,
                        savedBytes: savedBefore
                    ))
                }
                outcomes.append(outcome)
                if outcome.succeeded {
                    totalSaved += max(0, outcome.savedBytes)
                }
                onProgress(AppSlimmingProgress(
                    currentAppName: appName,
                    stage: outcome.succeeded ? String(localized: "Done") : (outcome.errorMessage ?? String(localized: "Skipped")),
                    completedCount: index + 1,
                    totalCount: total,
                    savedBytes: totalSaved
                ))
            }

            return AppSlimmingReport(
                finishedAt: Date(),
                outcomes: outcomes,
                wasCancelled: wasCancelled
            )
        }.value
    }

    static func slimApp(
        at appURL: URL,
        appName: String? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        allowedRoots: [URL]? = nil,
        onStage: @Sendable (String) -> Void = { _ in }
    ) -> AppSlimmingOutcome {
        let std = appURL.standardizedFileURL
        let displayName = appName ?? std.deletingPathExtension().lastPathComponent

        if case .refused(let reason) = AppSlimScanPolicy.isEligibleBundle(
            std,
            home: home,
            allowedRoots: allowedRoots
        ) {
            return AppSlimmingOutcome(
                appName: displayName,
                appPath: std.path,
                thinnedBinaries: 0,
                savedBytes: 0,
                succeeded: false,
                errorMessage: reason
            )
        }

        if AppSlimScanPolicy.isApplicationRunning(at: std) {
            return AppSlimmingOutcome(
                appName: displayName,
                appPath: std.path,
                thinnedBinaries: 0,
                savedBytes: 0,
                succeeded: false,
                errorMessage: String(localized: "App is running. Quit it first.")
            )
        }

        let fm = FileManager.default
        do {
            onStage(String(localized: "Creating a safe copy…"))
            let stagingDir = try fm.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: std,
                create: true
            )
            defer { try? fm.removeItem(at: stagingDir) }

            let stagedAppURL = stagingDir.appendingPathComponent(std.lastPathComponent, isDirectory: true)
            try fm.copyItem(at: std, to: stagedAppURL)

            if Task.isCancelled {
                return AppSlimmingOutcome(
                    appName: displayName,
                    appPath: std.path,
                    thinnedBinaries: 0,
                    savedBytes: 0,
                    succeeded: false,
                    errorMessage: String(localized: "Cancelled")
                )
            }

            onStage(String(localized: "Removing Intel code…"))
            let sealedPlainPaths = CodeResourcesInspector.sealedPlainFilePaths(inAppBundle: stagedAppURL)
            var thinnedCount = 0
            var savedBytes: Int64 = 0

            if let enumerator = fm.enumerator(
                at: stagedAppURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: []
            ) {
                for case let itemURL as URL in enumerator {
                    if Task.isCancelled {
                        return AppSlimmingOutcome(
                            appName: displayName,
                            appPath: std.path,
                            thinnedBinaries: 0,
                            savedBytes: 0,
                            succeeded: false,
                            errorMessage: String(localized: "Cancelled")
                        )
                    }
                    let path = itemURL.path
                    if path.contains("/_CodeSignature/") || itemURL.lastPathComponent == "_CodeSignature" {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                          values.isSymbolicLink != true,
                          values.isRegularFile == true
                    else { continue }

                    let ext = itemURL.pathExtension.lowercased()
                    if !ext.isEmpty && AppSlimScanPolicy.skippedAssetExtensions.contains(ext) {
                        continue
                    }

                    let canonical = itemURL.deletingLastPathComponent()
                        .resolvingSymlinksInPath()
                        .appendingPathComponent(itemURL.lastPathComponent)
                        .standardizedFileURL.path
                    if sealedPlainPaths.contains(canonical) { continue }

                    if let freed = try? MachOFatThinner.thinToArm64InPlace(at: itemURL), freed > 0 {
                        thinnedCount += 1
                        savedBytes += freed
                    }
                }
            }

            guard thinnedCount > 0, savedBytes > 0 else {
                return AppSlimmingOutcome(
                    appName: displayName,
                    appPath: std.path,
                    thinnedBinaries: 0,
                    savedBytes: 0,
                    succeeded: false,
                    errorMessage: String(localized: "No removable Intel code found.")
                )
            }

            onStage(String(localized: "Verifying signature and Gatekeeper…"))
            guard verifyCodeSignatureAndGatekeeper(at: stagedAppURL.path) else {
                return AppSlimmingOutcome(
                    appName: displayName,
                    appPath: std.path,
                    thinnedBinaries: 0,
                    savedBytes: 0,
                    succeeded: false,
                    errorMessage: String(localized: "Signature verification failed. The original app was kept.")
                )
            }

            if AppSlimScanPolicy.isApplicationRunning(at: std) {
                return AppSlimmingOutcome(
                    appName: displayName,
                    appPath: std.path,
                    thinnedBinaries: 0,
                    savedBytes: 0,
                    succeeded: false,
                    errorMessage: String(localized: "App opened during slimming. The original app was kept.")
                )
            }

            onStage(String(localized: "Replacing app and moving original to Trash…"))
            var trashedURL: NSURL?
            try fm.trashItem(at: std, resultingItemURL: &trashedURL)
            do {
                try fm.moveItem(at: stagedAppURL, to: std)
            } catch {
                if let backupPath = trashedURL?.path {
                    try? fm.moveItem(atPath: backupPath, toPath: std.path)
                }
                throw error
            }

            return AppSlimmingOutcome(
                appName: displayName,
                appPath: std.path,
                thinnedBinaries: thinnedCount,
                savedBytes: savedBytes,
                succeeded: true,
                errorMessage: nil
            )
        } catch {
            return AppSlimmingOutcome(
                appName: displayName,
                appPath: std.path,
                thinnedBinaries: 0,
                savedBytes: 0,
                succeeded: false,
                errorMessage: error.localizedDescription
            )
        }
    }

    private static func verifyCodeSignatureAndGatekeeper(at appPath: String) -> Bool {
        let codesign = ProcessRunner.run(
            executablePath: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", appPath],
            timeout: 120
        )
        guard codesign?.succeeded == true else { return false }

        let spctl = ProcessRunner.run(
            executablePath: "/usr/sbin/spctl",
            arguments: ["--assess", "--type", "execute", appPath],
            timeout: 120
        )
        return spctl?.succeeded == true
    }
}

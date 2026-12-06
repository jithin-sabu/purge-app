import Foundation

/// Filters a leftover scan into the rows the removed-app review sheet shows
/// (issue #65). Lives outside `RemovedAppWatchPolicy` so the background agent
/// can share that policy file without compiling uninstall models.
enum RemovedAppReviewFiltering {
    /// Never the bundle (it has already left), never a leftover another installed
    /// app also claims. `appGroupClaims` holds the app groups the survivors list
    /// in their entitlements.
    ///
    /// A row the scan left unticked stays unticked: a scripts folder with files
    /// in it (#352), or a catalog dot folder.
    ///
    /// Only identifier-anchored matches inside the home folder start ticked. This
    /// review opens unprompted from a record another process could have written, so
    /// anything outside home (`/Library/LaunchDaemons`, shared Application Support)
    /// is listed but left for the user to tick. Those are the paths that can need
    /// the administrator helper, and it must never act on a default choice here.
    nonisolated static func reviewItems(
        from scanned: [UninstallItem],
        owner: InstalledApp,
        survivors: [InstalledApp],
        appGroupClaims: AppGroupClaims,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [UninstallItem] {
        let homePrefix = home.standardizedFileURL.path + "/"
        return scanned.compactMap { item in
            guard item.category != .bundle else { return nil }
            let sharedWith = AppUninstallScanPolicy.claimant(
                forLeftoverName: item.path.lastPathComponent,
                category: item.category,
                ownerID: owner.id,
                among: survivors,
                appGroupClaims: appGroupClaims,
                path: item.path
            )
            guard sharedWith == nil else { return nil }
            var reviewed = item
            reviewed.isSelected = item.isSelected
                && item.matchReason.isHighConfidence
                && item.path.standardizedFileURL.path.hasPrefix(homePrefix)
            return reviewed
        }
    }
}

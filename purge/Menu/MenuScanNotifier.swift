import UserNotifications

/// Surfaces the outcome of a menu-initiated scan (and its follow-up clean) as a
/// user notification. Used only when the status item is off screen — e.g. an
/// auto-hiding menu bar — so feedback never disappears with the bar. The junk
/// result carries a Clean action that routes through the same safe-clean path
/// as the menu's "Clean Safe Files".
enum MenuScanNotifier {
    static let categoryIdentifier = "purge.menuScan.result"
    static let cleanActionIdentifier = "purge.menuScan.clean"

    /// Registers the result category + Clean action. Idempotent; safe to call
    /// on every launch.
    static func configure() {
        let clean = UNNotificationAction(
            identifier: cleanActionIdentifier,
            title: String(localized: "Clean Safe Files"),
            options: []
        )
        let category = UNNotificationCategory(
            identifier: categoryIdentifier,
            actions: [clean],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    static func notifyScanResult(readyBytes bytes: Int64) async {
        // The tests run in a hosted copy of the app, which has the user's own
        // permission to notify. A menu clean a test runs must not post a banner
        // on their Mac, or ask for that permission (#183).
        guard !TestHost.isActive() else { return }
        guard await ScheduledCleanupNotifier.requestAuthorizationIfNeeded() else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Scan complete")
        if bytes > 0 {
            content.body = String(localized: "\(formatBytes(bytes)) ready to clean.")
            content.categoryIdentifier = categoryIdentifier
        } else {
            content.body = String(localized: "You're all clear.")
        }
        content.sound = .default
        await deliver(content)
    }

    /// The line under "Moved … to Trash", with how many items stayed, as the Clean
    /// Safe Junk shortcut says it. A build cache in use counts as one.
    static func cleanedBody(failedCount: Int) -> String {
        String(localized: "Empty the trash to reclaim the space.") + IntentRouter.CleanOutcome.failureNote(failedCount)
    }

    static func notifyCleaned(bytesMovedToTrash bytes: Int64, failedCount: Int) async {
        guard !TestHost.isActive() else { return }
        guard await ScheduledCleanupNotifier.requestAuthorizationIfNeeded() else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Moved \(formatBytes(bytes)) to Trash")
        content.body = cleanedBody(failedCount: failedCount)
        content.sound = .default
        await deliver(content)
    }

    /// What the notification's clean says when nothing moved, or nil when there is
    /// nothing to say. A failure comes first: it can hide a build cache that stayed.
    static func nothingMovedMessage(for summary: PurgeStore.ScheduledCleaningSummary) -> String? {
        if summary.failed {
            return String(localized: "The clean couldn't finish, so nothing was moved. Try again in a moment.")
        }
        if summary.movedNothingWithCacheInUse {
            return String(localized: "Nothing moved. Something safe to clean was in use, or Purge couldn't check it.")
        }
        return nil
    }

    static func notifyNothingMoved(_ message: String) async {
        guard !TestHost.isActive() else { return }
        guard await ScheduledCleanupNotifier.requestAuthorizationIfNeeded() else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Clean Safe Files")
        content.body = message
        content.sound = .default
        await deliver(content)
    }

    private static func deliver(_ content: UNMutableNotificationContent) async {
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        _ = await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            UNUserNotificationCenter.current().add(request) { _ in cont.resume() }
        }
    }
}

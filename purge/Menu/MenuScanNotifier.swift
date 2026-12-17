import UserNotifications

/// Surfaces the outcome of a menu-initiated scan (and its follow-up clean) as a
/// user notification. Used only when the status item is off screen — e.g. an
/// auto-hiding menu bar — so feedback never disappears with the bar. The junk
/// result carries a Clean action that routes through the same safe-clean path
/// as the menu's "Clean Safe Files".
enum MenuScanNotifier {
    static let categoryIdentifier = "purge.menuScan.result"
    static let cleanActionIdentifier = "purge.menuScan.clean"

    // Bootstrap also calls configure() after the model publishes its initial setting.
    private static var registeredPermanent: Bool?

    /// Registers the result category + Clean action. Idempotent; safe to call
    /// on every launch.
    static func configure(permanently requested: Bool? = nil) {
        let permanently = requested ?? registeredPermanent ?? false
        guard !TestHost.isActive(), registeredPermanent != permanently else { return }
        registeredPermanent = permanently
        let clean = UNNotificationAction(
            identifier: cleanActionIdentifier,
            title: permanently ? String(localized: "Delete permanently") : String(localized: "Clean Safe Files"),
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

    static func notifyCleaned(bytes: Int64, permanently: Bool) async {
        guard !TestHost.isActive() else { return }
        guard await ScheduledCleanupNotifier.requestAuthorizationIfNeeded() else { return }
        let content = UNMutableNotificationContent()
        if permanently {
            content.title = String(localized: "Deleted \(formatBytes(bytes)) permanently")
        } else {
            content.title = String(localized: "Moved \(formatBytes(bytes)) to Trash")
            content.body = String(localized: "Empty the trash to reclaim the space.")
        }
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

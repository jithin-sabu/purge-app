import Combine
import Foundation

/// Tells macOS that Purge is busy while a scan or a clean runs (#643). Once other
/// windows cover Purge, App Nap lowers its priority and slows its timers, so a scan
/// left in the background took far longer than one in view. The Mac may still go to
/// sleep when nobody uses it.
@MainActor
final class AppNapGuard {
    private var busy: Set<Int> = []
    /// Ends by itself when released, so a store that goes away mid-scan leaves no
    /// hold behind.
    private var activity: NSObjectProtocol?
    private var watching: [AnyCancellable] = []

    /// Whether macOS is being asked to leave Purge at full speed.
    var isHolding: Bool { activity != nil }
    /// Called with each change to `isHolding`. Only tests set it.
    var onChange: ((Bool) -> Void)?

    /// Holds App Nap off while any of `flags` is true. Each flag's own value is used,
    /// because `@Published` sends it before the property holds it.
    func watch(_ flags: [AnyPublisher<Bool, Never>]) {
        watching = flags.enumerated().map { index, flag in
            flag.removeDuplicates().sink { [weak self] isBusy in
                self?.set(index, isBusy)
            }
        }
    }

    private func set(_ flag: Int, _ isBusy: Bool) {
        if isBusy { busy.insert(flag) } else { busy.remove(flag) }
        if busy.isEmpty {
            guard let activity else { return }
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
            onChange?(false)
        } else if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Scanning or cleaning"
            )
            onChange?(true)
        }
    }
}

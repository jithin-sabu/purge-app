import AppKit
import Foundation
import Testing
@testable import Purge

/// The test host is a real app with a window on the user's screen. While it showed
/// the whole app, a click in it scanned the real disk, wrote the real defaults and
/// moved a real app to the Trash.
@MainActor
@Suite("Nothing on screen in the test host can act on the user's Mac")
struct TestHostWindowTests {
    @Test func theWindowShowsOnlyTheNotice() async throws {
        var window: NSWindow?
        for _ in 0..<100 {
            window = NSApp.windows.first { $0.isVisible && $0.title == "Purge test run" }
            if window?.frameAutosaveName == "" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let shown = try #require(window)
        // Purge's own window can't be this narrow.
        #expect(shown.frame.width < AppWindowLayout.width)
        // macOS would save its frame in the real defaults.
        #expect(shown.frameAutosaveName == "")
        // Other tests make windows with Purge's name and never show them.
        #expect(MainWindowLocator.appWindow(in: NSApp.windows.filter(\.isVisible)) == nil)
    }

    @Test func theMenusHaveNoneOfPurgesCommands() throws {
        let menu = try #require(NSApp.mainMenu)
        let titles = menu.items.flatMap { $0.submenu?.items ?? [] }.map(\.title)
        #expect(!titles.isEmpty)
        for command in ["Scan Everything", "Uninstall Purge…", "Settings…", "Check for Updates…"] {
            #expect(!titles.contains(command))
        }
    }

    @Test func theSharedStoreKeepsItsFiguresOutOfTheRealDefaults() {
        #expect(AppEnvironment.store.defaults === TestHost.defaults)
        #expect(TestHost.defaults !== UserDefaults.standard)
    }

    /// `PurgeApp.init` runs before any test and fills in settings that are missing.
    @Test func launchFillsInSettingsOutsideTheRealDefaults() {
        #expect(TestHost.defaults.object(forKey: StartupPreferenceStore.showMenuBarIconKey) != nil)
        // Missing there on every Mac, also one where Purge is set up.
        #expect(TestHost.defaults.object(forKey: FirstRunGate.firstSeenAtKey) != nil)
    }

    /// Never call the shared router's own actions here. If this gate broke, they
    /// would scan and clean the real disk.
    @Test func shortcutsAndFinderRequestsAreRefused() {
        #expect(IntentRouter.takesRequests(onboardingCompleted: true, environment: [:]))
        #expect(!IntentRouter.takesRequests(onboardingCompleted: false, environment: [:]))
        #expect(!IntentRouter.takesRequests(onboardingCompleted: true))
    }
}

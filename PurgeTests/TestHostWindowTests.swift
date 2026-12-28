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
            // Other tests make windows with the same name and never show them.
            window = MainWindowLocator.appWindow(in: NSApp.windows.filter(\.isVisible))
            if window?.title == "Purge test run" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let shown = try #require(window)
        #expect(shown.title == "Purge test run")
        // Purge's own window can't be this narrow.
        #expect(shown.frame.width < AppWindowLayout.width)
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
        #expect(AppEnvironment.store.defaults !== UserDefaults.standard)
    }
}

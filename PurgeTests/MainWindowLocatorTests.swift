import AppKit
import Foundation
import Testing
@testable import Purge

/// Covers the "Open Purge" menu item, which silently did nothing whenever the
/// app's window was closed or parked on another Space.
@MainActor
@Suite("MainWindowLocator finds the app window in every state")
struct MainWindowLocatorTests {

    /// `.titled` alone let Sparkle's update window or an alert stand in for
    /// Purge's own window (#183).
    @Test
    func otherTitledWindowsAreNotTheAppWindow() {
        #expect(!MainWindowLocator.isAppWindow(WindowFixtures.titledWindow()))
        #expect(!MainWindowLocator.isAppWindow(WindowFixtures.titledPanel()))
        let appWindow = WindowFixtures.appWindow()
        let windows: [NSWindow] = [WindowFixtures.titledWindow(), WindowFixtures.titledPanel(), appWindow]
        #expect(MainWindowLocator.appWindow(in: windows) === appWindow)
    }

    @Test
    func noAppWindowYieldsNil() {
        let windows: [NSWindow] = [
            WindowFixtures.statusBarStyleWindow(),
            WindowFixtures.menuBarPanel(),
        ]
        #expect(MainWindowLocator.appWindow(in: windows) == nil)
    }

    /// SwiftUI sets `primary` and `fullScreenNone` on this window (observed mask
    /// 66048). Revealing it must add a bit, not replace the mask.
    @Test
    func prepareForRevealPreservesExistingCollectionBehavior() {
        let window = WindowFixtures.appWindow()
        window.collectionBehavior = [.primary, .fullScreenNone]

        MainWindowLocator.prepareForReveal(window)

        #expect(window.collectionBehavior.contains(.moveToActiveSpace))
        #expect(window.collectionBehavior.contains(.primary))
        #expect(window.collectionBehavior.contains(.fullScreenNone))
    }
}

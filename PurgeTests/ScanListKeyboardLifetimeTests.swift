import AppKit
import Combine
import SwiftUI
import Testing
@testable import Purge

/// How long a tab's keys last. The controller and the closures it runs used to
/// keep each other alive, so every visit to the Uninstaller or Dev Tools left
/// its rows in memory until Purge quit. Return ticks a row and ⌘⌫ opens its
/// delete sheet, so these also check that a list that has gone does nothing,
/// and that the keys only ever act on the rows on screen.
///
/// The app has one key monitor, and other suites can put lists of their own on
/// it at any moment. So these only look at the list in their own window, and
/// press a key in the same step that finds it there.
@MainActor
@Suite("Scan list keys end with their list", .serialized)
struct ScanListKeyboardLifetimeTests {
    private let suite = ThrowawayDefaults()
    private let own = OwnWindow()

    @Test func aControllerWhoseListIsGoneDoesNothing() {
        let controller = ScanListKeyboardController()
        controller.rowVisibilityOverride = { _ in true }
        var acted = 0
        let act: (String) -> Bool = { _ in acted += 1; return true }
        var handlers: ScanListKeyHandlers? = ScanListKeyHandlers()
        controller.update(
            rows: [["a"], ["b"]],
            actions: ScanListKeyActions<String>(
                toggle: act, trash: act, previewURL: { _ in acted += 1; return nil },
                copyURLs: { _ in acted += 1; return [] }, stillExists: act,
                expand: act, collapse: act, openGroup: act, closeGroup: act
            ),
            isBlocked: { false },
            in: handlers!
        )
        controller.highlight("a")
        #expect(controller.perform(.toggle, isRepeat: false))
        #expect(acted == 1)
        #expect(controller.isBlocked == !FirstRunGate.hasCompletedOnboarding)

        handlers = nil
        let everyKey: [ScanListKey] = [
            .up, .down, .left, .right, .openGroup, .closeGroup, .space, .toggle, .trash, .copy,
        ]
        for key in everyKey {
            #expect(!controller.perform(key, isRepeat: false))
        }
        controller.orderDidChange(to: ["b"])
        #expect(acted == 1)
        #expect(controller.highlight.id == AnyHashable("a"))
        #expect(controller.isBlocked)
    }

    /// Tabs crossfade, so the new one appears before the old one disappears.
    /// While both are there the keys go to the new tab only. Back on the first
    /// tab, whose rows changed meanwhile, they act on its new rows.
    @Test func theKeysFollowTheTabOnScreen() async {
        let model = KeyTabModel(rows: ["one": ["old"], "two": ["c", "d"]])
        let window = open(KeyTabHost(model: model))
        defer { window.tearDown() }
        #expect(await press(.down, .toggle, once: { rowIsOnScreen("old") }))
        #expect(model.acted == ["one tick old"])

        model.acted = []
        model.mounted = ["one", "two"]
        #expect(await press(.down, .toggle, .trash, once: { rowIsOnScreen("c") }))
        #expect(model.gone.isEmpty)
        // The old tab's late goodbye does not take the keys from the new one.
        model.mounted = ["two"]
        #expect(await eventually { model.gone == ["one"] })
        #expect(await press(.toggle, once: { rowIsOnScreen("c") }))
        #expect(model.acted == ["two tick c", "two trash c", "two tick c"])

        model.rows["one"] = ["new"]
        model.acted = []
        model.mounted = ["two", "one"]
        #expect(await eventually { rowIsOnScreen("new") })
        model.mounted = ["one"]
        #expect(await eventually { model.gone == ["one", "two"] })
        #expect(await press(.down, .toggle, .trash, once: { rowIsOnScreen("new") }))
        #expect(model.acted == ["one tick new", "one trash new"])
    }

    /// The same views leave the window and return, and then the window closes
    /// and opens with other rows, as in menu bar mode.
    @Test func aListThatComesBackActsOnItsRowsNow() async {
        let model = KeyTabModel(rows: ["one": ["a", "b"]])
        let window = open(KeyTabHost(model: model))
        defer { window.tearDown() }
        #expect(await press(.down, once: { rowIsOnScreen("a") }))

        window.takeContentOut()
        #expect(showing == nil)
        window.putContentBack()
        #expect(await press(.toggle, once: { rowIsOnScreen("a") }))
        #expect(model.acted == ["one tick a"])

        window.close()
        model.rows["one"] = ["z"]
        model.acted = []
        window.open()
        #expect(await press(.down, .toggle, .trash, once: { rowIsOnScreen("z") }))
        #expect(model.acted == ["one tick z", "one trash z"])
    }

    /// Ten visits to each real tab leave no controller behind. On every visit
    /// Return ticks the first row, and after it no key does anything.
    @Test(arguments: RealTab.allCases)
    fileprivate func tenVisitsLeaveNothingBehind(_ tab: RealTab) async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        store.hasFullDiskAccess = false
        tab.fill(store)
        let shown = ShownTab()
        let window = open(RealTabHost(shown: shown).environmentObject(store).defaultAppStorage(suite.defaults))
        defer { window.tearDown() }

        var visits: [WeakController] = []
        for visit in 1...10 {
            shown.tab = tab
            #expect(await press(.down, .toggle, once: {
                guard firstRowIsOnScreen, let showing else { return false }
                visits.append(WeakController(showing))
                return true
            }), "visit \(visit)")
            guard visits.count == visit else { return }
            #expect(tab.tickedCount(store) == 1, "visit \(visit)")
            #expect(await press(.toggle, once: { firstRowIsOnScreen }))

            shown.tab = nil
            #expect(await eventually { visits[visit - 1].controller?.window == nil })
            #expect(showing == nil)
            for key in [ScanListKey.down, .toggle, .trash] {
                #expect(visits[visit - 1].controller?.perform(key, isRepeat: false) != true)
            }
            #expect(tab.tickedCount(store) == 0)
        }
        #expect(await eventually { visits.allSatisfy { $0.controller == nil } },
                "\(visits.filter { $0.controller != nil }.count) of 10 still alive")
    }

    /// The Uninstaller keeps one controller per section for as long as the tab
    /// is open, while the list under it is built again on each switch.
    @Test func theUninstallerSectionsKeepTheirKeys() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        store.hasFullDiskAccess = false
        RealTab.uninstaller.fill(store)
        let shown = ShownTab()
        shown.tab = .uninstaller
        let window = open(RealTabHost(shown: shown).environmentObject(store).defaultAppStorage(suite.defaults))
        defer { window.tearDown() }
        var apps: ScanListKeyboardController?
        #expect(await press(.down, .toggle, once: {
            apps = showing
            return firstRowIsOnScreen
        }))
        #expect(store.selectedAppIDs.count == 1)

        store.uninstallSection = .leftovers
        #expect(await press(.down, .toggle, once: { showing !== apps && firstRowIsOnScreen }))
        #expect(store.orphanSelectedIDs.count == 1)
        // The apps' controller is still there, but its list is not.
        #expect(await eventually { apps?.perform(.down, isRepeat: false) == false })
        #expect(store.selectedAppIDs.count == 1)

        store.selectedAppIDs = []
        store.installedApps = [RealTab.app(77)]
        store.uninstallSection = .installedApps
        #expect(await press(.down, .toggle, once: { showing === apps && firstRowIsOnScreen }))
        #expect(store.selectedAppIDs == [RealTab.app(77).id])
        #expect(store.orphanSelectedIDs.count == 1)
    }

    // MARK: - Helpers

    private func open(_ view: some View) -> OffscreenWindow {
        let window = OffscreenWindow(view)
        own.window = window.window
        return window
    }

    /// The controller the monitor hands this window's keys to.
    private var showing: ScanListKeyboardController? {
        guard let current = ScanListKeyMonitor.shared.current as? ScanListKeyboardController,
              let window = current.window, window === own.window else { return nil }
        return current
    }

    /// Waits until `ready`, then presses the keys before anything else can run.
    /// True when a list used every one of them.
    private func press(_ keys: ScanListKey..., once ready: () -> Bool) async -> Bool {
        var used = false
        let wasReady = await eventually {
            guard ready(), let showing else { return false }
            used = keys.allSatisfy { showing.perform($0, isRepeat: false) }
            return true
        }
        return wasReady && used
    }

    private func rowIsOnScreen(_ id: String) -> Bool {
        showing?.anchors.isMostlyVisible(AnyHashable(id)) ?? false
    }

    private var firstRowIsOnScreen: Bool {
        guard let showing, let first = showing.rows.first?.first else { return false }
        return showing.anchors.isMostlyVisible(first)
    }
}

@MainActor
private final class OwnWindow {
    weak var window: NSWindow?
}

private final class WeakController {
    weak var controller: ScanListKeyboardController?
    init(_ controller: ScanListKeyboardController) { self.controller = controller }
}

/// A real window, far off every screen and never active.
@MainActor
private final class OffscreenWindow {
    let window = NSWindow(
        contentRect: NSRect(x: -9_000, y: -9_000, width: 1_000, height: 700),
        styleMask: [.borderless], backing: .buffered, defer: false
    )
    private let content: NSView

    init(_ view: some View) {
        content = NSHostingView(rootView: view)
        window.isReleasedWhenClosed = false
        window.contentView = content
        open()
    }

    func open() { window.orderBack(nil) }
    func close() { window.close() }
    func takeContentOut() { window.contentView = nil }
    func putContentBack() { window.contentView = content }

    /// A closed window keeps its views, and with them a list that would still
    /// be the current one in the next test.
    func tearDown() {
        takeContentOut()
        close()
    }
}

// MARK: - A small tab

@MainActor
private final class KeyTabModel: ObservableObject {
    /// The tabs in the window. Two of them, while one fades into the other.
    @Published var mounted = ["one"]
    @Published var rows: [String: [String]]
    /// What the keys did, as "tab verb row".
    var acted: [String] = []
    /// The tabs that have disappeared.
    var gone: [String] = []

    init(rows: [String: [String]]) { self.rows = rows }
}

private struct KeyTabHost: View {
    @ObservedObject var model: KeyTabModel

    var body: some View {
        ZStack {
            ForEach(model.mounted, id: \.self) { KeyTab(name: $0, model: model) }
        }
        .frame(width: 400, height: 300)
    }
}

/// Wired the way the Uninstaller is: the view's `@State` owns the controller,
/// and the actions call the view's own functions.
private struct KeyTab: View {
    let name: String
    @ObservedObject var model: KeyTabModel
    @State private var keyboard = ScanListKeyboardController()

    private var rows: [String] { model.rows[name] ?? [] }

    var body: some View {
        VStack {
            ForEach(rows, id: \.self) { row in
                Text(verbatim: row).frame(width: 200, height: 30).scanListRow(row, in: keyboard)
            }
        }
        .scanListKeyboard(
            keyboard,
            rows: rows.map { [$0] },
            actions: ScanListKeyActions(
                toggle: { act("tick", $0) },
                trash: { act("trash", $0) },
                previewURL: { _ in nil },
                copyURLs: { _ in [] },
                stillExists: { rows.contains($0) }
            ),
            isBlocked: { false }
        )
        .onDisappear { model.gone.append(name) }
    }

    private func act(_ verb: String, _ row: String) -> Bool {
        model.acted.append("\(name) \(verb) \(row)")
        return true
    }
}

// MARK: - The app's own tabs

@MainActor
private final class ShownTab: ObservableObject {
    @Published var tab: RealTab?
}

private struct RealTabHost: View {
    @ObservedObject var shown: ShownTab
    @EnvironmentObject private var store: PurgeStore

    var body: some View {
        ZStack {
            switch shown.tab {
            case .appCaches:
                AppCachesView(items: $store.cacheItems, isLoading: false, scanPhase: .idle, usesExternalScrollContainer: true)
            case .devTools:
                DevToolsView(isLoading: false, scanPhase: .idle, usesExternalScrollContainer: true)
            case .largeFiles:
                LargeFilesView(isLoading: false, onScan: {}, searchQuery: .constant(""))
            case .uninstaller:
                UninstallView()
            case nil:
                Color.clear
            }
        }
        .frame(width: 1_000, height: 700)
    }
}

/// The four scan tabs with one row each, at paths that never existed.
private enum RealTab: CaseIterable {
    case appCaches, devTools, largeFiles, uninstaller

    @MainActor private static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("purge-key-lifetime-\(UUID().uuidString)", isDirectory: true)

    @MainActor static func app(_ number: Int) -> InstalledApp {
        InstalledApp(
            name: "Key Test \(number)", bundleURL: folder.appendingPathComponent("Key Test \(number).app"),
            bundleID: "com.purgetest.keys\(number)", bundleSizeBytes: 5_000_000, isRunning: false
        )
    }

    @MainActor func fill(_ store: PurgeStore) {
        let path = Self.folder.appendingPathComponent("com.purgetest.keys")
        let day = Date(timeIntervalSinceNow: -9_000_000)
        let info = SafetyInfo(level: .safe, headline: "Cache", explanation: "", recoverySteps: "", reinstallCommand: nil)
        switch self {
        case .appCaches:
            store.cacheItems = [CacheItem(
                definitionKey: nil,
                location: CacheLocation(path: path, sizeBytes: 5_000_000, lastModified: day, folderName: path.lastPathComponent),
                appName: "Key Test", safetyInfo: info, gitStatus: .clean
            )]
        case .devTools:
            let artifact = ProjectCacheArtifact(
                kind: DeletableArtifactKind.allCases[0], path: path.appendingPathComponent("artifact"), projectRoot: path,
                sizeBytes: 5_000_000, lastModified: day, isSelected: false, safetyInfo: info,
                reinstallSafety: .reinstallable, gitStatus: .clean, checkFirstReason: nil
            )
            store.projectGroups = [ProjectGroup(displayName: "Key Test", rootPath: path, inferredTypes: [], artifacts: [artifact])]
        case .largeFiles:
            store.largeFiles = [LargeFile(path: path, sizeBytes: 900_000_000, lastUsed: day, category: .video)]
        case .uninstaller:
            store.installedApps = [Self.app(1)]
            store.orphanLeftovers = [UninstallItem(
                path: path, sizeBytes: 1, category: .caches, safetyInfo: info, matchReason: .bundleID, isSelected: false
            )]
        }
    }

    @MainActor func tickedCount(_ store: PurgeStore) -> Int {
        switch self {
        case .appCaches: store.scanSelection.cacheIDs.count
        case .devTools: store.scanSelection.artifactIDs.count
        case .largeFiles: store.largeFileSelection.ids.count
        case .uninstaller: store.selectedAppIDs.count
        }
    }
}

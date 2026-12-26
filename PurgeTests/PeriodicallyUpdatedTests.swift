import AppKit
import SwiftUI
import Testing
@testable import Purge

/// The clock behind "Scanned 5m ago" in the page header. Hosted in a window that is
/// off every screen and never shown.
@MainActor
@Suite("The page header's clock", .serialized)
struct PeriodicallyUpdatedTests {
    @MainActor
    private final class Log {
        var dates: [Date] = []
        var texts: [String] = []
        var scannedAt: Date?
        /// Frames of an animation running beside the clock.
        var frames = 0
        /// Times the clock's content was measured.
        var measures = 0
    }

    /// Lays out its one child and counts how often it is asked for a size.
    private struct CountingLayout: Layout {
        let log: Log

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            MainActor.assumeIsolated { log.measures += 1 }
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: proposal)
        }
    }

    private func show(_ view: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 980, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: view)
        window.orderBack(nil)
        return window
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
    }

    /// Nothing but the clock changes here: no store, no state. The scan's age starts
    /// at the first draw, a second short of the next text, so a slow test run can't
    /// get past the change before it looks.
    @Test
    func theAgoTextMovesByItself() async {
        let log = Log()
        let window = show(PeriodicallyUpdated(interval: .milliseconds(50)) { now in
            let scannedAt = log.scannedAt ?? now.addingTimeInterval(-59)
            let _ = log.scannedAt = scannedAt
            let text = compactAgoText(from: scannedAt, to: now)
            let _ = log.texts.append(text)
            Text(verbatim: text)
        })
        defer { close(window) }

        #expect(await eventually { Set(log.texts).count >= 2 })
    }

    @Test
    func everyTickBringsALaterTime() async {
        let log = Log()
        let window = show(PeriodicallyUpdated(interval: .milliseconds(20)) { now in
            let _ = log.dates.append(now)
            Text(verbatim: now.description)
        })
        defer { close(window) }

        #expect(await eventually { log.dates.count >= 5 })
        #expect(log.dates == log.dates.sorted())
        #expect(Set(log.dates).count >= 5)
    }

    /// The clock's task holds the content, so the content going away shows that the
    /// task ended with the view.
    @Test
    func theClockStopsWithItsView() async {
        var log: Log? = Log()
        weak let released = log
        let window = show(PeriodicallyUpdated(interval: .milliseconds(20)) { [log] now in
            let _ = log?.dates.append(now)
            Text(verbatim: now.description)
        })
        log = nil
        #expect(await eventually { (released?.dates.count ?? 0) >= 3 })

        close(window)
        #expect(await eventually { released == nil })
    }

    // MARK: - Cost

    /// An animation beside the clock costs its content nothing.
    @Test
    func anAnimationBesideItNeitherRebuildsNorMeasuresIt() async {
        let log = Log()
        let window = show(VStack {
            PeriodicallyUpdated(interval: .seconds(3600)) { now in
                let _ = log.dates.append(now)
                CountingLayout(log: log) { Text(verbatim: "Scanned 5m ago") }
            }
            TimelineView(.animation) { _ in
                let _ = log.frames += 1
                Text(verbatim: "Scanning")
            }
        })
        defer { close(window) }

        // The first frames settle the window.
        #expect(await eventually { log.frames >= 30 })
        log.dates = []
        log.measures = 0
        log.frames = 0
        #expect(await eventually { log.frames >= 60 })
        #expect(log.dates.isEmpty)
        #expect(log.measures == 0)
    }

    /// The case above is cheap with a `TimelineView` too. The header was laid out again
    /// on each frame only in the whole window, and every time only in the first window
    /// of a launch, which a hosted test can't count on. So this reads what the window
    /// is made of.
    @Test
    func theWindowHoldsNoPeriodicTimeline() {
        let window = String(reflecting: ContentView.Body.self)
        #expect(window.contains("PeriodicallyUpdated"))
        #expect(!window.contains("PeriodicTimelineSchedule"))
    }

    // MARK: - The header's buttons

    private struct HeaderButton: Equatable {
        let label: String
        let isEnabled: Bool
    }

    /// The buttons as VoiceOver and a click see them, top to bottom.
    private func buttons(in window: NSWindow, named names: String...) -> [HeaderButton] {
        var found: [HeaderButton] = []
        func visit(_ element: Any, depth: Int) {
            guard depth < 60, let object = element as? NSObject,
                  object.responds(to: #selector(NSAccessibilityProtocol.accessibilityRole)) else { return }
            // SwiftUI's elements answer the protocol's calls without declaring it.
            let node = unsafeBitCast(object, to: NSAccessibilityProtocol.self)
            if node.accessibilityRole() == .button, let label = node.accessibilityLabel(),
               names.contains(where: { label.hasPrefix($0) }) {
                found.append(HeaderButton(label: label, isEnabled: node.isAccessibilityEnabled()))
            }
            node.accessibilityChildren()?.forEach { visit($0, depth: depth + 1) }
        }
        if let content = window.contentView { visit(content, depth: 0) }
        return found
    }

    private static let accessibilityTreeKey = "AXEnhancedUserInterface" as NSString

    /// What VoiceOver sets when it starts. SwiftUI builds no accessibility tree without
    /// it. It holds for the whole app, so the caller puts back what was there.
    private func setAccessibilityTree(on: Bool) {
        (NSApplication.shared as NSObject).perform(
            Selector(("accessibilitySetValue:forAttribute:")), with: on as NSNumber, with: Self.accessibilityTreeKey
        )
    }

    private var isAccessibilityTreeOn: Bool {
        let value = (NSApplication.shared as NSObject)
            .perform(Selector(("accessibilityAttributeValue:")), with: Self.accessibilityTreeKey)?.takeUnretainedValue()
        return (value as? NSNumber)?.boolValue ?? false
    }

    /// The header's buttons twice: on their own, and in the clock with an hour to go.
    /// Whatever the first shows, the second has to show at that same moment.
    private struct TwoHeaders: View {
        @EnvironmentObject private var store: PurgeStore
        let tab: PurgeStore.Tab

        private var bar: some View {
            PageHeaderActionBar(
                tab: tab,
                scanSelection: store.scanSelection,
                largeFileSelection: store.largeFileSelection
            )
        }

        var body: some View {
            VStack {
                bar
                PeriodicallyUpdated(interval: .seconds(3600)) { _ in bar }
            }
        }
    }

    /// Waits for the plain header to show `isEnabled`, then reads the other one with no wait.
    private func bothTurn(_ isEnabled: Bool, _ names: String..., in window: NSWindow) async -> Bool {
        func now() -> [HeaderButton] { names.flatMap { buttons(in: window, named: $0) } }
        guard await eventually({ now().first?.isEnabled == isEnabled }) else { return false }
        let shown = now()
        return shown.count == 2 && shown[0] == shown[1]
    }

    /// A clean or a scan that starts between two ticks must not leave a button that
    /// removes files looking ready.
    @Test
    func theCleanButtonsFollowTheStoreBetweenTicks() async throws {
        let wasOn = isAccessibilityTreeOn
        setAccessibilityTree(on: true)
        defer { setAccessibilityTree(on: wasOn) }
        let folder = "com.purge.test.header-clock-\(UUID().uuidString).ShipIt"
        let row = CacheItem(
            definitionKey: folder,
            location: CacheLocation(
                path: URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
                    .appendingPathComponent("Library/Caches/\(folder)", isDirectory: true),
                sizeBytes: 1_000_000,
                lastModified: .distantPast,
                folderName: folder
            ),
            appName: folder,
            safetyInfo: SafetyInfo(level: .safe, headline: folder, explanation: "", recoverySteps: "", reinstallCommand: nil),
            gitStatus: .clean
        )
        let scans = FakeScans()
        scans.hasAccess = true
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        store.requestScan(.cachesAndDevTools)
        try #require(await eventually {
            store.isSettled(.appCaches) && store.isSettled(.devTools) && !store.scanQueue.isRunning
                && !store.isEnrichingGeneral && !store.isEnrichingDeveloper
        })
        store.cacheItems = [row]

        // The Overview: Clean Safe Items, which waits for scans too.
        let overview = show(TwoHeaders(tab: .overview).environmentObject(store).environmentObject(DiskSummaryStore()))
        defer { close(overview) }
        #expect(await bothTurn(true, "Clean Safe Items", in: overview))
        store.isScanningGeneral = true
        #expect(await bothTurn(false, "Clean Safe Items", in: overview))
        store.isScanningGeneral = false
        #expect(await bothTurn(true, "Clean Safe Items", in: overview))
        store.isDeleting = true
        #expect(await bothTurn(false, "Clean Safe Items", in: overview))
        #expect(await bothTurn(false, "Scan Everything", in: overview))
        store.isDeleting = false
        #expect(await bothTurn(true, "Clean Safe Items", in: overview))

        // App Caches: Clean Selected, and Scan.
        let caches = show(TwoHeaders(tab: .appCaches).environmentObject(store).environmentObject(DiskSummaryStore()))
        defer { close(caches) }
        #expect(await bothTurn(false, "Clean Selected", in: caches))
        store.setCacheSelected(id: row.id, isSelected: true)
        #expect(await bothTurn(true, "Clean Selected", in: caches))
        store.isDeleting = true
        #expect(await bothTurn(false, "Clean Selected", in: caches))
        store.isDeleting = false
        #expect(await bothTurn(true, "Clean Selected", in: caches))
    }
}

import AppKit
import Combine
import SwiftUI
import Testing
@testable import Purge

/// App Caches and Large Files built every row in the list on every change, on
/// screen or not. `ScanListRowStack` makes each one a single row, so only the rows
/// on screen are built. These host the real tabs in a window that never shows, and
/// check that nothing is lost by it: every row is there in order, a row grows when
/// a caption lands, rows still come and go, and what a row shows is what a clean takes.
///
/// The rows are made up. No path here exists, and nothing reads the disk.
@MainActor
@Suite("Scan lists build only the rows on screen", .serialized)
struct ScanListRowBuildTests {
    private static let home = "/nonexistent/ScanListRowBuildTests"

    // MARK: - Rows

    private static func safety(_ title: String, _ level: SafetyLevel = .safe) -> SafetyInfo {
        SafetyInfo(level: level, headline: title, explanation: "Rebuilt when needed.", recoverySteps: "", reinstallCommand: nil)
    }

    /// Bigger comes first, so row `index` of a list is item `index`.
    private static func bytes(_ index: Int) -> Int64 { Int64(1_000 - index) * 1_000_000 }

    private static func cache(
        _ index: Int, hasCaption: Bool = false, level: SafetyLevel = .safe, bytes: Int64? = nil
    ) -> CacheItem {
        let name = "com.example.app\(index)"
        return CacheItem(
            definitionKey: nil,
            location: CacheLocation(
                path: URL(fileURLWithPath: "\(home)/Library/Caches/\(name)"),
                sizeBytes: bytes ?? Self.bytes(index), lastModified: .distantPast, folderName: name
            ),
            appName: "App \(index)",
            safetyInfo: safety("App \(index)", level),
            reinstallSafety: hasCaption ? .missingLockfile : .notApplicable,
            gitStatus: .clean
        )
    }

    private static func file(_ index: Int) -> LargeFile {
        LargeFile(
            path: URL(fileURLWithPath: "\(home)/Movies/clip\(index).mov"),
            sizeBytes: bytes(index), lastUsed: .distantPast, category: .video
        )
    }

    // MARK: - Building rows

    /// A row that starts with an `if`, as every scan row does.
    private struct BranchingRow: View {
        let index: Int
        let onBuild: (Int) -> Void

        var body: some View {
            let _ = onBuild(index)
            if index.isMultiple(of: 2) {
                Text(verbatim: "Row \(index)")
            } else {
                Text(verbatim: "Row \(index)").padding(4)
            }
        }
    }

    @Test func aListBuildsOnlyTheRowsOnScreen() {
        var built = Set<Int>()
        let list = HostedList(List {
            ForEach(0..<500, id: \.self) { index in
                ScanListRowStack { BranchingRow(index: index) { built.insert($0) } }
            }
        })
        defer { list.close() }

        #expect(list.rowCount == 500)
        #expect(!built.isEmpty)
        #expect(built.count < 100, "built \(built.count) of 500 rows")
    }

    /// The views themselves, by type: what each long `ForEach` draws starts with
    /// the stack. An `if` or a `switch` around it brings the slow list back.
    @Test func theLongListsWrapTheirRows() throws {
        let caches = ForEachRoot.all(in: AppCachesView.Body.self)
        #expect(!caches.isEmpty)
        #expect(caches.allSatisfy { $0.view == "Purge.ScanListRowStack" }, "\(caches.map(\.view))")

        let file = try #require(ForEachRoot.all(in: LargeFilesView.Body.self).first { $0.content.contains(".LargeFileRow") })
        #expect(file.view == "Purge.ScanListRowStack")
    }

    /// Every built row observes the selection, so its observers count the rows
    /// the real tabs build. Left out where Combine's own storage can't be read.
    @Test(.enabled(if: Observers.canCount))
    func theTabsBuildOnlyTheRowsOnScreen() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        store.cacheItems = (0..<300).map { Self.cache($0) }
        store.largeFiles = (0..<300).map(Self.file)

        let caches = HostedList(CachesTab(), store: store, defaults: scans.defaults)
        defer { caches.close() }
        let files = HostedList(FilesTab(), store: store, defaults: scans.defaults)
        defer { files.close() }
        #expect(caches.rowCount == 301)
        #expect(files.rowCount == 301)

        for change in ["shown", "store changed", "row ticked"] {
            if change == "store changed" { store.objectWillChange.send() }
            if change == "row ticked" {
                store.setCacheSelected(id: store.cacheItems[1].id, isSelected: true)
                store.setLargeFileSelected(id: store.largeFiles[1].id, isSelected: true)
            }
            try? await Task.sleep(for: .milliseconds(50))
            let cacheRows = Observers.count(store.scanSelection.objectWillChange)
            let fileRows = Observers.count(store.largeFileSelection.objectWillChange)
            #expect((5..<100).contains(cacheRows), "\(change): \(cacheRows) App Caches rows")
            #expect((5..<100).contains(fileRows), "\(change): \(fileRows) Large Files rows")
        }
    }

    // MARK: - Nothing lost

    @Test func appCachesDrawsLiveAndSavedRowsInOrder() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        let items = (0..<120).map { Self.cache($0) }
        // Every third row is still the last scan's.
        store.cacheItems = items.enumerated().filter { $0.offset % 3 != 0 }.map(\.element)
        store.lastScanRows.cacheItems = items

        let list = HostedList(CachesTab(), store: store, defaults: scans.defaults)
        defer { list.close() }
        #expect(await eventually { list.everyRow() == items.map(\.id) })

        // The scan finds the rest: the rows turn live in place.
        store.cacheItems = items
        #expect(await eventually { list.everyRow() == items.map(\.id) })
        #expect(list.rowCount == items.count + 1)
    }

    @Test func largeFilesDrawsEveryRowInOrder() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        store.largeFiles = (0..<120).map(Self.file)

        let list = HostedList(FilesTab(), store: store, defaults: scans.defaults)
        defer { list.close() }
        #expect(await eventually { list.everyRow() == store.largeFiles.map(\.id) })
    }

    @Test func aRowGrowsWhenItsCaptionLandsAndShrinksBack() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        store.cacheItems = (0..<60).map { Self.cache($0) }
        let list = HostedList(CachesTab(), store: store, defaults: scans.defaults)
        defer { list.close() }
        let height = list.height(ofRow: 1)

        store.cacheItems[1] = Self.cache(1, hasCaption: true)
        #expect(await eventually { list.height(ofRow: 1) > height })
        #expect(list.height(ofRow: 0) == height)

        store.cacheItems[1] = Self.cache(1)
        #expect(await eventually { list.height(ofRow: 1) == height })
    }

    @Test func rowsLandAndLeaveInPlace() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        store.cacheItems = stride(from: 0, to: 80, by: 2).map { Self.cache($0) }
        let list = HostedList(CachesTab(), store: store, defaults: scans.defaults)
        defer { list.close() }

        store.cacheItems += stride(from: 1, to: 50, by: 2).map { Self.cache($0) }
        #expect(await eventually { list.rowCount == 66 })
        #expect(await eventually { list.everyRow() == store.cacheItems.sorted { $0.sizeBytes > $1.sizeBytes }.map(\.id) })

        store.cacheItems.removeAll { $0.appName.hasSuffix("4") }
        #expect(await eventually { list.rowCount == store.cacheItems.count + 1 })
        #expect(await eventually { list.everyRow() == store.cacheItems.sorted { $0.sizeBytes > $1.sizeBytes }.map(\.id) })
    }

    /// Whether the rows on screen stay put when others land above them is up to
    /// macOS, and differs between versions. The stack around a row changes nothing
    /// about it: a list without it, as these were, ends up on the same row.
    @Test func rowsLandingAboveMoveTheListAsTheyDidWithoutTheStack() async {
        for start in [CGFloat(0), 700] {
            let model = PlacedRows()
            let bare = HostedList(PlacedList(model: model, isStacked: false))
            defer { bare.close() }
            let stacked = HostedList(PlacedList(model: model, isStacked: true))
            defer { stacked.close() }
            for list in [bare, stacked] { list.scroll(to: start) }
            #expect(await eventually { bare.topRow == stacked.topRow }, "at \(start)")

            for change in [Array(-6..<200), Array(-6..<200).filter { $0 % 7 != 0 }] {
                model.rows = change
                #expect(await eventually { bare.rowCount == change.count && stacked.rowCount == change.count })
                #expect(await eventually { bare.topRow == stacked.topRow },
                        "at \(start), \(change.count) rows: \(bare.topRow) without the stack, \(stacked.topRow) with it")
            }
        }
    }

    private final class PlacedRows: ObservableObject {
        @Published var rows = Array(0..<200)
    }

    private struct PlacedList: View {
        @ObservedObject var model: PlacedRows
        let isStacked: Bool

        // Two whole lists: an `if` inside the `ForEach` would undo the stack.
        var body: some View {
            if isStacked {
                List {
                    ForEach(model.rows, id: \.self) { index in
                        ScanListRowStack { BranchingRow(index: index) { _ in } }.listRowSeparator(.hidden)
                    }
                }
            } else {
                List {
                    ForEach(model.rows, id: \.self) { index in
                        BranchingRow(index: index) { _ in }.listRowSeparator(.hidden)
                    }
                }
            }
        }
    }

    /// Rows are built as they scroll in, from an index into the list. Once the
    /// list shrank, a row built late must not read past its new end.
    @Test func scrollingAListThatJustShrankIsSafe() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        store.cacheItems = (0..<200).map { Self.cache($0) }
        store.largeFiles = (0..<200).map(Self.file)
        let lists = [
            HostedList(CachesTab(), store: store, defaults: scans.defaults),
            HostedList(FilesTab(), store: store, defaults: scans.defaults),
        ]
        defer { lists.forEach { $0.close() } }

        lists.forEach { $0.scroll(to: 2_000) }
        store.cacheItems.removeLast(195)
        store.largeFiles.removeLast(195)
        // No turn of the run loop in between.
        for list in lists {
            for y in stride(from: CGFloat(3_000), through: 9_000, by: 500) { list.scroll(to: y) }
        }
        #expect(await eventually { lists.map(\.rowCount) == [6, 6] })
    }

    @Test func aFinishedScanScrollsToTheFirstRow() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        store.cacheItems = (0..<200).map { Self.cache($0) }
        let phase = Phase()
        let list = HostedList(CachesTab(phase: phase), store: store, defaults: scans.defaults)
        defer { list.close() }

        list.scroll(to: 3_000)
        #expect(list.offset > 1_000)
        phase.value = .completed
        #expect(await eventually { list.offset < 1 })
    }

    // MARK: - What a row shows is what a clean takes

    /// A tick, the row's badge, Select All and the count on the clean button all
    /// change in one step: nothing is ever drawn with only some of them changed.
    /// The pictures are compared with a list built from scratch from the same store,
    /// which can't hold anything old.
    @Test func ticksBadgesAndCountsChangeInOneStep() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        store.cacheItems = (0..<40).map { Self.cache($0) }
        store.largeFiles = (0..<40).map(Self.file)

        func cachesList() -> HostedList { HostedList(WithCleanButton(tab: .appCaches), store: store, defaults: scans.defaults) }
        func filesList() -> HostedList { HostedList(WithCleanButton(tab: .largeFiles), store: store, defaults: scans.defaults) }

        await expectOneStep(cachesList, "a tick") { store.setCacheSelected(id: store.cacheItems[1].id, isSelected: true) }
        await expectOneStep(cachesList, "a ticked row turns Check First") { store.cacheItems[1] = Self.cache(1, level: .medium) }
        await expectOneStep(cachesList, "Select All") { store.setAllCachesSelected(true, ids: store.cacheItems.map(\.id)) }
        await expectOneStep(cachesList, "the tick goes") { store.setCacheSelected(id: store.cacheItems[1].id, isSelected: false) }

        await expectOneStep(filesList, "a tick") { store.setLargeFileSelected(id: store.largeFiles[1].id, isSelected: true) }
        await expectOneStep(filesList, "Select All") { store.setAllLargeFilesSelected(true, ids: store.largeFiles.map(\.id)) }
        await expectOneStep(filesList, "the tick goes") { store.setLargeFileSelected(id: store.largeFiles[1].id, isSelected: false) }
    }

    /// A tick belongs to its file, not to its place: after rows land, leave and
    /// change places, the ticks are still on the rows a clean would take.
    @Test func ticksStayOnTheirRowsWhileTheListChanges() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        store.cacheItems = (0..<40).map { Self.cache($0) }
        store.largeFiles = (0..<40).map(Self.file)
        store.setCacheSelected(id: store.cacheItems[2].id, isSelected: true)
        store.setLargeFileSelected(id: store.largeFiles[2].id, isSelected: true)
        let caches = HostedList(WithCleanButton(tab: .appCaches), store: store, defaults: scans.defaults)
        defer { caches.close() }
        let files = HostedList(WithCleanButton(tab: .largeFiles), store: store, defaults: scans.defaults)
        defer { files.close() }

        let changes: [(name: String, apply: () -> Void)] = [
            ("the first row leaves", { store.cacheItems.removeFirst(); store.largeFiles.removeFirst() }),
            ("rows land above", {
                store.cacheItems += (100..<102).map { Self.cache($0, bytes: 2_000_000_000 + Int64($0)) }
                store.largeFiles.insert(contentsOf: store.largeFiles.suffix(2), at: 0)
                store.largeFiles.removeLast(2)
            }),
            ("rows change places", {
                store.cacheItems[0] = Self.cache(1, bytes: 995_500_000)
                store.largeFiles.swapAt(0, 3)
            }),
            ("a saved row shows", { store.lastScanRows.cacheItems = [Self.cache(50, bytes: 3_000_000_000)] }),
            ("the scan finds it", { store.cacheItems.append(Self.cache(50, bytes: 3_000_000_000)) }),
        ]
        for change in changes {
            change.apply()
            await expect(caches, matchesAFresh: WithCleanButton(tab: .appCaches), of: store, scans, change.name)
            await expect(files, matchesAFresh: WithCleanButton(tab: .largeFiles), of: store, scans, change.name)
        }
        #expect(store.scanSelection.cacheIDs == [Self.cache(2).id])
        #expect(store.largeFileSelection.ids == [Self.file(2).id])
    }

    /// A row that can't be picked now, Claude's disk while Claude is open, has its
    /// checkbox off, and gets a live one only once the scan offers it.
    @Test func aHeldRowGetsALiveCheckboxOnlyOnceOffered() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = Self.store(scans)
        let image = URL(fileURLWithPath: "\(Self.home)/rootfs.img")
        let info = Self.safety("Claude's disk", .medium)
        let hold = CoworkVMImageScanPolicy.Hold(
            image: image, sizeBytes: 9_000_000_000, lastModified: .distantPast, reason: .claudeRunning, safetyInfo: info
        )
        let tool = DevTool(
            definitionKey: "cowork", toolName: "Claude's disk", paths: [image], sizeBytes: 9_000_000_000, isDetected: true, safetyInfo: info
        )
        store.devTools = [tool]
        let list = HostedList(WithCleanButton(tab: .devTools), store: store, defaults: scans.defaults)
        defer { list.close() }
        await expect(list, matchesAFresh: WithCleanButton(tab: .devTools), of: store, scans, "the disk is offered")
        let offered = list.picture()

        store.devTools = []
        store.coworkVMImageHold = hold
        await expect(list, matchesAFresh: WithCleanButton(tab: .devTools), of: store, scans, "the disk is held")
        #expect(list.picture() != offered)

        store.coworkVMImageHold = nil
        store.devTools = [tool]
        #expect(await eventually { list.picture() == offered })
    }

    /// `change` is drawn at once: every picture on the way is the one before it or
    /// the one a new list draws after it.
    private func expectOneStep(
        _ makeList: () -> HostedList, _ name: String, sourceLocation: SourceLocation = #_sourceLocation, change: () -> Void
    ) async {
        let list = makeList()
        defer { list.close() }
        let check = makeList()
        defer { check.close() }
        #expect(await eventually { list.picture() == check.picture() }, "before \(name)", sourceLocation: sourceLocation)
        let before = list.picture()

        change()
        var drawn: [Data] = []
        for _ in 0..<8 {
            drawn.append(list.picture())
            try? await Task.sleep(for: .milliseconds(3))
        }
        let fresh = makeList()
        defer { fresh.close() }
        #expect(await eventually { list.picture() == fresh.picture() }, "\(name) left something old", sourceLocation: sourceLocation)
        let after = list.picture()
        #expect(before != after, "\(name) drew nothing", sourceLocation: sourceLocation)
        #expect(drawn.allSatisfy { $0 == before || $0 == after }, "\(name) was drawn in parts", sourceLocation: sourceLocation)
    }

    private func expect(
        _ list: HostedList, matchesAFresh view: some View, of store: PurgeStore, _ scans: FakeScans, _ name: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let fresh = HostedList(view, store: store, defaults: scans.defaults)
        defer { fresh.close() }
        // From the top: some versions of macOS keep the rows on screen where they
        // are when others land above them, and a new list starts at the first row.
        let isSame = await eventually {
            list.scroll(to: 0)
            fresh.scroll(to: 0)
            return list.picture() == fresh.picture()
        }
        #expect(isSame, "\(name): \(list.difference(from: fresh))", sourceLocation: sourceLocation)
        #expect(await eventually { list.everyRow() == fresh.everyRow() }, "\(name): the order", sourceLocation: sourceLocation)
    }

    // MARK: - Hosting

    private static func store(_ scans: FakeScans) -> PurgeStore {
        scans.hasAccess = true
        scans.defaults.set(SafetyFilter.all.rawValue, forKey: SafetyFilter.appCachesKey)
        scans.defaults.set(SafetyFilter.all.rawValue, forKey: SafetyFilter.devToolsKey)
        return scans.makeStore()
    }

    private final class Phase: ObservableObject {
        @Published var value: PurgeStore.ScanPhase = .idle
    }

    private struct CachesTab: View {
        @EnvironmentObject var store: PurgeStore
        @ObservedObject var phase = Phase()
        var body: some View {
            AppCachesView(items: $store.cacheItems, isLoading: false, scanPhase: phase.value, usesExternalScrollContainer: true)
        }
    }

    private struct FilesTab: View {
        var body: some View { LargeFilesView(isLoading: false, onScan: {}, searchQuery: .constant("")) }
    }

    /// A tab under the page header's buttons, which show the selected count.
    private struct WithCleanButton: View {
        @EnvironmentObject var store: PurgeStore
        let tab: PurgeStore.Tab

        var body: some View {
            VStack(spacing: 0) {
                PageHeaderActionBar(tab: tab, scanSelection: store.scanSelection, largeFileSelection: store.largeFileSelection)
                    .frame(height: 44)
                switch tab {
                case .appCaches: CachesTab()
                case .devTools: DevToolsView(isLoading: false, scanPhase: .idle, usesExternalScrollContainer: true)
                case .largeFiles: FilesTab()
                case .overview, .uninstaller, .settings, .about: EmptyView()
                }
            }
        }
    }
}

/// A list in a window that is never shown, with animations off.
@MainActor
private final class HostedList {
    private let window: NSWindow

    init(_ view: some View) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.transaction {
            $0.animation = nil
            $0.disablesAnimations = true
        })
        window.layoutIfNeeded()
    }

    convenience init(_ view: some View, store: PurgeStore, defaults: UserDefaults) {
        self.init(view.environmentObject(store).defaultAppStorage(defaults))
    }

    func close() { window.contentView = nil }

    private var table: NSTableView? { window.contentView.flatMap { Self.views(NSTableView.self, in: $0).first } }

    var rowCount: Int { table?.numberOfRows ?? 0 }
    var offset: CGFloat { table?.visibleRect.minY ?? 0 }
    func height(ofRow row: Int) -> CGFloat { table?.rect(ofRow: row).height ?? 0 }
    /// The row at the top of what is on screen.
    var topRow: Int { table.map { $0.row(at: NSPoint(x: 10, y: $0.visibleRect.minY + 1)) } ?? -1 }

    /// What a failed comparison shows: the place, the size and how much of the picture.
    func difference(from other: HostedList) -> String {
        let (a, b) = (picture(), other.picture())
        let changed = a.count == b.count ? zip(a, b).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) } : -1
        return "\(changed) of \(a.count) bytes differ, offset \(offset) and \(other.offset), "
            + "\(rowCount) and \(other.rowCount) rows, first rows \(everyRow().prefix(4)) and \(other.everyRow().prefix(4))"
    }

    func scroll(to y: CGFloat) {
        table?.scroll(NSPoint(x: 0, y: y))
        window.layoutIfNeeded()
    }

    /// The window as drawn now.
    func picture() -> Data {
        guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return Data() }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let pixels = bitmap.bitmapData else { return Data() }
        return Data(bytes: pixels, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    /// The id of every row, top to bottom, read off the rows' keyboard anchors
    /// while scrolling through the list. Ask again until it holds: rows that just
    /// landed or left take a moment to reach their place.
    func everyRow() -> [String] {
        var ids: [String] = []
        var y: CGFloat = 0
        while let table {
            scroll(to: y)
            let mounted = Self.views(ScanRowAnchorView.self, in: table)
                .map { (y: $0.convert($0.bounds, to: table).minY, id: Self.id(of: $0)) }
                .sorted { $0.y < $1.y }
            for row in mounted where !ids.contains(row.id) { ids.append(row.id) }
            let end = table.frame.height - table.visibleRect.height
            if y >= end { break }
            y = min(y + table.visibleRect.height / 2, end)
        }
        scroll(to: 0)
        return ids
    }

    private static func id(of anchor: ScanRowAnchorView) -> String {
        guard let id = Mirror(reflecting: anchor).descendant("rowID") as? AnyHashable else { return "no id" }
        return "\(id.base)"
    }

    private static func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        if let match = view as? T { return [match] }
        return view.subviews.flatMap { views(type, in: $0) }
    }
}

/// Reads how many subscribers a Combine publisher holds. There is no public
/// count, so `canCount` first checks the reading against a known one.
@MainActor
private enum Observers {
    static let canCount: Bool = {
        let publisher = ObservableObjectPublisher()
        let subscribers = (0..<7).map { _ in publisher.sink {} }
        return count(publisher) == subscribers.count
    }()

    static func count(_ publisher: ObservableObjectPublisher) -> Int {
        largestCollection(in: publisher, depth: 0)
    }

    private static func largestCollection(in value: Any, depth: Int) -> Int {
        guard depth < 8 else { return 0 }
        var mirror: Mirror? = Mirror(reflecting: value)
        var largest = 0
        while let current = mirror {
            switch current.displayStyle {
            case .set, .collection, .dictionary: return current.children.count
            default: break
            }
            for child in current.children {
                largest = max(largest, largestCollection(in: child.value, depth: depth + 1))
            }
            mirror = current.superclassMirror
        }
        return largest
    }
}

/// What a `ForEach` inside a view draws for each element, read from the view's type.
private struct ForEachRoot {
    /// The whole type of one element's content.
    let content: String
    /// Its outermost view, under the modifiers put on it.
    let view: String

    static func all(in type: Any.Type) -> [ForEachRoot] {
        let name = String(reflecting: type)
        var found: [ForEachRoot] = []
        var rest = name[...]
        while let start = rest.range(of: "SwiftUI.ForEach<") {
            rest = rest[start.upperBound...]
            guard let content = genericArguments(rest).last else { continue }
            found.append(ForEachRoot(content: content, view: outermostView(content)))
        }
        return found
    }

    private static func outermostView(_ type: String) -> String {
        for wrapper in ["SwiftUI.ModifiedContent<", "SwiftUI.IDView<"] where type.hasPrefix(wrapper) {
            let arguments = genericArguments(type.dropFirst(wrapper.count))
            return arguments.first.map(outermostView) ?? type
        }
        return String(type.prefix { $0 != "<" })
    }

    /// The arguments of a generic type, from just after its `<`.
    private static func genericArguments(_ text: Substring) -> [String] {
        var arguments: [String] = []
        var current = ""
        var depth = 0
        var previous: Character = " "
        for character in text {
            switch character {
            case "<", "(": depth += 1
            case ")": depth -= 1
            case ">" where previous != "-":
                if depth == 0 { return arguments + [current] }
                depth -= 1
            case "," where depth == 0:
                arguments.append(current)
                current = ""
                previous = character
                continue
            default: break
            }
            if !(current.isEmpty && character == " ") { current.append(character) }
            previous = character
        }
        return arguments
    }
}

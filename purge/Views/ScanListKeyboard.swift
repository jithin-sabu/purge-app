import AppKit
import Combine
import SwiftUI

// Finder-style keys in the scan lists (#96).
//
// Each scan tab owns one `ScanListKeyboardController`. The tab hands it its
// rows in display order and what each key does to a row; the controller keeps
// the highlight, moves it, keeps it in view and runs the key's action. One
// app-wide key monitor feeds the controller of the tab that is showing.
//
// The highlight is not the selection: moving it never ticks a row. It lives in
// its own observable, like `ScanSelection` and `LargeFileSelection`, so a move
// redraws the rows and never the List itself, whose redraw reverts the scroll.
// Rows are kept in view by asking the row's own AppKit view to scroll itself
// visible, never through ScrollViewReader (see `LargeFilesView.resultsList`).

// The two classes here hold row ids as `AnyHashable` and are not generic. A
// generic class's deinit crashed the Swift 6.3 optimizer in CI's Release build
// (swiftlang/swift#90150: generic class, MainActor default isolation, a macOS
// 13 target). Tabs still pass their own id types; `ScanListKeyActions` and the
// modifiers below convert at the edge.

/// Which row of a scan list is current. Observed only by the rows.
@MainActor
final class ScanHighlight: ObservableObject {
    @Published var id: AnyHashable?
    /// Whether the ring shows on the current row. Like a browser's
    /// `:focus-visible`, it shows once a list key is pressed and hides on the
    /// next click: a click still makes its row current, without the ring.
    @Published var showsRing = false
}

/// What the keys do to a row of one tab. Every action returns whether it acted;
/// a refusal beeps, as Finder does.
@MainActor
struct ScanListKeyActions<ID: Hashable> {
    /// Return or X.
    var toggle: (ID) -> Bool
    /// ⌘⌫. Opens the row's confirm sheet, on the route its tab already uses.
    var trash: (ID) -> Bool
    /// Space. Nil means there is nothing to preview.
    var previewURL: (ID) -> URL?
    /// ⌘C. The paths to copy, largest first; empty beeps.
    var copyURLs: (ID) -> [URL]
    /// Whether the row is still in the scan results at all, as opposed to only
    /// hidden by a filter or search. A row that left them, as after a trash,
    /// hands the highlight to the next row. A saved row from the last scan
    /// still exists: a filter that hides it clears the highlight instead.
    var stillExists: (ID) -> Bool
    /// The group a nested row sits in, for ← and for a group that closes.
    var parent: (ID) -> ID? = { _ in nil }
    /// → in a list: open the group. False when the row is no closed group.
    var expand: (ID) -> Bool = { _ in false }
    /// ← in a list: close the group. False when the row is no open group.
    var collapse: (ID) -> Bool = { _ in false }
    /// ⌘↓ and ⌘↑ in the grid: open or close the group's tray.
    var openGroup: (ID) -> Bool = { _ in false }
    var closeGroup: (ID) -> Bool = { _ in false }
    /// True in the Uninstaller's grid, where ← and → step through the tiles.
    var arrowsStepSideways = false
}

extension ScanListKeyActions {
    /// The same actions on `AnyHashable` row ids, as the controller keeps them.
    /// An id of another type matches no row.
    func erased() -> ScanListKeyActions<AnyHashable> {
        let row: (AnyHashable) -> ID? = { $0.base as? ID }
        return ScanListKeyActions<AnyHashable>(
            toggle: { row($0).map(toggle) ?? false },
            trash: { row($0).map(trash) ?? false },
            previewURL: { row($0).flatMap(previewURL) },
            copyURLs: { row($0).map(copyURLs) ?? [] },
            stillExists: { row($0).map(stillExists) ?? false },
            parent: { row($0).flatMap(parent).map(AnyHashable.init) },
            expand: { row($0).map(expand) ?? false },
            collapse: { row($0).map(collapse) ?? false },
            openGroup: { row($0).map(openGroup) ?? false },
            closeGroup: { row($0).map(closeGroup) ?? false },
            arrowsStepSideways: arrowsStepSideways
        )
    }
}

/// What the app-wide monitor needs from the controller of the tab that shows.
@MainActor
protocol ScanListKeyResponder: AnyObject {
    /// The window the list is in, or nil while no row is on screen.
    var window: NSWindow? { get }
    /// True while a sheet, review, clean or alert owns the window.
    var isBlocked: Bool { get }
    func perform(_ key: ScanListKey, isRepeat: Bool) -> Bool
}

/// What the keys do in one list, for as long as that list is mounted.
///
/// The closures hold the tab's view, and that view's `@State` owns the
/// controller. While the controller kept them itself, neither was ever freed:
/// each visit to the Uninstaller left all its rows behind. So the list's
/// modifier owns this, and the controller only looks at it.
@MainActor
final class ScanListKeyHandlers {
    fileprivate var actions: ScanListKeyActions<AnyHashable>?
    fileprivate var isBlocked: () -> Bool = { true }
}

@MainActor
final class ScanListKeyboardController: ScanListKeyResponder {
    typealias RowID = AnyHashable

    let highlight = ScanHighlight()
    let anchors = ScanRowAnchorRegistry()

    private(set) var rows: [[RowID]] = []
    private var order: [RowID] = []
    private var orderSet: Set<RowID> = []
    /// Weak, so once the list is gone every key does nothing.
    private weak var handlers: ScanListKeyHandlers?
    private var actions: ScanListKeyActions<RowID>? { handlers?.actions }
    /// The order the highlight was last reconciled against.
    private var reconciledOrder: [RowID] = []

    /// Answers "is this row on screen" in place of the anchors. Only tests set
    /// it, since no row views exist there.
    var rowVisibilityOverride: ((RowID) -> Bool)?

    private func isRowOnScreen(_ id: RowID) -> Bool {
        rowVisibilityOverride?(id) ?? anchors.isOnScreen(id)
    }

    var window: NSWindow? { anchors.window }

    var isBlocked: Bool { (handlers?.isBlocked() ?? true) || !FirstRunGate.hasCompletedOnboarding }

    /// Called from the tab's body with the rows as drawn now. The caller keeps
    /// `handlers`, which holds the closures from here on.
    func update<ID: Hashable>(
        rows: [[ID]], actions: ScanListKeyActions<ID>, isBlocked: @escaping () -> Bool, in handlers: ScanListKeyHandlers
    ) {
        update(erasedRows: rows.map { $0.map(AnyHashable.init) }, actions: actions.erased(), isBlocked: isBlocked, in: handlers)
    }

    func update(
        erasedRows rows: [[RowID]], actions: ScanListKeyActions<RowID>, isBlocked: @escaping () -> Bool,
        in handlers: ScanListKeyHandlers
    ) {
        handlers.actions = actions
        handlers.isBlocked = isBlocked
        self.handlers = handlers
        self.rows = rows
        let order = rows.flatMap { $0 }
        if order != self.order {
            self.order = order
            orderSet = Set(order)
        }
    }

    /// A click on a row makes it the current one, without the ring. No scroll:
    /// it is on screen.
    func highlight<ID: Hashable>(_ id: ID) {
        highlightRow(AnyHashable(id))
    }

    private func highlightRow(_ id: RowID) {
        if highlight.showsRing { highlight.showsRing = false }
        guard highlight.id != id else { return }
        highlight.id = id
        followWithPreview(id)
    }

    /// The list appeared with this order.
    func orderDidAppear(_ order: [RowID]) {
        reconciledOrder = order
    }

    /// The list's order changed: a filter, a search, a scan, a trash, a group.
    func orderDidChange(to newOrder: [RowID]) {
        let oldOrder = reconciledOrder
        reconciledOrder = newOrder
        guard let current = highlight.id, let actions else { return }
        let next = ScanListHighlight.reconciled(
            current,
            oldOrder: oldOrder,
            newOrder: newOrder,
            stillExists: actions.stillExists,
            parent: actions.parent
        )
        guard next != current else { return }
        highlight.id = next
        guard let next else {
            if QuickLookPreview.isVisible { QuickLookPreview.close() }
            return
        }
        anchors.requestScroll(to: next, from: nil, direction: nil)
        followWithPreview(next)
    }

    func perform(_ key: ScanListKey, isRepeat: Bool) -> Bool {
        let used = performKey(key, isRepeat: isRepeat)
        // Any key the list used shows the ring on the current row, the one a
        // click made current included.
        if used, highlight.id != nil, !highlight.showsRing { highlight.showsRing = true }
        return used
    }

    private func performKey(_ key: ScanListKey, isRepeat: Bool) -> Bool {
        guard let actions else { return false }
        // A current row scrolled out of sight counts as none, for every key:
        // nothing ticks, trashes, previews or copies a row the user can't see.
        // A click makes its row current without the ring, so after a scroll
        // the user may not know which row that is.
        let current = highlight.id.flatMap { orderSet.contains($0) && isRowOnScreen($0) ? $0 : nil }

        switch key {
        case .up:
            return move(.up, from: current)
        case .down:
            return move(.down, from: current)
        case .left, .right:
            if let current {
                if key == .right, actions.expand(current) { return true }
                if key == .left {
                    if actions.collapse(current) { return true }
                    if !actions.arrowsStepSideways, let parent = actions.parent(current), orderSet.contains(parent) {
                        moveHighlight(to: parent, from: current, direction: .up)
                        return true
                    }
                }
            }
            if actions.arrowsStepSideways { return move(key == .left ? .left : .right, from: current) }
            // Nothing to open or close: swallow the key so the List underneath
            // doesn't act on it, but only when a row is current.
            return current != nil
        case .openGroup, .closeGroup:
            guard let current else { return false }
            guard !isRepeat else { return true }
            let acted = key == .openGroup ? actions.openGroup(current) : actions.closeGroup(current)
            if !acted { NSSound.beep() }
            return true
        case .space:
            // Holding Space must not close the preview its first press opened.
            guard !isRepeat else { return QuickLookPreview.isVisible || current != nil }
            if QuickLookPreview.isVisible {
                QuickLookPreview.close()
                return true
            }
            guard let current else { return false }
            if let url = actions.previewURL(current) {
                QuickLookPreview.show(url: url)
            } else {
                NSSound.beep()
            }
            return true
        case .toggle:
            guard let current else { return false }
            guard !isRepeat else { return true }
            if !actions.toggle(current) { NSSound.beep() }
            return true
        case .trash:
            guard let current else { return false }
            guard !isRepeat else { return true }
            QuickLookPreview.close()
            if !actions.trash(current) { NSSound.beep() }
            return true
        case .copy:
            guard let current else { return false }
            guard !isRepeat else { return true }
            let urls = actions.copyURLs(current)
            if urls.isEmpty {
                NSSound.beep()
            } else {
                FinderReveal.copyPaths(urls)
            }
            return true
        }
    }

    /// An arrow. A highlight scrolled out of sight counts as none, so the key
    /// starts from the first row on screen instead of yanking the list back.
    private func move(_ direction: ScanListHighlight.Direction, from: RowID?) -> Bool {
        let firstVisible = order.first { anchors.isMostlyVisible($0) }
        guard let next = ScanListHighlight.moved(from: from, direction, in: rows, firstVisible: firstVisible) else {
            return false
        }
        moveHighlight(to: next, from: from, direction: direction)
        return true
    }

    private func moveHighlight(to next: RowID, from: RowID?, direction: ScanListHighlight.Direction) {
        anchors.requestScroll(to: next, from: from, direction: direction)
        guard highlight.id != next else { return }
        highlight.id = next
        followWithPreview(next)
    }

    /// With the preview open, it follows the highlight, as in Finder.
    private func followWithPreview(_ id: RowID) {
        guard let actions, QuickLookPreview.isVisible else { return }
        if let url = actions.previewURL(id) {
            QuickLookPreview.update(url: url)
        } else {
            QuickLookPreview.close()
        }
    }
}

// MARK: - The key monitor

/// One local key-down monitor for the whole app. The tab that appeared last
/// gets the keys: tabs crossfade, so the old tab's `onDisappear` can come after
/// the new tab's `onAppear`, and each list only ever removes itself.
@MainActor
final class ScanListKeyMonitor {
    static let shared = ScanListKeyMonitor()

    private struct Entry {
        weak var responder: ScanListKeyResponder?
    }

    private var entries: [Entry] = []
    private var monitor: Any?

    /// The list that gets the keys.
    var current: ScanListKeyResponder? { entries.last?.responder }

    func activate(_ responder: ScanListKeyResponder) {
        entries.removeAll { $0.responder == nil || $0.responder === responder }
        entries.append(Entry(responder: responder))
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                ScanListKeyMonitor.shared.handle(event) ? nil : event
            }
        }
    }

    func deactivate(_ responder: ScanListKeyResponder) {
        entries.removeAll { $0.responder == nil || $0.responder === responder }
        guard entries.isEmpty, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    /// True when a list used the key, which then goes no further.
    private func handle(_ event: NSEvent) -> Bool {
        guard let responder = current,
              let window = responder.window,
              let key = ScanListKey(
                  keyCode: event.keyCode,
                  charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                  modifierFlags: event.modifierFlags
              )
        else { return false }

        let fromPreview = QuickLookPreview.isPreviewWindow(event.window)
        guard event.window === window || fromPreview else { return false }
        guard window.attachedSheet == nil, NSApp.modalWindow == nil, !responder.isBlocked else { return false }
        // A dropdown or popover open over the list owns the keys.
        if window.childWindows?.contains(where: \.isVisible) == true { return false }
        // Typing in a search field, or a control focused from the keyboard, keeps
        // its keys. A preview's own text view doesn't count: the keys there are ours.
        if !fromPreview, Self.firstResponderTakesKeys(window.firstResponder) { return false }

        return responder.perform(key, isRepeat: event.isARepeat)
    }

    private static func firstResponderTakesKeys(_ responder: NSResponder?) -> Bool {
        if responder is NSText { return true }
        if let control = responder as? NSControl, !(control is NSTableView) { return true }
        return false
    }
}

// MARK: - Keeping the current row in view

/// The AppKit views behind the rows on screen, by row id. Lists drop rows that
/// scroll away, so only rows near the visible part are here.
@MainActor
final class ScanRowAnchorRegistry {
    private final class Weak {
        weak var view: ScanRowAnchorView?
        init(_ view: ScanRowAnchorView) { self.view = view }
    }

    private var views: [AnyHashable: Weak] = [:]
    /// A row the highlight moved to before the list had drawn it.
    private var pendingScroll: AnyHashable?

    var window: NSWindow? {
        for entry in views.values {
            if let window = entry.view?.window { return window }
        }
        return nil
    }

    func register(_ view: ScanRowAnchorView, id: AnyHashable) {
        views[id] = Weak(view)
        if pendingScroll == id {
            pendingScroll = nil
            // After this layout pass, once the row has its final frame.
            DispatchQueue.main.async { [weak view] in view?.scrollIntoView() }
        }
    }

    func unregister(_ view: ScanRowAnchorView, id: AnyHashable) {
        if views[id]?.view === view { views[id] = nil }
    }

    private func mountedView(_ id: AnyHashable) -> ScanRowAnchorView? {
        guard let view = views[id]?.view, view.window != nil else { return nil }
        return view
    }

    func isOnScreen(_ id: AnyHashable) -> Bool {
        guard let view = mountedView(id) else { return false }
        return !view.visibleRect.isEmpty
    }

    func isMostlyVisible(_ id: AnyHashable) -> Bool {
        guard let view = mountedView(id), view.bounds.height > 0 else { return false }
        return view.visibleRect.height >= view.bounds.height / 2
    }

    /// Scrolls `id` into view. A row the list hasn't drawn yet is reached by
    /// first scrolling the space past the row it came from into view, which
    /// makes the list draw it; it then scrolls itself the rest of the way.
    func requestScroll(to id: AnyHashable, from previous: AnyHashable?, direction: ScanListHighlight.Direction?) {
        if let view = mountedView(id) {
            pendingScroll = nil
            view.scrollIntoView()
            return
        }
        pendingScroll = id
        if let previous, let direction, let view = mountedView(previous) {
            view.scrollPast(direction)
        }
    }
}

/// An empty AppKit view behind a row. It never takes clicks.
final class ScanRowAnchorView: NSView {
    fileprivate var rowID: AnyHashable?
    fileprivate weak var registry: ScanRowAnchorRegistry?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reregister()
    }

    fileprivate func set(id: AnyHashable, registry: ScanRowAnchorRegistry) {
        guard id != rowID || registry !== self.registry else { return }
        if let rowID { self.registry?.unregister(self, id: rowID) }
        rowID = id
        self.registry = registry
        reregister()
    }

    private func reregister() {
        guard let rowID, let registry else { return }
        if window == nil {
            registry.unregister(self, id: rowID)
        } else {
            registry.register(self, id: rowID)
        }
    }

    /// Space kept between the row and the list's edges, so the row clears the
    /// soft edge under the header.
    private var margin: CGFloat { AppStyle.Spacing.large }

    func scrollIntoView() {
        scrollToVisible(bounds.insetBy(dx: 0, dy: -margin))
    }

    /// Scrolls the space one row beyond this one into view.
    fileprivate func scrollPast(_ direction: ScanListHighlight.Direction) {
        let height = bounds.height
        switch direction {
        case .down, .right:
            scrollToVisible(NSRect(x: 0, y: 0, width: bounds.width, height: height * 2 + margin))
        case .up, .left:
            scrollToVisible(NSRect(x: 0, y: -(height + margin), width: bounds.width, height: height * 2 + margin))
        }
    }
}

private struct ScanRowAnchor: NSViewRepresentable {
    let id: AnyHashable
    let registry: ScanRowAnchorRegistry

    func makeNSView(context: Context) -> ScanRowAnchorView {
        let view = ScanRowAnchorView()
        view.set(id: id, registry: registry)
        return view
    }

    func updateNSView(_ view: ScanRowAnchorView, context: Context) {
        // Lists reuse row views for other rows.
        view.set(id: id, registry: registry)
    }
}

// MARK: - Modifiers

/// How the highlight ring sits on a row.
enum ScanListRingPlacement {
    /// Just outside the card, like a focus ring, so it never reads as the
    /// selection outline some cards draw on their own edge (the app tiles).
    case outside
    /// On the card's edge, for a row inside a card that clips what it holds.
    case inside
}

/// Draws the highlight ring on the current row.
///
/// Each ring keeps its own on or off state and redraws only when that changes.
/// Observing `highlight` directly redrew every row's ring whenever the current
/// row moved, which in the uninstaller is hundreds of rows per click (#457).
private struct ScanListHighlightRing: View {
    let highlight: ScanHighlight
    let id: AnyHashable
    let cornerRadius: CGFloat
    let placement: ScanListRingPlacement

    @State private var isOn: Bool

    init(highlight: ScanHighlight, id: AnyHashable, cornerRadius: CGFloat, placement: ScanListRingPlacement) {
        self.highlight = highlight
        self.id = id
        self.cornerRadius = cornerRadius
        self.placement = placement
        _isOn = State(initialValue: highlight.id == id && highlight.showsRing)
    }

    private static var gap: CGFloat { AppStyle.Spacing.xxxSmall }

    var body: some View {
        ring
            // `@Published` sends new values before it stores them, so this
            // uses what it is sent, not `highlight` itself.
            .onReceive(highlight.$id.combineLatest(highlight.$showsRing)) { current, showsRing in
                let on = current == id && showsRing
                if on != isOn { isOn = on }
            }
            .onChange(of: id) { newID in
                let on = highlight.id == newID && highlight.showsRing
                if on != isOn { isOn = on }
            }
    }

    @ViewBuilder
    private var ring: some View {
        if isOn {
            switch placement {
            case .outside:
                RoundedRectangle(cornerRadius: cornerRadius + Self.gap, style: .continuous)
                    .strokeBorder(AppColors.actionPrimary, lineWidth: 2)
                    .padding(-Self.gap)
                    .allowsHitTesting(false)
            case .inside:
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(AppColors.actionPrimary, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// Wires a scan list to the keys. `rows` is the order as drawn: one id per
    /// row in a list, up to four per row in a grid.
    func scanListKeyboard<ID: Hashable>(
        _ controller: ScanListKeyboardController,
        rows: [[ID]],
        actions: ScanListKeyActions<ID>,
        isBlocked: @escaping () -> Bool
    ) -> some View {
        modifier(ScanListKeyboardModifier(
            controller: controller,
            rows: rows.map { $0.map(AnyHashable.init) },
            actions: actions.erased(),
            isBlocked: isBlocked
        ))
    }

    /// Marks a row of a keyboard-wired scan list: the ring when it is current,
    /// and the anchor that keeps it in view. Put it on the row's card, outside
    /// its padding, so the ring follows the card's edge.
    func scanListRow<ID: Hashable>(
        _ id: ID,
        in controller: ScanListKeyboardController,
        cornerRadius: CGFloat = AppStyle.Radius.lg,
        ring placement: ScanListRingPlacement = .outside
    ) -> some View {
        let rowID = AnyHashable(id)
        return background(ScanRowAnchor(id: rowID, registry: controller.anchors))
            .overlay(ScanListHighlightRing(
                highlight: controller.highlight, id: rowID, cornerRadius: cornerRadius, placement: placement
            ))
    }
}

private struct ScanListKeyboardModifier: ViewModifier {
    let controller: ScanListKeyboardController
    let rows: [[AnyHashable]]
    let actions: ScanListKeyActions<AnyHashable>
    let isBlocked: () -> Bool

    /// Goes when the list goes, and the closures with it.
    @State private var handlers = ScanListKeyHandlers()

    func body(content: Content) -> some View {
        let order = rows.flatMap { $0 }
        // Not observed state: the monitor reads it when a key comes in.
        let _ = controller.update(erasedRows: rows, actions: actions, isBlocked: isBlocked, in: handlers)
        content
            .onAppear { ScanListKeyMonitor.shared.activate(controller) }
            .onDisappear { ScanListKeyMonitor.shared.deactivate(controller) }
            .modifier(OrderChangeObserver(order: order, controller: controller))
    }
}

/// Reconciles the highlight when the order changes. The previous order is
/// kept on the controller, not in view state, so nothing here redraws the List.
private struct OrderChangeObserver: ViewModifier {
    let order: [AnyHashable]
    let controller: ScanListKeyboardController

    func body(content: Content) -> some View {
        content
            .onAppear { controller.orderDidAppear(order) }
            .onChange(of: order) { newOrder in
                controller.orderDidChange(to: newOrder)
            }
    }
}

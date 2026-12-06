import CoreServices
import Foundation

/// What changed on disk under the folders open on the Everything else map
/// (#527), as normalized paths.
nonisolated struct EverythingElseFolderChanges: Equatable, Sendable {
    /// Folders whose own entries changed: something in them was added,
    /// deleted, renamed or written.
    var folders: [String] = []
    /// Folders where anything under them may have changed, when FSEvents
    /// could not say exactly what (events dropped, or the watched folder
    /// itself moved or went away).
    var subtrees: [String] = []

    /// Whether the contents sized for `folder` may no longer be right: a
    /// change happened in it or below it, or a subtree it sits in changed.
    /// A change in the folder above leaves it alone.
    func touches(_ folder: String) -> Bool {
        folders.contains { PathContainment.isSameOrInside($0, folder) }
            || subtrees.contains {
                PathContainment.isSameOrInside($0, folder) || PathContainment.isSameOrInside(folder, $0)
            }
    }
}

/// A watch on one folder and everything under it. `stop()` ends it.
protocol FolderChangeWatch: AnyObject {
    func stop()
}

/// Watches the outermost folder open on the Everything else map, and every
/// folder under it, so the map follows what changes on disk while it is
/// open (#527). It only listens: it reads no folder and changes nothing.
///
/// Directory-level FSEvents: each event names the folder whose entries
/// changed, which is what tells the store which sized folders are out of
/// date. `NoDefer` hands over the first change of a quiet spell at once, so
/// a folder deleted in Finder shows within a moment; the latency batches the
/// stream of writes an app makes in its own cache. The stream holds an
/// unretained pointer to the watcher, so `stop()`, or `deinit` if no one
/// called it, ends the stream before the watcher goes.
final class EverythingElseFolderWatcher: FolderChangeWatch {
    /// The watched folder as the map spells it.
    private let folder: String
    /// The same folder as FSEvents spells it, links resolved.
    private let eventFolder: String
    private let onChange: (EverythingElseFolderChanges) -> Void
    /// Written on the main actor only; `nonisolated(unsafe)` so `deinit` can
    /// end it.
    private nonisolated(unsafe) var stream: FSEventStreamRef?

    /// Nil when FSEvents can't create or start the stream, so the owner
    /// records no watch and tries again on the next open or close.
    init?(folder url: URL, latency: TimeInterval = 0.5, onChange: @escaping (EverythingElseFolderChanges) -> Void) {
        folder = OverviewSizedItem.normalized(url.standardizedFileURL.path)
        eventFolder = Self.eventPath(for: folder)
        self.onChange = onChange
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        // `WatchRoot` reports the folder itself being moved or deleted.
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            everythingElseFolderWatcherCallback,
            &context,
            [eventFolder] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
            )
        ) else { return nil }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        Self.end(stream)
    }

    deinit {
        if let stream { Self.end(stream) }
    }

    private nonisolated static func end(_ stream: FSEventStreamRef) {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// `realpath` rather than `resolvingSymlinksInPath()`, which strips
    /// `/private` back off and so never matches what the stream delivers.
    private nonisolated static func eventPath(for path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return OverviewSizedItem.normalized(String(cString: resolved))
    }

    /// The changes in one batch of events, with each path put back in the
    /// map's spelling. Paths outside the watched folder are dropped.
    nonisolated static func changes(
        paths: [String],
        flags: [FSEventStreamEventFlags],
        folder: String,
        eventFolder: String
    ) -> EverythingElseFolderChanges {
        let rescanMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped
        )
        var changes = EverythingElseFolderChanges()
        for (index, raw) in paths.enumerated() {
            let flag = index < flags.count ? flags[index] : 0
            let path = OverviewSizedItem.normalized(raw)
            let mapped: String?
            if PathContainment.isSameOrInside(path, eventFolder) {
                mapped = folder + path.dropFirst(eventFolder.count)
            } else if PathContainment.isSameOrInside(path, folder) {
                mapped = path
            } else {
                mapped = nil
            }
            if flag & rescanMask != 0 {
                // A dropped batch or a moved root can stand for anything
                // under the folder.
                changes.subtrees.append(mapped ?? folder)
            } else if let mapped {
                changes.folders.append(mapped)
            }
        }
        return changes
    }

    fileprivate func handle(paths: [String], flags: [FSEventStreamEventFlags]) {
        let changes = Self.changes(paths: paths, flags: flags, folder: folder, eventFolder: eventFolder)
        guard !changes.folders.isEmpty || !changes.subtrees.isEmpty else { return }
        onChange(changes)
    }
}

/// Scheduled on the main queue, so the hop into the main actor is only an assertion.
private nonisolated func everythingElseFolderWatcherCallback(
    _ stream: ConstFSEventStreamRef,
    _ info: UnsafeMutableRawPointer?,
    _ count: Int,
    _ eventPaths: UnsafeMutableRawPointer,
    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIDs: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
    let flags = (0..<count).map { eventFlags[$0] }
    let watcher = Unmanaged<EverythingElseFolderWatcher>.fromOpaque(info).takeUnretainedValue()
    MainActor.assumeIsolated {
        watcher.handle(paths: paths, flags: flags)
    }
}

import Darwin
import Foundation
import Testing
@testable import Purge

/// Move to… in Large Files (#434): copy to a folder on another drive, check
/// the copy, then move the original to the Trash. Every test works in its own
/// temporary folders and hands in a fake Trash, so nothing reaches the user's
/// files or Trash.
@Suite("Move to another drive: rules (#434)")
struct LargeFileMovePolicyTests {
    private let fm = FileManager.default

    private func makeFolder() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("purge-434-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFreeNameNeverReplacesAFile() throws {
        let folder = try makeFolder()
        defer { try? fm.removeItem(at: folder) }
        #expect(LargeFileMovePolicy.freeName(for: "Film.mov", in: folder).lastPathComponent == "Film.mov")

        try Data([1]).write(to: folder.appendingPathComponent("Film.mov"))
        #expect(LargeFileMovePolicy.freeName(for: "Film.mov", in: folder).lastPathComponent == "Film 2.mov")

        try Data([1]).write(to: folder.appendingPathComponent("Film 2.mov"))
        try Data([1]).write(to: folder.appendingPathComponent("Film 3.mov"))
        #expect(LargeFileMovePolicy.freeName(for: "Film.mov", in: folder).lastPathComponent == "Film 4.mov")

        try Data([1]).write(to: folder.appendingPathComponent("README"))
        #expect(LargeFileMovePolicy.freeName(for: "README", in: folder).lastPathComponent == "README 2")
    }

    /// A broken link still holds the name, so it counts as taken.
    @Test func aBrokenLinkHoldsItsName() throws {
        let folder = try makeFolder()
        defer { try? fm.removeItem(at: folder) }
        try fm.createSymbolicLink(at: folder.appendingPathComponent("a.bin"), withDestinationURL: folder.appendingPathComponent("gone"))
        #expect(LargeFileMovePolicy.freeName(for: "a.bin", in: folder).lastPathComponent == "a 2.bin")
    }

    @Test func onlyAPlainFileWithOneNameIsMovable() throws {
        let folder = try makeFolder()
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.bin")
        try Data([1, 2, 3]).write(to: file)
        #expect(LargeFileMovePolicy.isMovableFile(file))

        let link = folder.appendingPathComponent("link.bin")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(!LargeFileMovePolicy.isMovableFile(link))

        let sub = folder.appendingPathComponent("sub", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        #expect(!LargeFileMovePolicy.isMovableFile(sub))

        // Trashing one name of a hard-linked file frees nothing.
        let other = folder.appendingPathComponent("hard.bin")
        try fm.linkItem(at: file, to: other)
        #expect(!LargeFileMovePolicy.isMovableFile(file))
        #expect(!LargeFileMovePolicy.isMovableFile(folder.appendingPathComponent("missing.bin")))
    }

    @Test func theDestinationIsRefusedWhenMovingWouldFreeNothingOrCannotWork() throws {
        let destination = try makeFolder()
        let sources = try makeFolder()
        defer {
            try? fm.removeItem(at: destination)
            try? fm.removeItem(at: sources)
        }
        let file = sources.appendingPathComponent("a.bin")
        let onDrive: (URL) -> Bool = { $0.path.hasPrefix(destination.resolvingSymlinksInPath().path) }
        let otherDrive: (URL) -> AnyHashable? = { onDrive($0) ? "drive" : "mac" }
        let otherContainer: (URL) -> String? = { onDrive($0) ? "disk9" : "disk3" }
        func refusal(
            _ folder: URL,
            sources: [URL]? = nil,
            volume: @escaping (URL) -> AnyHashable? = otherDrive,
            container: @escaping (URL) -> String? = otherContainer,
            readOnly: Bool = false,
            local: Bool = true
        ) -> String? {
            LargeFileMovePolicy.destinationRefusalKey(
                for: folder, sources: sources ?? [file], volumeID: volume, containerID: container,
                isReadOnly: { _ in readOnly }, isLocalDisk: { _ in local }
            )
        }

        #expect(refusal(destination) == nil)

        // The same disk: copying there frees nothing.
        #expect(refusal(destination, volume: { _ in "mac" }) == LargeFileMovePolicy.sameDiskKey)
        // A source disk that can't be named can't be shown to be another one.
        #expect(refusal(destination, volume: { onDrive($0) ? "drive" : nil }) == LargeFileMovePolicy.unknownSourceDiskKey)

        // Another APFS volume in the same container shares its free space.
        #expect(refusal(destination, container: { _ in "disk3" }) == LargeFileMovePolicy.sameDiskKey)
        // A container that can't be read doesn't stand in for a match.
        #expect(refusal(destination, container: { _ in nil }) == nil)

        // A network share or a macFUSE mount can't prove the copy is stored.
        #expect(refusal(destination, local: false) == LargeFileMovePolicy.notLocalDiskKey)

        // The live rules on a temporary folder: it shares the files' disk.
        #expect(LargeFileMovePolicy.destinationRefusalKey(for: destination, sources: [file]) == LargeFileMovePolicy.sameDiskKey)
        // A file whose folder is gone is still judged by the disk it was on,
        // through the nearest folder that exists.
        let orphan = sources.appendingPathComponent("gone/deeper/a.bin")
        #expect(LargeFileMovePolicy.destinationRefusalKey(for: destination, sources: [orphan]) == LargeFileMovePolicy.sameDiskKey)

        #expect(refusal(destination, readOnly: true) == LargeFileMovePolicy.readOnlyDestinationKey)
        #expect(refusal(destination.appendingPathComponent("gone", isDirectory: true)) == LargeFileMovePolicy.missingDestinationKey)

        let trash = destination.appendingPathComponent(".Trashes/501", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        #expect(refusal(trash) == LargeFileMovePolicy.trashDestinationKey)
    }

    @Test func aVolumeIsNamedAfterItsContainersDisk() {
        #expect(LargeFileMovePolicy.wholeDisk(ofDevice: "/dev/disk3s5") == "disk3")
        #expect(LargeFileMovePolicy.wholeDisk(ofDevice: "/dev/disk3s1s1") == "disk3")
        #expect(LargeFileMovePolicy.wholeDisk(ofDevice: "/dev/rdisk12s2") == "disk12")
        #expect(LargeFileMovePolicy.wholeDisk(ofDevice: "/dev/disk4") == "disk4")
        #expect(LargeFileMovePolicy.wholeDisk(ofDevice: "//me@nas/share") == nil)
        #expect(LargeFileMovePolicy.wholeDisk(ofDevice: "map auto_home") == nil)
        // A test's own temporary folder is on some disk device.
        #expect(LargeFileMovePolicy.containerIdentifier(fm.temporaryDirectory) != nil)
    }

    @Test func aLockedFileIsNotMovable() throws {
        let folder = try makeFolder()
        defer {
            for name in ["locked.bin", "append.bin"] { _ = lchflags(folder.appendingPathComponent(name).path, 0) }
            try? fm.removeItem(at: folder)
        }
        let locked = folder.appendingPathComponent("locked.bin")
        try Data([1]).write(to: locked)
        #expect(chflags(locked.path, UInt32(UF_IMMUTABLE)) == 0)
        #expect(!LargeFileMovePolicy.isMovableFile(locked))

        let appendOnly = folder.appendingPathComponent("append.bin")
        try Data([1]).write(to: appendOnly)
        #expect(chflags(appendOnly.path, UInt32(UF_APPEND)) == 0)
        #expect(!LargeFileMovePolicy.isMovableFile(appendOnly))

        // A hidden file is not locked.
        let hidden = folder.appendingPathComponent("hidden.bin")
        try Data([1]).write(to: hidden)
        #expect(chflags(hidden.path, UInt32(UF_HIDDEN)) == 0)
        #expect(LargeFileMovePolicy.isMovableFile(hidden))
    }

    /// Only "no such file" counts as gone. A copy behind a folder that can't
    /// be searched may still be there, so it is reported, not forgotten.
    @Test func onlyAMissingCopyCountsAsGone() throws {
        let folder = try makeFolder()
        let locked = folder.appendingPathComponent("locked", isDirectory: true)
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        let inside = locked.appendingPathComponent("copy.bin")
        try Data([1]).write(to: inside)
        defer {
            chmod(locked.path, 0o755)
            try? fm.removeItem(at: folder)
        }
        #expect(LargeFileMover.isGone(folder.appendingPathComponent("missing.bin")))
        #expect(!LargeFileMover.isGone(inside))
        #expect(chmod(locked.path, 0) == 0)
        // The error branch only, so a run as root, which can search any
        // folder, fails here instead of passing without testing it.
        var info = stat()
        #expect(lstat(inside.path, &info) != 0 && errno == EACCES)
        #expect(!LargeFileMover.isGone(inside))
    }

    @Test func everyExtendedAttributeMustArriveIntact() throws {
        let folder = try makeFolder()
        defer { try? fm.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.bin")
        let copy = folder.appendingPathComponent("copy.bin")
        try Data([1]).write(to: source)
        try Data([1]).write(to: copy)
        func set(_ url: URL, _ name: String, _ value: String) {
            let result = value.withCString { setxattr(url.path, name, $0, strlen($0), 0, 0) }
            #expect(result == 0, "setxattr \(name) failed: \(String(cString: strerror(errno)))")
        }
        func matches() -> Bool {
            let left = open(source.path, O_RDONLY)
            let right = open(copy.path, O_RDONLY)
            defer { close(left); close(right) }
            return LargeFileMover.extendedAttributesMatch(left, right)
        }

        #expect(matches())
        set(source, "com.apple.ResourceFork", "fork")
        #expect(!matches())
        set(copy, "com.apple.ResourceFork", "frok")
        #expect(!matches())
        set(copy, "com.apple.ResourceFork", "fork")
        #expect(matches())
        // macOS sets this one on any new file itself, so the original's need
        // not arrive.
        set(source, "com.apple.provenance", "x")
        #expect(matches())
    }

    @Test func onlyPlainFileRowsOfferMoveTo() {
        let path = URL(fileURLWithPath: "/tmp/purge-434/a.mov")
        #expect(LargeFile(path: path, sizeBytes: 1, lastUsed: Date(), category: .video).canMoveToAnotherDrive)
        #expect(LargeFile(path: URL(fileURLWithPath: "/tmp/purge-434/a.ipsw"), sizeBytes: 1, lastUsed: Date(), category: .archive)
            .canMoveToAnotherDrive)
        // iCloud Drive's own folder, a virtual machine, an unfinished download,
        // a labelled row and a row of several parts are left out.
        #expect(!LargeFile(path: path, sizeBytes: 1, lastUsed: Date(), category: .video, canMoveToTrash: false).canMoveToAnotherDrive)
        #expect(!LargeFile(path: URL(fileURLWithPath: "/tmp/purge-434/Win.pvm"), sizeBytes: 1, lastUsed: Date(), category: .virtualMachine)
            .canMoveToAnotherDrive)
        #expect(!LargeFile(path: URL(fileURLWithPath: "/tmp/purge-434/a.crdownload"), sizeBytes: 1, lastUsed: Date(), category: .other)
            .canMoveToAnotherDrive)
        #expect(!LargeFile(path: path, sizeBytes: 1, lastUsed: Date(), category: .aiModel, sourceLabel: "Ollama").canMoveToAnotherDrive)
        #expect(!LargeFile(
            path: path, sizeBytes: 1, lastUsed: Date(), category: .video,
            componentPaths: [path, URL(fileURLWithPath: "/tmp/purge-434/b.mov")]
        ).canMoveToAnotherDrive)
    }
}

/// A value the mover's callbacks may change from its own thread.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    func withValue<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&stored)
    }

    var value: Value { withValue { $0 } }
}

/// Records what the mover asked the Trash to take, and can refuse.
private final class RecordingTrash: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    var refuses = false

    /// Runs inside the Trash step before the check, like an app saving.
    var beforeCheck: (@Sendable (URL) -> Void)?

    /// Asks the mover's check right before the move, as `FileDeleter` does.
    var trash: LargeFileMover.Trash {
        { [self] url, size, stillChecked in
            beforeCheck?(url)
            lock.lock()
            defer { lock.unlock() }
            guard !refuses, stillChecked(url) else { return nil }
            paths.append(url.standardizedFileURL.path)
            return size
        }
    }

    var trashedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }
}

@Suite("Move to another drive: copy, check, Trash (#434)")
struct LargeFileMoverTests {
    private let fm = FileManager.default

    private struct Fixture {
        let root: URL
        let source: URL
        let destination: URL
    }

    private func fixture() throws -> Fixture {
        let root = fm.temporaryDirectory.appendingPathComponent("purge-434-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("Mac", isDirectory: true)
        let destination = root.appendingPathComponent("Drive/Archive", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        return Fixture(root: root, source: source, destination: destination)
    }

    private func bytes(_ count: Int, seed: UInt8 = 7) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) })
    }

    private func mover(
        trash: RecordingTrash,
        eligible: Bool = true,
        listing: String? = "",
        free: Int64? = nil,
        refusal: String? = nil,
        chunk: Int = 1024
    ) -> LargeFileMover {
        LargeFileMover(
            isEligible: { _ in eligible },
            listOpenFiles: { listing },
            trash: trash.trash,
            availableBytes: { _ in free },
            destinationRefusal: { _, _ in refusal },
            chunkBytes: chunk,
            // A copy given up on would go to the drive's Trash; here it goes
            // nowhere real, and the test only sees it leave its folder.
            trashCopy: { unlink($0.path) == 0 }
        )
    }

    private func leftovers(in folder: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".purge-move-") }
    }

    @Test func aFileIsCopiedCheckedAndItsOriginalTrashed() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("Film.mov")
        let data = bytes(10_000)
        try data.write(to: file)
        let trash = RecordingTrash()

        let phases = Locked<[LargeFileMoveProgress.Phase]>([])
        let report = await mover(trash: trash).move([file], to: f.destination) { progress in
            phases.withValue { list in
                if list.last != progress.phase { list.append(progress.phase) }
            }
        }

        let copy = f.destination.appendingPathComponent("Film.mov")
        #expect(report.skipped.isEmpty)
        #expect(report.moved.map(\.copyPath) == [copy.resolvingSymlinksInPath().path])
        #expect(report.moved.first?.sizeBytes == 10_000)
        #expect(report.bytesMovedToTrash == 10_000)
        #expect(try Data(contentsOf: copy) == data)
        #expect(trash.trashedPaths == [file.standardizedFileURL.path])
        #expect(try leftovers(in: f.destination).isEmpty)
        #expect(phases.value == [.copying, .checking])
    }

    @Test func aFileOfTheSameNameOnTheDriveIsKept() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("Film.mov")
        try bytes(3000).write(to: file)
        let existing = f.destination.appendingPathComponent("Film.mov")
        let old = bytes(500, seed: 99)
        try old.write(to: existing)
        let trash = RecordingTrash()

        let report = await mover(trash: trash).move([file], to: f.destination)

        #expect(try Data(contentsOf: existing) == old)
        #expect(report.moved.map { URL(fileURLWithPath: $0.copyPath).lastPathComponent } == ["Film 2.mov"])
        #expect(try Data(contentsOf: f.destination.appendingPathComponent("Film 2.mov")) == bytes(3000))
    }

    @Test func aFileTheGateRefusesIsNeitherCopiedNorTrashed() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("a.bin")
        try bytes(100).write(to: file)
        let trash = RecordingTrash()

        let report = await mover(trash: trash, eligible: false).move([file], to: f.destination)

        #expect(report.moved.isEmpty)
        #expect(report.skipped.map(\.reasonKey) == [LargeFileMover.notEligibleKey])
        #expect(trash.trashedPaths.isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: f.destination.path).isEmpty)
        #expect(fm.fileExists(atPath: file.path))
    }

    @Test func aFileOpenInAnAppStays() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("a.bin")
        try bytes(100).write(to: file)
        let trash = RecordingTrash()
        let listing = "p123\ncFinal Cut Pro\nn\(file.resolvingSymlinksInPath().path)\n"

        let open = await mover(trash: trash, listing: listing).move([file], to: f.destination)
        #expect(open.skipped.map(\.reasonKey) == [LargeFileMover.openInAppKey])

        // No listing is no proof that nothing has it open.
        let unknown = await mover(trash: trash, listing: nil).move([file], to: f.destination)
        #expect(unknown.skipped.map(\.reasonKey) == [LargeFileMover.openCheckUnavailableKey])

        #expect(trash.trashedPaths.isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: f.destination.path).isEmpty)
    }

    /// The copy stays on the drive and the original on the Mac: nothing lost.
    @Test func whenTheTrashRefusesBothCopiesStay() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("a.bin")
        try bytes(2048).write(to: file)
        let trash = RecordingTrash()
        trash.refuses = true

        let report = await mover(trash: trash).move([file], to: f.destination)

        let copy = f.destination.appendingPathComponent("a.bin")
        #expect(report.moved.isEmpty)
        #expect(report.skipped.map(\.reasonKey) == [LargeFileMover.trashFailedKey])
        #expect(report.skipped.first?.copyPath == copy.resolvingSymlinksInPath().path)
        #expect(report.skipped.first?.copyConfirmed == true)
        #expect(try Data(contentsOf: copy) == bytes(2048))
        #expect(fm.fileExists(atPath: file.path))
    }

    @Test func aFileThatChangesWhileCopyingStaysAndItsCopyGoes() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("growing.log")
        try bytes(8192).write(to: file)
        let trash = RecordingTrash()
        let didAppend = Locked(false)

        let report = await mover(trash: trash, chunk: 1024).move([file], to: f.destination) { progress in
            let first = didAppend.withValue { done -> Bool in
                defer { done = true }
                return !done && progress.phase == .copying
            }
            guard first else { return }
            if let handle = try? FileHandle(forWritingTo: file) {
                handle.seekToEndOfFile()
                handle.write(Data([1, 2, 3]))
                try? handle.close()
            }
        }

        #expect(report.moved.isEmpty)
        #expect(report.skipped.map(\.reasonKey) == [LargeFileMover.changedKey])
        #expect(trash.trashedPaths.isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: f.destination.path).isEmpty)
    }

    /// The key fact: no original goes to the Trash unless the copy on the
    /// drive matches it byte for byte. Here the copy is damaged after it was
    /// written, while it is being checked.
    @Test func aCopyThatDoesNotMatchIsRemovedAndTheOriginalStays() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("a.bin")
        try bytes(8192).write(to: file)
        let trash = RecordingTrash()
        let damaged = Locked(false)
        let destination = f.destination

        let report = await mover(trash: trash, chunk: 1024).move([file], to: f.destination) { progress in
            let first = damaged.withValue { done -> Bool in
                guard !done, progress.phase == .checking else { return false }
                done = true
                return true
            }
            guard first,
                  let name = try? FileManager.default.contentsOfDirectory(atPath: destination.path)
                      .first(where: { $0.hasPrefix(".purge-move-") }),
                  let handle = FileHandle(forWritingAtPath: destination.appendingPathComponent(name).path)
            else { return }
            handle.seek(toFileOffset: 6000)
            handle.write(Data([0xFF, 0xFE]))
            try? handle.close()
        }

        #expect(damaged.value)
        #expect(report.moved.isEmpty)
        #expect(report.skipped.map(\.reasonKey) == [LargeFileMover.mismatchKey])
        #expect(trash.trashedPaths.isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: f.destination.path).isEmpty)
        #expect(try Data(contentsOf: file) == bytes(8192))
    }

    /// An app that saves by writing a new file and renaming it over the old
    /// one keeps nothing open. If that happens after the check, the newer
    /// file must not go to the Trash.
    @Test func aFileReplacedBeforeTheTrashStays() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("doc.pages")
        try bytes(4096).write(to: file)
        let trash = RecordingTrash()
        trash.beforeCheck = { url in
            // Same bytes, new file: only its identity tells.
            try? Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: url, options: .atomic)
        }

        let report = await mover(trash: trash).move([file], to: f.destination)

        #expect(report.moved.isEmpty)
        #expect(report.skipped.map(\.reasonKey) == [LargeFileMover.trashFailedKey])
        #expect(trash.trashedPaths.isEmpty)
        #expect(fm.fileExists(atPath: file.path))
    }

    /// The copy on the drive changed after it took its name: the original
    /// must not go to the Trash on the strength of it.
    @Test func aCopyChangedBeforeTheTrashKeepsTheOriginal() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("a.bin")
        try bytes(4096).write(to: file)
        let trash = RecordingTrash()
        let copy = f.destination.appendingPathComponent("a.bin")
        trash.beforeCheck = { _ in
            if let handle = FileHandle(forWritingAtPath: copy.path) {
                handle.write(Data([9]))
                try? handle.close()
            }
        }

        let report = await mover(trash: trash).move([file], to: f.destination)

        #expect(report.moved.isEmpty)
        #expect(trash.trashedPaths.isEmpty)
        #expect(fm.fileExists(atPath: file.path))
    }

    /// A rewrite in place that puts the modified date back still shows,
    /// through the change time.
    @Test func aFileRewrittenInPlaceBeforeTheTrashStays() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("a.bin")
        try bytes(4096).write(to: file)
        let trash = RecordingTrash()
        let identities = Locked<(before: MoveSourceIdentity?, after: MoveSourceIdentity?)>((nil, nil))
        trash.beforeCheck = { url in
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return }
            let before = MoveSourceIdentity(url)
            // Same length, new bytes, and the modified date put back exactly.
            if let handle = FileHandle(forWritingAtPath: url.path) {
                handle.write(Data([0xEE]))
                try? handle.close()
            }
            var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), info.st_mtimespec]
            _ = utimensat(AT_FDCWD, url.path, &times, AT_SYMLINK_NOFOLLOW)
            identities.withValue { $0 = (before, MoveSourceIdentity(url)) }
        }

        let report = await mover(trash: trash).move([file], to: f.destination)

        // Only the change time tells the files apart.
        let seen = identities.value
        let before = try #require(seen.before)
        let after = try #require(seen.after)
        #expect(after.inode == before.inode && after.size == before.size)
        #expect(after.modifiedSeconds == before.modifiedSeconds && after.modifiedNanoseconds == before.modifiedNanoseconds)
        #expect(after.changedSeconds != before.changedSeconds || after.changedNanoseconds != before.changedNanoseconds)
        #expect(try Data(contentsOf: file) != bytes(4096))
        #expect(report.moved.isEmpty)
        #expect(trash.trashedPaths.isEmpty)
    }

    /// The copy is changed in a part the check already read: the rest still
    /// matches, but its identity shows the change.
    @Test func aCopyChangedBehindTheCheckIsRemovedAndTheOriginalStays() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("a.bin")
        try bytes(8192).write(to: file)
        let trash = RecordingTrash()
        let changed = Locked(false)
        let destination = f.destination

        let report = await mover(trash: trash, chunk: 1024).move([file], to: f.destination) { progress in
            let first = changed.withValue { done -> Bool in
                guard !done, progress.phase == .checking else { return false }
                done = true
                return true
            }
            guard first,
                  let name = try? FileManager.default.contentsOfDirectory(atPath: destination.path)
                      .first(where: { $0.hasPrefix(".purge-move-") }),
                  let handle = FileHandle(forWritingAtPath: destination.appendingPathComponent(name).path)
            else { return }
            handle.seek(toFileOffset: 10)
            handle.write(Data([0xFF]))
            try? handle.close()
        }

        #expect(changed.value)
        #expect(report.moved.isEmpty)
        #expect(report.skipped.map(\.reasonKey) == [LargeFileMover.mismatchKey])
        #expect(trash.trashedPaths.isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: f.destination.path).isEmpty)
    }

    @Test func aLinkIsNotMoved() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let target = f.source.appendingPathComponent("real.bin")
        try bytes(100).write(to: target)
        let link = f.source.appendingPathComponent("link.bin")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let trash = RecordingTrash()

        let report = await mover(trash: trash).move([link], to: f.destination)

        #expect(report.skipped.map(\.reasonKey) == [LargeFileMover.notMovableKey])
        #expect(trash.trashedPaths.isEmpty)
    }

    @Test func aFullOrMissingDriveCopiesNothing() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let file = f.source.appendingPathComponent("a.bin")
        try bytes(4096).write(to: file)
        let trash = RecordingTrash()

        let full = await mover(trash: trash, free: 1000).move([file], to: f.destination)
        #expect(full.skipped.map(\.reasonKey) == [LargeFileMover.noSpaceKey])

        let gone = await mover(trash: trash, refusal: LargeFileMovePolicy.missingDestinationKey).move([file], to: f.destination)
        #expect(gone.skipped.map(\.reasonKey) == [LargeFileMover.driveGoneKey])

        #expect(trash.trashedPaths.isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: f.destination.path).isEmpty)
    }

    @Test func stoppingKeepsEveryOriginalNotYetDone() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.root) }
        let files = try (1...3).map { index -> URL in
            let url = f.source.appendingPathComponent("\(index).bin")
            try bytes(4096, seed: UInt8(index)).write(to: url)
            return url
        }
        let trash = RecordingTrash()
        let mover = mover(trash: trash)

        // Stop pressed while the first file copies: the callback runs on the
        // move's own task.
        let report = await Task {
            await mover.move(files, to: f.destination) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }.value

        #expect(report.moved.isEmpty)
        #expect(report.skipped.map(\.reasonKey) == Array(repeating: LargeFileMover.stoppedKey, count: 3))
        #expect(trash.trashedPaths.isEmpty)
        #expect(try leftovers(in: f.destination).isEmpty)
        for file in files { #expect(fm.fileExists(atPath: file.path)) }
    }

    @MainActor @Test func historyRecordsTheOriginalsAndTheFolder() {
        let destination = URL(fileURLWithPath: "/Volumes/Backup/Archive", isDirectory: true)
        let report = LargeFileMoveReport(
            date: Date(timeIntervalSince1970: 2_000_000_000),
            destination: destination,
            moved: [LargeFileMoveItem(sourcePath: "/Users/me/Movies/a.mov", copyPath: "/Volumes/Backup/Archive/a.mov", sizeBytes: 900, bytesMovedToTrash: 900)],
            skipped: [
                LargeFileMoveSkip(path: "/Users/me/Movies/b.mov", reasonKey: LargeFileMover.trashFailedKey,
                                  copyPath: "/Volumes/Backup/Archive/b.mov", copyConfirmed: true),
                LargeFileMoveSkip(path: "/Users/me/Movies/c.mov", reasonKey: LargeFileMover.openInAppKey),
                // A file Purge couldn't confirm: recorded, but not named as a copy.
                LargeFileMoveSkip(path: "/Users/me/Movies/d.mov", reasonKey: LargeFileMover.copyChangedKey,
                                  copyPath: "/Volumes/Backup/Archive/d.mov"),
            ]
        )
        let entry = CleanupHistoryStore.entry(for: report)
        #expect(entry.kind == .movedToAnotherDrive)
        #expect(entry.destination == destination.path)
        #expect(entry.deletedItems.map(\.path) == ["/Users/me/Movies/a.mov"])
        #expect(entry.deletedItems.map(\.copyPath) == ["/Volumes/Backup/Archive/a.mov"])
        #expect(entry.trashedItems.map(\.path) == ["/Users/me/Movies/a.mov"])
        #expect(entry.bytesMovedToTrash == 900)
        // Only the file with a copy on the drive is recorded: the others are
        // as they were.
        #expect(entry.skippedItems.map(\.path) == ["/Users/me/Movies/b.mov", "/Users/me/Movies/d.mov"])
        #expect(entry.skippedItems.map(\.copyPath) == ["/Volumes/Backup/Archive/b.mov", nil])
        // The sheet names the unconfirmed one as possible only.
        #expect(LargeFileMoveResult.detail(for: report.skipped[2]).contains("/Volumes/Backup/Archive/d.mov"))
        #expect(LargeFileMoveResult.detail(for: report.skipped[0]) == report.skipped[0].localizedReason)
        #expect(!CleanupLedgerStore.HistorySnapshot.importsIntoLedger(.movedToAnotherDrive))

        let decoded = try? JSONDecoder.iso8601.decode(CleanupHistoryEntry.self, from: JSONEncoder.iso8601.encode(entry))
        #expect(decoded == entry)
    }
}

@MainActor
@Suite("Move to another drive: the store (#434)")
struct LargeFileMoveStoreTests {
    private let fm = FileManager.default

    @Test func confirmingMovesThroughTheLargeFilesGateAndLeavesTheRestSelected() async throws {
        let home = fm.temporaryDirectory.appendingPathComponent("purge-434-home-\(UUID().uuidString)", isDirectory: true)
        let drive = fm.temporaryDirectory.appendingPathComponent("purge-434-drive-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: home)
            try? fm.removeItem(at: drive)
        }
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        let file = downloads.appendingPathComponent("Film.mov")
        try Data(repeating: 5, count: 4096).write(to: file)

        let scans = FakeScans()
        scans.hasAccess = true
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = scans.makeStore(fileDeleter: FileDeleter(home: home, trash: trash.trash))
        store.pickLargeFileMoveDestination = { _ in drive }
        store.largeFileMoverFactory = { storeTrash in
            LargeFileMover(
                isEligible: { _ in true },
                listOpenFiles: { "" },
                trash: storeTrash,
                destinationRefusal: { _, _ in nil },
                trashCopy: { unlink($0.path) == 0 }
            )
        }

        let row = LargeFile(path: file, sizeBytes: 4096, lastUsed: Date(), category: .video)
        let model = LargeFile(
            path: home.appendingPathComponent(".ollama/models/manifests/x"), sizeBytes: 10, lastUsed: Date(),
            category: .aiModel, sourceLabel: "Ollama"
        )
        store.largeFiles = [row, model]
        store.setAllLargeFilesSelected(true, ids: [row.id, model.id])

        await store.requestLargeFileMove()
        let request = try #require(store.pendingLargeFileMove)
        #expect(request.files.map(\.id) == [row.id])
        #expect(request.leftOutCount == 1)
        #expect(store.lastLargeFileMoveDestination?.standardizedFileURL.path == drive.standardizedFileURL.path)

        store.confirmLargeFileMove()
        #expect(store.isDeleting)
        await request.session.task?.value

        guard case .done(let report) = request.session.phase else {
            Issue.record("the move did not finish")
            return
        }
        #expect(report.moved.map(\.sourcePath) == [file.standardizedFileURL.path])
        // The original went through FileDeleter and the Large Files gate.
        #expect(trash.trashedPaths == [file.standardizedFileURL.path])
        #expect(try Data(contentsOf: drive.appendingPathComponent("Film.mov")) == Data(repeating: 5, count: 4096))
        #expect(store.largeFiles.map(\.id) == [model.id])
        #expect(!store.isDeleting)
        #expect(!store.isMovingLargeFiles)
        // Other suites write History at the same time, so find this run's entry.
        let entry = try #require(CleanupHistoryStore.shared.archive.entries.first {
            $0.destination == report.destination.path
        })
        #expect(entry.kind == .movedToAnotherDrive)
        #expect(entry.deletedItems.map(\.path) == [file.standardizedFileURL.path])

        store.dismissLargeFileMove()
        #expect(store.pendingLargeFileMove == nil)
    }

    /// The result sheet holds back no scheduled clean; review and moving do.
    @Test func onlyAnOpenReviewOrARunningMoveHoldsScheduledCleans() {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        let row = LargeFile(path: URL(fileURLWithPath: "/tmp/purge-434-\(UUID().uuidString)/a.mov"), sizeBytes: 1, lastUsed: Date(), category: .video)
        let request = LargeFileMoveRequest(files: [row], destination: URL(fileURLWithPath: "/tmp", isDirectory: true))
        store.pendingLargeFileMove = request
        #expect(store.isReviewingOrCleaning)
        request.session.phase = .moving(nil)
        #expect(store.isReviewingOrCleaning)
        request.session.phase = .done(LargeFileMoveReport(date: Date(), destination: request.destination, moved: [], skipped: []))
        #expect(!store.isReviewingOrCleaning)
        #expect(store.isAnotherSheetOpen)
    }

    @Test func aRunningMoveCannotBeDismissed() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        let row = LargeFile(path: URL(fileURLWithPath: "/tmp/purge-434-\(UUID().uuidString)/a.mov"), sizeBytes: 1, lastUsed: Date(), category: .video)
        store.pendingLargeFileMove = LargeFileMoveRequest(files: [row], destination: URL(fileURLWithPath: "/tmp", isDirectory: true))
        store.pendingLargeFileMove?.session.phase = .moving(nil)
        store.dismissLargeFileMove()
        #expect(store.pendingLargeFileMove != nil)
    }

    /// The panel isn't modal. A second Move to… that opened meanwhile, or a
    /// running move, must not be replaced by the first panel's answer.
    @Test func aLatePanelAnswerReplacesNothing() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        let first = LargeFile(path: URL(fileURLWithPath: "/tmp/purge-434-\(UUID().uuidString)/a.mov"), sizeBytes: 1, lastUsed: Date(), category: .video)
        let second = LargeFile(path: URL(fileURLWithPath: "/tmp/purge-434-\(UUID().uuidString)/b.mov"), sizeBytes: 1, lastUsed: Date(), category: .video)
        store.largeFiles = [first, second]
        let drive = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let other = LargeFileMoveRequest(files: [second], destination: drive)
        store.pickLargeFileMoveDestination = { _ in
            store.pendingLargeFileMove = other
            return drive
        }
        await store.requestLargeFileMove(for: first)
        #expect(store.pendingLargeFileMove?.id == other.id)

        // Change… answered after Move started.
        store.pickLargeFileMoveDestination = { _ in
            store.pendingLargeFileMove?.session.phase = .moving(nil)
            return URL(fileURLWithPath: "/private", isDirectory: true)
        }
        await store.changeLargeFileMoveDestination()
        #expect(store.pendingLargeFileMove?.id == other.id)
        #expect(store.pendingLargeFileMove?.destination == drive)

        // Another kind of sheet opened while the panel was up.
        store.pendingLargeFileMove = nil
        store.pickLargeFileMoveDestination = { _ in
            store.pendingRemoveDownload = RemoveDownloadRequest(files: [first])
            return drive
        }
        await store.requestLargeFileMove(for: first)
        #expect(store.pendingLargeFileMove == nil)
        store.pendingRemoveDownload = nil
    }

    @Test func theFolderPanelBeingCancelledOpensNothing() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        store.pickLargeFileMoveDestination = { _ in nil }
        let row = LargeFile(path: URL(fileURLWithPath: "/tmp/purge-434-\(UUID().uuidString)/a.mov"), sizeBytes: 1, lastUsed: Date(), category: .video)
        store.largeFiles = [row]
        await store.requestLargeFileMove(for: row)
        #expect(store.pendingLargeFileMove == nil)
    }
}

@Suite("Move to another drive: the Trash step (#434)")
struct LargeFileMoveTrashStepTests {
    private let fm = FileManager.default

    private func home() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("purge-434-trash-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: url.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        return url
    }

    @Test func aNoRightBeforeTheMoveLeavesTheFile() async throws {
        let home = try home()
        defer { try? fm.removeItem(at: home) }
        let file = home.appendingPathComponent("Downloads/Film.mov")
        try Data(repeating: 1, count: 100).write(to: file)
        let trash = FakeTrash()
        let deleter = FileDeleter(home: home, trash: trash.trash)

        let refused = try await deleter.deleteUserSelectedFiles(at: [file], largeFilesOnly: true, beforeTrash: { _ in false })
        #expect(refused.deletedItems.isEmpty)
        #expect(refused.skippedItems.map(\.path) == [file.path])
        #expect(trash.trashedPaths.isEmpty)

        let allowed = try await deleter.deleteUserSelectedFiles(at: [file], largeFilesOnly: true, beforeTrash: { _ in true })
        #expect(allowed.deletedItems.map(\.path) == [file.path])
    }

    /// Move to… answers to the Large Files gate alone: a leftover the
    /// uninstaller's gate would take is refused.
    @Test func largeFilesOnlyRefusesWhatAnotherGateWouldTake() async throws {
        let home = try home()
        defer { try? fm.removeItem(at: home) }
        let leftover = home.appendingPathComponent("Library/Application Support/com.example.app/data.bin")
        try fm.createDirectory(at: leftover.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100).write(to: leftover)
        let trash = FakeTrash()
        let deleter = FileDeleter(home: home, trash: trash.trash)

        let report = try await deleter.deleteUserSelectedFiles(at: [leftover], largeFilesOnly: true)
        #expect(report.deletedItems.isEmpty)
        #expect(trash.trashedPaths.isEmpty)
    }
}

private extension JSONEncoder {
    static var iso8601: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

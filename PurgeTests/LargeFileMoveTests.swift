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
        let otherDrive: (URL) -> AnyHashable? = { url in
            url.path.hasPrefix(destination.resolvingSymlinksInPath().path) ? "drive" : "mac"
        }

        #expect(LargeFileMovePolicy.destinationRefusalKey(
            for: destination, sources: [file], volumeID: otherDrive, isReadOnly: { _ in false }
        ) == nil)

        // The same disk: copying there frees nothing.
        #expect(LargeFileMovePolicy.destinationRefusalKey(
            for: destination, sources: [file], volumeID: { _ in "mac" }, isReadOnly: { _ in false }
        ) == LargeFileMovePolicy.sameDiskKey)

        // The live rule on a temporary folder: it shares the files' disk.
        #expect(LargeFileMovePolicy.destinationRefusalKey(for: destination, sources: [file]) == LargeFileMovePolicy.sameDiskKey)
        // A file whose folder is gone is still judged by the disk it was on,
        // through the nearest folder that exists.
        let orphan = sources.appendingPathComponent("gone/deeper/a.bin")
        #expect(LargeFileMovePolicy.destinationRefusalKey(for: destination, sources: [orphan]) == LargeFileMovePolicy.sameDiskKey)

        #expect(LargeFileMovePolicy.destinationRefusalKey(
            for: destination, sources: [file], volumeID: otherDrive, isReadOnly: { _ in true }
        ) == LargeFileMovePolicy.readOnlyDestinationKey)

        #expect(LargeFileMovePolicy.destinationRefusalKey(
            for: destination.appendingPathComponent("gone", isDirectory: true), sources: [file],
            volumeID: otherDrive, isReadOnly: { _ in false }
        ) == LargeFileMovePolicy.missingDestinationKey)

        let trash = destination.appendingPathComponent(".Trashes/501", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        #expect(LargeFileMovePolicy.destinationRefusalKey(
            for: trash, sources: [file], volumeID: otherDrive, isReadOnly: { _ in false }
        ) == LargeFileMovePolicy.trashDestinationKey)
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

    var trash: LargeFileMover.Trash {
        { [self] url, size in
            lock.lock()
            defer { lock.unlock() }
            guard !refuses else { return nil }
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
            chunkBytes: chunk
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
                LargeFileMoveSkip(path: "/Users/me/Movies/b.mov", reasonKey: LargeFileMover.trashFailedKey, copyPath: "/Volumes/Backup/Archive/b.mov"),
                LargeFileMoveSkip(path: "/Users/me/Movies/c.mov", reasonKey: LargeFileMover.openInAppKey),
            ]
        )
        let entry = CleanupHistoryStore.entry(for: report)
        #expect(entry.kind == .movedToAnotherDrive)
        #expect(entry.destination == destination.path)
        #expect(entry.deletedItems.map(\.path) == ["/Users/me/Movies/a.mov"])
        #expect(entry.trashedItems.map(\.path) == ["/Users/me/Movies/a.mov"])
        #expect(entry.bytesMovedToTrash == 900)
        // Only the file with a copy on the drive is recorded: the others are
        // as they were.
        #expect(entry.skippedItems.map(\.path) == ["/Users/me/Movies/b.mov"])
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
                destinationRefusal: { _, _ in nil }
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

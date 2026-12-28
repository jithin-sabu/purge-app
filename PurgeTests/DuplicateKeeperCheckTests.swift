import Foundation
import Testing
@testable import Purge

/// Delete extra copies promises to keep one good copy. The list it works from can
/// be days old, so each copy moves only while the kept one is still there and
/// both are still the files that were compared.
@MainActor
@Suite("Delete extra copies keeps a copy that is really there")
struct DuplicateKeeperCheckTests {
    private let fm = FileManager.default

    /// Two identical files in a throwaway home, scanned, with the review open.
    @MainActor
    private final class Fixture {
        let home: URL
        let keeper: URL
        let copy: URL
        let trash = FakeTrash()
        let scans = FakeScans()
        let store: PurgeStore

        init(keeperName: String = "Movies/film.bin", copyName: String = "Downloads/film copy.bin") async throws {
            let fm = FileManager.default
            home = fm.temporaryDirectory.appendingPathComponent("purge-keeper-\(UUID().uuidString)", isDirectory: true)
            keeper = home.appendingPathComponent(keeperName)
            copy = home.appendingPathComponent(copyName)
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            for url in [keeper, copy] {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(repeating: 0x5A, count: 64 * 1024).write(to: url)
                try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            }
            scans.hasAccess = true
            scans.largeFileEvents = [keeper, copy].map {
                .file(LargeFile(path: $0, sizeBytes: 64 * 1024, lastUsed: date, category: .other))
            }
            store = scans.makeStore(fileDeleter: FileDeleter(home: home, trash: trash.trash))
            await store.scanLargeFiles()
            let store = store
            try #require(await eventually { !store.largeFileDuplicates.isChecking && !store.largeFileDuplicates.index.isEmpty })
            store.requestDuplicateCleanup()
            try #require(store.pendingDuplicateCleanup?.sets.count == 1)
        }

        /// Confirms the review, keeping `keeper`.
        func confirm() async throws {
            let set = try #require(store.pendingDuplicateCleanup?.sets.first)
            await store.confirmDuplicateCleanup(keeperByGroupID: [set.id: keeper.standardizedFileURL.path])
        }

        var copyPath: String { copy.standardizedFileURL.path }

        func cleanUp() {
            scans.cleanUp()
            try? FileManager.default.removeItem(at: home)
        }
    }

    /// Nothing moved, and the finished screen says why.
    private func expectCopyStayed(_ fixture: Fixture, _ comment: Comment) throws {
        #expect(fixture.trash.trashedPaths == [], comment)
        let session = try #require(fixture.store.manualDeletionSession)
        #expect(session.failedItems.map(\.path) == [fixture.copyPath], comment)
        #expect(session.failedItems.first?.reason.explanation.hasPrefix("One of these copies") == true, comment)
        #expect(session.failedItems.first?.reason.showsRetry == false, comment)
    }

    @Test func anUnchangedPairLosesItsExtraCopy() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanUp() }
        try await fixture.confirm()
        #expect(fixture.trash.trashedPaths == [fixture.copyPath])
        #expect(fixture.store.manualDeletionSession?.failedItems.isEmpty == true)
    }

    @Test func aCopyStaysWhenTheKeptOneIsGone() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanUp() }
        try fm.removeItem(at: fixture.keeper)
        try await fixture.confirm()
        try expectCopyStayed(fixture, "the kept file was deleted")
    }

    @Test func aCopyStaysWhenEitherFileWasEdited() async throws {
        for editsKeeper in [true, false] {
            let fixture = try await Fixture()
            defer { fixture.cleanUp() }
            // The same size, so only the date tells.
            try Data(repeating: 0x33, count: 64 * 1024).write(to: editsKeeper ? fixture.keeper : fixture.copy)
            try await fixture.confirm()
            try expectCopyStayed(fixture, "edited the \(editsKeeper ? "kept file" : "copy")")
        }
    }

    /// An app can edit a file and put its date back. Only the change time tells,
    /// and a Finder tag moves that too, so then the contents are read again.
    @Test func anEditThatPutsTheDateBackIsSeenAndATagIsNotAnEdit() async throws {
        let edited = try await Fixture()
        defer { edited.cleanUp() }
        let date = try #require(fm.attributesOfItem(atPath: edited.keeper.path)[.modificationDate] as? Date)
        try Data(repeating: 0x33, count: 64 * 1024).write(to: edited.keeper)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: edited.keeper.path)
        try await edited.confirm()
        try expectCopyStayed(edited, "edited, with the date put back")

        let tagged = try await Fixture()
        defer { tagged.cleanUp() }
        try #require(setxattr(tagged.keeper.path, "com.example.tag", "red", 3, 0, 0) == 0)
        try await tagged.confirm()
        #expect(tagged.trash.trashedPaths == [tagged.copyPath])
    }

    /// The user can pick another copy to keep, and a set can hold more than two.
    @Test func theCopyTheUserPicksIsTheOneChecked() throws {
        let folder = fm.temporaryDirectory.appendingPathComponent("purge-keeper-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = ["a", "b", "c"].map { folder.appendingPathComponent($0) }
        for url in urls { try Data("same".utf8).write(to: url) }
        let files = urls.map { LargeFile(path: $0, sizeBytes: 4, lastUsed: Date(), category: .other) }
        let digest = try #require(DuplicateFileDetector.contentDigest(of: urls[0]))
        let stamps = Dictionary(uniqueKeysWithValues: files.compactMap { file in
            DuplicateFileStamp(path: file.id).map { (file.id, $0) }
        })
        func check(_ stamps: [String: DuplicateFileStamp], keeping keeper: Int) -> DuplicateKeeperCheck {
            DuplicateKeeperCheck(
                sets: [DuplicateCopySet(id: digest, copies: files, suggestedKeeperID: files[0].id, stamps: stamps)],
                keeperByGroupID: [digest: files[keeper].id]
            )
        }

        let keepsB = check(stamps, keeping: 1)
        #expect(urls.map(keepsB.mayTrash) == [true, false, true])
        // Nothing is known about a file that was never stamped.
        #expect(urls.map(check([:], keeping: 1).mayTrash) == [false, false, false])

        // The suggested copy going changes nothing. The picked one does.
        try fm.removeItem(at: urls[0])
        #expect(keepsB.mayTrash(urls[2]))
        try Data("longer".utf8).write(to: urls[1])
        #expect(!keepsB.mayTrash(urls[2]))
    }

    /// Files read again by the check, in order.
    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ url: URL) { lock.lock(); defer { lock.unlock() }; names.append(url.lastPathComponent) }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return names }
    }

    /// Three copies of one file and a check that keeps "a", with its reads noted.
    /// `whileReading` runs during each read.
    private func threeCopies(
        in folder: URL, reads: Reads, keepsChangeTime: Bool = true, failsFirstRead: Bool = false,
        whileReading: @escaping @Sendable (URL) -> Void = { _ in }
    ) throws -> (urls: [URL], check: DuplicateKeeperCheck) {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = ["a", "b", "c"].map { folder.appendingPathComponent($0) }
        for url in urls { try Data("same".utf8).write(to: url) }
        let files = urls.map { LargeFile(path: $0, sizeBytes: 4, lastUsed: Date(), category: .other) }
        let set = DuplicateCopySet(
            id: try #require(DuplicateFileDetector.contentDigest(of: urls[0])), copies: files, suggestedKeeperID: files[0].id,
            stamps: Dictionary(uniqueKeysWithValues: files.compactMap { file in DuplicateFileStamp(path: file.id).map { (file.id, $0) } })
        )
        return (urls, DuplicateKeeperCheck(sets: [set], keeperByGroupID: [:], digest: { url in
            reads.add(url)
            whileReading(url)
            if failsFirstRead, reads.all.count == 1 { return nil }
            return DuplicateFileDetector.contentDigest(of: url)
        }, keepsChangeTime: { _ in keepsChangeTime }))
    }

    /// Every copy in a set shares the kept file, so a tag on it must not mean
    /// one read of a large file for each.
    @Test func aTaggedKeptFileIsReadOnce() throws {
        let folder = fm.temporaryDirectory.appendingPathComponent("purge-keeper-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let reads = Reads()
        let (urls, check) = try threeCopies(in: folder, reads: reads)
        try #require(setxattr(urls[0].path, "com.example.tag", "red", 3, 0, 0) == 0)
        #expect(check.mayTrash(urls[1]) && check.mayTrash(urls[2]) && check.mayTrash(urls[1]))
        #expect(reads.all == ["a"])

        // Written to since that read, with the date put back.
        let date = try #require(fm.attributesOfItem(atPath: urls[0].path)[.modificationDate] as? Date)
        try Data("edit".utf8).write(to: urls[0])
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: urls[0].path)
        #expect(!check.mayTrash(urls[1]) && !check.mayTrash(urls[2]))
    }

    /// A drive that hiccups once must not turn into "this file has changed".
    @Test func aFailedReadIsNotRemembered() throws {
        let folder = fm.temporaryDirectory.appendingPathComponent("purge-keeper-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let (urls, check) = try threeCopies(in: folder, reads: Reads(), failsFirstRead: true)
        try #require(setxattr(urls[0].path, "com.example.tag", "red", 3, 0, 0) == 0)
        #expect(!check.mayTrash(urls[1]))
        #expect(check.mayTrash(urls[1]))
    }

    /// Reading the copy can take a while, and the kept file can change meanwhile.
    @Test(arguments: ["a", "b"])
    func anEditDuringTheOtherFilesReadIsSeen(edited: String) throws {
        let folder = fm.temporaryDirectory.appendingPathComponent("purge-keeper-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let reads = Reads()
        let (urls, check) = try threeCopies(in: folder, reads: reads) { url in
            guard url.lastPathComponent != edited else { return }
            try? Data("edit".utf8).write(to: folder.appendingPathComponent(edited))
        }
        for url in urls.prefix(2) { try #require(setxattr(url.path, "com.example.tag", "red", 3, 0, 0) == 0) }
        #expect(!check.mayTrash(urls[1]))
        #expect(!reads.all.isEmpty)
    }

    /// exFAT and FAT give the modified time as the change time (checked on
    /// macOS 27.0), so an edit that puts the date back leaves no trace there.
    @Test func aDriveWithoutChangeTimesIsReadEveryTime() throws {
        let folder = fm.temporaryDirectory.appendingPathComponent("purge-keeper-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let reads = Reads()
        let (urls, check) = try threeCopies(in: folder, reads: reads, keepsChangeTime: false)
        #expect(check.mayTrash(urls[1]) && check.mayTrash(urls[2]))
        #expect(reads.all == ["b", "a", "c", "a"])
        #expect(DuplicateKeeperCheck.driveKeepsChangeTime(folder.path))
        #expect(!DuplicateKeeperCheck.driveKeepsChangeTime(folder.appendingPathComponent("missing").path))
    }

    /// The list drops rows and restates sizes after the pass. What each file
    /// looked like has to come along.
    @Test func theStampsOutliveChangesToTheList() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanUp() }
        let group = try #require(fixture.store.largeFileDuplicates.index.groups.first)
        #expect(Set(group.stamps.keys) == [fixture.keeper.standardizedFileURL.path, fixture.copyPath])
        var three = group
        three = DuplicateGroup(id: group.id, fileIDs: group.fileIDs + ["/gone"], sizeBytes: 1, stamps: group.stamps)
        let restated = group.fileIDs.map {
            LargeFile(path: URL(fileURLWithPath: $0), sizeBytes: 2, lastUsed: Date(), category: .other)
        }
        let index = DuplicateIndex(groups: [three]).removing(fileIDs: ["/gone"]).withDisplaySizes(from: restated)
        #expect(index.groups.first?.sizeBytes == 2)
        #expect(index.groups.first?.stamps == group.stamps)
    }

    /// The kept name now leads to the copy itself, so moving the copy would
    /// leave nothing. The dates match, so only the file's identity tells.
    @Test func aCopyStaysWhenTheKeptNameLeadsToIt() async throws {
        let linkedFile = try await Fixture()
        defer { linkedFile.cleanUp() }
        try fm.removeItem(at: linkedFile.keeper)
        try fm.createSymbolicLink(at: linkedFile.keeper, withDestinationURL: linkedFile.copy)
        try await linkedFile.confirm()
        try expectCopyStayed(linkedFile, "the kept file became a link")

        let hardLinked = try await Fixture()
        defer { hardLinked.cleanUp() }
        try fm.removeItem(at: hardLinked.keeper)
        try fm.linkItem(at: hardLinked.copy, to: hardLinked.keeper)
        try await hardLinked.confirm()
        try expectCopyStayed(hardLinked, "the kept file became a second name for the copy")

        let linkedFolder = try await Fixture(keeperName: "Movies/film.bin", copyName: "Downloads/film.bin")
        defer { linkedFolder.cleanUp() }
        let movies = linkedFolder.keeper.deletingLastPathComponent()
        try fm.removeItem(at: movies)
        try fm.createSymbolicLink(at: movies, withDestinationURL: linkedFolder.copy.deletingLastPathComponent())
        #expect(fm.fileExists(atPath: linkedFolder.keeper.path))
        try await linkedFolder.confirm()
        try expectCopyStayed(linkedFolder, "the kept file's folder became a link")
    }

    /// A Retry can come long after the clean.
    @Test func aRetryChecksTheKeptCopyAgain() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanUp() }
        fixture.trash.failNextCalls(1)
        try await fixture.confirm()
        let session = try #require(fixture.store.manualDeletionSession)
        let failure = try #require(session.failedItems.first)
        #expect(failure.reason.showsRetry)

        try fm.removeItem(at: fixture.keeper)
        #expect(await fixture.store.retryCleanFailure(failure, session: session) == nil)
        try expectCopyStayed(fixture, "the kept file was deleted before Retry")
    }

    @Test func aRetryWithTheKeptCopyInPlaceStillWorks() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanUp() }
        fixture.trash.failNextCalls(1)
        try await fixture.confirm()
        let session = try #require(fixture.store.manualDeletionSession)
        let failure = try #require(session.failedItems.first)
        #expect(await fixture.store.retryCleanFailure(failure, session: session) != nil)
        #expect(fixture.trash.trashedPaths == [fixture.copyPath])
    }
}

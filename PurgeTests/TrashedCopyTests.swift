import Darwin
import Foundation
import os
import Testing
@testable import Purge

/// The finished screen deletes for good only what its clean moved to the Trash
/// (#368). Every test uses a Trash folder of its own.
@Suite("Only this clean's items are deleted from the Trash")
struct TrashedCopyTests {
    private let fixture = TrashFixture()
    private var trash: URL { fixture.trash }
    private var root: URL { fixture.root }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func trashNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: trash.path).sorted()
    }

    @Test func deletesTheCopyAndLeavesTheRestOfTheTrash() async throws {
        defer { fixture.cleanUp() }
        let copy = try fixture.trashFolder("cache", files: ["inner/file", "inner/deep/file"])
        try fixture.write(trash.appendingPathComponent("photo.jpg"))

        let result = await fixture.remover.remove([copy])

        #expect(result.deleted == [copy])
        #expect(try trashNames() == ["photo.jpg"])
    }

    /// The user put the item back and something else now has its name.
    @Test func aDifferentFileWithTheSameNameStays() async throws {
        defer { fixture.cleanUp() }
        let copy = try fixture.trashFile("cache")
        let putBack = root.appendingPathComponent("cache")
        try FileManager.default.moveItem(at: copy.url, to: putBack)
        try fixture.write(copy.url, "another file")

        let result = await fixture.remover.remove([copy])

        #expect(result == .init(noLongerThere: [copy]))
        #expect(exists(copy.url) && exists(putBack))
    }

    /// The engine's move and the file it reads back must be the same file.
    @Test func aFileThatTookTheNameDuringTheMoveIsNotRecorded() throws {
        defer { fixture.cleanUp() }
        let original = root.appendingPathComponent("original")
        let other = trash.appendingPathComponent("original")
        try fixture.write(original)
        try fixture.write(other)
        let source = TrashedCopy.Identity(at: original)
        #expect(TrashedCopy(at: other, source: source, itemPath: "/o", sizeBytes: 1) == nil)
        #expect(TrashedCopy(at: other, source: nil, itemPath: "/o", sizeBytes: 1) == nil)
    }

    /// Like Empty Trash: what was added or written since the clean goes too.
    @Test(arguments: ["new", "inner/new", "inner/deep/new"])
    func aFolderSomethingWasAddedToIsDeletedWhole(added: String) async throws {
        defer { fixture.cleanUp() }
        let copy = try fixture.trashFolder("cache", files: ["inner/deep/file"])
        try fixture.write(copy.url.appendingPathComponent(added), "added later")

        #expect(await fixture.remover.remove([copy]).deleted == [copy])
        #expect(try trashNames().isEmpty)
    }

    @Test func aFileWrittenToInTheTrashIsDeleted() async throws {
        defer { fixture.cleanUp() }
        let file = try fixture.trashFile("notes")
        let folder = try fixture.trashFolder("cache", files: ["a", "inner/b"])
        for url in [file.url, folder.url.appendingPathComponent("inner/b")] {
            let handle = try FileHandle(forWritingTo: url)
            try handle.write(contentsOf: Data("edited".utf8))
            try handle.close()
        }

        #expect(await fixture.remover.remove([file, folder]).deleted == [file, folder])
        #expect(try trashNames().isEmpty)
    }

    @Test func aFileOnlyItsAttributesChangedOnIsDeleted() async throws {
        defer { fixture.cleanUp() }
        let folder = try fixture.trashFolder("cache", files: ["future", "tagged"]) { folder in
            try? FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: 86_400)],
                ofItemAtPath: folder.appendingPathComponent("future").path)
        }
        #expect(setxattr(folder.url.appendingPathComponent("tagged").path, "com.purge.test", "x", 1, 0, 0) == 0)

        #expect(await fixture.remover.remove([folder]).deleted == [folder])
    }

    @Test func aFolderWithAPartAnAccessListProtectsStaysWhole() async throws {
        defer { fixture.cleanUp() }
        let folder = try fixture.trashFolder("cache", files: ["a", "kept", "z"])
        let kept = folder.url.appendingPathComponent("kept").path
        func chmodACL(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/chmod")
            process.arguments = arguments + [kept]
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        try chmodACL("+a", "everyone deny delete")

        let result = await fixture.remover.remove([folder])

        #expect(result.remaining == [folder])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() == ["a", "kept", "z"])
        try chmodACL("-N")
    }

    /// An unreadable file can still be deleted, so the folder goes whole.
    @Test func aFolderWithAnUnreadableFileAndABrokenLinkIsDeleted() async throws {
        defer { fixture.cleanUp() }
        let folder = try fixture.trashFolder("cache", files: ["a", "secret"]) { folder in
            chmod(folder.appendingPathComponent("secret").path, 0)
            symlink("/nowhere/368", folder.appendingPathComponent("broken").path)
        }
        #expect(await fixture.remover.remove([folder]).deleted == [folder])
        #expect(try trashNames().isEmpty)
    }

    /// Deleting would stop halfway, so nothing in it is deleted.
    @Test func aFolderWithAPartThatCannotBeDeletedStaysWhole() async throws {
        defer { fixture.cleanUp() }
        let readOnly = try fixture.trashFolder("module", files: ["a", "locked/b"]) { folder in
            chmod(folder.appendingPathComponent("locked").path, 0o555)
        }
        let immutable = try fixture.trashFolder("flagged", files: ["a", "b"]) { folder in
            chflags(folder.appendingPathComponent("b").path, UInt32(UF_IMMUTABLE))
        }
        defer {
            chmod(readOnly.url.appendingPathComponent("locked").path, 0o755)
            chflags(immutable.url.appendingPathComponent("b").path, 0)
        }

        let result = await fixture.remover.remove([readOnly, immutable])

        #expect(result.remaining == [readOnly, immutable])
        #expect(result.reasons == [readOnly.url: .locked, immutable.url: .locked])
        #expect(exists(readOnly.url.appendingPathComponent("a")))
        #expect(exists(readOnly.url.appendingPathComponent("locked/b")))
        #expect(exists(immutable.url.appendingPathComponent("a")))
    }

    /// One huge folder must not leave the bar still: it moves with the files in
    /// it, only forward, and never past the folder's own share.
    @Test func progressMovesInsideALargeFolder() async throws {
        defer { fixture.cleanUp() }
        let small = try fixture.trashFile("small", item: "/368/small", size: 100)
        let files = (0..<40).map { "d\($0 % 4)/f\($0)" }
        let large = try fixture.trashFolder("large", files: files, item: "/368/large", size: 900)

        let (result, updates) = await progress(removing: [small, large])

        #expect(result.deleted == [small, large])
        #expect(updates.first == .init(itemPath: nil, settledWeight: 0))
        #expect(updates.filter { $0.itemPath == "/368/small" }.map(\.settledWeight) == [0, 100])
        let inside = updates.filter { $0.itemPath == "/368/large" }.map(\.settledWeight)
        #expect(inside.first == 100 && inside.last == 1000)
        #expect(inside.contains { $0 > 100 && $0 < 1000 })
        #expect(updates.map(\.settledWeight) == updates.map(\.settledWeight).sorted())
    }

    /// A locked copy is dealt with before anything goes, so its share is already
    /// behind the first copy that is deleted.
    @Test func aLockedCopyCountsAsSettled() async throws {
        defer { fixture.cleanUp() }
        let copy = try fixture.trashFile("cache", item: "/368/cache", size: 2)
        let locked = try fixture.trashFile("flagged", item: "/368/flagged", size: 3)
        chflags(locked.url.path, UInt32(UF_IMMUTABLE))
        defer { chflags(locked.url.path, 0) }

        let (result, updates) = await progress(removing: [copy, locked])

        #expect(result.deleted == [copy] && result.remaining == [locked])
        #expect(updates.filter { $0.itemPath == "/368/cache" }.map(\.settledWeight) == [3, 5])
        #expect(!updates.contains { $0.itemPath == "/368/flagged" })
    }

    /// Removes `copies` with every file reported, however fast the disk is.
    private func progress(
        removing copies: [TrashedCopy]
    ) async -> (TrashedCopyRemover.Result, [TrashedCopyRemover.Progress]) {
        let seen = OSAllocatedUnfairLock(initialState: [TrashedCopyRemover.Progress]())
        let remover = TrashedCopyRemover(trashFolder: trash, progressInterval: .zero)
        let result = await remover.remove(copies) { update in
            seen.withLock { $0.append(update) }
        }
        return (result, seen.withLock { $0 })
    }

    @Test func anItemThatFailsToDeleteGoesBackUnderItsName() async throws {
        defer { fixture.cleanUp() }
        let copy = try fixture.trashFile("cache")
        let failing = TrashedCopyRemover(
            trashFolder: trash, delete: { _ in throw CocoaError(.fileWriteNoPermission) })

        let result = await failing.remove([copy])

        #expect(result.remaining == [copy] && result.reasons == [copy.url: .failed])
        #expect(try trashNames() == ["cache"])
    }

    /// Something took the copy's name while the delete ran. The copy goes back
    /// under another name, and that is the one a second try deletes.
    @Test func aCopyPutBackUnderAnotherNameIsFoundAgain() async throws {
        defer { fixture.cleanUp() }
        let copy = try fixture.trashFile("cache")
        let newcomer = trash.appendingPathComponent("cache")
        let failing = TrashedCopyRemover(trashFolder: trash, delete: { _ in
            try Data("someone else's".utf8).write(to: newcomer)
            throw CocoaError(.fileWriteNoPermission)
        })

        let kept = try #require(await failing.remove([copy]).remaining.first)

        #expect(kept.url != copy.url && kept.url.lastPathComponent.hasSuffix(" cache"))
        #expect(TrashedCopy.Identity(at: kept.url) == copy.identity)

        #expect(await fixture.remover.remove([kept]).deleted == [kept])
        #expect(try trashNames() == ["cache"])
        #expect(try String(contentsOf: newcomer, encoding: .utf8) == "someone else's")
    }

    /// The delete failed and the Trash then refused the copy back. It is
    /// reported where it is, with a reason that is not tried again.
    @Test func aCopyThatCannotGoBackIsReportedWhereItIs() async throws {
        defer { fixture.cleanUp() }
        let copy = try fixture.trashFile("cache")
        let trash = trash
        defer { chmod(trash.path, 0o755) }
        let failing = TrashedCopyRemover(trashFolder: trash, delete: { _ in
            chmod(trash.path, 0o555)
            throw CocoaError(.fileWriteNoPermission)
        })

        let result = await failing.remove([copy])
        chmod(trash.path, 0o755)

        let kept = try #require(result.remaining.first)
        let folder = kept.url.deletingLastPathComponent().lastPathComponent
        #expect(folder.hasPrefix("Purge ") && kept.url.lastPathComponent == "cache")
        #expect(result.reasons == [kept.url: .stranded(folder: folder)])
        #expect(TrashedCopy.Identity(at: kept.url) == copy.identity)
        #expect(!TrashedCopyRemover.KeptReason.stranded(folder: folder).canRetry)
    }

    /// The longest name a file can have leaves no room for the prefix, so the
    /// other name is cut to fit and keeps the end, where the extension is.
    @Test func aCopyWithTheLongestNameStillGoesBack() async throws {
        defer { fixture.cleanUp() }
        let name = String(repeating: "n", count: 251) + ".zip"
        let copy = try fixture.trashFile(name)
        let newcomer = trash.appendingPathComponent(name)
        let failing = TrashedCopyRemover(trashFolder: trash, delete: { _ in
            try Data("someone else's".utf8).write(to: newcomer)
            throw CocoaError(.fileWriteNoPermission)
        })

        let kept = try #require(await failing.remove([copy]).remaining.first)

        #expect(kept.url.deletingLastPathComponent().path == trash.path)
        #expect(kept.url.lastPathComponent.utf8.count == 255 && kept.url.pathExtension == "zip")
        #expect(TrashedCopy.Identity(at: kept.url) == copy.identity)
        #expect(try trashNames().count == 2)
        let fallback = TrashedCopyRemover.fallbackName(for: String(repeating: "\u{e9}", count: 127) + "x")
        #expect(fallback.utf8.count <= 255 && fallback.hasSuffix("x"))
    }

    /// A process that still has the copy open could write to it while it is
    /// deleted. This one reads the real `lsof`.
    /// Like Empty Trash: an item a process still has open goes too. The
    /// process keeps what it has until it closes the file.
    @Test func aCopyAProcessHasOpenIsDeleted() async throws {
        defer { fixture.cleanUp() }
        let open = try fixture.trashFolder("open", files: ["inner/log"])
        let handle = try FileHandle(forWritingTo: open.url.appendingPathComponent("inner/log"))
        defer { try? handle.close() }

        #expect(await fixture.remover.remove([open]).deleted == [open])
        #expect(try trashNames().isEmpty)
    }

    @Test func nothingOutsideTheTrashIsDeleted() async throws {
        defer { fixture.cleanUp() }
        let outside = root.appendingPathComponent("documents/file")
        let nested = trash.appendingPathComponent("folder/file")
        try fixture.write(outside)
        try fixture.write(nested)
        for url in [outside, nested, trash, trash.appendingPathComponent("../documents/file")] {
            let copy = try #require(fixture.copy(at: url))
            #expect(await fixture.remover.offered([copy]).isEmpty)
            #expect(await fixture.remover.remove([copy]).deleted.isEmpty)
        }
        #expect(exists(outside) && exists(nested))
    }

    @Test func aLinkGoesWithoutWhatItPointsAt() async throws {
        defer { fixture.cleanUp() }
        let target = root.appendingPathComponent("documents/file")
        try fixture.write(target)
        let link = trash.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target.deletingLastPathComponent())

        let result = await fixture.remover.remove([try #require(fixture.copy(at: link))])

        #expect(result.deleted.count == 1)
        #expect(exists(target) && !exists(link))
    }

    @Test func aTrashThatIsALinkOrCannotBeListedOffersNothing() async throws {
        defer { fixture.cleanUp() }
        let copy = try fixture.trashFile("file")
        let linked = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: trash)
        let throughLink = try #require(fixture.copy(at: linked.appendingPathComponent("file")))
        #expect(await TrashedCopyRemover(trashFolder: linked).offered([throughLink]).isEmpty)
        #expect(await TrashedCopyRemover(trashFolder: linked).remove([throughLink]).remaining == [throughLink])

        chmod(trash.path, 0o311)
        defer { chmod(trash.path, 0o755) }
        #expect(TrashedCopy.Identity(at: copy.url) != nil)
        #expect(await fixture.remover.offered([copy]).isEmpty)
    }

    /// A folder emptied entry by entry is one item with many copies.
    @Test func anItemWithOneCopyElsewhereIsNotOffered() async throws {
        defer { fixture.cleanUp() }
        let a = try fixture.trashFile("a", item: "/logs")
        let b = try fixture.trashFile("b")
        let elsewhere = root.appendingPathComponent("iCloud/.Trash/c")
        try fixture.write(elsewhere)
        let c = try #require(fixture.copy(at: elsewhere, item: "/logs"))
        #expect(await fixture.remover.offered([a, c, b]) == [b])
    }

    @Test func theEngineRecordsWhereAnItemLanded() async throws {
        defer { fixture.cleanUp() }
        let movie = root.appendingPathComponent("home/Movies/old.mov")
        try fixture.write(movie)
        let report = try await fixture.deleter().deleteUserSelectedFiles(at: [movie])
        #expect(report.trashedCopies.map(\.url) == [trash.appendingPathComponent("old.mov")])
        #expect(await fixture.remover.offered(report.trashedCopies).count == 1)
    }
}

@MainActor
@Suite("What the finished screen and History say after deleting from the Trash")
struct TrashedCopyAccountingTests {
    private let fixture = TrashFixture()

    private func session(_ copies: [TrashedCopy], moved: Int, entry: UUID? = nil) -> DeletionSession {
        let session = DeletionSession.completed(
            bytesMovedToTrash: 10, elapsedSeconds: 1, movedToTrashCount: moved, failedItems: [])
        session.allowPermanentDeletion(historyEntryID: entry)
        session.offerTrashedCopies(copies)
        return session
    }

    private func saveEntry(_ items: [String: Int64]) throws -> UUID {
        let id = UUID()
        let report = DeletionReport(
            bytesMovedToTrash: items.values.reduce(0, +), bytesRemovedDirectly: 0,
            deletedItems: items.map { DeletedItem(path: $0.key, sizeBytes: $0.value, displayName: nil) },
            failedItems: [], skippedItems: [], capacityBefore: nil, capacityAfter: nil, timestamp: Date())
        CleanupHistoryStore.shared.append(id: id, trigger: .manual, report: report)
        return id
    }

    private func savedEntry(_ id: UUID) throws -> CleanupHistoryEntry {
        try #require(CleanupHistoryStore.shared.archive.entries.first { $0.id == id })
    }

    /// The screen names each item that stayed and why. One whose delete failed
    /// is offered again, and a locked one is not.
    @Test func anItemThatStayedIsListedWithItsReason() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let failed = try fixture.trashFile("busy", item: "/368/busy", size: 2)
        let locked = try fixture.trashFile("flagged", item: "/368/flagged", size: 3)
        chflags(locked.url.path, UInt32(UF_IMMUTABLE))
        defer { chflags(locked.url.path, 0) }
        let session = session([failed, locked], moved: 2)
        let trash = fixture.trash
        let failing = TrashedCopyRemover(trashFolder: trash, delete: { _ in throw CocoaError(.fileWriteNoPermission) })

        await scans.makeOfferingStore(trashedCopyRemover: failing).deleteTrashedCopies(of: session)

        #expect(session.keptInTrash == [
            KeptInTrash(itemPath: "/368/busy", reason: .failed),
            KeptInTrash(itemPath: "/368/flagged", reason: .locked),
        ])
        #expect(session.trashedCopies == [failed])
        #expect(session.movedToTrashCount == 2 && session.removedPermanentlyCount == 0)

        await scans.makeOfferingStore(trashedCopyRemover: fixture.remover).deleteTrashedCopies(of: session)

        #expect(session.keptInTrash == [KeptInTrash(itemPath: "/368/flagged", reason: .locked)])
        #expect(session.trashedCopies.isEmpty)
        #expect(session.movedToTrashCount == 1 && session.removedPermanentlyCount == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == ["flagged"])
    }

    /// The first try deletes part of a folder and the second the rest. History
    /// lists the folder once, with all of its bytes.
    @Test func aSecondTryMergesIntoTheSameHistoryRow() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let first = try fixture.trashFile("first", item: "/368/logs", size: 4)
        let second = try fixture.trashFile("second", item: "/368/logs", size: 5)
        let entry = try saveEntry(["/368/logs": 9])
        let session = session([first, second], moved: 1, entry: entry)
        let failingOnSecond = TrashedCopyRemover(trashFolder: fixture.trash, delete: { url in
            guard url.lastPathComponent != "second" else { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        })

        await scans.makeOfferingStore(trashedCopyRemover: failingOnSecond).deleteTrashedCopies(of: session)

        #expect(session.trashedCopies == [second] && session.removedPermanentlyCount == 0)
        var saved = try savedEntry(entry)
        #expect(saved.trashedItems.map(\.sizeBytes) == [5])
        #expect(saved.permanentlyDeletedItems.map(\.sizeBytes) == [4])

        await scans.makeOfferingStore(trashedCopyRemover: fixture.remover).deleteTrashedCopies(of: session)

        #expect(session.trashedCopies.isEmpty && session.removedPermanentlyCount == 1)
        saved = try savedEntry(entry)
        #expect(saved.trashedItems.isEmpty)
        #expect(saved.permanentlyDeletedItems.map(\.path) == ["/368/logs"])
        #expect(saved.permanentlyDeletedItems.map(\.sizeBytes) == [9])
        #expect(saved.bytesMovedToTrash == 0 && saved.bytesMovedToTrashByClean == 9)
    }

    /// The screen's bar starts over, ends full and names the last item, even when
    /// another item stayed.
    @Test func theBarEndsFullWhenAnItemStayed() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let copy = try fixture.trashFile("cache", item: "/368/cache", size: 2)
        let locked = try fixture.trashFile("flagged", item: "/368/flagged", size: 3)
        chflags(locked.url.path, UInt32(UF_IMMUTABLE))
        defer { chflags(locked.url.path, 0) }
        let session = session([copy, locked], moved: 2)

        await scans.makeOfferingStore(trashedCopyRemover: fixture.remover).deleteTrashedCopies(of: session)

        #expect(session.trashDeletionProgress == TrashDeletionProgress(itemName: "cache", fraction: 1))
        _ = session.beginDeletingTrashedCopies()
        #expect(session.trashDeletionProgress == TrashDeletionProgress())
    }

    /// Nothing was deleted, so the bar must not end full.
    @Test func theBarStaysEmptyWhenEveryItemStayed() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let locked = try fixture.trashFile("flagged", item: "/368/flagged", size: 3)
        chflags(locked.url.path, UInt32(UF_IMMUTABLE))
        defer { chflags(locked.url.path, 0) }
        let session = session([locked], moved: 1)

        #expect(await scans.makeOfferingStore(trashedCopyRemover: fixture.remover).deleteTrashedCopies(of: session))

        #expect(session.trashDeletionProgress == TrashDeletionProgress())
        #expect(!session.isDeletingTrashedCopies)
    }

    /// Items are checked 20 at a time. A locked batch moves the share that is dealt
    /// with, but not the bar.
    @Test func theBarStaysEmptyWhenTwoBatchesStayed() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let locked = try (10..<31).map { try fixture.trashFile("flagged\($0)", item: "/368/flagged\($0)", size: 3) }
        for copy in locked { chflags(copy.url.path, UInt32(UF_IMMUTABLE)) }
        defer { for copy in locked { chflags(copy.url.path, 0) } }
        let session = session(locked, moved: 21)

        await scans.makeOfferingStore(trashedCopyRemover: fixture.remover).deleteTrashedCopies(of: session)

        #expect(session.keptInTrash.count == 21)
        #expect(session.trashDeletionProgress == TrashDeletionProgress())
    }

    /// The screen puts its button back at once when another clean is running.
    @Test func aRefusedDeleteSaysNothingStarted() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let copy = try fixture.trashFile("cache", item: "/368/cache", size: 2)
        let session = session([copy], moved: 1)
        let store = scans.makeOfferingStore(trashedCopyRemover: fixture.remover)
        store.isDeleting = true

        #expect(await !store.deleteTrashedCopies(of: session))

        #expect(session.trashedCopies == [copy])
        #expect(FileManager.default.fileExists(atPath: copy.url.path))
    }

    /// Checking the next items names none of them, and the bar stays where it was.
    @Test func checkingTheNextItemsNamesNone() throws {
        defer { fixture.cleanUp() }
        let session = session([], moved: 0)
        session.noteTrashDeletionProgress(itemPath: "/368/a", fraction: 0.6)
        session.noteTrashDeletionProgress(itemPath: nil, fraction: 0.6)
        #expect(session.trashDeletionProgress == TrashDeletionProgress(itemName: nil, fraction: 0.6))
    }

    @Test func theBarNeverMovesBack() throws {
        defer { fixture.cleanUp() }
        let session = session([], moved: 0)
        session.noteTrashDeletionProgress(itemPath: "/368/a", fraction: 0.6)
        session.noteTrashDeletionProgress(itemPath: "/368/b", fraction: 0.4)
        #expect(session.trashDeletionProgress == TrashDeletionProgress(itemName: "b", fraction: 0.6))
    }

    /// A retry added a copy while the alert was open. The alert never counted
    /// it, so it is not deleted and stays offered.
    @Test func onlyTheCopiesTheAlertCountedAreDeleted() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let counted = try fixture.trashFile("counted", item: "/368/counted", size: 2)
        let late = try fixture.trashFile("late", item: "/368/late", size: 3)
        let session = session([counted, late], moved: 2)

        await scans.makeOfferingStore(trashedCopyRemover: fixture.remover)
            .deleteTrashedCopies(of: session, confirmed: [counted.url])

        #expect(session.trashedCopies == [late])
        #expect(session.movedToTrashCount == 1 && session.removedPermanentlyCount == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.trash.path) == ["late"])
    }

    /// One folder, three outcomes: an entry deleted, one whose delete failed
    /// and one that is locked. The failed entry can be tried again on its own,
    /// and the row keeps saying why the folder isn't gone.
    @Test func aCopyThatWentBackIsTriedAgainBesideALockedOne() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let gone = try fixture.trashFile("gone", item: "/368/logs", size: 1)
        let failed = try fixture.trashFile("failed", item: "/368/logs", size: 2)
        let locked = try fixture.trashFile("locked", item: "/368/logs", size: 3)
        chflags(locked.url.path, UInt32(UF_IMMUTABLE))
        defer { chflags(locked.url.path, 0) }
        let session = session([gone, failed, locked], moved: 1)
        let failingOnOne = TrashedCopyRemover(trashFolder: fixture.trash, delete: { url in
            guard url.lastPathComponent != "failed" else { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        })

        await scans.makeOfferingStore(trashedCopyRemover: failingOnOne).deleteTrashedCopies(of: session)

        #expect(session.keptInTrash == [KeptInTrash(itemPath: "/368/logs", reason: .locked)])
        #expect(session.trashedCopies == [failed])

        await scans.makeOfferingStore(trashedCopyRemover: fixture.remover).deleteTrashedCopies(of: session)

        #expect(session.keptInTrash == [KeptInTrash(itemPath: "/368/logs", reason: .locked)])
        #expect(session.trashedCopies.isEmpty)
        #expect(session.movedToTrashCount == 1 && session.removedPermanentlyCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.trash.path) == ["locked"])
    }

    @Test func aStrandedCopyNamesItsFolderAheadOfOtherReasons() {
        let stranded = TrashedCopyRemover.KeptReason.stranded(folder: "Purge 1")
        #expect(KeptInTrash.merged([.failed, .locked, stranded]) == stranded)
        #expect(KeptInTrash.merged([.failed, .locked]) == .locked)
        #expect(KeptInTrash.merged([.failed]) == .failed)
    }

    @Test func deletedItemsMoveToDeletedPermanently() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let copy = try fixture.trashFile("a", item: "/368/a", size: 2)
        let entry = try saveEntry(["/368/a": 2, "/368/b": 3])
        let session = session([copy], moved: 2, entry: entry)
        let store = scans.makeOfferingStore(trashedCopyRemover: fixture.remover)

        await store.deleteTrashedCopies(of: session)

        #expect(session.movedToTrashCount == 1 && session.removedPermanentlyCount == 1)
        #expect(session.trashedCopies.isEmpty && !session.isDeletingTrashedCopies && !store.isDeleting)
        #expect(!session.someTrashedCopiesStayed && !session.someTrashedCopiesWereGone)
        let saved = try savedEntry(entry)
        #expect(saved.permanentlyDeletedItems.map(\.path) == ["/368/a"])
        #expect(saved.trashedItems.map(\.path) == ["/368/b"])
        #expect(saved.bytesMovedToTrash == 3 && saved.bytesDeletedPermanently == 2)
        #expect(saved.bytesMovedToTrashByClean == 5)
        #expect(CleanupLedgerStore.HistorySnapshot(saved).bytesMovedToTrash == 5)
    }

    /// Delete extra copies kept one file and moved the other here. Nothing deleted
    /// from the Trash comes back, so the kept one is looked at once more.
    @Test func anExtraCopyStaysInTheTrashOnceTheKeptOneIsGone() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let kept = ["one", "two"].map { fixture.root.appendingPathComponent($0) }
        var sets: [DuplicateCopySet] = []
        var copies: [TrashedCopy] = []
        for (index, url) in kept.enumerated() {
            try Data("same".utf8).write(to: url)
            let stamp = try #require(DuplicateFileStamp(path: url.path))
            let item = "/368/copy\(index)"
            copies.append(try fixture.trashFile("copy\(index)", item: item, size: 2))
            let files = [url, URL(fileURLWithPath: item)].map {
                LargeFile(path: $0, sizeBytes: 4, lastUsed: Date(), category: .other)
            }
            sets.append(DuplicateCopySet(
                id: "set\(index)", copies: files, suggestedKeeperID: files[0].id,
                stamps: [files[0].id: stamp, files[1].id: stamp]
            ))
        }
        let session = session(copies, moved: 2)
        session.duplicateKeeperCheck = DuplicateKeeperCheck(sets: sets, keeperByGroupID: [:])
        try FileManager.default.removeItem(at: kept[0])

        await scans.makeOfferingStore(trashedCopyRemover: fixture.remover).deleteTrashedCopies(of: session)

        #expect(session.keptInTrash == [KeptInTrash(itemPath: "/368/copy0", reason: .keptCopyChanged)])
        #expect(session.trashedCopies.isEmpty, "a second try would end the same way")
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.trash.path) == ["copy0"])
        #expect(session.movedToTrashCount == 1 && session.removedPermanentlyCount == 1)
    }

    /// One entry of a folder was put back and one is locked, so neither is claimed.
    @Test func aFolderDeletedInPartIsSplitInHistory() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let gone = try fixture.trashFile("gone", item: "/368/logs", size: 4)
        let putBack = try fixture.trashFile("putBack", item: "/368/logs", size: 3)
        let grew = try fixture.trashFolder("grew", files: ["x"], item: "/368/logs", size: 2)
        try FileManager.default.moveItem(at: putBack.url, to: fixture.root.appendingPathComponent("putBack"))
        chflags(grew.url.appendingPathComponent("x").path, UInt32(UF_IMMUTABLE))
        defer { chflags(grew.url.appendingPathComponent("x").path, 0) }
        let entry = try saveEntry(["/368/logs": 9])
        let session = session([gone, putBack, grew], moved: 1, entry: entry)

        await scans.makeOfferingStore(trashedCopyRemover: fixture.remover).deleteTrashedCopies(of: session)

        #expect(session.movedToTrashCount == 1 && session.removedPermanentlyCount == 0)
        #expect(session.someTrashedCopiesStayed && session.someTrashedCopiesWereGone)
        #expect(session.trashedCopies.isEmpty)
        let saved = try savedEntry(entry)
        #expect(saved.trashedItems.map(\.sizeBytes) == [5])
        #expect(saved.permanentlyDeletedItems.map(\.sizeBytes) == [4])
        #expect(saved.bytesMovedToTrash == 5 && saved.bytesMovedToTrashByClean == 9)
        #expect(CleanupHistorySummaryRow(entry: saved).detailText == String(localized: "\(1) items"))
        let reread = try JSONDecoder().decode(CleanupHistoryEntry.self, from: JSONEncoder().encode(saved))
        #expect(reread.bytesMovedToTrashByClean == 9)
        let imported = CleanupLedgerStore.HistorySnapshot(saved).items
        #expect(imported.map(\.path) == ["/368/logs"] && imported.map(\.bytes) == [9])
    }

    /// The clean failed on it, a retry moved it, and the user then deleted it.
    /// The retry has its own ledger line, so the clean's import leaves it out.
    @Test func aRetriedItemIsListedAsDeletedNotFailed() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let file = fixture.root.appendingPathComponent("home/Movies/b.mov")
        try fixture.write(file)
        let entry = UUID()
        CleanupHistoryStore.shared.append(id: entry, trigger: .manual, report: DeletionReport(
            bytesMovedToTrash: 3, bytesRemovedDirectly: 0,
            deletedItems: [DeletedItem(path: "/368/a", sizeBytes: 3, displayName: nil)],
            failedItems: [FailedDeletionItem(path: file.path, displayName: "b", reason: .unknown, sizeBytes: 7)],
            skippedItems: [], capacityBefore: nil, capacityAfter: nil, timestamp: Date()))
        #expect(try savedEntry(entry).failedItems.map(\.path) == [file.path])
        let item = CleanFailureItem(
            path: file.path, displayName: "b", reason: .unknown, sizeBytes: 7,
            route: .userSelected(isAIModel: false, privilegedEligible: false))
        let session = DeletionSession.completed(
            bytesMovedToTrash: 3, elapsedSeconds: 1, movedToTrashCount: 1, failedItems: [item])
        session.allowPermanentDeletion(historyEntryID: entry)
        let store = scans.makeOfferingStore(fileDeleter: fixture.deleter(), trashedCopyRemover: fixture.remover)
        let moved = try #require(await store.retryCleanFailure(item, session: session))

        await store.deleteTrashedCopies(of: session)

        let saved = try savedEntry(entry)
        #expect(saved.failedItems.isEmpty)
        #expect(saved.permanentlyDeletedItems.map(\.path) == [file.path])
        #expect(saved.bytesDeletedPermanently == moved && saved.bytesMovedToTrash == 3)
        #expect(saved.bytesMovedToTrashByClean == 3)
        #expect(CleanupLedgerStore.HistorySnapshot(saved).items.map(\.path) == ["/368/a"])
    }

    /// The clean moved part of a folder and a retry moved more of it, but some
    /// of it still fails.
    @Test func aFolderRetriedInPartStaysListedAsFailed() throws {
        defer { fixture.cleanUp() }
        let byClean = try fixture.trashFile("a", item: "/368/logs", size: 4)
        var byRetry = try fixture.trashFile("b", item: "/368/logs", size: 2)
        byRetry.movedByRetry = true
        let entry = CleanupHistoryEntry(
            trigger: .manual, bytesMovedToTrash: 4,
            deletedItems: [CleanupHistoryDeletedItemDTO(path: "/368/logs", sizeBytes: 4, movedToTrash: true)],
            failedItems: [CleanupHistoryFailedItemDTO(path: "/368/logs", sizeBytes: 3, reason: .unknown)])
        let result = TrashedCopyRemover.Result(deleted: [byClean, byRetry])

        let marked = entry.markingDeletedFromTrash(result, stillFailing: ["/368/logs/c"])

        #expect(marked.failedItems == entry.failedItems)
        #expect(marked.deletedItems.map(\.sizeBytes) == [6] && marked.bytesMovedToTrash == 0)
        #expect(marked.bytesMovedToTrashByClean == 4)
        #expect(CleanupLedgerStore.HistorySnapshot(marked).items.map(\.bytes) == [4])
        #expect(entry.markingDeletedFromTrash(result).failedItems.isEmpty)
    }

    @Test func anItemThatHadLeftTheTrashIsNotCalledDeleted() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let copy = try fixture.trashFile("a")
        try FileManager.default.removeItem(at: copy.url)
        let session = session([copy], moved: 1)

        await scans.makeOfferingStore(trashedCopyRemover: fixture.remover).deleteTrashedCopies(of: session)

        #expect(session.someTrashedCopiesWereGone && session.goneFromTrashCount == 1)
        #expect(session.movedToTrashCount == 1 && session.removedPermanentlyCount == 0)
    }

    @Test func nothingIsDeletedWhileAnotherCleanRuns() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let copy = try fixture.trashFile("a")
        let session = session([copy], moved: 1)
        let store = scans.makeOfferingStore(trashedCopyRemover: fixture.remover)
        store.isDeleting = true

        await store.deleteTrashedCopies(of: session)

        #expect(store.errorMessage != nil && store.isDeleting)
        #expect(session.trashedCopies == [copy])
        #expect(FileManager.default.fileExists(atPath: copy.url.path))
    }

    @Test func aRetryIsRefusedWhileItemsAreDeleted() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let session = session([try fixture.trashFile("a")], moved: 1)
        _ = session.beginDeletingTrashedCopies()
        let file = fixture.root.appendingPathComponent("home/Movies/b.mov")
        try fixture.write(file)
        let store = scans.makeOfferingStore(fileDeleter: fixture.deleter(), trashedCopyRemover: fixture.remover)
        let item = CleanFailureItem(
            path: file.path, displayName: "b", reason: .unknown, sizeBytes: 1,
            route: .userSelected(isAIModel: false, privilegedEligible: false))
        #expect(await store.retryCleanFailure(item, session: session) == nil)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

/// Who may offer the button. A clean nobody is watching never does.
@MainActor
@Suite("Which cleans offer to delete from the Trash")
struct TrashedCopyOfferTests {
    private let fixture = TrashFixture()
    private let safety = SafetyInfo(level: .safe, headline: "x", explanation: "", recoverySteps: "", reinstallCommand: nil)

    private func overviewSession(offers: Bool?, onboarding: Bool = false) async throws -> DeletionSession? {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let store = scans.makeOfferingStore(fileDeleter: FileDeleter(trash: FakeTrash().trash), trashedCopyRemover: fixture.remover)
        store.defaults.set(onboarding, forKey: PurgeStore.pendingOnboardingCelebrationKey)
        let folder = "com.purge.test.offer-\(UUID().uuidString).ShipIt"
        store.cacheItems = [CacheItem(
            definitionKey: folder,
            location: CacheLocation(
                path: URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath).appendingPathComponent("Library/Caches/\(folder)"),
                sizeBytes: 1, lastModified: .distantPast, folderName: folder),
            appName: folder, safetyInfo: safety, gitStatus: .clean)]
        let clean = if let offers {
            store.cleanSafeItemsFromOverview(reduceMotion: true, offersPermanentDeletion: offers)
        } else {
            store.cleanSafeItemsFromOverview(reduceMotion: true)
        }
        _ = await (try #require(clean)).value
        return store.interactiveSafeCleanupSession
    }

    @Test func onlyTheOverviewButtonOffersAfterASafeClean() async throws {
        defer { fixture.cleanUp() }
        #expect(try #require(await overviewSession(offers: true)).offersPermanentDeletion)
        #expect(try !#require(await overviewSession(offers: nil)).offersPermanentDeletion)
        #expect(try await overviewSession(offers: true, onboarding: true)?.offersPermanentDeletion != true)
    }

    /// The shortcut, the scheduled clean and the menu bar must not ask for it.
    @Test func onlyOneCallerAsksForTheOffer() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("purge")
        let files = try #require(FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let callers = try files.filter {
            try String(contentsOf: $0, encoding: .utf8).contains("offersPermanentDeletion: true")
        }.map(\.lastPathComponent)
        #expect(Set(callers) == ["PageHeaderActionBar.swift", "PurgeStore.swift"])
        let intent = try String(contentsOf: source.appendingPathComponent("Intents/IntentRouter.swift"), encoding: .utf8)
        #expect(!intent.contains("offersPermanentDeletion"))
    }

    @Test func aLargeFilesCleanOffersAndDeletesWhatItMoved() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let movie = fixture.root.appendingPathComponent("home/Movies/old-\(UUID().uuidString).mov")
        try fixture.write(movie)
        let store = scans.makeOfferingStore(fileDeleter: fixture.deleter(), trashedCopyRemover: fixture.remover)
        let file = LargeFile(path: movie, sizeBytes: 1, lastUsed: Date(), category: .video)
        store.largeFiles = [file]
        store.setLargeFileSelected(id: file.id, isSelected: true)
        store.showLargeFileDeletionSheet = true
        await store.confirmLargeFileDeletion()

        let session = try #require(store.manualDeletionSession)
        let landed = fixture.trash.appendingPathComponent(movie.lastPathComponent)
        #expect(session.offersPermanentDeletion && session.trashedCopies.map(\.url) == [landed])
        #expect(session.offeredItemCount == 1 && session.offeredBytes == 1)

        await store.deleteTrashedCopies(of: session)

        #expect(!FileManager.default.fileExists(atPath: landed.path))
        let entry = try #require(CleanupHistoryStore.shared.archive.entries.first { $0.id == session.historyEntryID })
        #expect(entry.permanentlyDeletedItems.map(\.path) == [movie.path] && entry.trashedItems.isEmpty)
    }

    @Test(arguments: [true, false])
    func aRetryIsOfferedOnlyWhereTheCleanWas(offers: Bool) async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let file = fixture.root.appendingPathComponent("home/Movies/b.mov")
        try fixture.write(file)
        let store = scans.makeOfferingStore(fileDeleter: fixture.deleter(), trashedCopyRemover: fixture.remover)
        let item = CleanFailureItem(
            path: file.path, displayName: "b", reason: .unknown, sizeBytes: 1,
            route: .userSelected(isAIModel: false, privilegedEligible: false))
        let session = DeletionSession.completed(
            bytesMovedToTrash: 0, elapsedSeconds: 1, movedToTrashCount: 0, failedItems: [item])
        if offers { session.allowPermanentDeletion(historyEntryID: nil) }

        #expect(await store.retryCleanFailure(item, session: session) != nil)

        #expect(session.trashedCopies.count == (offers ? 1 : 0))
    }

    /// Settings' switch is off until the user turns it on, and with it off a
    /// clean offers nothing and an offer made before deletes nothing.
    @Test func nothingIsOfferedOrDeletedWhileTheSwitchIsOff() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let movie = fixture.root.appendingPathComponent("home/Movies/old-\(UUID().uuidString).mov")
        try fixture.write(movie)
        let store = scans.makeStore(fileDeleter: fixture.deleter(), trashedCopyRemover: fixture.remover)
        #expect(!PermanentDeletionOffer.isEnabled(userDefaults: store.defaults))
        let file = LargeFile(path: movie, sizeBytes: 1, lastUsed: Date(), category: .video)
        store.largeFiles = [file]
        store.setLargeFileSelected(id: file.id, isSelected: true)
        store.showLargeFileDeletionSheet = true
        await store.confirmLargeFileDeletion()

        let session = try #require(store.manualDeletionSession)
        let landed = fixture.trash.appendingPathComponent(movie.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: landed.path))
        #expect(!session.offersPermanentDeletion && session.trashedCopies.isEmpty)

        let offered = try #require(fixture.copy(at: landed, item: movie.path))
        session.allowPermanentDeletion(historyEntryID: nil)
        session.offerTrashedCopies([offered])
        await store.deleteTrashedCopies(of: session)
        #expect(FileManager.default.fileExists(atPath: landed.path))

        // The switch, not the copy, is what stopped it.
        store.defaults.set(true, forKey: PermanentDeletionOffer.userDefaultsKey)
        await store.deleteTrashedCopies(of: session)
        #expect(!FileManager.default.fileExists(atPath: landed.path))
    }

    @Test func leftoversOfAnAppRemovedOutsidePurgeAreNotOffered() async throws {
        defer { fixture.cleanUp() }
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeOfferingStore(fileDeleter: FileDeleter(trash: FakeTrash().trash), trashedCopyRemover: fixture.remover)
        let home = URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
        let bundleID = "com.purge.test.gone-\(UUID().uuidString)"
        let item = UninstallItem(
            path: home.appendingPathComponent("Library/Caches/\(bundleID)"), sizeBytes: 1, category: .caches,
            safetyInfo: safety, matchReason: .bundleID, isSelected: true)
        let app = InstalledApp(
            name: "Gone", bundleURL: fixture.root.appendingPathComponent("Gone.app"), bundleID: bundleID,
            bundleSizeBytes: 1, isRunning: false)

        let plan = RemovedAppLeftoverPlan(app: app, items: [item], trashedBundleURL: nil)
        store.removedAppLeftoverPlan = plan
        await store.confirmRemovedAppLeftovers(plan)
        #expect(try !#require(store.manualDeletionSession).offersPermanentDeletion)
        store.dismissManualDeletionSession()

        await store.confirmOrphanCleanup(OrphanCleanupPlan(items: [item]))
        #expect(try #require(store.manualDeletionSession).offersPermanentDeletion)
    }
}

private extension FakeScans {
    /// A store with Settings' switch on, which every offer needs (#368).
    func makeOfferingStore(
        fileDeleter: FileDeleter = FileDeleter(),
        trashedCopyRemover: TrashedCopyRemover
    ) -> PurgeStore {
        let store = makeStore(fileDeleter: fileDeleter, trashedCopyRemover: trashedCopyRemover)
        store.defaults.set(true, forKey: PermanentDeletionOffer.userDefaultsKey)
        return store
    }
}

/// A Trash folder of the test's own, and files moved into it the way a clean does.
private struct TrashFixture {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("purge-trashed-copy-\(UUID().uuidString)", isDirectory: true)
    var trash: URL { root.appendingPathComponent(".Trash", isDirectory: true) }
    /// Reads no open files, so a test doesn't depend on what else runs on the Mac.
    var remover: TrashedCopyRemover { TrashedCopyRemover(trashFolder: trash) }

    init() {
        try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func write(_ url: URL, _ text: String = "x") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func deleter() -> FileDeleter {
        let trash = trash
        return FileDeleter(home: root.appendingPathComponent("home"), locatingTrash: { url in
            let landed = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: landed)
            return landed
        })
    }

    func copy(at url: URL, item: String? = nil, size: Int64 = 1) -> TrashedCopy? {
        TrashedCopy(at: url, source: TrashedCopy.Identity(at: url), itemPath: item ?? url.path, sizeBytes: size)
    }

    func trashFile(_ name: String, item: String? = nil, size: Int64 = 1) throws -> TrashedCopy {
        try move(name, item: item, size: size) { try write($0) }
    }

    func trashFolder(
        _ name: String, files: [String], item: String? = nil, size: Int64 = 1, prepare: (URL) -> Void = { _ in }
    ) throws -> TrashedCopy {
        try move(name, item: item, size: size) { folder in
            for file in files { try write(folder.appendingPathComponent(file)) }
            prepare(folder)
        }
    }

    private func move(_ name: String, item: String?, size: Int64, make: (URL) throws -> Void) throws -> TrashedCopy {
        let original = root.appendingPathComponent("originals/\(name)")
        try make(original)
        let source = TrashedCopy.Identity(at: original)
        let landed = trash.appendingPathComponent(name)
        try FileManager.default.moveItem(at: original, to: landed)
        return try #require(TrashedCopy(at: landed, source: source, itemPath: item ?? "/original/\(name)", sizeBytes: size))
    }
}

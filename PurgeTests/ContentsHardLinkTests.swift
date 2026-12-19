import Foundation
import Testing
@testable import Purge

/// A folder emptied entry by entry books each file once, however many names it
/// has in the folder, so the clean's figure agrees with the row's (#581).
/// Telegram keeps much of its media under two names. Summing the names said
/// 22 GB was cleaned from a row that showed 11 GB.
@Suite("Contents hard links")
struct ContentsHardLinkTests {
    private let fm = FileManager.default

    private func makeFolder() throws -> URL {
        let url = fm.temporaryDirectory
            .appendingPathComponent("ContentsHardLinkTests-\(UUID().uuidString)/media", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func remove(_ folder: URL) {
        try? fm.removeItem(at: folder.deletingLastPathComponent())
    }

    private func write(_ bytes: Int, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: url)
    }

    /// A second name for the same file, not a copy.
    private func link(_ source: URL, to destination: URL) throws {
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.linkItem(at: source, to: destination)
    }

    private func allocated(_ url: URL) throws -> Int64 {
        Int64(try #require(url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize))
    }

    /// What the scan shows for a row: the folder sized whole.
    private func scanned(_ folder: URL) throws -> Int64 {
        try #require(FolderSizing.directorySizes(at: [folder], split: .spread)[folder.standardizedFileURL.path])
    }

    private func total(_ sizes: [URL: Int64]) -> Int64 {
        sizes.values.reduce(0, +)
    }

    @Test("Two names at the top for one file count as one file")
    func twoTopLevelNamesCountOnce() throws {
        let media = try makeFolder()
        defer { remove(media) }
        let photo = media.appendingPathComponent("photo")
        let twin = media.appendingPathComponent("photo_partial")
        try write(200_000, to: photo)
        try link(photo, to: twin)
        let bytes = try allocated(photo)

        let sizes = FileDeleter.contentsEntrySizes([photo, twin])
        #expect(total(sizes) == bytes)
        // The first name listed takes the bytes, whichever it is.
        #expect(sizes[photo] == bytes)
        #expect(sizes[twin] == 0)
        let reversed = FileDeleter.contentsEntrySizes([twin, photo])
        #expect(reversed[twin] == bytes)
        #expect(reversed[photo] == 0)
    }

    @Test("A file named at the top and inside a folder counts once")
    func aTopLevelNameAndOneInAFolderCountOnce() throws {
        let media = try makeFolder()
        defer { remove(media) }
        let video = media.appendingPathComponent("video")
        let cache = media.appendingPathComponent("cache", isDirectory: true)
        try write(300_000, to: video)
        try link(video, to: cache.appendingPathComponent("video"))
        try write(50_000, to: cache.appendingPathComponent("thumbnail"))
        let bytes = try allocated(video)
        let cacheAlone = try scanned(cache)

        let fileFirst = FileDeleter.contentsEntrySizes([video, cache])
        #expect(fileFirst[video] == bytes)
        #expect(fileFirst[cache] == cacheAlone - bytes)

        let folderFirst = FileDeleter.contentsEntrySizes([cache, video])
        #expect(folderFirst[cache] == cacheAlone)
        #expect(folderFirst[video] == 0)

        #expect(total(fileFirst) == cacheAlone)
        #expect(total(folderFirst) == cacheAlone)
    }

    @Test("A file named in two folders counts once")
    func namesInTwoFoldersCountOnce() throws {
        let media = try makeFolder()
        defer { remove(media) }
        let storage = media.appendingPathComponent("storage", isDirectory: true)
        let cache = media.appendingPathComponent("cache", isDirectory: true)
        let original = storage.appendingPathComponent("deep/voice")
        try write(250_000, to: original)
        try link(original, to: cache.appendingPathComponent("voice"))
        try write(40_000, to: cache.appendingPathComponent("lone"))
        let bytes = try allocated(original)
        let storageAlone = try scanned(storage)
        let cacheAlone = try scanned(cache)

        let sizes = FileDeleter.contentsEntrySizes([storage, cache])
        #expect(sizes[storage] == storageAlone)
        #expect(sizes[cache] == cacheAlone - bytes)
        #expect(total(sizes) == storageAlone + cacheAlone - bytes)
    }

    /// The row's size comes from one walk of the folder, which counts a file
    /// once. The entries have to add up to the same figure.
    @Test("The entries add up to the folder's scanned size")
    func entriesAddUpToTheScannedSize() throws {
        let media = try makeFolder()
        defer { remove(media) }
        // Telegram's shape: most files under two names at the top.
        for index in 0..<6 {
            let file = media.appendingPathComponent("telegram-cloud-photo-\(index)")
            try write(60_000 + index * 9_000, to: file)
            try link(file, to: media.appendingPathComponent("telegram-cloud-photo-\(index)_partial"))
        }
        try write(120_000, to: media.appendingPathComponent("lone"))
        let shared = media.appendingPathComponent("shared")
        try write(150_000, to: shared)
        try link(shared, to: media.appendingPathComponent("cache/shared"))
        try link(shared, to: media.appendingPathComponent("short-cache/shared"))
        let nested = media.appendingPathComponent("storage/a/b/nested")
        try write(90_000, to: nested)
        try link(nested, to: media.appendingPathComponent("cache-storage/nested"))
        try write(30_000, to: media.appendingPathComponent("cache-storage/lone"))
        try fm.createSymbolicLink(
            at: media.appendingPathComponent("latest"),
            withDestinationURL: media.appendingPathComponent("storage", isDirectory: true)
        )

        let entries = try FileDeleter.visibleContents(of: media)
        try #require(entries.count == 19)
        let sizes = FileDeleter.contentsEntrySizes(entries)
        let row = try scanned(media)

        #expect(total(sizes) == row)
        // Sized one by one, the way a clean used to book them, they pass it.
        var oneByOne: Int64 = 0
        for entry in entries {
            let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isDirectory == true, values.isSymbolicLink != true {
                oneByOne += try scanned(entry)
            } else {
                oneByOne += try allocated(entry)
            }
        }
        #expect(oneByOne > row)
    }

    @Test("Files with one name count as before")
    func filesWithOneNameAreUnchanged() throws {
        let media = try makeFolder()
        defer { remove(media) }
        let one = media.appendingPathComponent("one")
        let two = media.appendingPathComponent("two")
        let folder = media.appendingPathComponent("folder", isDirectory: true)
        // The same bytes in two files are still two files.
        try write(100_000, to: one)
        try write(100_000, to: two)
        try write(70_000, to: folder.appendingPathComponent("inside"))
        try write(70_000, to: folder.appendingPathComponent("deeper/inside"))

        let sizes = FileDeleter.contentsEntrySizes([one, two, folder])
        #expect(sizes[one] == (try allocated(one)))
        #expect(sizes[two] == (try allocated(two)))
        #expect(sizes[folder] == (try scanned(folder)))
        #expect(total(sizes) == (try scanned(media)))
    }

    /// The other name is somewhere the clean doesn't reach. The row counted the
    /// file once, so the entry still does.
    @Test("A file whose other name is outside the list counts in full")
    func aNameOutsideTheListStillCounts() throws {
        let media = try makeFolder()
        defer { remove(media) }
        let inside = media.appendingPathComponent("inside")
        let folder = media.appendingPathComponent("folder", isDirectory: true)
        try write(80_000, to: inside)
        try link(inside, to: media.deletingLastPathComponent().appendingPathComponent("outside"))
        try write(80_000, to: folder.appendingPathComponent("kept"))
        try link(folder.appendingPathComponent("kept"), to: media.deletingLastPathComponent().appendingPathComponent("elsewhere"))

        let sizes = FileDeleter.contentsEntrySizes([inside, folder])
        #expect(sizes[inside] == (try allocated(inside)))
        #expect(sizes[folder] == (try scanned(folder)))
    }

    /// Telegram takes a download's `_partial` name away when it finishes. If
    /// that happens after an earlier entry counted the file, the name that is
    /// left has one link, and it is still the same file.
    @Test("A file an earlier entry counted is not counted again when its other name is gone")
    func aNameLeftAloneAfterItWasCountedIsNotCountedAgain() throws {
        let media = try makeFolder()
        defer { remove(media) }
        let inFolder = media.appendingPathComponent("cache/video")
        let atTop = media.appendingPathComponent("video")
        try write(120_000, to: inFolder)
        try link(inFolder, to: atTop)

        // The walk reads the folder while the file has both names.
        let cache = inFolder.deletingLastPathComponent().standardizedFileURL.path
        let walked = try #require(FolderWalker.shared.sizesKeepingLinkedFilesApart(of: [cache]).first ?? nil)
        var counted = Set(walked.linkedFiles.keys)
        try #require(counted.count == 1)

        try fm.removeItem(at: inFolder)
        #expect(!FileDeleter.isFirstName(of: atTop, counted: &counted))

        // A file no entry has counted is a first name once, and so is one that is gone.
        let lone = media.appendingPathComponent("lone")
        try write(10_000, to: lone)
        #expect(FileDeleter.isFirstName(of: lone, counted: &counted))
        #expect(!FileDeleter.isFirstName(of: lone, counted: &counted))
        #expect(FileDeleter.isFirstName(of: media.appendingPathComponent("missing"), counted: &counted))
    }

    /// The same, with the folder listed after the file. The walk still lists
    /// the file for the folder, and the name at the top has already taken it.
    @Test("A folder does not count a file again that a single name at the top already took")
    func aFolderDoesNotRecountAFileWhoseTopNameHasOneLink() throws {
        let media = try makeFolder()
        defer { remove(media) }
        let inFolder = media.appendingPathComponent("cache/video")
        let atTop = media.appendingPathComponent("video")
        try write(120_000, to: inFolder)
        try link(inFolder, to: atTop)
        let cache = inFolder.deletingLastPathComponent().standardizedFileURL.path
        let walked = try #require(FolderWalker.shared.sizesKeepingLinkedFilesApart(of: [cache]).first ?? nil)
        try #require(walked.linkedFiles.count == 1)
        try fm.removeItem(at: inFolder)

        var counted = Set<FileKey>()
        #expect(FileDeleter.isFirstName(of: atTop, counted: &counted))
        // The folder adds only the files that are not in `counted` yet.
        #expect(counted.isSuperset(of: walked.linkedFiles.keys))
    }

    // MARK: Through a clean

    /// Collects the sizes a clean reports as each entry moves.
    private final class Moved: @unchecked Sendable {
        private let lock = NSLock()
        private var sizes: [Int64] = []

        func add(_ bytes: Int64) {
            lock.lock(); sizes.append(bytes); lock.unlock()
        }

        var all: [Int64] {
            lock.lock()
            defer { lock.unlock() }
            return sizes
        }
    }

    /// `~/Library/Caches` is emptied entry by entry, and the gate offers a folder
    /// there by its path. The two folders are this test's own and are removed
    /// afterwards; the fake Trash moves nothing (#171).
    private func twoCacheFoldersSharingAFile(_ folders: RealHomeFolders) throws -> (first: URL, second: URL, bytes: Int64) {
        let id = UUID().uuidString
        let first = try folders.make("Library/Caches/com.purge.test.hardlink-\(id)-a")
        let second = try folders.make("Library/Caches/com.purge.test.hardlink-\(id)-b")
        let file = first.appendingPathComponent("blob")
        try write(180_000, to: file)
        try link(file, to: second.appendingPathComponent("blob"))
        try #require(DeletionSafetyPolicy.isOfferedForCleanup(first))
        try #require(DeletionSafetyPolicy.isOfferedForCleanup(second))
        return (first, second, try scanned(first))
    }

    @Test("A clean books a file shared by two entries once")
    func aCleanBooksASharedFileOnce() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let (first, second, bytes) = try twoCacheFoldersSharingAFile(folders)
        let caches = first.deletingLastPathComponent()
        try #require(DeletionSafetyPolicy.shouldDeleteContentsOnly(caches))
        let trash = FakeTrash()
        let moved = Moved()
        let deleter = FileDeleter(trash: trash.trash, listContents: { _ in [first, second] })

        let report = try await deleter.deleteItems(at: [caches], onProgress: { event in
            if case .itemPartlyDeleted(let sizeBytes) = event { moved.add(sizeBytes) }
        })

        // Both entries still move. Only the number changed.
        #expect(trash.trashedPaths == [first, second].map(\.standardizedFileURL.path))
        #expect(report.bytesMovedToTrash == bytes)
        #expect(report.deletedItems.map(\.sizeBytes) == [bytes])
        #expect(moved.all == [bytes, 0])
    }

    /// The first entry holds the shared file's bytes. When it stays, they stay
    /// with its failed row for a Retry, and the entry that moved claims nothing.
    @Test("A shared file's bytes stay with the first entry when it fails to move")
    func aSharedFilesBytesStayWithTheFirstEntry() async throws {
        let folders = RealHomeFolders()
        defer { folders.remove() }
        let (first, second, bytes) = try twoCacheFoldersSharingAFile(folders)
        let trash = FakeTrash()
        trash.failNextCalls(1)
        let deleter = FileDeleter(trash: trash.trash, listContents: { _ in [first, second] })

        let report = try await deleter.deleteItems(at: [first.deletingLastPathComponent()])

        #expect(trash.trashedPaths == [second.standardizedFileURL.path])
        #expect(report.bytesMovedToTrash == 0)
        #expect(report.failedItems.map(\.path) == [first.path])
        #expect(report.failedItems.map(\.sizeBytes) == [bytes])
    }
}

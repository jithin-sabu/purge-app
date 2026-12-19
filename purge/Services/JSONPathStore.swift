import Foundation

/// Entries keyed by path, kept as one JSON file in Purge's Application Support
/// folder and cached after the first read. The exclusion lists each keep one (#185).
nonisolated final class JSONPathStore<Entry: Codable & Sendable>: @unchecked Sendable {
    private let fileName: String
    /// Re-keys what was read from disk. Stores whose keys never change spelling
    /// pass entries through as they are.
    private let migrate: @Sendable ([String: Entry]) -> [String: Entry]
    /// A file that exists but can't be read or decoded is never cached as
    /// empty and never written over. Off for the exclusion lists, which start
    /// again from empty; on for a list whose entries can't be rebuilt, such as
    /// the folders Purge marked for Time Machine (#560).
    private let keepsUnreadableFile: Bool
    private let lock = NSLock()
    private var loadedEntries: [String: Entry]?

    init(
        fileName: String,
        keepsUnreadableFile: Bool = false,
        migrate: @escaping @Sendable ([String: Entry]) -> [String: Entry] = { $0 }
    ) {
        self.fileName = fileName
        self.keepsUnreadableFile = keepsUnreadableFile
        self.migrate = migrate
    }

    var fileURL: URL {
        AppSupportFolder.url().appendingPathComponent(fileName, isDirectory: false)
    }

    /// Reads the entries under the lock. A file kept because it can't be read
    /// reads as empty, without being cached.
    func read<Result>(_ body: ([String: Entry]) -> Result) -> Result {
        lock.withLock { body(loadLocked() ?? [:]) }
    }

    /// Changes the entries and writes the file. `body` returns false when it
    /// changed nothing, and nothing is written. Returns false when the file could
    /// not be written: the change still holds until Purge quits, but it was not
    /// saved, and the caller says so. Also false, with nothing changed or
    /// written, when the file is kept because it can't be read. Loading and
    /// writing happen under one lock. A store that keeps an unreadable file
    /// reads the disk again on every update, cache or not, so a file that
    /// went bad or was changed by something else since the last read is
    /// never written over with stale entries. The lock covers this store
    /// only: another process could still change the file between that read
    /// and the write.
    @discardableResult
    func update(_ body: (inout [String: Entry]) -> Bool) -> Bool {
        lock.withLock {
            if keepsUnreadableFile {
                guard let disk = readFromDisk() else { return false }
                loadedEntries = disk
            }
            guard var entries = loadLocked() else { return false }
            guard body(&entries) else { return true }
            loadedEntries = entries
            return write(entries)
        }
    }

    /// Whether the file on disk can be read now, skipping the cache. A missing
    /// file reads as an empty list, so it counts as readable.
    var fileIsReadable: Bool {
        lock.withLock { readFromDisk() != nil }
    }

    /// The entries as the file holds them now, skipping the cache, which then
    /// holds them too. Nil, with the cache left as it was, when the file can't
    /// be read. For a caller that decides from the entries and writes back.
    func reload() -> [String: Entry]? {
        lock.withLock {
            guard let disk = readFromDisk() else { return nil }
            loadedEntries = disk
            return disk
        }
    }

    /// Modification date of the file, if it exists on disk.
    var lastUpdated: Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    /// The cached entries, or the file's. Nil only for a file kept because it
    /// can't be read, which is not cached, so a later call reads it again.
    private func loadLocked() -> [String: Entry]? {
        if let loadedEntries { return loadedEntries }
        if let disk = readFromDisk() {
            loadedEntries = disk
            return disk
        }
        guard keepsUnreadableFile else {
            loadedEntries = [:]
            return [:]
        }
        return nil
    }

    /// The file's entries, empty when there is no file, nil when it exists but
    /// can't be read or decoded, or when Purge can't tell whether it exists.
    private func readFromDisk() -> [String: Entry]? {
        ensureDirectory()
        // `lstat`, not `fileExists`, which also answers false for a file in a
        // folder that can't be searched. Only a name that isn't there counts
        // as no file (#579): a list that may still hold entries must never
        // read as empty.
        var info = stat()
        if lstat(fileURL.path, &info) != 0 {
            return errno == ENOENT || errno == ENOTDIR ? [:] : nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode([String: Entry].self, from: data)
        else {
            return nil
        }
        return migrate(decoded)
    }

    private func write(_ entries: [String: Entry]) -> Bool {
        ensureDirectory()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(entries).write(to: fileURL, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    private func ensureDirectory() {
        try? FileManager.default.createDirectory(at: AppSupportFolder.url(), withIntermediateDirectories: true)
    }
}

import Foundation
@testable import Purge

/// Scan records kept in memory for one test. A read gives back exactly the
/// last value written, whatever else the test run is doing at the time.
nonisolated final class MemoryScanRecordStorage: ScanRecordStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func data(forKey key: String) -> Data? {
        lock.withLock { values[key] }
    }

    func set(_ value: Any?, forKey key: String) {
        lock.withLock { values[key] = value as? Data }
    }
}

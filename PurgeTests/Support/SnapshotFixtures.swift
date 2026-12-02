import Foundation
@testable import Purge

/// Local Time Machine snapshots for tests, built the way `diskutil` reports them.
enum SnapshotFixtures {
    static let prefix = "com.apple.TimeMachine."

    /// One entry of `diskutil apfs listSnapshots -plist`.
    struct Entry {
        var name: String
        var uuid: String
        var xid: Int
        var purgeable: Bool? = true
    }

    /// A valid snapshot UUID that is different for each number.
    static func uuid(_ number: Int) -> String {
        String(format: "00000000-0000-4000-8000-%012d", number)
    }

    /// `com.apple.TimeMachine.<ending>` taken as the `order`-th snapshot.
    static func entry(_ ending: String, order: Int, purgeable: Bool? = true) -> Entry {
        Entry(name: prefix + ending, uuid: uuid(order), xid: 15_380_000 + order, purgeable: purgeable)
    }

    /// The plist `diskutil apfs listSnapshots -plist` prints for these entries.
    static func plist(_ entries: [Entry]) -> Data {
        let snapshots = entries.map { entry -> [String: Any] in
            var fields: [String: Any] = [
                "LimitingContainerShrink": false,
                "RevertTo": false,
                "RootTo": false,
                "SnapshotName": entry.name,
                "SnapshotUUID": entry.uuid,
                "SnapshotXID": entry.xid
            ]
            if let purgeable = entry.purgeable { fields["Purgeable"] = purgeable }
            return fields
        }
        return try! PropertyListSerialization.data(fromPropertyList: ["Snapshots": snapshots], format: .xml, options: 0)
    }

    /// The reading `LocalSnapshotReader` makes of these entries.
    static func reading(_ entries: [Entry], mounted: Set<String> = []) -> LocalSnapshots {
        LocalSnapshotReader.parse(
            plist: plist(entries),
            mountSources: mounted.map { "\($0)@/dev/disk3s5" },
            timeZone: .gmt
        )!
    }

    /// Snapshots named by their endings, taken in the order given.
    static func reading(endings: [String], mounted: Set<String> = []) -> LocalSnapshots {
        reading(endings.enumerated().map { entry($1, order: $0 + 1) }, mounted: mounted)
    }
}

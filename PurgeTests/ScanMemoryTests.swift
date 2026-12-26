import CryptoKit
import Foundation
import Testing
@testable import Purge

/// The duplicate check reads a file in 1 MB chunks and frees each one before the
/// next. "Delete extra copies" trusts its answer, so a chunk that was skipped or
/// hashed twice could cost someone the only copy of a file. These files are
/// longer than two chunks, and the sample that runs first can't tell them apart.
@Suite("Duplicate check on files longer than one chunk")
struct ScanMemoryTests {
    /// Two whole 1 MB chunks and half of a third.
    private static let length = 2_621_440

    private func content() -> Data {
        var block = [UInt8]()
        var value: UInt8 = 7
        for _ in 0..<4096 {
            value = value &* 31 &+ 17
            block.append(value)
        }
        var data = Data(capacity: Self.length)
        while data.count < Self.length { data.append(contentsOf: block) }
        return data.prefix(Self.length)
    }

    /// Writes the files, runs the check, and removes them again.
    private func groups(of files: [Data]) async throws -> [DuplicateGroup] {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-chunk-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var rows: [LargeFile] = []
        for (index, data) in files.enumerated() {
            let url = root.appendingPathComponent("\(index).bin")
            try data.write(to: url)
            rows.append(LargeFile(
                path: url,
                sizeBytes: Int64(data.count),
                lastUsed: Date(),
                category: LargeFileCategory.category(forExtension: "bin")
            ))
        }
        return await DuplicateFileDetector().findDuplicates(in: rows).groups
    }

    /// One byte differs in the second chunk, then in the third. Both spots are
    /// outside the first and last 64 KB, so only the full read can see them.
    @Test(arguments: [1_572_864, 2_200_000])
    func aDifferenceAfterTheFirstChunkIsNotADuplicate(offset: Int) async throws {
        let original = content()
        var changed = original
        changed[changed.startIndex + offset] ^= 1
        #expect(try await groups(of: [original, changed]).isEmpty)
    }

    /// Identical files still group, and the group's digest is the SHA-256 of the
    /// whole file.
    @Test func identicalFilesGroupOnTheWholeFilesDigest() async throws {
        let original = content()
        let found = try await groups(of: [original, original])
        #expect(found.count == 1)
        #expect(found.first?.copyCount == 2)
        let expected = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        #expect(found.first?.id == expected)
    }
}

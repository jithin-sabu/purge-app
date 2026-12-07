import Foundation
@testable import Purge

/// The throwaway home folder the version-manager tests build their fixtures in,
/// and the file helpers every one of them used to copy.
///
/// A fixture namespace adopts it and names its issue:
///
///     private enum PY: FakeToolHome {
///         static let issue = 404
///     }
///
/// Then `PY.makeHome()`, `PY.write(...)` and `PY.link(...)` work as they did when
/// each file had its own copy. A namespace that needs a different `write`, such
/// as one that writes without `atomically`, declares its own, and that one wins.
protocol FakeToolHome {
    /// The issue the tests belong to. The home is named `purge-test-<issue>-<UUID>`,
    /// so a folder a crashed run leaves behind says which tests made it.
    static var issue: Int { get }
}

extension FakeToolHome {
    static var day: TimeInterval { 24 * 60 * 60 }

    /// A new empty folder under the temporary directory.
    static func makeHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-test-\(issue)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL
    }

    /// Writes `text` at `relative` under `home`, making the folders above it.
    static func write(_ text: String, _ home: URL, _ relative: String) throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// A symbolic link at `relative` under `home` holding `destination` as written.
    static func link(_ home: URL, _ relative: String, to destination: String) throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    }
}

/// Contexts for the version managers a test is not about: nothing pinned, every
/// file readable, no open files. Pass them so `OldToolVersionScanPolicy.definitions`
/// builds only the rows the test looks at.
enum InertToolContexts {
    static let nvm = NvmNodeVersionPolicy.Context(
        nvmrcFiles: { [] }, mayRead: { _ in true }, openFiles: { "" }, linkFolders: []
    )
    static let vitePlus = VitePlusNodeVersionPolicy.Context(
        pinFiles: { [] }, mayRead: { _ in true }, openFiles: { "" }, linkFolders: []
    )
}

/// Counts calls from any thread, for tests that check a slow read ran, or didn't.
final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

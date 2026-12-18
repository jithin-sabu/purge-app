import Darwin
import Foundation

/// Whether any of the user's processes has a file open, a working folder, or
/// its program inside a folder Purge is about to remove (#225). A tool still
/// running from `~/.hermes` would lose its files under it, so the removal is
/// refused until it quits.
///
/// One `lsof -u <uid>` lists every open file of the user in about 0.1 s,
/// where `lsof +D` would walk a 4 GB folder. When the listing cannot be read
/// the answer is `.unavailable`, which refuses the removal too: an empty
/// answer is not proof that nothing is open.
nonisolated enum OpenFileCheck {
    nonisolated struct Holder: Equatable, Sendable {
        let pid: Int32
        let command: String
    }

    nonisolated enum Result: Equatable, Sendable {
        case free
        case inUse([Holder])
        case unavailable
    }

    /// Returns `lsof -F pcn` output, or nil when it could not be read.
    typealias Lister = @Sendable () -> String?

    static func check(folders: [URL], lister: Lister = liveListing) -> Result {
        guard let listing = lister() else { return .unavailable }
        let prefixes = Set(folders.flatMap(spellings))
        let found = holders(in: listing, folders: prefixes)
        return found.isEmpty ? .free : .inUse(found)
    }

    /// The ways lsof may spell a folder. It reports the real path, such as
    /// `/private/var/…`, which `resolvingSymlinksInPath` shortens to `/var/…`,
    /// so `realpath(3)` supplies that one.
    static func spellings(of folder: URL) -> [String] {
        var result = [folder.standardizedFileURL.path, folder.standardizedFileURL.resolvingSymlinksInPath().path]
        if let resolved = realpath(folder.path, nil) {
            result.append(String(cString: resolved))
            free(resolved)
        }
        return result
    }

    /// The processes in an `lsof -F pcn` listing with any name equal to or
    /// inside one of `folders`, each once, in listing order.
    static func holders(in listing: String, folders: Set<String>) -> [Holder] {
        var result: [Holder] = []
        var pid: Int32?
        var command = ""
        var counted = false
        let roots = folders.map(comparable(path:))
        for line in listing.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let field = line.first else { continue }
            let value = String(line.dropFirst())
            switch field {
            case "p":
                pid = Int32(value)
                command = ""
                counted = false
            case "c":
                command = value
            case "n":
                guard let pid, !counted else { continue }
                if listed(value, isSameOrInsideAnyOf: folders, comparable: roots) {
                    result.append(Holder(pid: pid, command: command))
                    counted = true
                }
            default:
                continue
            }
        }
        return result
    }

    /// Whether a name from an `lsof -F pcn` listing is one of `folders` or
    /// inside one. `lsof` does not print every name as it is on disk (#576),
    /// so the name is compared as printed and as `comparable(listed:)` reads it.
    static func listed(_ name: String, isSameOrInsideAnyOf folders: Set<String>) -> Bool {
        listed(name, isSameOrInsideAnyOf: folders, comparable: folders.map(comparable(path:)))
    }

    private static func listed(_ name: String, isSameOrInsideAnyOf folders: Set<String>, comparable roots: [String]) -> Bool {
        if folders.contains(where: { PathContainment.isSameOrInside(name, $0) }) { return true }
        let read = comparable(listed: name)
        // The `/` after the folder is found as a byte: Swift joins a `/` and a
        // combining mark that starts the next name into one character.
        return roots.contains { read == $0 || PathContainment.separatorIndex(after: $0, in: read) != nil }
    }

    /// A listed name in the one spelling it is compared in. `lsof` writes a
    /// byte its locale can't print as `\xHH`, a backslash as two, and a control
    /// character as `\t`, `\n` or `^X`, so a name with an accent or a narrow
    /// space matches no path as printed (#576). The backslash forms are read
    /// back to the bytes on disk. `^A` is also how `lsof` prints a real caret
    /// before an A, and nothing tells the two apart, so every control
    /// character is written `^X` here and in `comparable(path:)`: a path fits
    /// when each caret pair fits either way. Bytes that are not UTF-8 once
    /// read back become U+FFFD, which leaves the folders above them as they are.
    static func comparable(listed name: String) -> String {
        guard name.utf8.contains(UInt8(ascii: "\\")) else { return comparable(path: name) }
        let bytes = Array(name.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
            default: nil
            }
        }
        let escapes: [UInt8: UInt8] = [
            UInt8(ascii: "\\"): UInt8(ascii: "\\"), UInt8(ascii: "t"): 9, UInt8(ascii: "n"): 10,
            UInt8(ascii: "r"): 13, UInt8(ascii: "b"): 8, UInt8(ascii: "f"): 12,
        ]
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\\"), index + 1 < bytes.count {
                let next = bytes[index + 1]
                if next == UInt8(ascii: "x"), index + 3 < bytes.count,
                   let high = hex(bytes[index + 2]), let low = hex(bytes[index + 3]) {
                    out.append(high << 4 | low)
                    index += 4
                    continue
                }
                if let plain = escapes[next] {
                    out.append(plain)
                    index += 2
                    continue
                }
            }
            out.append(byte)
            index += 1
        }
        return comparable(path: String(decoding: out, as: UTF8.self))
    }

    /// A path with each control character written `^X`, the way `lsof` prints
    /// most of them, so it compares with `comparable(listed:)`.
    static func comparable(path: String) -> String {
        guard path.utf8.contains(where: { $0 < 0x20 }) else { return path }
        var out: [UInt8] = []
        for byte in path.utf8 {
            if byte < 0x20 {
                out.append(UInt8(ascii: "^"))
                out.append(byte + 0x40)
            } else {
                out.append(byte)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static let liveListing: Lister = {
        guard let output = ProcessRunner.run(
            executablePath: "/usr/sbin/lsof",
            arguments: ["-n", "-P", "-w", "-F", "pcn", "-u", String(getuid())],
            timeout: 15,
            // One spelling whatever locale Purge was started in: every byte
            // outside ASCII escaped, which `comparable(listed:)` reads back.
            environment: ["LC_ALL": "C"]
        ), output.succeeded, !output.stdout.isEmpty else { return nil }
        return output.stdoutText
    }
}

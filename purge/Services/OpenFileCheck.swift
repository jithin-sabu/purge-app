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
                let names = spellings(ofListed: value)
                if folders.contains(where: { folder in names.contains { PathContainment.isSameOrInside($0, folder) } }) {
                    result.append(Holder(pid: pid, command: command))
                    counted = true
                }
            default:
                continue
            }
        }
        return result
    }

    /// The names on disk a listed name can stand for. `lsof` writes a byte its
    /// locale can't print as `\xHH`, a backslash as two, and a control character
    /// as `\t`, `\n` or `^X`, so a name with an accent or a narrow space matches
    /// no path as printed (#576). `^A` is also how it prints a real caret before
    /// an A, so both readings are given, and a path that fits either is in use.
    static func spellings(ofListed name: String) -> [String] {
        guard name.contains("\\") || name.contains("^") else { return [name] }
        let both = [unescaped(name, readingCarets: false), unescaped(name, readingCarets: true)]
        return both[0] == both[1] ? [both[0]] : both
    }

    /// A name that isn't UTF-8 once decoded is returned as given.
    private static func unescaped(_ name: String, readingCarets: Bool) -> String {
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
                let control: [UInt8: UInt8] = [
                    UInt8(ascii: "\\"): UInt8(ascii: "\\"), UInt8(ascii: "t"): 9, UInt8(ascii: "n"): 10,
                    UInt8(ascii: "r"): 13, UInt8(ascii: "b"): 8, UInt8(ascii: "f"): 12,
                ]
                if let plain = control[next] {
                    out.append(plain)
                    index += 2
                    continue
                }
            }
            if readingCarets, byte == UInt8(ascii: "^"), index + 1 < bytes.count,
               (UInt8(ascii: "@")...UInt8(ascii: "_")).contains(bytes[index + 1]) {
                out.append(bytes[index + 1] - UInt8(ascii: "@"))
                index += 2
                continue
            }
            out.append(byte)
            index += 1
        }
        return String(data: Data(out), encoding: .utf8) ?? name
    }

    static let liveListing: Lister = {
        guard let output = ProcessRunner.run(
            executablePath: "/usr/sbin/lsof",
            arguments: ["-n", "-P", "-w", "-F", "pcn", "-u", String(getuid())],
            timeout: 15,
            // One spelling whatever locale Purge was started in: every byte
            // outside ASCII escaped, which `spellings(ofListed:)` reads back.
            environment: ["LC_ALL": "C"]
        ), output.succeeded, !output.stdout.isEmpty else { return nil }
        return output.stdoutText
    }
}

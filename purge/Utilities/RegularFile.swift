import Darwin
import Foundation

/// Reads a small file at a path another program controls. `Data(contentsOf:)`
/// opens whatever is there, and opening a pipe waits for a writer, which would
/// hold up a scan. This opens once without waiting and checks what it opened, so
/// nothing can take the file's place between the check and the read (#597).
nonisolated enum RegularFile {
    /// The file's bytes. Nil when it is missing, can't be read, is not a regular
    /// file, or is larger than `limit`. A link is followed.
    static func contents(atPath path: String, limit: Int = 1024 * 1024) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= limit else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { return data }
            data.append(contentsOf: buffer[..<count])
            // It can grow while it is read.
            guard data.count <= limit else { return nil }
        }
    }
}

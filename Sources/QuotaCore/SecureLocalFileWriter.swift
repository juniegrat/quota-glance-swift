import Darwin
import Foundation

public extension URL {
    /// The home directory to search for CLI credentials and configuration.
    ///
    /// `homeDirectoryForCurrentUser` is macOS-only, and it deliberately reports the real home even
    /// for a sandboxed process — which is what the Mac app needs to find `~/.kimi-code`. On iOS the
    /// sandbox container is the only home that exists, and nothing is discoverable there anyway.
    static var userHomeDirectory: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
        #else
        URL(fileURLWithPath: NSHomeDirectory())
        #endif
    }
}

/// Writes private application state atomically with owner-only POSIX permissions.
///
/// Temporary files are created with mode `0600` before any bytes are written, then renamed
/// over the destination. The containing directory is kept at `0700`, including when it
/// already existed with broader permissions.
public enum SecureLocalFileWriter {
    public static let directoryPermissions: Int = 0o700
    public static let filePermissions: Int = 0o600

    public static func write(_ data: Data, to fileURL: URL) throws {
        let fileManager = FileManager.default
        let directoryURL = fileURL.deletingLastPathComponent()

        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: directoryPermissions]
        )
        try enforcePermissions(directoryPermissions, at: directoryURL)

        let temporaryURL = directoryURL.appendingPathComponent(
            ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        var shouldRemoveTemporaryFile = true
        defer {
            if shouldRemoveTemporaryFile {
                try? fileManager.removeItem(at: temporaryURL)
            }
        }

        let descriptor = try openPrivateFile(at: temporaryURL)
        do {
            try writeAll(data, to: descriptor)
            guard fsync(descriptor) == 0 else { throw posixError() }
            guard close(descriptor) == 0 else { throw posixError() }
        } catch {
            _ = close(descriptor)
            throw error
        }

        let renameResult = temporaryURL.withUnsafeFileSystemRepresentation { source in
            fileURL.withUnsafeFileSystemRepresentation { destination in
                guard let source, let destination else { return Int32(-1) }
                return Darwin.rename(source, destination)
            }
        }
        guard renameResult == 0 else { throw posixError() }
        shouldRemoveTemporaryFile = false

        try enforcePermissions(filePermissions, at: fileURL)
        try enforcePermissions(directoryPermissions, at: directoryURL)
    }

    public static func removeItemIfPresent(at fileURL: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        try fileManager.removeItem(at: fileURL)
    }

    /// Tightens permissions on state created by an older app version before it is read.
    public static func hardenExistingFile(at fileURL: URL) throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try enforcePermissions(directoryPermissions, at: fileURL.deletingLastPathComponent())
        try enforcePermissions(filePermissions, at: fileURL)
    }

    private static func openPrivateFile(at fileURL: URL) throws -> Int32 {
        let descriptor = fileURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(filePermissions))
        }
        guard descriptor >= 0 else { throw posixError() }
        return descriptor
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    bytes.count - offset
                )
                if written < 0 {
                    if errno == EINTR { continue }
                    throw posixError()
                }
                offset += written
            }
        }
    }

    private static func enforcePermissions(_ permissions: Int, at url: URL) throws {
        let result = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.chmod(path, mode_t(permissions))
        }
        guard result == 0 else { throw posixError() }
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}

import Foundation
#if canImport(Darwin)
import Darwin
#endif

// Shared with the bridge so quota refresh and credential installation have one writer.
final class CredentialFileLock: @unchecked Sendable {
    private var descriptor: Int32
    private let mutex = NSLock()

    private init(path: URL) throws {
        #if canImport(Darwin)
        descriptor = Darwin.open(path.path,
            O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG, fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else {
            _ = Darwin.close(descriptor)
            descriptor = -1
            throw AccountStoreError.activeCredentialMismatch
        }
        #else
        descriptor = -1
        #endif
    }

    deinit { release() }

    private func tryLock() throws -> Bool {
        #if canImport(Darwin)
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            // Darwin flock also excludes native POSIX record locks on auth.lock.
            return true
        }
        guard errno == EWOULDBLOCK || errno == EAGAIN else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return false
        #else
        return true
        #endif
    }

    static func withLock<T>(home: URL, _ body: () throws -> T) throws -> T {
        let paths = [home.appending(path: ".switcher-auth.lock"), home.appending(path: "auth.lock"),
                     home.appending(path: "auth.json").resolvingSymlinksInPath().appendingPathExtension("lock")]
        var locks: [CredentialFileLock] = []
        defer { for lock in locks.reversed() { lock.release() } }
        let deadline = Date().addingTimeInterval(10)
        for path in paths {
            let lock = try CredentialFileLock(path: path)
            locks.append(lock)
            while try !lock.tryLock() {
                try Task.checkCancellation()
                guard Date() < deadline else { throw CodexClientError.timeout }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        return try body()
    }

    func release() {
        mutex.lock()
        defer { mutex.unlock() }
        #if canImport(Darwin)
        if descriptor >= 0 {
            _ = flock(descriptor, LOCK_UN)
            _ = Darwin.close(descriptor)
            descriptor = -1
        }
        #endif
    }
}

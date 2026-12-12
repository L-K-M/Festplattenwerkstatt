import Darwin
import Foundation

final class JournalLock: Sendable {
    private let descriptor: Int32

    init(folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(folder.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_mode & 0o077 == 0, st.st_uid == getuid() else { throw JournalError.invalid }
        let path = folder.appending(path: "Journal.lock").path
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw JournalError.invalid }
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
              st.st_mode & 0o077 == 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw JournalError.invalid
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}

/// The tool inherits the same open file description. If the app dies, its
/// successor can detect that the original tool still owns the reservation
/// without guessing identity from a reusable PID.
final class JobLease: Sendable {
    let descriptor: Int32

    static func file(for job: UUID, in folder: URL) -> URL {
        folder.appending(path: "\(job.uuidString).lease")
    }

    init(job: UUID, folder: URL, create: Bool) throws {
        let path = Self.file(for: job, in: folder)
        let flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | (create ? O_CREAT | O_EXCL : 0)
        let fd = Darwin.open(path.path, flags, 0o600)
        guard fd >= 0 else { throw JournalError.invalid }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
            close(fd)
            throw JournalError.invalid
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw JournalError.unresolved
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}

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

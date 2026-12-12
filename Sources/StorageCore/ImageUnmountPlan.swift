import Darwin
import Foundation

/// Hold the exact mounted filesystem from preview until dispatch. O_EVTONLY
/// keeps a reference without making the mount busy. An ordinary open file
/// must still prevent an unmount. Never fall back to a pathname or force.
private final class MountedRoot: Sendable {
    let fd: Int32

    init(path: String) throws {
        guard Self.isDefaultPath(path) else { throw ReadError.mismatchedIdentity }
        fd = Darwin.open(path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw TransactionFailure(result: .denied) }
    }

    deinit { close(fd) }

    static func isDefaultPath(_ path: String) -> Bool {
        let name = path.dropFirst("/Volumes/".count)
        return path.hasPrefix("/Volumes/") && !name.isEmpty && !name.hasPrefix(".")
            && !name.contains("/") && !path.utf8.contains(0)
    }

    func check(volume: DiskID, path: String) throws {
        var fs = statfs()
        var held = stat()
        var named = stat()
        let required = UInt32(MNT_RDONLY | MNT_LOCAL | MNT_DONTBROWSE)
        guard fstat(fd, &held) == 0, lstat(path, &named) == 0,
              held.st_mode & S_IFMT == S_IFDIR, named.st_mode & S_IFMT == S_IFDIR,
              held.st_dev == named.st_dev, held.st_ino == named.st_ino,
              fstatfs(fd, &fs) == 0, fs.f_owner == getuid(), getuid() != 0, geteuid() == getuid(),
              fs.f_flags & required == required, fs.f_flags & UInt32(MNT_ROOTFS) == 0,
              Self.field(fs.f_mntfromname) == "/dev/" + volume.rawValue,
              Self.field(fs.f_fstypename) == "apfs", Self.field(fs.f_mntonname) == path else {
            throw TransactionFailure(result: .destinationChanged)
        }
    }

    private static func field<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

public struct ImageUnmountPlan: Identifiable, Sendable {
    public let id = UUID()
    public let volume: DiskID
    public let mountPoint: String
    public let attachment: ManagedImage
    let attachmentJob: UUID
    private let root: MountedRoot
    private let binding: ImageVerifyPlan.VolumeBinding
    private let store: DiskID
    private let container: DiskID

    init(attachment: ManagedImage, job: UUID) async throws {
        guard let disk = attachment.mountedVolume, attachment.hasAPFS,
              attachment.matchesRegistry else { throw ReadError.unavailable }
        let rows = try await ImageAttachmentPlan.attachments()
        guard attachment.presence(in: rows) == .attached,
              let path = rows.first(where: { $0.whole == attachment.disk })?.mounts[disk] else {
            throw ReadError.mismatchedIdentity
        }
        let held = try MountedRoot(path: path)
        let scope = try await ImageVerifyPlan.readScope(attachment, mounted: disk)
        guard let member = scope.volumes.first, member.disk == disk else { throw ReadError.mismatchedIdentity }
        try held.check(volume: disk, path: path)
        self.attachment = attachment
        attachmentJob = job
        volume = disk
        root = held
        mountPoint = path
        binding = member
        container = scope.container
        store = scope.store
    }

    func dispatch() async throws -> Int32 {
        let scope = try await ImageVerifyPlan.readScope(attachment, mounted: volume)
        guard scope.volumes == [binding], scope.container == container, scope.store == store else {
            throw TransactionFailure(result: .destinationChanged)
        }
        try root.check(volume: volume, path: mountPoint)
        guard attachment.matchesRegistry else { throw TransactionFailure(result: .destinationChanged) }
        return funmount(root.fd, 0) == 0 ? 0 : errno
    }

    static func observe(_ image: ManagedImage) async -> JobObservation? {
        guard let disk = image.mountedVolume, let rows = try? await ImageAttachmentPlan.attachments() else {
            return nil
        }
        switch image.presence(in: rows) {
        case .gone: return JobObservation(attachedDisk: image.disk, removed: true)
        case .uncertain: return nil
        case .attached: break
        }
        guard let row = rows.first(where: { $0.whole == image.disk }) else { return nil }
        let mounted = row.mounts[disk] != nil
        guard let scope = try? await ImageVerifyPlan.readScope(image, mounted: mounted ? disk : nil),
              scope.volumes.count == 1, scope.volumes.first?.disk == disk else { return nil }
        return JobObservation(attachedDisk: image.disk, volumeMounted: mounted)
    }
}

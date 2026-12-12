import Darwin
import Foundation

public struct ImageFileInspection: Sendable {
    public let identity: FileIdentity
    let version: FileVersion
    public let metadata: ImageMetadata
    public let fileLength: UInt64
    public let allocatedBytes: UInt64?

    public static func read(_ file: URL, passphrase: ImagePassphrase? = nil) async throws -> Self {
        guard file.isFileURL, ImageFormat.singleFile(at: file) != nil, !file.path.utf8.contains(0) else {
            throw ReadError.unavailable
        }
        let descriptor = Darwin.open(file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw ReadError.unavailable }
        defer { close(descriptor) }
        var initial = stat()
        var fs = statfs()
        guard fstat(descriptor, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG,
              fstatfs(descriptor, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0 else { throw ReadError.unavailable }
        let report = try await metadata(from: descriptor, passphrase: passphrase)
        guard passphrase == nil || report.usesAES256 else { throw ReadError.unavailable }
        var held = stat()
        var observed = stat()
        guard fstat(descriptor, &held) == 0, FileVersion(held) == FileVersion(initial),
              lstat(file.path, &observed) == 0, observed.st_mode & S_IFMT == S_IFREG,
              FileVersion(initial) == FileVersion(observed) else {
            throw ReadError.mismatchedIdentity
        }
        let blocks = UInt64(exactly: observed.st_blocks)
        return Self(identity: FileIdentity(initial), version: FileVersion(initial), metadata: report, fileLength: UInt64(observed.st_size),
                    allocatedBytes: blocks.flatMap { $0 <= UInt64.max / 512 ? $0 * 512 : nil })
    }

    static func metadata(from descriptor: Int32, alias: Int32? = nil,
                         passphrase: ImagePassphrase? = nil) async throws -> ImageMetadata {
        let child: Int32 = alias ?? (descriptor == 64 ? 65 : 64)
        let spec = ToolSpec(.diskutil, ["image", "--plist", "--stdinpassphrase", "info", "/dev/fd/\(child)"])
        var report = try PlistDecoder.image(await spec.run(inheriting: descriptor, as: child, passphrase: passphrase).plist())
        if report.format == ImageFormat.raw.rawValue, report.encrypted == false,
           report.partitions.map(\.content) == ["GUID_partition_scheme", "Microsoft Basic Data"],
           let bytes = report.logicalBytes, report.partitions[0].logicalBytes == bytes,
           report.partitions[1].logicalBytes == ImageMetadata.storeBytes(bytes) {
            report.basicFilesystem = try? GPTVerification.identifyBasicData(fd: descriptor, logicalBytes: bytes)
        }
        return report
    }
}

struct FileVersion: Codable, Equatable, Sendable {
    let identity: FileIdentity
    let size: Int64
    let modificationSeconds: Int
    let modificationNanos: Int
    let changeSeconds: Int
    let changeNanos: Int

    init(_ info: stat) {
        identity = FileIdentity(info)
        size = info.st_size
        modificationSeconds = info.st_mtimespec.tv_sec
        modificationNanos = info.st_mtimespec.tv_nsec
        changeSeconds = info.st_ctimespec.tv_sec
        changeNanos = info.st_ctimespec.tv_nsec
    }
}

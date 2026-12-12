import Darwin
import Foundation

extension ImageMetadata {
    /// The signed blank image backend uses a single APFS partition, with
    /// a 4 KiB-aligned start after the primary table and an aligned
    /// end before the 33 sectors of the secondary table.
    static func storeBytes(_ bytes: UInt64) -> UInt64 {
        guard bytes >= 40_960 else { return 0 }
        return (bytes - 33 * 512) / 4096 * 4096 - 20_480
    }

    public var supportsAPFSCopy: Bool {
        encrypted == false && isStandardAPFS(bytes: logicalBytes ?? 0, name: partitions.last?.name)
    }

    func isStandardAPFS(bytes: UInt64, name: String?) -> Bool {
        guard bytes >= 128_000_000, bytes <= UInt64(Int64.max), bytes.isMultiple(of: 512),
              logicalBytes == bytes, matches(filesystem: .apfs, volumeName: name) else { return false }
        return partitions.first?.logicalBytes == bytes &&
            partitions.dropFirst().allSatisfy { $0.logicalBytes == Self.storeBytes(bytes) }
    }
}

enum ImageTransform {
    struct Outcome: Sendable {
        let identity: FileIdentity
        let tool: ToolResult
        let observation: JobObservation
    }

    static func run(_ plan: ImageCreationPlan, image: Int32, stage: Int32,
                    lease: JobLease, identity: FileIdentity) async throws -> Outcome {
        let tool: ToolResult
        var observed = JobObservation(published: false)
        switch plan.verb {
        case .resizeImage:
            let child: Int32 = image == 64 ? 65 : 64
            tool = await ToolSpec(.diskutil, ["image", "--stdinpassphrase", "resize", "--size",
                                            String(plan.logicalBytes), "/dev/fd/\(child)"],
                                  milliseconds: 600_000, interruptible: false)
                .run(inheriting: image, as: child, lease: lease)
        case .repairVolume:
            // Work on an unlinked regular file. Neither the checker nor
            // the write-back can resolve a BSD name or reach live media.
            let bytes = plan.logicalBytes
            try GPTVerification.requireSingleAPFS(fd: image, logicalBytes: bytes)
            observed.partitionCount = 1
            let scratch = openat(stage, "store", O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard scratch >= 0 else { throw TransactionFailure(result: .stageFailed) }
            defer { close(scratch) }
            var info = stat()
            guard unlinkat(stage, "store", 0) == 0, fstat(scratch, &info) == 0, info.st_nlink == 0,
                  info.st_mode & S_IFMT == S_IFREG else { throw ReadError.mismatchedIdentity }
            let length = Int64(ImageMetadata.storeBytes(bytes))
            try transfer(from: image, start: 20_480, to: scratch, offset: 0, length: length)
            let child: Int32 = scratch == 64 ? 65 : 64
            let path = "/dev/fd/\(child)"
            let repair = await ToolSpec(.fsckAPFS, ["-y", "-W", path],
                                        milliseconds: 600_000, interruptible: false)
                .run(inheriting: scratch, as: child, lease: lease)
            guard repair.succeeded else { return Outcome(identity: identity, tool: repair, observation: observed) }
            guard fstat(scratch, &info) == 0, info.st_size == length, fsync(scratch) == 0 else {
                throw ReadError.mismatchedIdentity
            }
            tool = await ToolSpec(.fsckAPFS, ["-n", "-W", path], milliseconds: 600_000)
                .run(inheriting: scratch, as: child, lease: lease)
            observed.checkerPassed = tool.succeeded
            if tool.succeeded {
                try GPTVerification.requireSingleAPFS(fd: image, logicalBytes: bytes)
                try transfer(from: scratch, start: 0, to: image, offset: 20_480, length: length)
                try GPTVerification.requireSingleAPFS(fd: image, logicalBytes: bytes)
            }
        default: throw ReadError.unavailable
        }
        guard fsync(image) == 0 else { throw TransactionFailure(result: .stageFailed) }
        if let metadata = try? await ImageFileInspection.metadata(from: image) {
            observed.logicalBytes = metadata.logicalBytes
            observed.containerBytes = metadata.partitions.first { $0.content == "Apple_APFS_Container" }?.logicalBytes
        }
        return Outcome(identity: identity, tool: tool, observation: observed)
    }

    private static func transfer(from source: Int32, start: Int64, to output: Int32, offset: Int64, length: Int64) throws {
        var cursor: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        while cursor < length {
            let count = min(buffer.count, Int(length - cursor))
            guard pread(source, &buffer, count, start + cursor) == count,
                  pwrite(output, buffer, count, offset + cursor) == count else {
                throw TransactionFailure(result: errno == ENOSPC ? .noSpace : .stageFailed)
            }
            cursor += Int64(count)
        }
        guard fsync(output) == 0 else { throw TransactionFailure(result: .stageFailed) }
    }
}

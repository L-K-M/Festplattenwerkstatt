import Darwin
import Foundation
import zlib

/// The Apple image layout qualified here has two 92-byte GPT headers
/// and two identical 128 × 128-byte tables. Reject any other geometry.
enum GPTVerification {
    private static func read(_ fd: Int32, at offset: UInt64, count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        guard pread(fd, &bytes, count, Int64(offset)) == count else { throw ReadError.unavailable }
        return bytes
    }

    private static func number(_ data: [UInt8], at start: Int, count: Int = 8) -> UInt64 {
        data[start..<(start + count)].reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func checksum(_ data: [UInt8]) -> UInt64 {
        UInt64(crc32(0, data, UInt32(data.count)))
    }

    static func requireSingleAPFS(fd: Int32, logicalBytes bytes: UInt64) throws {
        let apfs: [UInt8] = [0xef, 0x57, 0x34, 0x7c, 0, 0, 0xaa, 0x11, 0xaa, 0x11, 0, 0x30, 0x65, 0x43, 0xec, 0xac]
        try requirePartition(fd: fd, logicalBytes: bytes, type: apfs)
    }

    static func identifyBasicData(fd: Int32, logicalBytes bytes: UInt64) throws -> ImageFilesystem {
        let basic: [UInt8] = [0xa2, 0xa0, 0xd0, 0xeb, 0xe5, 0xb9, 0x33, 0x44, 0x87, 0xc0, 0x68, 0xb6, 0xb7, 0x26, 0x99, 0xc7]
        try requirePartition(fd: fd, logicalBytes: bytes, type: basic)
        let boot = try read(fd, at: 20_480, count: 512)
        return try identifyBoot(boot, sectors: ImageMetadata.storeBytes(bytes) / 512)
    }

    static func identifyBoot(_ boot: [UInt8], sectors: UInt64) throws -> ImageFilesystem {
        guard boot.count == 512, boot[510...] == [0x55, 0xaa], sectors > 0 else { throw ReadError.malformed }
        if boot[3..<11].elementsEqual("EXFAT   ".utf8) {
            guard boot[11..<64].allSatisfy({ $0 == 0 }), boot[108] == 9, boot[109] <= 16,
                  boot[110] == 1, number(boot, at: 72) == sectors,
                  number(boot, at: 80, count: 4) > 0, number(boot, at: 84, count: 4) > 0,
                  number(boot, at: 88, count: 4) < sectors, number(boot, at: 92, count: 4) > 0 else {
                throw ReadError.malformed
            }
            return .exfat
        }
        let fat16 = boot[54..<62].elementsEqual("FAT16   ".utf8)
        let fat32 = boot[82..<90].elementsEqual("FAT32   ".utf8)
        guard fat16 != fat32, number(boot, at: 11, count: 2) == 512,
              boot[13].nonzeroBitCount == 1, boot[16] == 2,
              number(boot, at: 14, count: 2) > 0, number(boot, at: 19, count: 2) == 0,
              number(boot, at: 32, count: 4) == sectors,
              (number(boot, at: 17, count: 2) > 0) == fat16,
              (number(boot, at: 22, count: 2) > 0) == fat16,
              fat16 || number(boot, at: 36, count: 4) > 0 else { throw ReadError.malformed }
        return .fat
    }

    private static func requirePartition(fd: Int32, logicalBytes bytes: UInt64, type: [UInt8]) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size == Int64(exactly: bytes), bytes >= 128_000_000,
              bytes.isMultiple(of: 512) else { throw ReadError.malformed }
        let last = bytes / 512 - 1
        let mbr = try read(fd, at: 0, count: 512)
        guard mbr[510...] == [0x55, 0xaa], mbr[446] == 0, mbr[450] == 0xee,
              number(mbr, at: 454, count: 4) == 1,
              number(mbr, at: 458, count: 4) == min(last, UInt64(UInt32.max)),
              mbr[462..<510].allSatisfy({ $0 == 0 }) else { throw ReadError.malformed }

        func header(_ lba: UInt64, other: UInt64, table: UInt64) throws -> [UInt8] {
            var data = try read(fd, at: lba * 512, count: 512)
            let crc = number(data, at: 16, count: 4)
            data[16..<20] = [0, 0, 0, 0]
            guard data.prefix(8).elementsEqual("EFI PART".utf8),
                  number(data, at: 8, count: 4) == 0x10000,
                  number(data, at: 12, count: 4) == 92,
                  checksum(Array(data.prefix(92))) == crc,
                  number(data, at: 20, count: 4) == 0,
                  number(data, at: 24) == lba, number(data, at: 32) == other,
                  number(data, at: 40) == 34, number(data, at: 48) == last - 33,
                  data[56..<72].contains(where: { $0 != 0 }),
                  number(data, at: 72) == table, number(data, at: 80, count: 4) == 128,
                  number(data, at: 84, count: 4) == 128 else { throw ReadError.malformed }
            return data
        }
        let first = try header(1, other: last, table: 2)
        let backup = try header(last, other: 1, table: last - 32)
        let entries = try read(fd, at: 1024, count: 16_384)
        let mirrored = try read(fd, at: (last - 32) * 512, count: 16_384)
        guard first[56..<72] == backup[56..<72], entries == mirrored,
              checksum(entries) == number(first, at: 88, count: 4), first[88..<92] == backup[88..<92],
              entries.prefix(16).elementsEqual(type), entries[16..<32].contains(where: { $0 != 0 }),
              number(entries, at: 32) == 40, number(entries, at: 40) == 39 + ImageMetadata.storeBytes(bytes) / 512,
              number(entries, at: 48) == 0, entries.dropFirst(128).allSatisfy({ $0 == 0 }) else {
            throw ReadError.malformed
        }
    }
}

public struct ImageMapPlan: Identifiable, Sendable {
    public let id = UUID()
    public let image: ImageAttachmentPlan

    public init(source: URL, inspection: ImageFileInspection, capability: CapabilityContext) throws {
        let image = try ImageAttachmentPlan.prepare(source: source, inspection: inspection, capability: capability)
        guard image.format == .raw, inspection.metadata.supportsAPFSCopy,
              capability.status(for: .verifyPartitionMap, target: image.format.target) == .qualified else {
            throw DraftError.unqualifiedCombination
        }
        self.image = image
    }

    func check(_ fd: Int32) async throws {
        try image.validate(fd)
        try GPTVerification.requireSingleAPFS(fd: fd, logicalBytes: image.logicalBytes)
        try image.validate(fd)
    }
}

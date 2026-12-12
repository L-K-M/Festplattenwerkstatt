import Foundation
import Testing
@testable import StorageCore

struct BasicDataTests {
    @Test func partitionHintAloneNeverIdentifiesTheFileSystem() throws {
        let bytes = try PropertyListSerialization.data(fromPropertyList: [
            "Image Format": "RAW", "Encrypted": false,
            "Partitions": [["content-hint": "GUID_partition_scheme"],
                           ["content-hint": "Microsoft Basic Data", "volume-name": "BACKUP"]]
        ], format: .binary, options: 0)
        let metadata = try PlistDecoder.image(bytes)
        #expect(metadata.basicFilesystem == nil)
        #expect(!metadata.matches(filesystem: .fat, volumeName: "BACKUP"))
        #expect(!metadata.matches(filesystem: .exfat, volumeName: "BACKUP"))
    }

    @Test func basicDataRequiresMatchingBootGeometry() throws {
        // Minimal synthetic boot parameter blocks, not mountable filesystems.
        var sector = [UInt8](repeating: 0, count: 512)
        sector[510...] = [0x55, 0xaa]
        sector[3..<11] = ArraySlice("EXFAT   ".utf8)
        sector[72..<76] = [0xd0, 0xa0, 0x07, 0]
        sector[80] = 24
        sector[84] = 30
        sector[88] = 64
        sector[92] = 125
        sector[108] = 9
        sector[109] = 3
        sector[110] = 1
        #expect(try GPTVerification.identifyBoot(sector, sectors: 499_920) == .exfat)
        #expect(throws: ReadError.malformed) { try GPTVerification.identifyBoot(sector, sectors: 499_919) }
        sector[108] = 12
        #expect(throws: ReadError.malformed) { try GPTVerification.identifyBoot(sector, sectors: 499_920) }
        sector = [UInt8](repeating: 0, count: 512)
        sector[510...] = [0x55, 0xaa]
        sector[54..<62] = ArraySlice("FAT16   ".utf8)
        sector[11..<19] = [0, 2, 8, 1, 0, 2, 0, 2]
        sector[22] = 244
        sector[32..<36] = [0xd0, 0xa0, 0x07, 0]
        #expect(try GPTVerification.identifyBoot(sector, sectors: 499_920) == .fat)
        sector[82..<90] = ArraySlice("FAT32   ".utf8)
        #expect(throws: ReadError.malformed) { try GPTVerification.identifyBoot(sector, sectors: 499_920) }
        #expect(throws: ReadError.malformed) { try GPTVerification.identifyBoot([], sectors: 0) }
    }

    @Test func rawOnlyLabelSizeAndAccountLimits() {
        let admin = CapabilityContext(build: "26A434", access: .developmentQualification)
        let standard = CapabilityContext(build: "26A434", access: .developmentStandard)
        var draft = ImageDraft()
        for fs in [ImageFilesystem.exfat, .fat] {
            draft.filesystem = fs
            #expect(admin.canCreate(.raw, filesystem: fs))
            #expect(!admin.canCreate(.asif, filesystem: fs))
            #expect(!standard.canCreate(.raw, filesystem: fs))
            #expect(!fs.allowsImageSize(255_999_999))
            #expect(fs.allowsImageSize(50_000_000_000))
            #expect(!fs.allowsImageSize(50_000_000_512))
            for label in ["", "THISISLONGER", "-BOUND", "A B", "Straße"] {
                draft.volumeName = label
                #expect(!draft.validVolumeName)
            }
            draft.volumeName = "ARCHIVE_05"
            #expect(draft.validVolumeName)
        }
    }
}

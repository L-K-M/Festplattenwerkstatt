import Foundation
import Testing
@testable import StorageCore

struct FilesystemPersonalityTests {
    @Test func fat16Rejects64GBAndMissingLimitsStayUnknown() throws {
        let list: [[String: Any]] = [
            ["Personality": "MS-DOS FAT16", "UserVisibleName": "MS-DOS (FAT16)",
             "MinimumSize": 4_299_161, "MaximumSize": 2_147_483_648,
             "RequiresWholeDiskFormat": true, "SupportsResize": false],
            ["Personality": "FutureFS", "MaximumSize": "N/A", "UnmodeledProperty": true]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
        let rows = try PlistDecoder.filesystems(data)
        #expect(rows[0].accommodates(64_000_000_000) == false)
        #expect(rows[0].requiresWholeDisk == true)
        #expect(rows[0].supportsResize == false)
        #expect(rows[1].accommodates(1) == nil)
    }

    @Test func validatesBothShrinkLimitsAndAlignment() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: [
            "CurrentSize": 1_000_000, "MaximumSize": 1_024_000, "MinimumSizeNoGuard": 400_002,
            "MinimumSizePreferred": 500_001
        ], format: .binary, options: 0)
        let limits = try PlistDecoder.resizeLimits(data)
        #expect(limits.safeMinimum(alignment: 4_096) == 503_808)
        #expect(limits.safeMinimum(alignment: 0) == nil)
        #expect(!limits.permits(499_712, alignment: 4_096))
        #expect(!limits.permits(503_809, alignment: 4_096))
        #expect(limits.permits(503_808, alignment: 4_096))
    }

    @Test func malformedOrContradictoryBoundsAreRefused() throws {
        #expect(throws: ReadError.malformed) { try PlistDecoder.filesystems(Data("[]".utf8)) }
        let data = try PropertyListSerialization.data(fromPropertyList: [
            "CurrentSize": 1_000, "MaximumSize": 2_000, "MinimumSizeNoGuard": 500,
            "MinimumSizePreferred": 1_001
        ], format: .xml, options: 0)
        #expect(throws: ReadError.malformed) { try PlistDecoder.resizeLimits(data) }
        let overflow = ResizeLimits(current: .max, maximum: .max, minimumWithoutGuard: .max, preferredMinimum: .max)
        #expect(overflow.safeMinimum(alignment: 4096) == nil)
    }
}

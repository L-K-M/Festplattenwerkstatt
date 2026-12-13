import Foundation
import Testing
@testable import StorageCore

struct DecoderTests {
    @Test func twoVolumeImageUsesOneSharedCapacity() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try PlistDecoder.fixture(Data(contentsOf: root.appending(path: "fixtures/two-volume-asif.plist")))
        let snapshot = fixture.snapshot()
        let volumes = snapshot.nodes.values.filter { $0.kind == .volume }
        #expect(volumes.count == 2)
        #expect(snapshot.capacities.count == 1)
        #expect(Set(volumes.compactMap { snapshot.sharedCapacity(for: $0)?.container }).count == 1)
        let free = try #require(snapshot.capacities.values.first?.free)
        #expect(free > 0 && free < 50_000_000_000)
        #expect(volumes.allSatisfy { snapshot.sharedCapacity(for: $0)?.free == free })
        #expect(volumes.contains { $0.quota == 1_000_001_536 })
        #expect(fixture.image.logicalBytes == 50_000_000_000)
        #expect(fixture.image.format == "ASIF")
        #expect(fixture.image.encrypted == false)
        #expect(fixture.image.partitions.first?.usedBytes == nil)
        #expect(fixture.image.partitions.contains { $0.content == "Apple_APFS_Volume" && $0.name == "Fixture Primary" })
        #expect(fixture.attachments.count == 1)
    }

    @Test func apfsMergeKeepsFieldsOnlyTheBulkListReports() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try PlistDecoder.fixture(Data(contentsOf: root.appending(path: "fixtures/two-volume-asif.plist")))
        let merged = fixture.snapshot().nodes
        let primary = try #require(merged[DiskID("disk71s1")!])
        #expect(primary.size == 49_999_962_112)
        #expect(primary.used == 24_576)
        #expect(primary.content == "APFS")
        #expect(primary.container == DiskID("disk71"))
        let quota = try #require(merged[DiskID("disk71s2")!])
        #expect(quota.size == 49_999_962_112)
        #expect(quota.quota == 1_000_001_536)
        // The APFS overlay still wins where it has its own observation.
        #expect(primary.name == "Fixture Primary")
    }

    @Test func invalidAndOversizedInputFails() throws {
        #expect(throws: ReadError.malformed) { try PlistDecoder.list(Data("<plist><dict>".utf8)) }
        #expect(throws: ReadError.oversized) {
            try PlistDecoder.apfs(Data(repeating: 0, count: PlistDecoder.maximumBytes + 1))
        }
        #expect(DiskID("disk0s2s1") != nil)
        #expect(DiskID("-disk0") == nil)
        #expect(DiskID("disk0/../disk1") == nil)
    }

    @Test func unavailableIsDifferentFromZero() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["Containers": [
                ["ContainerReference": "disk1", "CapacityCeiling": 100, "CapacityFree": 0,
                 "Volumes": [], "PhysicalStores": []],
                ["ContainerReference": "disk2", "CapacityCeiling": 100, "CapacityFree": "N/A",
                 "Volumes": [], "PhysicalStores": [], "FutureKey": true],
                ["ContainerReference": "disk3", "CapacityCeiling": 100, "CapacityFree": false,
                 "Volumes": [], "PhysicalStores": []]
            ]], format: .binary, options: 0)
        let capacities = try PlistDecoder.apfs(data).capacities
        #expect(capacities[DiskID("disk1")!]?.free == 0)
        #expect(capacities[DiskID("disk2")!]?.free == nil)
        #expect(capacities[DiskID("disk3")!]?.free == nil)
    }

    #if DEBUG
    @Test func recordedUSBInventoryKeepsPhysicalAndFilesystemSizesSeparate() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "fixtures/usb-fat32.plist"))
        let snapshot = try PlistDecoder.fixtureSnapshot(data)
        let device = try #require(snapshot.roots.first)
        let partition = try #require(snapshot.nodes[DiskID("disk80s1")!])
        #expect(snapshot.roots.count == 1)
        #expect(partition.parent == device.disk)
        #expect(device.size == 30_784_094_208)
        #expect(partition.size == 30_783_045_632)
        #expect(partition.detail.value?.volumeSpace?.total == 30_766_284_800)
        #expect(PartitionLayout(partitions: [partition], deviceBytes: device.size).trailingBytes == 0)
    }
    #endif

    @Test func standaloneSpaceUsesFilesystemCapacityAndNeverDuplicatesAPFS() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try PlistDecoder.dictionary(Data(contentsOf: root.appending(path: "fixtures/usb-fat32.plist")))
        let device = try #require(fixture["device"] as? [String: Any])
        let whole = try PlistDecoder.detail(PropertyListSerialization.data(
            fromPropertyList: device, format: .binary, options: 0))
        #expect(whole.size == 30_784_094_208)
        #expect(whole.transport == "USB")
        #expect(whole.serial == nil)
        #expect(whole.health == "Not Supported")
        #expect(whole.volumeSpace == nil)
        var row = try #require(fixture["partition"] as? [String: Any])
        func read() throws -> DiskDetail {
            try PlistDecoder.detail(PropertyListSerialization.data(fromPropertyList: row, format: .binary, options: 0))
        }
        let detail = try read()
        #expect(detail.removable == true)
        #expect(detail.size == 30_783_045_632)
        #expect(detail.offset == 1_048_576)
        #expect(detail.volumeSpace?.free == 25_245_974_528)
        #expect(detail.volumeSpace?.used == 5_520_310_272)
        #expect(detail.volumeSpace?.total == 30_766_284_800)
        row["FreeSpace"] = 0
        #expect(try read().volumeSpace?.free == 0)
        for (key, value) in [("FilesystemType", "apfs" as Any), ("FreeSpace", true),
                             ("VolumeSize", 0), ("FreeSpace", 40_000_000_000),
                             ("MountPoint", ""), ("Mounted", false), ("Size", 4)] {
            let saved = row[key]
            row[key] = value
            #expect(try read().volumeSpace == nil)
            row[key] = saved
        }
    }

    @Test func mountPointsArePartOfTheAttachmentObservation() throws {
        func decode(_ point: Any?) throws -> ImageAttachment {
            var volume: [String: Any] = ["dev-entry": "/dev/disk41s1"]
            volume["mount-point"] = point
            let image: [String: Any] = ["image-path": "/dev/fd/80",
                                       "system-entities": [["dev-entry": "/dev/disk40"], volume]]
            let data = try PropertyListSerialization.data(fromPropertyList: ["images": [image]], format: .binary, options: 0)
            return try #require(PlistDecoder.attachments(data).first)
        }
        let first = try decode("/Volumes/Test")
        #expect(try first != decode(nil))
        #expect(try first != decode("/Volumes/Test 1"))
        #expect(first.mounts == [DiskID("disk41s1")!: "/Volumes/Test"])
        #expect(throws: ReadError.malformed) { try decode(1) }
        #expect(throws: ReadError.malformed) { try decode("relative") }
    }

    @Test func diskToolRunsWithStructuredOutput() async throws {
        // Restrict this test to a usage error so the fast suite has no live media dependency.
        let result = await ToolSpec(.diskutil, ["fpw-invalid-test-verb"]).run()
        #expect(result.systemError == 0)
        #expect(result.exitCode != 0)
        #expect(result.stdout.count + result.stderr.count > 0)
    }

    @Test func discoveryOutputLimits() {
        for arguments in [["list", "-plist"], ["apfs", "list", "-plist"],
                          ["apfs", "listVolumeGroups", "-plist"], ["apfs", "listSnapshots", "-plist", "disk9"]] {
            #expect(ToolSpec(.diskutil, arguments).maximumOutputBytes == PlistDecoder.maximumBytes)
        }
        #expect(ToolSpec(.hdiutil, ["info", "-plist"]).maximumOutputBytes == PlistDecoder.maximumBytes)
        #expect(ToolSpec(.diskutil, ["info", "-plist", "disk9"]).maximumOutputBytes == 256 * 1024)
        #expect(ToolSpec(.diskutil, [], maximumOutputBytes: .max).maximumOutputBytes == PlistDecoder.maximumBytes)
        #expect(ToolSpec(.diskutil, [], maximumOutputBytes: 0).maximumOutputBytes == 1)
    }

    @Test func aSmallOutputBoundMarksTruncation() async throws {
        let result = await ToolSpec(.diskutil, ["listFilesystems", "-plist"], maximumOutputBytes: 64).run()
        #expect(result.succeeded)
        #expect(result.discardedStdout > 0)
        #expect(throws: ReadError.oversized) { try result.plist() }
    }
}

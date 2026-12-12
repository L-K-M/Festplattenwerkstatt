import Foundation
import Testing
@testable import StorageCore

struct RobustnessTests {
    private func encoded(_ object: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
    }

    @Test func reorderedLookalikesKeepDistinctIdentities() throws {
        let name = "-\"Sicherung\" " + String(repeating: "資料", count: 36)
        let rows = ["disk81", "disk82"].map {
            ["DeviceIdentifier": $0, "VolumeName": name, "DiskUUID": "cloned", "Unknown": "future"]
        }
        for order in [rows, Array(rows.reversed())] {
            let devices = try PlistDecoder.list(encoded(["AllDisksAndPartitions": order]))
            #expect(Set(devices.values.map(\.id)).count == 2)
            #expect(Set(devices.values.map(\.name)) == [name])
        }
        let duplicates = try encoded(["AllDisksAndPartitions": [rows[0], rows[0]]])
        #expect(throws: ReadError.malformed) { try PlistDecoder.list(duplicates) }
    }

    @Test func untrustedJournalCannotSupplyADevicePath() {
        let data = Data(#"{"rawValue":"disk0/../../etc"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(DiskID.self, from: data) }
    }

    @Test func attachmentScopeRejectsIncompleteAndRepeatedEntities() throws {
        for names in [["disk3", "/dev/disk3"], ["disk3", "disk3s1/../disk2"]] {
            let plist = try encoded(["system-entities": names.map { ["dev-entry": $0] }])
            #expect(throws: ReadError.self) { try PlistDecoder.attachedDevices(plist) }
        }
    }

    @Test func filesystemPostconditionsRequireRealEvidence() throws {
        let blank: [String: Any] = ["content-hint": "", "total-space": 256_000_000, "volume-name": "N/A"]
        let sizes = ["Total Bytes": 256_000_000]
        let image = try PlistDecoder.image(encoded(["Partitions": [blank], "Size Info": sizes]))
        #expect(image.matches(filesystem: .none, volumeName: nil))
        #expect(!image.matches(filesystem: .apfs, volumeName: "Backup"))
        let missing = try PlistDecoder.image(encoded(["Size Info": sizes]))
        #expect(!missing.matches(filesystem: .none, volumeName: nil))
        #expect(!missing.matches(filesystem: .apfs, volumeName: nil))
    }

    @Test func signedImageAccessDoesNotQualifyOtherTargets() {
        for access in [AccessPath.developmentQualification, .developmentStandard] {
            let capability = CapabilityContext(build: "26A434", access: access)
            #expect(capability.canCreate(.asif, filesystem: .apfs))
            #expect(capability.canCreate(.raw, filesystem: .none))
            #expect(!capability.canCreate(.sparseBundle, filesystem: .apfs))
            #expect(!capability.canCreate(.asif, filesystem: .fat))
            #expect(capability.status(for: .eject, target: .localASIF) == .qualified)
            #expect(capability.status(for: .eject, target: .externalMedia) == .untested)
            #expect(capability.status(for: .eject, target: .startupDisk) == .unsupported)
            for target in [TargetType.localRAW, .localASIF] {
                for verb in [StorageVerb.eject, .attachReadOnly, .verifyAPFSContainer] {
                    #expect(capability.status(for: verb, target: target) == .qualified)
                }
                #expect(capability.status(for: .attachWritable, target: target) == .untested)
            }
            #expect(capability.status(for: .convertImage, target: .localRAW) == .untested)
        }
        for access in [AccessPath.distributionStandard, .distributionAdministrator, .shellAdministrator, .shellStandard] {
            #expect(!CapabilityContext(build: "26A434", access: access).canCreate(.asif, filesystem: .apfs))
        }
    }
}

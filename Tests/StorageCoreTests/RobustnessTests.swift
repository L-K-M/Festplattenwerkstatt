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

    @Test func systemAndDataMembersOfAMultiStoreContainerShareCapacity() throws {
        let members: [[String: Any]] = [
            ["DeviceIdentifier": "disk90s1", "Roles": ["System"], "Name": "System"],
            ["DeviceIdentifier": "disk90s2", "Roles": ["Data"], "Name": "Data"]
        ]
        let group: [String: Any] = ["APFSVolumeGroupUUID": "pair", "Volumes": members]
        let row: [String: Any] = [
            "ContainerReference": "disk90", "CapacityCeiling": 100, "CapacityFree": 17,
            "PhysicalStores": [["DeviceIdentifier": "disk30s2"], ["DeviceIdentifier": "disk31s2"]],
            "DesignatedPhysicalStore": "disk31s2", "Volumes": members, "VolumeGroups": [group]
        ]
        let data = try encoded(["Containers": [row]])
        let groups = try PlistDecoder.volumeGroups(data)
        let topology = try PlistDecoder.apfs(data)
        var snapshot = InventorySnapshot()
        snapshot.nodes = topology.nodes
        snapshot.capacities = topology.capacities
        let container = try #require(snapshot.nodes[DiskID("disk90")!])
        #expect(container.stores.map(\.rawValue) == ["disk30s2", "disk31s2"])
        #expect(container.parent?.rawValue == "disk31s2")
        #expect(snapshot.capacities.count == 1)
        for (index, role) in ["System", "Data"].enumerated() {
            let disk = DiskID("disk90s\(index + 1)")!
            let node = try #require(snapshot.nodes[disk])
            #expect(groups[disk] == "pair")
            #expect(node.roles == [role])
            #expect(snapshot.sharedCapacity(for: node)?.free == 17)
            #expect(snapshot.sharedCapacity(for: node)?.container == container.disk)
        }
    }

    @Test func deterministicSizeFuzzAndExactUnitRoundTrip() throws {
        var state: UInt64 = 0xA51F_27
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state
        }
        let glyphs = Array("0123456789,.٠١٥٤۵＋+e- GiBM\t\n\u{0}€")
        let units = ImageUnit.allCases
        let locales = ["de_DE", "en_US", "ar_EG"].map(Locale.init(identifier:))
        for index in 0..<512 {
            let unit = units[index % units.count]
            let locale = locales[index % locales.count]
            let bytes = next() | 1
            let rendered = unit.display(bytes, locale: locale)
            let restored = try ImageDraft.parse(rendered, defaultUnit: unit, locale: locale)
            #expect(restored.0 == bytes)
            let length = Int(next() % 128)
            let text = String((0..<length).map { _ in glyphs[Int(next() % UInt64(glyphs.count))] })
            if let (number, parsedUnit) = try? ImageDraft.parse(text, defaultUnit: unit, locale: locale) {
                #expect(number > 0)
                let formatted = parsedUnit.display(number, locale: locale)
                #expect(try ImageDraft.parse(formatted, defaultUnit: parsedUnit, locale: locale).0 == number)
            }
        }
    }

    @Test func customUnitDraftKeepsSizeInvariants() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let minimum = UInt64(128_000_000)
        for unit in ImageUnit.allCases {
            var draft = ImageDraft(unit: unit)
            let expected = max(50 * unit.multiplier,
                               (minimum + unit.multiplier - 1) / unit.multiplier * unit.multiplier)
            #expect(draft.unit == unit)
            #expect(draft.exactBytes == expected)
            #expect(draft.sizeText == String(expected / unit.multiplier))
            #expect(draft.filesystem.allowsImageSize(draft.alignedBytes))
            #expect(try ImageDraft.parse(draft.sizeText, defaultUnit: unit, locale: locale).0 == expected)
            try draft.commitSize(locale: locale)
            #expect(draft.exactBytes == expected)
            let target: ImageUnit = unit == .GB ? .GiB : .GB
            try draft.changeUnit(target, locale: locale)
            #expect(draft.unit == target)
            #expect(draft.exactBytes == expected)
            #expect(try ImageDraft.parse(draft.sizeText, defaultUnit: target, locale: locale).0 == expected)
        }
    }

    @Test func macBookImageQualificationIsSpecificToBuildAccountAndTarget() {
        let tested = CapabilityContext(build: "26B131", access: .developmentQualification)
        let shared: Set<StorageVerb> = [.inspect, .createImage, .attachReadOnly, .mount, .unmount, .verifyAPFSContainer, .verifyWithoutSnapshots, .encryptCopy, .eject]
        for target in [TargetType.localASIF, .localRAW] {
            let allowed = target == .localASIF ? shared.union([.convertImage, .createEncryptedImage, .openEncryptedImage, .repairVolume, .resizeImage, .renameVolume]) : shared.union([.repairVolume, .verifyPartitionMap])
            let qualified = StorageVerb.allCases.filter { tested.status(for: $0, target: target) == .qualified }
            #expect(Set(qualified) == allowed)
        }
        for format in ImageFormat.allCases {
            for filesystem in ImageFilesystem.allCases {
                let expected = format == .raw || (format == .asif && (filesystem == .apfs || filesystem == .none))
                #expect(tested.canCreate(format, filesystem: filesystem) == expected)
            }
        }
        for target in [TargetType.externalMedia, .startupDisk, .otherImage] {
            #expect(!StorageVerb.allCases.contains { tested.status(for: $0, target: target) == .qualified })
        }
        let untested = [AccessPath.developmentStandard, .distributionStandard, .distributionAdministrator,
                        .shellStandard, .shellAdministrator].map { CapabilityContext(build: "26B131", access: $0) }
        for context in untested + [CapabilityContext(build: "26B132", access: .developmentQualification)] {
            #expect(!context.supportsImageJobs)
            for target in [TargetType.localASIF, .localRAW] {
                #expect(!StorageVerb.allCases.contains { context.status(for: $0, target: target) == .qualified })
            }
        }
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
                for verb in [StorageVerb.eject, .attachReadOnly, .verifyAPFSContainer, .mount, .unmount] {
                    #expect(capability.status(for: verb, target: target) == .qualified)
                }
                #expect(capability.status(for: .attachWritable, target: target) == .untested)
            }
            #expect(capability.status(for: .convertImage, target: .localRAW) == .untested)
        }
        for access in [AccessPath.distributionStandard, .distributionAdministrator, .shellAdministrator, .shellStandard] {
            let path = CapabilityContext(build: "26A434", access: access)
            #expect(!path.canCreate(.asif, filesystem: .apfs))
            for verb in [StorageVerb.mount, .unmount] {
                #expect(path.status(for: verb, target: .localASIF) != .qualified)
                #expect(path.status(for: verb, target: .localRAW) != .qualified)
            }
        }
    }
}

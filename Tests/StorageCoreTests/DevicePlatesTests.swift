import Foundation
import Testing
@testable import StorageCore

@Suite struct DevicePlatesTests {
    private func device(_ name: String, model: String = "SanDisk 3.2Gen1", size: UInt64 = 30_784_094_208,
                        identity: DeviceIdentity.Reading, port: UInt32? = nil) -> DiskNode {
        var node = DiskNode(id: AttachmentID(disk: DiskID(name)!, registryEntry: 1), kind: .device, name: model)
        node.size = size
        node.identity = identity
        var detail = DiskDetail(disk: node.disk)
        detail.transport = "USB"
        detail.usbPort = port
        node.detail = .observed(detail, Date())
        return node
    }

    private func snapshot(_ nodes: [DiskNode]) -> InventorySnapshot {
        var result = InventorySnapshot()
        for node in nodes { result.nodes[node.disk] = node }
        return result
    }

    private func identity(_ serial: String, model: String = "0781:5581 SanDisk 3.2Gen1") -> DeviceIdentity.Reading {
        DeviceIdentity.reading(source: .usb, model: model, serial: serial)
    }

    /// An identity with a chosen digest, to force code collisions.
    private func forged(_ bytes: [UInt8]) -> DeviceIdentity.Reading {
        .observed(DeviceIdentity(source: .usb, model: "Forged", serialSuffix: "0000",
                                 digest: bytes + Array(repeating: 0, count: 32 - bytes.count)))
    }

    @Test func placeholderSerialsAreRefused() {
        for serial in ["", "  ", "0", "000000000000", "FFFFFFFF", "123456789", "0123456789ABCDEF", "Not Available", "none",
                       "0000 0000", "0000-0000", "1234 5678", "NOT  AVAILABLE", "F F F F", "NOT-AVAILABLE", "Serial_Number",
                       "None-", "1234567890", "12345678901234567890"] {
            if case .observed = DeviceIdentity.reading(source: .usb, model: "Stick", serial: serial) {
                Issue.record("\(serial) was accepted")
            }
        }
        #expect(DeviceIdentity.reading(source: .usb, model: "Stick", serial: nil) == .noSerial)
        #expect(DeviceIdentity.reading(source: .usb, model: "Stick", serial: "0000") == .placeholder)
        guard case let .observed(real) = DeviceIdentity.reading(source: .usb, model: "Stick", serial: " 4C530001231206114502 ") else {
            Issue.record("a real serial was refused")
            return
        }
        #expect(real.serialSuffix == "4502")
        // Separators inside a real serial number are kept in its identity.
        guard case let .observed(spaced) = DeviceIdentity.reading(source: .usb, model: "Stick", serial: "S6XN NS0T 1234"),
              case let .observed(joined) = DeviceIdentity.reading(source: .usb, model: "Stick", serial: "S6XNNS0T1234") else {
            Issue.record("a real serial with spaces was refused")
            return
        }
        #expect(spaced.digest != joined.digest)
        #expect(spaced.serialSuffix == "1234")
    }

    @Test func aRemovedDriveComesBackOnlyAsItself() {
        let stick = identity("4C530001231206114502")
        let back = snapshot([device("disk4", identity: stick)])
        #expect(back.returningDrive(identity: stick, hadPlate: true)?.disk == DiskID("disk4"))
        // Without a plate when it left, as one of two twins, it is never taken for another drive.
        #expect(back.returningDrive(identity: stick, hadPlate: false) == nil)
        let twins = snapshot([device("disk4", identity: stick), device("disk5", identity: stick)])
        #expect(twins.returningDrive(identity: stick, hadPlate: true) == nil)
        #expect(back.returningDrive(identity: .unread, hadPlate: true) == nil)
        #expect(back.returningDrive(identity: identity("4C530001231206119999"), hadPlate: true) == nil)
    }

    @Test func platesAreStableAndUseCrockfordCharacters() {
        let first = snapshot([device("disk4", identity: identity("4C530001231206114502"))]).plates()
        let again = snapshot([device("disk7", identity: identity("4C530001231206114502"))]).plates()
        guard let plate = first[DiskID("disk4")!]?.plate else {
            Issue.record("no plate")
            return
        }
        // The BSD name is reused freely; the plate follows the hardware.
        #expect(again[DiskID("disk7")!]?.plate == plate)
        #expect(plate.code.count == 4)
        #expect(plate.code.allSatisfy { DevicePlate.alphabet.contains($0) })
        #expect(!plate.code.contains { "ILOU".contains($0) })
        #expect(DevicePlate.lightColours.contains(plate.first) != DevicePlate.lightColours.contains(plate.second))
        #expect((0..<DevicePlate.paletteSize).contains(plate.first))
        #expect(plate.spoken.split(separator: " ").count == 4)
        // A different serial or model gives a different identity.
        let other = snapshot([device("disk4", identity: identity("4C530001231206114503"))]).plates()
        #expect(other[DiskID("disk4")!]?.plate != plate)
    }

    @Test func collidingCodesBothGrowToSixCharacters() {
        // Same first 20 bits, different after that.
        let left = device("disk4", identity: forged([0xAB, 0xCD, 0xE0, 0x00, 0x00, 0x00, 0x00, 0x00, 0, 0, 1, 2, 3]))
        let right = device("disk5", identity: forged([0xAB, 0xCD, 0xE7, 0xFF, 0x00, 0x00, 0x00, 0x00, 0, 0, 4, 5, 6]))
        let third = device("disk6", identity: forged([0x12, 0x34, 0x56, 0x78]))
        let plates = snapshot([left, right, third]).plates()
        let codes = [plates[left.disk]?.plate?.code, plates[right.disk]?.plate?.code]
        #expect(codes.allSatisfy { $0?.count == 6 })
        #expect(codes[0] != codes[1])
        #expect(codes[0]?.prefix(4) == codes[1]?.prefix(4))
        #expect(plates[third.disk]?.plate?.code.count == 4)
    }

    @Test func drivesReportingTheSameSerialGetNoPlate() {
        let a = device("disk4", identity: identity("AA11BB22CC33"))
        let b = device("disk5", identity: identity("AA11BB22CC33"))
        let plates = snapshot([a, b]).plates()
        #expect(plates[a.disk] == .sharedSerial([b.disk]))
        #expect(plates[b.disk] == .sharedSerial([a.disk]))
        let quiet = device("disk6", identity: .noSerial)
        let fake = device("disk7", identity: .placeholder)
        let more = snapshot([quiet, fake, device("disk8", identity: .unread)]).plates()
        #expect(more[quiet.disk] == .noSerial)
        #expect(more[fake.disk] == .placeholderSerial)
        #expect(more[DiskID("disk8")!] == .unread)
    }

    @Test func diskImagesHaveNoPlate() {
        var image = device("disk9", model: "Disk Image", identity: .noSerial)
        var detail = DiskDetail(disk: image.disk)
        detail.transport = "Disk Image"
        image.detail = .observed(detail, Date())
        #expect(snapshot([image]).plates().isEmpty)
    }

    @Test func lookalikesShareModelAndSizeAndAreToldApartByVerifiedFacts() {
        let a = device("disk4", identity: identity("AA11BB22CC33"), port: 0x0110_0000)
        let b = device("disk5", identity: identity("AA11BB22CC44"), port: 0x0120_0000)
        let bigger = device("disk6", size: 64_000_000_000, identity: identity("AA11BB22CC55"))
        let inventory = snapshot([a, b, bigger])
        #expect(inventory.lookalikes(of: a).map(\.disk) == [b.disk])
        #expect(inventory.lookalikes(of: bigger).isEmpty)
        #expect(inventory.distinguishes(a, from: b))
        // Without serial numbers only the ports tell them apart, and only
        // while neither is moved.
        let c = device("disk4", identity: .noSerial, port: 0x0110_0000)
        let d = device("disk5", identity: .noSerial, port: 0x0110_0000)
        #expect(!snapshot([c, d]).distinguishes(c, from: d))
        let e = device("disk5", identity: .noSerial, port: 0x0130_0000)
        #expect(snapshot([c, e]).distinguishes(c, from: e))
        // A drive known only by its BSD name so far is compared by the
        // media name it reports.
        var f = device("disk8", identity: .noSerial)
        f.name = "disk8"
        var reported = DiskDetail(disk: f.disk)
        reported.name = "SanDisk 3.2Gen1"
        f.detail = .observed(reported, Date())
        var g = device("disk9", identity: .noSerial)
        g.name = "disk9"
        #expect(snapshot([a, f, g]).lookalikes(of: f).map(\.disk) == [a.disk])
    }
}

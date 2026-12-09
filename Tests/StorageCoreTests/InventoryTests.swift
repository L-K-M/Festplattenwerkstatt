import Foundation
import Testing
@testable import StorageCore

private actor DeferredProbe {
    private var requests: [CheckedContinuation<Data, Error>] = []

    func read(_ spec: ToolSpec) async throws -> Data {
        guard spec.arguments.first == "info" else { throw ReadError.unavailable }
        return try await withCheckedThrowingContinuation { requests.append($0) }
    }

    func waitForProbe() async throws {
        for _ in 0..<100 {
            if !requests.isEmpty { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ReadError.unavailable
    }

    func complete(_ disk: DiskID, name: String, mount: String) throws {
        guard !requests.isEmpty else { throw ReadError.unavailable }
        let response = try PropertyListSerialization.data(
            fromPropertyList: ["DeviceIdentifier": disk.rawValue, "VolumeName": name, "MountPoint": mount],
            format: .binary, options: 0
        )
        requests.removeFirst().resume(returning: response)
    }
}

struct InventoryTests {
    @Test func unrelatedEventsDoNotInvalidateInFlightDetails() async throws {
        let probe = DeferredProbe()
        let inventory = Inventory(read: { try await probe.read($0) })
        let disk = DiskID("disk43")!
        let other = DiskID("disk44")!
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true))
        var updates = await inventory.updates().makeAsyncIterator()
        let attachment = try #require(await updates.next()?.nodes[disk]?.id)
        await inventory.requestDetail(attachment)
        try await probe.waitForProbe()
        await inventory.receive(MediaEvent(kind: .appeared, disk: other, registryEntry: 44, whole: true))
        try await probe.complete(disk, name: "Ready", mount: "/Volumes/Ready")

        let snapshot = try await observedSnapshot(for: attachment, in: inventory)
        #expect(snapshot.node(attachment)?.detail.value?.mountPoint == "/Volumes/Ready")
        #expect(snapshot.nodes[other] != nil)
    }

    @Test func changedAttachmentReceivesFreshDetailAfterStaleReply() async throws {
        let probe = DeferredProbe()
        let inventory = Inventory(read: { try await probe.read($0) })
        let disk = DiskID("disk43")!
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true))
        var updates = await inventory.updates().makeAsyncIterator()
        let attachment = try #require(await updates.next()?.nodes[disk]?.id)
        await inventory.requestDetail(attachment)
        try await probe.waitForProbe()
        await inventory.receive(MediaEvent(kind: .changed, disk: disk, registryEntry: 43, whole: true,
                                           name: "New", mountPoint: "/Volumes/New", mountable: true))
        try await probe.complete(disk, name: "Old", mount: "/Volumes/Old")
        try await probe.waitForProbe()
        try await probe.complete(disk, name: "New", mount: "/Volumes/New")

        let snapshot = try await observedSnapshot(for: attachment, in: inventory)
        #expect(snapshot.node(attachment)?.detail.value?.mountPoint == "/Volumes/New")
    }

    private func observedSnapshot(for attachment: AttachmentID, in inventory: Inventory) async throws -> InventorySnapshot {
        for _ in 0..<100 {
            var current = await inventory.updates().makeAsyncIterator()
            if let snapshot = await current.next(), let node = snapshot.node(attachment),
               case .observed = node.detail {
                return snapshot
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ReadError.unavailable
    }

    @Test func lateDetailsCannotReplaceANewerMountEventOrReusedBSDIdentifier() async throws {
        let probe = DeferredProbe()
        let inventory = Inventory(read: { try await probe.read($0) })
        var updates = await inventory.updates().makeAsyncIterator()
        let disk = DiskID("disk43")!
        let other = DiskID("disk44")!
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true,
                                           name: "Original", mountPoint: "/Volumes/Original", mountable: true))
        let original = try #require(await updates.next()?.nodes[disk]?.id)
        await inventory.requestDetail(original)
        try await probe.waitForProbe()
        await inventory.receive(MediaEvent(kind: .appeared, disk: other, registryEntry: 44, whole: true,
                                           name: "Independent"))
        #expect(await updates.next()?.nodes[other]?.name == "Independent")
        await inventory.receive(MediaEvent(kind: .changed, disk: disk, registryEntry: 43, whole: true,
                                           name: "Renamed", mountPoint: "/Volumes/Renamed", mountable: true))
        let renamed = try #require(await updates.next()?.nodes[disk])
        #expect(renamed.id == original)
        #expect(renamed.detail.value?.mountPoint == "/Volumes/Renamed")
        try await probe.complete(disk, name: "Stale", mount: "/Volumes/Old")
        try await probe.waitForProbe()
        await inventory.receive(MediaEvent(kind: .disappeared, disk: disk, registryEntry: 43))
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 45, whole: true,
                                           name: "Replacement"))
        try await probe.complete(disk, name: "Displaced", mount: "/Volumes/Renamed")
        let replacement = try #require(await updates.next()?.nodes[disk])
        #expect(replacement.id != original)
        #expect(replacement.id.registryEntry == 45)
        #expect(replacement.name == "Replacement")
        #expect(replacement.detail.value?.mountPoint == nil)
    }
}

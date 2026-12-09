import Foundation
import Testing
@testable import StorageCore

private actor DeferredProbe {
    private var requests: [CheckedContinuation<Data, Error>] = []

    func read(_ spec: ToolSpec) async throws -> Data {
        guard spec.arguments.first == "info" else { throw ReadError.unavailable }
        return try await suspend()
    }

    func suspend() async throws -> Data {
        try await withCheckedThrowingContinuation { requests.append($0) }
    }

    func waitForProbe() async throws {
        for _ in 0..<100 {
            if !requests.isEmpty { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ReadError.unavailable
    }

    func complete(_ disk: DiskID, name: String, mount: String) throws {
        let response = try PropertyListSerialization.data(
            fromPropertyList: ["DeviceIdentifier": disk.rawValue, "VolumeName": name, "MountPoint": mount],
            format: .binary, options: 0
        )
        try complete(response)
    }

    func complete(_ data: Data) throws {
        guard !requests.isEmpty else { throw ReadError.unavailable }
        requests.removeFirst().resume(returning: data)
    }
}

struct InventoryTests {
    @Test func staleDisappearanceDoesNotInvalidateBulkDiscovery() async throws {
        let probe = DeferredProbe()
        let inventory = Inventory(read: { spec in
            guard spec.arguments == ["list", "-plist"] else { throw ReadError.unavailable }
            return try await probe.suspend()
        })
        let updates = await inventory.updates()
        let disk = DiskID("disk43")!
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true))
        try await probe.waitForProbe()
        await inventory.receive(MediaEvent(kind: .disappeared, disk: disk, registryEntry: 42))
        let listed = DiskID("disk44")!
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["AllDisksAndPartitions": [["DeviceIdentifier": listed.rawValue]]],
            format: .binary, options: 0)
        try await probe.complete(data)

        let observed = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await update in updates where update.nodes[listed] != nil {
                    return update.nodes[disk]?.id.registryEntry == 43
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return false
            }
            let first = await group.next()
            group.cancelAll()
            return first == true
        }
        #expect(observed)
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

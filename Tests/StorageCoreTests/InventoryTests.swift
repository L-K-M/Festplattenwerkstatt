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
    @Test func newerDiskListsArePublishedDuringAStalledAPFSRead() async throws {
        let slow = DeferredProbe()
        let lists = DeferredProbe()
        let inventory = Inventory(read: { spec in
            switch spec.arguments {
            case ["list", "-plist"]: return try await lists.suspend()
            case ["apfs", "list", "-plist"]: return try await slow.suspend()
            default: throw ReadError.unavailable
            }
        })
        await inventory.refresh()
        try await slow.waitForProbe()
        try await lists.waitForProbe()
        try await lists.complete(Data())
        let event = DiskID("disk45")!
        await inventory.receive(MediaEvent(kind: .appeared, disk: event, registryEntry: 45, whole: true))
        try await lists.waitForProbe()
        let listed = DiskID("disk46")!
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["AllDisksAndPartitions": [["DeviceIdentifier": listed.rawValue]]],
            format: .binary, options: 0)
        try await lists.complete(data)
        var received = false
        for _ in 0..<100 {
            var updates = await inventory.updates().makeAsyncIterator()
            if let snapshot = await updates.next(), snapshot.nodes[listed] != nil {
                #expect(snapshot.nodes[event]?.id.registryEntry == 45)
                #expect(snapshot.refreshing)
                received = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(received)
        try await slow.complete(Data())
        try await slow.waitForProbe()
        try await slow.complete(Data())
    }

    @Test func bulkInventoryPreservesAPFSVolumeFields() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try Data(contentsOf: root.appending(path: "fixtures/two-volume-asif.plist"))
        let fixture = try PlistDecoder.dictionary(source)
        func encode(_ plist: Any) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        }
        let replies = try [
            ["list", "-plist"]: encode(#require(fixture["list"])),
            ["apfs", "list", "-plist"]: encode(#require(fixture["apfs"])),
            ["apfs", "listVolumeGroups", "-plist"]: encode(["Containers": []]),
            ["info", "-plist"]: encode(#require(fixture["attachments"]))
        ]
        let volumeID = DiskID("disk71s1")!
        let inventory = Inventory(read: { spec in
            guard let reply = replies[spec.arguments] else { throw ReadError.unavailable }
            return reply
        })
        let updates = await inventory.updates()
        await inventory.refresh()

        let observed = await withTaskGroup(of: DiskNode?.self) { group in
            group.addTask {
                for await update in updates where update.readAt != nil && !update.refreshing {
                    return update.nodes[volumeID]
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        let volume = try #require(observed)
        #expect(volume.size == 49_999_962_112)
        #expect(volume.content == "APFS")
        #expect(volume.used == 24_576)
        #expect(volume.container == DiskID("disk71"))
    }

    @Test func failedRefreshPublishesBusyStateWithoutClaimingFreshData() async throws {
        let probe = DeferredProbe()
        let inventory = Inventory(read: { spec in
            guard spec.arguments == ["list", "-plist"] else { throw ReadError.unavailable }
            return try await probe.suspend()
        })
        var before = await inventory.updates().makeAsyncIterator()
        #expect(await before.next()?.refreshing == false)
        await inventory.refresh()
        var during = await inventory.updates().makeAsyncIterator()
        #expect(await during.next()?.refreshing == true)
        let updates = await inventory.updates()
        try await probe.waitForProbe()
        try await probe.complete(Data())

        let final = await withTaskGroup(of: InventorySnapshot?.self) { group in
            group.addTask {
                for await update in updates where !update.refreshing && update.incomplete { return update }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        #expect(try #require(final).readAt == nil)
    }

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

    /// A retired identifier that reappears only in a bulk read must be dropped
    /// while the scan finishes. applyBulk deletes tombstoned keys from the
    /// merged dictionary during enumeration; the removal must never disturb
    /// the iteration itself.
    @Test func bulkScanDropsTombstonedListedDisksWithoutDisturbingEnumeration() async throws {
        let probe = DeferredProbe()
        let inventory = Inventory(read: { spec in
            guard spec.arguments == ["list", "-plist"] else { throw ReadError.unavailable }
            return try await probe.suspend()
        })
        let retired = DiskID("disk41")!
        let survivor = DiskID("disk42")!
        // Fill several buckets so deletion order varies across runs.
        for index in 43..<57 {
            await inventory.receive(MediaEvent(kind: .appeared, disk: DiskID("disk\(index)")!,
                                               registryEntry: UInt64(index), whole: true))
        }
        await inventory.receive(MediaEvent(kind: .appeared, disk: retired, registryEntry: 41, whole: true))
        await inventory.receive(MediaEvent(kind: .appeared, disk: survivor, registryEntry: 42, whole: true))
        try await probe.waitForProbe()
        await inventory.receive(MediaEvent(kind: .disappeared, disk: retired, registryEntry: 41))
        let rows: [[String: String]] = ([retired, DiskID("disk58")!] + (43..<57).map { DiskID("disk\($0)")! } + [survivor])
            .map { ["DeviceIdentifier": $0.rawValue] }
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["AllDisksAndPartitions": rows], format: .binary, options: 0)
        // Finish the superseded probe and then its replacement.
        try await probe.complete(data)
        try await probe.waitForProbe()
        try await probe.complete(data)

        let snapshot = try #require(await settledSnapshot(survivor, in: inventory))
        #expect(snapshot.nodes[DiskID("disk58")!] != nil) // Only the bulk list knows this disk.
        #expect(snapshot.nodes[retired] == nil)
        #expect(snapshot.nodes[survivor] != nil)
        #expect((43..<57).allSatisfy { snapshot.nodes[DiskID("disk\($0)")!] != nil })
    }

    private func settledSnapshot(_ survivor: DiskID, in inventory: Inventory) async throws -> InventorySnapshot? {
        for _ in 0..<100 {
            var iterator = await inventory.updates().makeAsyncIterator()
            if let update = await iterator.next(), update.nodes[survivor] != nil, !update.scanning {
                return update
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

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

    /// Free space belongs to the mounted filesystem: events leaving the
    /// mount point untouched must not drop it, while any mount point
    /// change — including unmounting — invalidates the reading.
    @Test func volumeSpaceSurvivesMountlessEventsAndDropsOnMountChanges() async throws {
        let probe = DeferredProbe()
        let inventory = Inventory(read: { try await probe.read($0) })
        let disk = DiskID("disk43")!
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true,
                                           mountPoint: "/Volumes/Ready", mountable: true))
        var updates = await inventory.updates().makeAsyncIterator()
        let attachment = try #require(await updates.next()?.nodes[disk]?.id)
        await inventory.requestDetail(attachment)
        try await probe.waitForProbe()
        let response = try PropertyListSerialization.data(
            fromPropertyList: ["DeviceIdentifier": disk.rawValue, "VolumeName": "Ready",
                               "MountPoint": "/Volumes/Ready", "FilesystemType": "exfat",
                               "VolumeSize": UInt64(8000), "FreeSpace": UInt64(3000),
                               "Size": UInt64(10000)],
            format: .binary, options: 0)
        try await probe.complete(response)
        let observed = try await observedSnapshot(for: attachment, in: inventory)
        #expect(observed.node(attachment)?.detail.value?.volumeSpace?.free == 3000)

        // An event carrying the same mount point leaves the reading in place.
        await inventory.receive(MediaEvent(kind: .changed, disk: disk, registryEntry: 43, whole: true,
                                           mountPoint: "/Volumes/Ready", mountable: true))
        var current = await inventory.updates().makeAsyncIterator()
        #expect(await current.next()?.node(attachment)?.detail.value?.volumeSpace?.free == 3000)

        // Losing the mount point invalidates it immediately.
        await inventory.receive(MediaEvent(kind: .changed, disk: disk, registryEntry: 43, whole: true,
                                           mountable: true))
        var unmounted = await inventory.updates().makeAsyncIterator()
        let node = await unmounted.next()?.node(attachment)
        #expect(node?.detail.value?.volumeSpace == nil)
        #expect(node?.detail.value?.mountPoint == nil)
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
        let stalledUntil = ContinuousClock.now.advanced(by: .seconds(5))
        await inventory.receive(MediaEvent(kind: .appeared, disk: other, registryEntry: 44, whole: true,
                                           name: "Independent"))
        #expect(await updates.next()?.nodes[other]?.name == "Independent")
        await inventory.receive(MediaEvent(kind: .changed, disk: disk, registryEntry: 43, whole: true,
                                           name: "Renamed", mountPoint: "/Volumes/Renamed", mountable: true))
        let renamed = try #require(await updates.next()?.nodes[disk])
        #expect(renamed.id == original)
        #expect(renamed.detail.value?.mountPoint == "/Volumes/Renamed")
        // Discovery and mount updates must arrive before the blocked probe returns.
        #expect(ContinuousClock.now < stalledUntil)
        try await Task.sleep(until: stalledUntil, clock: .continuous)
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

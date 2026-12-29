import Foundation
import Testing
@testable import StorageCore

struct SnapshotAccessTests {
    private func volume(mounted: Bool?, locked: Bool?) -> DiskNode {
        var node = DiskNode(id: AttachmentID(disk: DiskID("disk71s1")!),
                            kind: .volume, name: "Fixture")
        node.container = DiskID("disk71")
        node.locked = locked
        var detail = DiskDetail(disk: node.disk)
        detail.mounted = mounted
        detail.mountPoint = mounted == true ? "/Volumes/Fixture" : nil
        node.detail = .observed(detail, Date())
        return node
    }

    @Test func aMountedUnlockedVolumeCanBeRead() {
        #expect(SnapshotAccess(volume(mounted: true, locked: false)) == .readable)
    }

    @Test func anUnmountedVolumeNeedsMountingNotUnlocking() {
        #expect(SnapshotAccess(volume(mounted: false, locked: false)) == .needsMount)
    }

    @Test func aLockedVolumeNeedsUnlockingAndSaysWhenItIsUnmountedToo() {
        #expect(SnapshotAccess(volume(mounted: false, locked: true)) == .needsMountAndUnlock)
        // Not known whether it is mounted: unlocking is what it takes first.
        #expect(SnapshotAccess(volume(mounted: nil, locked: true)) == .needsUnlock)
    }

    @Test func aStateThatWasNotObservedSaysWhichOne() {
        // The lock state was not read, but the mount state was.
        #expect(SnapshotAccess(volume(mounted: true, locked: nil)) == .lockUnknown)
        #expect(SnapshotAccess(volume(mounted: false, locked: nil)) == .lockUnknown)
        // The mount state was not read; the lock state does not matter yet.
        #expect(SnapshotAccess(volume(mounted: nil, locked: false)) == .mountUnknown)
        #expect(SnapshotAccess(volume(mounted: nil, locked: nil)) == .mountUnknown)
        // Details kept from an earlier reading carry no mount state.
        var stale = volume(mounted: false, locked: false)
        stale.detail = .lastKnown(DiskDetail(disk: stale.disk), Date())
        #expect(SnapshotAccess(stale) == .mountUnknown)
    }

    @Test func everyCombinationHasItsState() {
        // Rows: mounted, unmounted, not known. Columns: locked, unlocked, not known.
        let table: [[SnapshotAccess]] = [
            [.needsUnlock, .readable, .lockUnknown],
            [.needsMountAndUnlock, .needsMount, .lockUnknown],
            [.needsUnlock, .mountUnknown, .mountUnknown],
        ]
        let inputs: [Bool?] = [true, false, nil]
        for (row, mounted) in inputs.enumerated() {
            for (column, locked) in inputs.enumerated() {
                let actual = SnapshotAccess(volume(mounted: mounted, locked: locked))
                #expect(actual == table[row][column],
                        "mounted \(String(describing: mounted)), locked \(String(describing: locked))")
            }
        }
    }

    /// The section offers to read exactly when the inventory would run
    /// the tool, so nobody is sent to unlock a volume the app would refuse.
    @Test func whatTheSectionOffersIsWhatTheInventoryReads() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try PlistDecoder.dictionary(try Data(contentsOf: root.appending(path: "fixtures/two-volume-asif.plist")))
        func plist(_ value: Any) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
        }
        let replies: [[String]: Data] = try [
            ["list", "-plist"]: plist(fixture["list"] ?? [:]),
            ["apfs", "list", "-plist"]: plist(fixture["apfs"] ?? [:]),
            ["apfs", "listVolumeGroups", "-plist"]: plist(["Containers": []]),
            ["apfs", "listSnapshots", "-plist"]: plist(["Snapshots": []]),
        ]
        // The tool would run for any volume; only the inventory's own check refuses.
        let inventory = Inventory(read: { spec in
            guard let reply = replies[Array(spec.arguments.prefix(3))] else { throw ReadError.unavailable }
            return reply
        })
        await inventory.refresh()
        let primary = DiskID("disk71s1")!
        let quota = DiskID("disk71s2")!
        var snapshot = InventorySnapshot()
        for _ in 0..<100 {
            var updates = await inventory.updates().makeAsyncIterator()
            snapshot = await updates.next() ?? InventorySnapshot()
            if snapshot.nodes[primary]?.container != nil, snapshot.nodes[quota]?.container != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let mounted = try #require(snapshot.nodes[primary])
        let unmounted = try #require(snapshot.nodes[quota])
        // Bulk data carries no mount state: unknown, and nothing is read.
        #expect(SnapshotAccess(mounted) == .mountUnknown)
        #expect(SnapshotAccess(unmounted) == .mountUnknown)
        await #expect(throws: ReadError.unavailable) { try await inventory.snapshots(for: mounted.id) }
        await inventory.receive(MediaEvent(kind: .appeared, disk: primary, mountPoint: "/Volumes/Fixture Primary", mountable: true))
        await inventory.receive(MediaEvent(kind: .appeared, disk: quota, mountable: true))
        var updates = await inventory.updates().makeAsyncIterator()
        snapshot = try #require(await updates.next())
        let live = try #require(snapshot.nodes[primary]), idle = try #require(snapshot.nodes[quota])
        #expect(SnapshotAccess(live) == .readable)
        #expect(SnapshotAccess(idle) == .needsMount)
        #expect(try await inventory.snapshots(for: live.id).isEmpty)
        await #expect(throws: ReadError.unavailable) { try await inventory.snapshots(for: idle.id) }
    }
}

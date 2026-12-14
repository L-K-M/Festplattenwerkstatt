import Foundation
import Testing
@testable import StorageCore

struct ContainerVolumesTests {
    @Test func clonedGroupsAndDuplicateNamesStayWithinOneContainer() {
        var snapshot = InventorySnapshot()
        func add(_ name: String, to owner: DiskID? = nil, group: String? = nil) -> AttachmentID {
            let id = AttachmentID(disk: DiskID(name)!)
            var node = DiskNode(id: id, kind: owner == nil ? .container : .volume, name: "Backup")
            node.container = owner
            node.volumeGroup = group
            snapshot.nodes[id.disk] = node
            return id
        }
        let first = add("disk1")
        let clone = add("disk2")
        let system = add("disk1s1", to: first.disk, group: "pair")
        let other = add("disk1s10", to: first.disk)
        let data = add("disk1s2", to: first.disk, group: "pair")
        _ = add("disk2s1", to: clone.disk, group: "pair")
        #expect(snapshot.relatedVolumes(for: first).map(\.id) == [system, data, other])
        #expect(snapshot.relatedVolumes(for: system).map(\.id) == [data])
        #expect(snapshot.relatedVolumes(for: other).isEmpty)
        #expect(snapshot.relatedVolumes(for: AttachmentID(disk: first.disk)).isEmpty)
        snapshot.nodes[first.disk] = nil
        #expect(snapshot.relatedVolumes(for: system).isEmpty)
    }

    @Test func usageRequiresConsistentObservations() {
        let owner = DiskID("disk1")!
        let space = SharedCapacity(container: owner, ceiling: 100, free: 30, readAt: Date())
        var volume = DiskNode(id: AttachmentID(disk: DiskID("disk1s1")!), kind: .volume)
        volume.container = owner
        #expect(space.unattributedBytes(among: [volume]) == nil)
        volume.used = 25
        #expect(space.unattributedBytes(among: [volume]) == 45)
        var other = DiskNode(id: AttachmentID(disk: DiskID("disk1s2")!), kind: .volume)
        other.container = owner
        other.used = .max
        #expect(space.unattributedBytes(among: [volume, other]) == nil)
        other.used = 45
        #expect(space.unattributedBytes(among: [volume, other]) == 0)
    }

    /// The sealed system volume is mounted from a snapshot, disk3s1s1, that
    /// reports no usage. Its blocks are the system volume's, so the
    /// breakdown still adds up without it.
    @Test func aMountedSnapshotDoesNotHideTheBreakdown() {
        let owner = DiskID("disk3")!
        let space = SharedCapacity(container: owner, ceiling: 100, free: 30, readAt: Date())
        var system = DiskNode(id: AttachmentID(disk: DiskID("disk3s1")!), kind: .volume)
        system.container = owner
        system.used = 20
        var sealed = DiskNode(id: AttachmentID(disk: DiskID("disk3s1s1")!), kind: .volume)
        sealed.container = owner
        #expect(sealed.isMountedSnapshot)
        #expect(!system.isMountedSnapshot)
        #expect(space.unattributedBytes(among: [system, sealed]) == 50)
    }
}

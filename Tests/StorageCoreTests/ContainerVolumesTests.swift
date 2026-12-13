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
}

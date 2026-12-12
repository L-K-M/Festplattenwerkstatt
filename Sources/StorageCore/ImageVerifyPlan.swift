import Darwin
import Foundation

public struct ImageVerifyPlan: Sendable, Identifiable {
    public let id = UUID()
    public let disk: DiskID
    public let container: DiskID
    public let volumes: [DiskID]
    public let skipSnapshots: Bool
    var verb: StorageVerb { skipSnapshots ? .verifyWithoutSnapshots : .verifyAPFSContainer }
    let store: DiskID
    let storeRegistryID: UInt64
    let attachment: ManagedImage
    let topology: Set<VolumeBinding>

    struct VolumeBinding: Hashable, Sendable {
        let disk: DiskID
        let uuid: String
    }

    init(attachment: ManagedImage, skipSnapshots: Bool = false) async throws {
        self.skipSnapshots = skipSnapshots
        self.attachment = attachment
        disk = attachment.disk
        let scope = try await Self.readScope(attachment)
        container = scope.container
        store = scope.store
        topology = scope.volumes
        volumes = scope.volumes.map(\.disk).sorted()
        guard let identity = MediaRegistry.registryID(for: scope.store) else { throw ReadError.unavailable }
        storeRegistryID = identity
    }

    func validate() async throws {
        let live = try await Self.readScope(attachment)
        guard live.container == container, live.store == store, live.volumes == topology,
              MediaRegistry.registryID(for: store) == storeRegistryID else {
            throw TransactionFailure(result: .destinationChanged)
        }
    }

    func openStore() throws -> Int32 {
        guard MediaRegistry.registryID(for: attachment.disk) == attachment.registryID,
              MediaRegistry.registryID(for: store) == storeRegistryID else {
            throw TransactionFailure(result: .destinationChanged)
        }
        let path = "/dev/r" + store.rawValue
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw TransactionFailure(result: .denied) }
        var held = stat()
        var named = stat()
        guard fstat(fd, &held) == 0, lstat(path, &named) == 0,
              held.st_mode & S_IFMT == S_IFCHR, named.st_mode & S_IFMT == S_IFCHR,
              held.st_rdev == named.st_rdev, held.st_ino == named.st_ino,
              MediaRegistry.registryID(for: attachment.disk) == attachment.registryID,
              MediaRegistry.registryID(for: store) == storeRegistryID else {
            close(fd)
            throw TransactionFailure(result: .destinationChanged)
        }
        return fd
    }

    func run(_ fd: Int32, lease: JobLease) async -> ToolResult {
        // The Darwin descriptor path duplicates the open raw media handle.
        // The container is unmounted, and -n disallows repair.
        let child: Int32 = fd == 64 ? 65 : 64
        let flags = skipSnapshots ? ["-n", "-W", "-S"] : ["-n", "-W"]
        return await ToolSpec(.fsckAPFS, flags + ["/dev/fd/\(child)"],
                              milliseconds: 120_000).run(inheriting: fd, as: child, lease: lease)
    }

    static func readScope(_ attachment: ManagedImage, mounted: DiskID? = nil) async throws
    -> (container: DiskID, store: DiskID, volumes: Set<VolumeBinding>) {
        guard attachment.matchesRegistry else { throw TransactionFailure(result: .destinationChanged) }
        let records = try await ImageAttachmentPlan.attachments()
        let rows = records.filter { $0.path == attachment.alias }
        guard rows.count == 1, rows.first?.whole == attachment.disk,
              rows.first.map({ Set($0.entities) }) == attachment.entities,
              rows.first.map({ Set($0.mounts.keys) }) == Set([mounted].compactMap { $0 }),
              MediaRegistry.registryID(for: attachment.disk) == attachment.registryID else {
            throw TransactionFailure(result: .destinationChanged)
        }
        let topology = try PlistDecoder.apfs(await ToolSpec(.diskutil, ["apfs", "list", "-plist"]).run().plist())
        let list = try PlistDecoder.list(await ToolSpec(.diskutil, ["list", "-plist"]).run().plist())
        let partitions = Set(list.values.filter { $0.parent == attachment.disk && $0.kind == .partition }.map(\.disk))
        let containers = topology.nodes.values.filter { $0.kind == .container && !$0.stores.allSatisfy { !partitions.contains($0) } }
        guard containers.count == 1, let container = containers.first, container.stores.count == 1,
              let store = container.stores.first, partitions.contains(store),
              attachment.entities.contains(container.disk), attachment.entities.contains(store) else {
            throw TransactionFailure(result: .outputMismatch)
        }
        var volumes: Set<VolumeBinding> = []
        var uuids: Set<String> = []
        for item in topology.nodes.values where item.kind == .volume && item.container == container.disk {
            guard attachment.entities.contains(item.disk), item.locked == false,
                  let uuid = item.mediaUUID, uuids.insert(uuid).inserted else {
                throw TransactionFailure(result: .outputMismatch)
            }
            volumes.insert(VolumeBinding(disk: item.disk, uuid: uuid))
        }
        guard !volumes.isEmpty else { throw TransactionFailure(result: .outputMismatch) }
        if let mounted {
            guard volumes.count == 1, volumes.first?.disk == mounted,
                  topology.nodes[mounted]?.roles == [], topology.nodes[mounted]?.volumeGroup == nil,
                  attachment.entities == [attachment.disk, container.disk, store, mounted],
                  partitions == [store] else { throw TransactionFailure(result: .destinationChanged) }
        }
        for disk in attachment.entities.sorted() {
            let info = try PlistDecoder.detail(await ToolSpec(.diskutil, ["info", "-plist", disk.rawValue]).run().plist())
            if disk == mounted {
                guard info.mounted == true, info.mountPoint == rows.first?.mounts[disk],
                      info.volumeUUID == volumes.first?.uuid else { throw TransactionFailure(result: .destinationChanged) }
            } else if info.mounted == true || info.mountPoint != nil {
                throw TransactionFailure(result: .attachmentInUse)
            }
            guard info.disk == disk, info.writable == false,
                  info.transport == "Disk Image", info.internalMedia == false, info.systemImage == false,
                  disk != attachment.disk || info.size == attachment.logicalBytes else {
                throw TransactionFailure(result: .attachmentInUse)
            }
        }
        guard MediaRegistry.registryID(for: attachment.disk) == attachment.registryID,
              try await ImageAttachmentPlan.attachments().filter({ $0.path == attachment.alias }) == rows else {
            throw TransactionFailure(result: .destinationChanged)
        }
        return (container.disk, store, volumes)
    }
}

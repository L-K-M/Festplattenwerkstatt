import CoreFoundation
import Foundation

public enum ReadError: Error, Equatable {
    case oversized, malformed, missingField(String), mismatchedIdentity, unavailable
}

public enum PlistDecoder {
    public static let maximumBytes = 8 * 1024 * 1024
    typealias Dict = [String: Any]

    static func root(_ data: Data) throws -> Any {
        guard data.count <= maximumBytes else { throw ReadError.oversized }
        guard let parsed = try? PropertyListSerialization.propertyList(from: data, format: nil) else {
            throw ReadError.malformed
        }
        return parsed
    }

    static func dictionary(_ data: Data) throws -> Dict {
        guard let dictionary = try root(data) as? Dict else { throw ReadError.malformed }
        return dictionary
    }

    private static func children(_ key: String, in dict: Dict) throws -> [Dict] {
        guard let rows = dict[key] as? [Dict], rows.count <= 50_000 else {
            throw ReadError.missingField(key)
        }
        return rows
    }

    private static func disk(_ field: String, _ dict: Dict) throws -> DiskID {
        guard let value = (dict[field] as? String).flatMap(DiskID.init) else {
            throw ReadError.missingField(field)
        }
        return value
    }

    static func bytes(_ field: String, _ dict: Dict) -> UInt64? {
        guard let value = dict[field] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return UInt64(value.stringValue)
    }

    static func flag(_ field: String, _ dict: Dict) -> Bool? {
        guard let value = dict[field] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    public static func list(_ data: Data) throws -> [DiskID: DiskNode] {
        var nodes: [DiskID: DiskNode] = [:]
        for row in try children("AllDisksAndPartitions", in: dictionary(data)) {
            let id = try disk("DeviceIdentifier", row)
            let synthesized = row["APFSPhysicalStores"] != nil
            var node = DiskNode(id: AttachmentID(disk: id), kind: synthesized ? .container : .device,
                                name: row["VolumeName"] as? String)
            node.content = row["Content"] as? String
            node.size = bytes("Size", row)
            node.mediaUUID = row["DiskUUID"] as? String
            guard nodes.updateValue(node, forKey: id) == nil else { throw ReadError.malformed }
            for (key, kind) in [("Partitions", DiskKind.partition), ("APFSVolumes", .volume)] where row[key] != nil {
                for child in try children(key, in: row) {
                    let childID = try disk("DeviceIdentifier", child)
                    var entry = DiskNode(id: AttachmentID(disk: childID), kind: kind, name: child["VolumeName"] as? String)
                    entry.parent = id
                    entry.content = child["Content"] as? String
                    entry.size = bytes("Size", child)
                    entry.mediaUUID = child["DiskUUID"] as? String
                    if synthesized { entry.container = id }
                    guard nodes.updateValue(entry, forKey: childID) == nil else { throw ReadError.malformed }
                }
            }
        }
        return nodes
    }

    public struct APFS: Sendable {
        public let nodes: [DiskID: DiskNode]
        public let capacities: [DiskID: SharedCapacity]

        func overlay(on listed: [DiskID: DiskNode]) -> [DiskID: DiskNode] {
            listed.merging(nodes) { $0.merging($1) }
        }
    }

    // A hot-plug can briefly expose a container without PhysicalStores,
    // including a different container from the one being checked. Discard
    // the entire incomplete read. Never retry a write, identity mismatch,
    // or a complete report of a changed layout.
    static func liveImageTopology(
        read: () async throws -> Data = {
            try await ToolSpec(.diskutil, ["apfs", "list", "-plist"]).run().plist()
        }
    ) async throws -> APFS {
        for attempt in 0..<3 {
            do { return try apfs(await read()) }
            catch ReadError.missingField("PhysicalStores") where attempt < 2 {
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        throw ReadError.missingField("PhysicalStores")
    }

    public static func apfs(_ data: Data, readAt: Date = Date()) throws -> APFS {
        var nodes: [DiskID: DiskNode] = [:]
        var capacities: [DiskID: SharedCapacity] = [:]
        for row in try children("Containers", in: dictionary(data)) {
            let id = try disk("ContainerReference", row)
            var node = DiskNode(id: AttachmentID(disk: id), kind: .container)
            node.mediaUUID = row["APFSContainerUUID"] as? String
            node.size = bytes("CapacityCeiling", row)
            node.stores = try children("PhysicalStores", in: row).map { try disk("DeviceIdentifier", $0) }
            node.parent = (row["DesignatedPhysicalStore"] as? String).flatMap(DiskID.init) ?? node.stores.first
            let reported = bytes("CapacityFree", row)
            let free = reported.flatMap { value in node.size.map { value <= $0 } == false ? nil : value }
            capacities[id] = SharedCapacity(container: id, ceiling: node.size, free: free, readAt: readAt)
            guard nodes.updateValue(node, forKey: id) == nil else { throw ReadError.malformed }
            for volume in try children("Volumes", in: row) {
                let volumeID = try disk("DeviceIdentifier", volume)
                var entry = DiskNode(id: AttachmentID(disk: volumeID), kind: .volume, name: volume["Name"] as? String)
                entry.content = "APFS"
                entry.mediaUUID = volume["APFSVolumeUUID"] as? String
                entry.parent = id
                entry.container = id
                entry.used = bytes("CapacityInUse", volume)
                entry.quota = bytes("CapacityQuota", volume)
                entry.reserve = bytes("CapacityReserve", volume)
                entry.roles = volume["Roles"] as? [String] ?? []
                entry.locked = flag("Locked", volume)
                entry.ordinaryUnencryptedAPFS = (volume["Roles"] as? [String]) == [] &&
                    flag("Encryption", volume) == false && flag("FileVault", volume) == false &&
                    flag("CryptoMigrationOn", volume) == false && entry.locked == false
                guard nodes.updateValue(entry, forKey: volumeID) == nil else { throw ReadError.malformed }
            }
        }
        return APFS(nodes: nodes, capacities: capacities)
    }

    public static func volumeGroups(_ data: Data) throws -> [DiskID: String] {
        var result: [DiskID: String] = [:]
        for container in try children("Containers", in: dictionary(data)) {
            for group in try children("VolumeGroups", in: container) {
                guard let uuid = group["APFSVolumeGroupUUID"] as? String else {
                    throw ReadError.missingField("APFSVolumeGroupUUID")
                }
                for volume in try children("Volumes", in: group) {
                    let id = try disk("DeviceIdentifier", volume)
                    guard result.updateValue(uuid, forKey: id) == nil else { throw ReadError.malformed }
                }
            }
        }
        return result
    }

    public static func snapshots(_ data: Data) throws -> [VolumeSnapshot] {
        var seen: Set<String> = []
        return try children("Snapshots", in: dictionary(data)).map { row in
            guard let id = row["SnapshotUUID"] as? String, let name = row["SnapshotName"] as? String,
                  seen.insert(id).inserted else { throw ReadError.malformed }
            return VolumeSnapshot(id: id, name: name, transaction: bytes("SnapshotXID", row),
                                  purgeable: flag("Purgeable", row))
        }
    }

    public static func detail(_ data: Data) throws -> DiskDetail {
        let row = try dictionary(data)
        let mount = (row["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let filesystem = row["FilesystemType"] as? String
        var space: VolumeSpace?
        if let filesystem, ["msdos", "exfat", "hfs"].contains(filesystem),
           mount != nil, flag("Mounted", row) != false,
           let total = bytes("VolumeSize", row), total > 0,
           let free = bytes("FreeSpace", row), free <= total,
           let physical = bytes("Size", row), total <= physical {
            space = VolumeSpace(total: total, free: free)
        }
        return DiskDetail(
            disk: try disk("DeviceIdentifier", row),
            name: [row["VolumeName"], row["MediaName"], row["IORegistryEntryName"]]
                .compactMap { $0 as? String }.first { !$0.isEmpty },
            transport: row["BusProtocol"] as? String, mountPoint: mount,
            mounted: flag("Mounted", row) ?? (row["MountPoint"] is String ? mount != nil : nil),
            internalMedia: flag("Internal", row), systemImage: flag("SystemImage", row),
            mediaUUID: row["DiskUUID"] as? String, volumeUUID: row["VolumeUUID"] as? String,
            health: row["SMARTStatus"] as? String, offset: bytes("PartitionMapPartitionOffset", row),
            size: bytes("TotalSize", row) ?? bytes("Size", row),
            filesystem: row["FilesystemName"] as? String, volumeSpace: space,
            removable: flag("Removable", row), location: row["DeviceTreePath"] as? String,
            serial: row["DeviceSerialNumber"] as? String, ejectable: flag("Ejectable", row),
            writable: flag("Writable", row), imagePath: nil
        )
    }

    public static func image(_ data: Data) throws -> ImageMetadata {
        let row = try dictionary(data)
        let sizes = row["Size Info"] as? Dict ?? row["Size Information"] as? Dict ?? [:]
        let encryption = row["Encryption Info"] as? Dict ?? [:]
        let encrypted = flag("Is Encrypted", encryption) ?? bytes("Is Encrypted", encryption).flatMap {
            $0 == 0 ? false : ($0 == 1 ? true : nil)
        }
        return ImageMetadata(
            format: (row["Image Format"] ?? row["Format"]) as? String,
            logicalBytes: bytes("Total Bytes", sizes),
            encrypted: encrypted ?? flag("Encrypted", row),
            partitions: (try? children("Partitions", in: row))?.map { partition in
                ImagePartition(content: partition["content-hint"] as? String,
                               name: (partition["volume-name"] as? String).flatMap { $0 == "N/A" ? nil : $0 },
                               logicalBytes: bytes("total-space", partition), usedBytes: bytes("used-space", partition))
            } ?? [],
            encryptionKeyBits: bytes("Key Size", encryption),
            encryptionMethod: encryption["Encryption Method"] as? String
        )
    }

    static func createdImagePath(_ data: Data) throws -> String {
        guard let path = try dictionary(data)["image-path"] as? String, path.hasPrefix("/") else {
            throw ReadError.missingField("image-path")
        }
        return path
    }

    public static func attachments(_ data: Data) throws -> [ImageAttachment] {
        try children("images", in: dictionary(data)).compactMap { row in
            guard let path = row["image-path"] as? String, path.hasPrefix("/") else { return nil }
            let entities = try devices(row)
            var attachment = ImageAttachment(path: path, entities: entities)
            if flag("writeable", row) == true, flag("image-encrypted", row) == false,
               row["shadow-path"] == nil, row["shadow-paths"] == nil, row["image-type"] as? String == "read/write disk image",
               let uid = bytes("owner-uid", row) {
                attachment.writableOwner = UInt32(exactly: uid)
            }
            for (disk, entity) in zip(entities, try children("system-entities", in: row)) {
                if let raw = entity["mount-point"] {
                    guard let point = raw as? String, point.hasPrefix("/"), !point.utf8.contains(0) else {
                        throw ReadError.malformed
                    }
                    attachment.mounts[disk] = point
                }
            }
            return attachment
        }
    }

    static func attachedDevices(_ data: Data) throws -> [DiskID] {
        try devices(dictionary(data))
    }

    private static func devices(_ dict: Dict) throws -> [DiskID] {
        var seen: Set<DiskID> = []
        return try children("system-entities", in: dict).map { entity in
            guard let entry = entity["dev-entry"] as? String,
                  let disk = DiskID(entry.hasPrefix("/dev/") ? String(entry.dropFirst(5)) : entry),
                  seen.insert(disk).inserted else { throw ReadError.malformed }
            return disk
        }
    }

    public struct Fixture: Sendable {
        public let list: [DiskID: DiskNode]
        public let apfs: APFS
        public let info: [DiskDetail]
        public let image: ImageMetadata
        public let attachments: [ImageAttachment]

        public func snapshot() -> InventorySnapshot {
            var result = InventorySnapshot()
            result.nodes = apfs.overlay(on: list)
            result.capacities = apfs.capacities
            result.images = attachments
            result.scanning = false
            result.revision = 1
            for detail in info {
                result.nodes[detail.disk]?.detail = .observed(detail, Date())
            }
            return result
        }
    }

    #if DEBUG
    /// The USB recording contains two diskutil info replies, without a bulk list or image.
    public static func fixtureSnapshot(_ data: Data) throws -> InventorySnapshot {
        let rows = try dictionary(data)
        guard let device = rows["device"] as? Dict else { return try fixture(data).snapshot() }
        guard let partition = rows["partition"] as? Dict else { throw ReadError.malformed }
        let whole = try disk("DeviceIdentifier", device)
        guard try disk("ParentWholeDisk", partition) == whole else { throw ReadError.mismatchedIdentity }
        var result = InventorySnapshot()
        for (row, kind) in [(device, DiskKind.device), (partition, .partition)] {
            let info = try detail(PropertyListSerialization.data(fromPropertyList: row, format: .binary, options: 0))
            var node = DiskNode(id: AttachmentID(disk: info.disk), kind: kind, name: info.name)
            if kind == .partition { node.parent = whole }
            node.content = row["Content"] as? String
            node.size = info.size
            node.detail = .observed(info, Date())
            guard result.nodes.updateValue(node, forKey: info.disk) == nil else { throw ReadError.malformed }
        }
        result.scanning = false
        result.revision = 1
        return result
    }
    #endif

    public static func fixture(_ data: Data) throws -> Fixture {
        let fixture = try dictionary(data)
        func encode(_ value: Any?) throws -> Data {
            guard let value else { throw ReadError.malformed }
            return try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
        }
        return Fixture(list: try list(encode(fixture["list"])),
                       apfs: try apfs(encode(fixture["apfs"])),
                       info: try children("info", in: fixture).map { try detail(encode($0)) },
                       image: try image(encode(fixture["image"])),
                       attachments: try attachments(encode(fixture["attachments"])))
    }
}

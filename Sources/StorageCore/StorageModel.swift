import Foundation

public struct DiskID: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init?(_ value: String) {
        guard value.utf8.count <= 48,
              value.wholeMatch(of: /disk[0-9]+(?:s[0-9]+)*/) != nil else { return nil }
        rawValue = value
    }

    private enum CodingKeys: String, CodingKey { case rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let value = try container.decode(String.self, forKey: .rawValue)
        guard let id = DiskID(value) else {
            throw DecodingError.dataCorruptedError(forKey: .rawValue, in: container, debugDescription: "Invalid BSD identifier")
        }
        self = id
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.compare(rhs.rawValue, options: .numeric) == .orderedAscending
    }

    public var description: String { rawValue }
}

public enum DiskKind: String, Sendable, Codable {
    case device, partition, container, volume, snapshot
}

public enum Fact<Value: Sendable>: Sendable {
    case pending
    case unavailable
    case observed(Value, Date)
    case lastKnown(Value, Date)

    public var value: Value? {
        switch self {
        case let .observed(value, _), let .lastKnown(value, _): value
        case .pending, .unavailable: nil
        }
    }
}

public struct AttachmentID: Hashable, Sendable, Codable {
    public let disk: DiskID
    public let generation: UUID
    public let registryEntry: UInt64?

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.disk == rhs.disk && lhs.generation == rhs.generation
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(disk)
        hasher.combine(generation)
    }

    public init(disk: DiskID, generation: UUID = UUID(), registryEntry: UInt64? = nil) {
        self.disk = disk
        self.generation = generation
        self.registryEntry = registryEntry
    }
}

public struct DiskNode: Identifiable, Sendable {
    public internal(set) var id: AttachmentID
    public var kind: DiskKind
    public var name: String
    public var content: String?
    public var size: UInt64?
    public var mediaUUID: String?
    public var parent: DiskID?
    public var container: DiskID?
    public var stores: [DiskID] = []
    public var roles: [String] = []
    public var volumeGroup: String?
    public var used: UInt64?
    public var quota: UInt64?
    public var reserve: UInt64?
    public var locked: Bool?
    var ordinaryUnencryptedAPFS = false
    /// A whole device's model and serial number, read from the I/O
    /// Registry when it appears.
    public var identity: DeviceIdentity.Reading = .unread
    public var detail: Fact<DiskDetail> = .pending
    public internal(set) var mountRevision: UInt64 = 0

    public var disk: DiskID { id.disk }

    init(id: AttachmentID, kind: DiskKind, name: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name.flatMap { $0.isEmpty ? nil : $0 } ?? id.disk.rawValue
    }

    /// Overlay `newer` onto this node, keeping a field when the newer node has
    /// no observation for it. `diskutil apfs list` omits volume capacity and
    /// content that `diskutil list` supplies, so a wholesale replacement would
    /// silently discard them.
    func merging(_ newer: DiskNode) -> DiskNode {
        var result = newer
        if result.size == nil { result.size = size }
        // The APFS decoder supplies a fallback label for volumes; prefer
        // the content type observed by diskutil list when it has one.
        result.content = content ?? result.content
        if result.mediaUUID == nil { result.mediaUUID = mediaUUID }
        if result.used == nil { result.used = used }
        if result.quota == nil { result.quota = quota }
        if result.reserve == nil { result.reserve = reserve }
        if result.locked == nil { result.locked = locked }
        if result.roles.isEmpty { result.roles = roles }
        if result.stores.isEmpty { result.stores = stores }
        if result.parent == nil { result.parent = parent }
        if result.container == nil { result.container = container }
        if result.volumeGroup == nil { result.volumeGroup = volumeGroup }
        if result.detail.value == nil { result.detail = detail }
        if result.identity == .unread { result.identity = identity }
        if result.name == result.disk.rawValue, name != result.disk.rawValue { result.name = name }
        return result
    }
}

public struct DiskDetail: Sendable {
    public let disk: DiskID
    public var name: String?
    public var transport: String?
    public var mountPoint: String?
    public var mounted: Bool?
    public var internalMedia: Bool?
    public var systemImage: Bool?
    public var mediaUUID: String?
    public var volumeUUID: String?
    public var health: String?
    public var offset: UInt64?
    public var size: UInt64?
    public var filesystem: String?
    public var volumeSpace: VolumeSpace?
    public var removable: Bool?
    public var usbProduct: String?
    public var location: String?
    public var serial: String?
    public var bridgeSerialSuffix: String?
    public var usbPort: UInt32?
    public var ejectable: Bool?
    public var writable: Bool?
    public var imagePath: String?
}

/// Space reported by a mounted standalone filesystem. APFS sharing is
/// represented exclusively by SharedCapacity on the container.
public struct VolumeSpace: Sendable {
    public let total: UInt64
    public let free: UInt64
    public var used: UInt64 { total - free }
}

public struct VolumeSnapshot: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let transaction: UInt64?
    public let purgeable: Bool?
}

public struct SharedCapacity: Sendable {
    public let container: DiskID
    public let ceiling: UInt64?
    public let free: UInt64?
    public let readAt: Date
    public var isCurrent = true
}

public struct ImagePartition: Sendable {
    public let content: String?
    public let name: String?
    public let logicalBytes: UInt64?
    public let usedBytes: UInt64?
}

public struct ImageMetadata: Sendable {
    public let format: String?
    public let logicalBytes: UInt64?
    public let encrypted: Bool?
    public let partitions: [ImagePartition]
    public internal(set) var basicFilesystem: ImageFilesystem?
    public internal(set) var encryptionKeyBits: UInt64?
    public internal(set) var encryptionMethod: String?

    var usesAES256: Bool {
        encrypted == true && encryptionKeyBits == 256 && encryptionMethod == "AES-CBC"
    }
}

public struct ImageAttachment: Sendable, Equatable {
    public let path: String
    public let entities: [DiskID]
    var mounts: [DiskID: String] = [:]
    var writableOwner: UInt32?

    public func isRenameCandidate(_ volume: DiskID) -> Bool {
        writableOwner == getuid() && getuid() != 0 && getuid() == geteuid()
            && entities.count == 4 && mounts.count == 1 && mounts[volume] != nil
            && path.lowercased().hasSuffix(".asif") && !path.utf8.contains(0)
    }

    public var whole: DiskID? {
        let candidates = entities.filter { $0.rawValue.dropFirst(4).allSatisfy(\.isNumber) }
        // hdiutil may include the synthesized container as an entity. The first entity
        // must describe the image device, and callers corroborate its physical store.
        guard let first = entities.first, candidates.contains(first) else { return nil }
        return first
    }
}

public struct InventorySnapshot: Sendable {
    public var revision: UInt64 = 0
    public var nodes: [DiskID: DiskNode] = [:]
    public var capacities: [DiskID: SharedCapacity] = [:]
    public var images: [ImageAttachment] = []
    public var scanning = true
    public internal(set) var refreshing = false
    public internal(set) var readAt: Date?
    public var incomplete = false

    public init() {}

    public var roots: [DiskNode] {
        nodes.values.filter { node in
            node.parent.flatMap { nodes[$0] } == nil
        }.sorted { $0.disk < $1.disk }
    }

    public func node(_ identity: AttachmentID) -> DiskNode? {
        guard let node = nodes[identity.disk], node.id.generation == identity.generation else { return nil }
        return node
    }

    public func sharedCapacity(for node: DiskNode) -> SharedCapacity? {
        (node.kind == .container ? node.disk : node.container).flatMap { capacities[$0] }
    }

    public func ancestors(of node: DiskNode) -> [DiskNode] {
        var path = [node]
        var seen: Set<DiskID> = [node.disk]
        while let parent = path.last?.parent, let next = nodes[parent], seen.insert(parent).inserted {
            path.append(next)
        }
        return path.reversed()
    }
}

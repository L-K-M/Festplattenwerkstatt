import StorageCore
import SwiftUI

/// What the cutaway draws for one selection: the whole device cut at its
/// true partition offsets and, when the selection lives inside a partition,
/// an enlarged detail of that partition's contents.
struct CutawayModel: Equatable {
    enum Material: Equatable {
        case partition(Color, support: Bool)
        case volume(Color)
        /// Space before, between or after partitions large enough to matter.
        case unallocated
        /// Alignment gaps and partition-map headers. Drawn, never labelled.
        case filler
        /// Container metadata and space not attributed to a listed volume.
        case unattributed
        /// Free space shared by every volume in the container, or a
        /// standalone file system's free space.
        case free
    }

    struct Item: Identifiable, Equatable {
        let id: String
        let bytes: UInt64
        /// Byte offset on the device, for device rows.
        let offset: UInt64?
        let material: Material
        let title: String
        let kind: String?
        /// The object a click selects.
        let target: AttachmentID?
        /// An APFS volume's quota and reserve, when it has either.
        var limits: Limits?
        var magnifiable: Bool {
            switch material {
            case .filler: false
            default: true
            }
        }
        /// Whether arrow keys stop here.
        var selectable: Bool { target != nil && !isSpace }
        var isSpace: Bool {
            switch material {
            case .free, .unallocated, .unattributed, .filler: true
            default: false
            }
        }
    }

    /// APFS space limits. A volume's reported use already includes any
    /// reserve it has not filled, so a reserve always lies inside its block.
    struct Limits: Equatable {
        var quota: UInt64?
        var reserve: UInt64?

        init?(_ volume: DiskNode) {
            quota = volume.quota.flatMap { $0 > 0 ? $0 : nil }
            reserve = volume.reserve.flatMap { $0 > 0 ? $0 : nil }
            if quota == nil, reserve == nil { return nil }
        }
    }

    struct Row: Equatable {
        enum Kind: Equatable { case device, container, filesystem }
        let id: String
        let kind: Kind
        let title: String
        let items: [Item]
        let selected: String?
        /// The selection lies inside the selected block, which is then
        /// drawn open rather than marked as the selection itself.
        var selectionInside = false
        /// The row's own object, selected as a whole (a container).
        let selectedWhole: Bool
        let target: AttachmentID?
        let summary: String
        var totalBytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }
        var extents: [MapLens.Extent] { items.map { MapLens.Extent(bytes: $0.bytes, magnifiable: $0.magnifiable) } }
    }

    let device: Row
    let detail: Row?
    /// The device item the detail enlarges.
    let detailParent: String?
}

extension CutawayModel {
    /// Nil when the device's partitions cannot be drawn to scale, for
    /// example while offsets are still being read. The partition table then
    /// carries the information on its own.
    init?(node: DiskNode, snapshot: InventorySnapshot) {
        let path = snapshot.ancestors(of: node)
        guard let root = path.first, root.kind == .device else { return nil }
        let partitions = snapshot.nodes.values.filter { $0.parent == root.disk && $0.kind == .partition }
        let layout = PartitionLayout(partitions: partitions, deviceBytes: root.size)
        guard let total = layout.drawableBytes, !layout.rows.isEmpty else { return nil }

        let selectedPartition = path.first { $0.kind == .partition }
        // Gaps too small to see at any useful scale are alignment, not space
        // anyone can use.
        let fillerLimit = min(UInt64(128_000_000), total / 1_000)
        var items: [Item] = []
        var cursor: UInt64 = 0
        func gap(upTo end: UInt64) {
            guard end > cursor else { return }
            let bytes = end - cursor
            let filler = bytes < fillerLimit
            items.append(Item(id: "gap-\(cursor)", bytes: bytes, offset: cursor,
                              material: filler ? .filler : .unallocated,
                              title: String(localized: "Unallocated"), kind: nil, target: nil))
        }
        for partition in layout.rows {
            guard let offset = partition.partitionOffset, let size = partition.size else { continue }
            gap(upTo: offset)
            let content = partition.detail.value?.filesystem ?? partition.content
            items.append(Item(id: partition.disk.rawValue, bytes: size, offset: offset,
                              material: .partition(CutawayPalette.partition(partition.content), support: CutawayPalette.isSupport(partition.content)),
                              title: snapshot.displayName(for: partition),
                              kind: StorageNames.describe(content).flatMap { $0 == snapshot.displayName(for: partition) ? nil : $0 },
                              target: partition.id))
            cursor = offset + size
        }
        gap(upTo: total)

        let partitionCount = layout.rows.count
        let scheme = Self.scheme(root.content)
        device = Row(id: root.disk.rawValue, kind: .device, title: snapshot.displayName(for: root), items: items,
                     selected: selectedPartition?.disk.rawValue, selectionInside: selectedPartition.map { $0.disk != node.disk } ?? false,
                     selectedWhole: false, target: root.id,
                     summary: [DisplayBytes.short(total), scheme,
                               String(localized: "\(partitionCount) partitions")].compactMap { $0 }.joined(separator: " · "))

        guard let partition = selectedPartition else {
            detail = nil
            detailParent = nil
            return
        }
        detailParent = partition.disk.rawValue
        detail = Self.containerRow(for: partition, path: path, selection: node, snapshot: snapshot)
            ?? Self.filesystemRow(for: partition, snapshot: snapshot)
    }

    private static func containerRow(for partition: DiskNode, path: [DiskNode], selection: DiskNode,
                                     snapshot: InventorySnapshot) -> Row? {
        let container = path.first { $0.kind == .container }
            ?? snapshot.nodes.values.first { $0.kind == .container && ($0.parent == partition.disk || $0.stores.contains(partition.disk)) }
        guard let container, let capacity = snapshot.capacities[container.disk],
              let ceiling = capacity.ceiling, let free = capacity.free, ceiling > 0 else { return nil }
        // Colours follow the container section's legend, which lists every
        // related volume, so keep its indices.
        let listed = snapshot.relatedVolumes(for: container.id)
        // A mounted snapshot such as the sealed system volume's disk3s1s1
        // shares its volume's blocks and reports no usage of its own.
        let volumes = listed.enumerated().filter { !$0.element.isMountedSnapshot }
        // Draw the breakdown only when the observations add up, as the
        // container section below does.
        guard let other = capacity.unattributedBytes(among: volumes.map(\.element)) else { return nil }
        var items: [Item] = []
        for (index, volume) in volumes {
            guard let used = volume.used, used > 0 else { continue }
            items.append(Item(id: volume.disk.rawValue, bytes: used, offset: nil,
                              material: .volume(CutawayPalette.volume(at: index)),
                              title: snapshot.displayName(for: volume),
                              kind: Self.roles(volume, title: snapshot.displayName(for: volume)),
                              target: volume.id, limits: Limits(volume)))
        }
        if other > 0 {
            items.append(Item(id: "other", bytes: other, offset: nil, material: .unattributed,
                              title: String(localized: "Other"), kind: nil, target: container.id))
        }
        if free > 0 {
            items.append(Item(id: "free", bytes: free, offset: nil, material: .free,
                              title: String(localized: "Free"), kind: nil, target: container.id))
        }
        guard !items.isEmpty else { return nil }
        let selected = selection.kind == .volume && selection.container == container.disk ? selection.disk.rawValue : nil
        let summary = volumes.count == 1 ? String(localized: "\(DisplayBytes.short(free)) free")
            : String(localized: "\(DisplayBytes.short(free)) free, shared by \(volumes.count) volumes")
        return Row(id: container.disk.rawValue, kind: .container, title: snapshot.displayName(for: container),
                   items: items, selected: selected, selectedWhole: selection.disk == container.disk,
                   target: container.id, summary: summary)
    }

    /// APFS roles, unless they only repeat the volume's name ("Data").
    private static func roles(_ volume: DiskNode, title: String) -> String? {
        let roles = volume.roles.joined(separator: ", ")
        return roles.isEmpty || roles.caseInsensitiveCompare(title) == .orderedSame ? nil : roles
    }

    private static func filesystemRow(for partition: DiskNode, snapshot: InventorySnapshot) -> Row? {
        guard case let .observed(detail, _) = partition.detail, let space = detail.volumeSpace,
              space.total > 0, space.free <= space.total else { return nil }
        let color = CutawayPalette.partition(partition.content)
        var items: [Item] = []
        if space.used > 0 {
            items.append(Item(id: "used", bytes: space.used, offset: nil, material: .volume(color),
                              title: String(localized: "Used"), kind: StorageNames.describe(detail.filesystem),
                              target: partition.id))
        }
        if space.free > 0 {
            items.append(Item(id: "free", bytes: space.free, offset: nil, material: .free,
                              title: String(localized: "Free"), kind: nil, target: partition.id))
        }
        guard !items.isEmpty else { return nil }
        return Row(id: "fs-" + partition.disk.rawValue, kind: .filesystem, title: snapshot.displayName(for: partition),
                   items: items, selected: nil, selectedWhole: false, target: partition.id,
                   summary: String(localized: "\(DisplayBytes.short(space.used)) of \(DisplayBytes.short(space.total)) used"))
    }

    private static func scheme(_ content: String?) -> String? {
        switch content {
        case "GUID_partition_scheme": String(localized: "GUID Partition Table")
        case "FDisk_partition_scheme": String(localized: "Master Boot Record")
        case "Apple_partition_scheme": String(localized: "Apple Partition Map")
        default: nil
        }
    }
}

/// Colours by content type, shared with the partition table so a dot in the
/// table matches its block in the drawing.
enum CutawayPalette {
    /// System colours that stay distinct in both appearances. Red and gray
    /// are left out: red reads as a warning and gray marks unattributed space.
    static let volumes: [Color] = [.blue, .purple, .orange, .teal, .pink, .indigo, .green, .yellow, .brown, .mint, .cyan]

    static func volume(at index: Int) -> Color { volumes[index % volumes.count] }

    static func partition(_ content: String?) -> Color {
        switch content {
        case let value? where value.contains("APFS"): .blue
        case let value? where value.contains("EFI"): .gray
        case let value? where value.contains("Microsoft") || value.hasPrefix("Windows_FAT") || value.hasPrefix("DOS_FAT"): .orange
        case let value? where value.contains("HFS"): .green
        case let value? where value.contains("CoreStorage"): .purple
        default: Color(nsColor: .systemGray)
        }
    }

    /// Partitions the system keeps for itself, drawn in a lighter tone.
    static func isSupport(_ content: String?) -> Bool {
        guard let content else { return false }
        return content.contains("ISC") || content.contains("Recovery") || content.contains("EFI")
            || content == "Microsoft Reserved"
    }
}

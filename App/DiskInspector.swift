import StorageCore
import SwiftUI

struct DiskInspector: View {
    let node: DiskNode
    let snapshot: InventorySnapshot
    let originalImage: URL?
    let select: (AttachmentID) -> Void
    let loadSnapshots: () async throws -> [VolumeSnapshot]
    @State private var snapshots: [VolumeSnapshot]?
    @State private var loadingSnapshots = false
    @State private var snapshotReadFailed = false
    @State private var snapshotRequest: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                let ancestors = snapshot.ancestors(of: node)
                let attachment = snapshot.images.first { $0.whole == ancestors.first?.disk }
                VStack(alignment: .leading, spacing: 5) {
                    ancestry(ancestors.dropLast())
                    Text(snapshot.displayName(for: node))
                        .font(.largeTitle.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .textSelection(.enabled)
                    Label(node.kind.displayName, systemImage: snapshot.symbol(for: node))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let size = node.size, node.kind == .device {
                        Text(DisplayBytes.short(size))
                            .font(.title3.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Capacity")
                            .accessibilityValue(DisplayBytes.short(size))
                    }
                }
                if case let .lastKnown(_, at) = node.detail {
                    Text("Last known details from \(at.formatted(date: .omitted, time: .standard)). Refresh to check again.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if snapshot.incomplete {
                    Label("Some disk information is unavailable. Refresh to retry.", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                    field("Device Identifier", node.disk.rawValue)
                    if let size = node.size { field("Capacity", DisplayBytes.exact(size)) }
                    if let scheme = partitionScheme {
                        field("Partition Map", scheme)
                    } else if let format = node.detail.value?.filesystem ?? node.content, !format.isEmpty {
                        field("Format", format)
                    }
                    if let used = node.used { field("Volume Used", DisplayBytes.exact(used)) }
                    if let quota = node.quota { field("Quota", quota == 0 ? String(localized: "None") : DisplayBytes.exact(quota)) }
                    if let reserve = node.reserve { field("Reserve", reserve == 0 ? String(localized: "None") : DisplayBytes.exact(reserve)) }
                    if !node.roles.isEmpty { field("APFS Roles", node.roles.joined(separator: ", ")) }
                    if let detail = node.detail.value {
                        if let transport = detail.transport { field("Connection", transport) }
                        if let mount = detail.mountPoint { field("Mount Point", mount) }
                        else if node.kind == .volume || detail.filesystem != nil, detail.mounted == false {
                            field("Mount State", String(localized: "Unmounted"))
                        }
                        if let location = detail.location { field("Location", location) }
                        if let serial = detail.serial { field("Serial Suffix", String(serial.suffix(8))) }
                        if let product = detail.usbProduct { field("USB Vendor and Product", product) }
                        if let bridge = detail.bridgeSerialSuffix { field("USB Serial Suffix", bridge) }
                        if node.kind == .device, let removable = detail.removable { field("Removable Media", yesNo(removable)) }
                        if let port = detail.usbPort { field("USB Location", String(format: "0x%08X", port)) }
                        if let ejectable = detail.ejectable { field("Ejectable", yesNo(ejectable)) }
                        if let writable = detail.writable { field("Writable", yesNo(writable)) }
                        if detail.systemImage == true { field("System Image", yesNo(true)) }
                    }
                    let mediaUUID = node.detail.value?.mediaUUID ?? node.mediaUUID
                    if let mediaUUID { field("Media UUID", mediaUUID) }
                    if let volumeUUID = node.detail.value?.volumeUUID, volumeUUID != mediaUUID {
                        field("Volume UUID", volumeUUID)
                    }
                    if node.locked == true { field("Encryption", String(localized: "Locked")) }
                    if let attached = attachment {
                        if let originalImage { field("Opened From", originalImage.path) }
                        else if !attached.path.hasPrefix("/dev/fd/") { field("Backing File", attached.path) }
                        else { field("Attachment", String(localized: "Opened from a file descriptor")) }
                    }
                    if node.kind == .device, attachment == nil, node.detail.value?.transport != "Disk Image" {
                        field("SMART Status", node.detail.value?.health ?? String(localized: "Unavailable"))
                    }
                }
                if case let .observed(detail, at) = node.detail, let space = detail.volumeSpace,
                   node.container == nil, snapshot.sharedCapacity(for: node) == nil {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("File System Space").font(.headline).accessibilityAddTraits(.isHeader)
                        CapacityBar(used: space.used, total: space.total,
                                    caption: String(localized: "\(DisplayBytes.short(space.used)) of \(DisplayBytes.short(space.total)) used"))
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                            field("Volume Capacity", DisplayBytes.exact(space.total))
                            field("Volume Used", DisplayBytes.exact(space.used))
                            field("Free Space", DisplayBytes.exact(space.free))
                            field("Read At", at.formatted(date: .abbreviated, time: .standard))
                        }
                    }
                }
                if node.kind == .volume, let used = node.used, let quota = node.quota, quota > 0 {
                    CapacityBar(used: used, total: quota,
                                caption: String(localized: "\(DisplayBytes.short(used)) of \(DisplayBytes.short(quota)) used"))
                }
                if let capacity = snapshot.sharedCapacity(for: node) { container(capacity) }
                partitionMap
                if node.kind == .volume && node.container != nil { snapshotSection }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("disk-inspector")
        .onChange(of: node.mountRevision) {
            snapshotRequest = nil
            snapshots = nil
            snapshotReadFailed = false
            loadingSnapshots = false
        }
    }

    @ViewBuilder
    private func ancestry(_ parents: ArraySlice<DiskNode>) -> some View {
        if !parents.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    ForEach(parents) { parent in
                        Button(snapshot.displayName(for: parent)) { select(parent.id) }
                            .buttonStyle(.link)
                        Image(systemName: "chevron.forward")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .fixedSize()

                Menu("Enclosing Disks") {
                    ForEach(parents) { parent in
                        Button(snapshot.displayName(for: parent)) { select(parent.id) }
                    }
                }
                .fixedSize()
            }
            .font(.subheadline)
        }
    }

    private var partitionScheme: String? {
        guard node.kind == .device else { return nil }
        switch node.content {
        case "GUID_partition_scheme": return String(localized: "GUID Partition Table")
        case "FDisk_partition_scheme": return String(localized: "Master Boot Record")
        case "Apple_partition_scheme": return String(localized: "Apple Partition Map")
        default: return nil
        }
    }

    private var snapshotSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            Text("Snapshots").font(.headline).accessibilityAddTraits(.isHeader)
            if node.detail.value?.mounted != true || node.locked != false {
                Text("Mount and unlock this volume to inspect snapshots.").foregroundStyle(.secondary)
            } else {
                Button("Read Snapshots") {
                    loadingSnapshots = true
                    snapshotReadFailed = false
                    let request = UUID()
                    snapshotRequest = request
                    Task {
                        let observation = try? await loadSnapshots()
                        guard request == snapshotRequest else { return }
                        snapshots = observation
                        snapshotReadFailed = observation == nil
                        loadingSnapshots = false
                    }
                }
                .disabled(loadingSnapshots)
                if loadingSnapshots { ProgressView() }
                if snapshotReadFailed {
                    Text("Snapshots are unavailable. Refresh the disk and retry.").foregroundStyle(.secondary)
                }
                if let snapshots {
                    if snapshots.isEmpty { Text("No Snapshots").foregroundStyle(.secondary) }
                    ForEach(snapshots) { snapshot in
                        HStack(spacing: 8) {
                            Text(snapshot.name).textSelection(.enabled)
                            if let transaction = snapshot.transaction {
                                Text("#\(transaction)").monospacedDigit().foregroundStyle(.secondary)
                            }
                            if snapshot.purgeable == true {
                                Text("Purgeable").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
            }
        }
    }

    private func partitionColor(_ content: String?) -> Color {
        switch content {
        case let value where value?.contains("APFS") == true: return .blue
        case let value where value?.contains("EFI") == true: return .gray
        case let value where value?.contains("Microsoft") == true || value?.hasPrefix("Windows_FAT") == true: return .orange
        case let value where value?.contains("HFS") == true: return .green
        case let value where value?.contains("CoreStorage") == true: return .purple
        default: return .secondary
        }
    }

    private func field(_ name: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary)
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }

    private func yesNo(_ value: Bool) -> String {
        value ? String(localized: "Yes") : String(localized: "No")
    }

    private func container(_ capacity: SharedCapacity) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("APFS Container").font(.headline).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                field("Device Identifier", capacity.container.rawValue)
                field("Shared Free Space", capacity.free.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                    .accessibilityIdentifier("shared-container-free")
                field("Source", String(localized: "APFS container topology"))
                field(capacity.isCurrent ? "Read At" : "Last Known At",
                      capacity.readAt.formatted(date: .abbreviated, time: .standard))
                if let container = snapshot.nodes[capacity.container], !container.stores.isEmpty {
                    field("Physical Stores", container.stores.map(\.rawValue).joined(separator: ", "))
                }
            }
            if let ceiling = capacity.ceiling, let free = capacity.free, ceiling > 0, free <= ceiling {
                CapacityBar(used: ceiling - free, total: ceiling,
                            caption: String(localized: "\(DisplayBytes.short(ceiling - free)) of \(DisplayBytes.short(ceiling)) used"))
            }
            if let group = node.volumeGroup {
                ForEach(snapshot.nodes.values.filter { $0.volumeGroup == group && $0.id != node.id }
                    .sorted { $0.disk < $1.disk }) { partner in
                    Button { select(partner.id) } label: {
                        Label(partner.name, systemImage: "link")
                    }
                    .help("Select the paired APFS volume")
                }
            }
        }
    }

    private var partitions: [DiskNode] {
        guard let root = snapshot.ancestors(of: node).first, root.kind == .device else { return [] }
        return snapshot.nodes.values.filter { $0.parent == root.disk && $0.kind == .partition }
            .sorted { $0.disk < $1.disk }
    }

    @ViewBuilder
    private var partitionMap: some View {
        let partitions = self.partitions
        if !partitions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                Text("Partitions").font(.headline).accessibilityAddTraits(.isHeader)
                if let size = snapshot.ancestors(of: node).first?.size, size > 0,
                   partitions.allSatisfy({ part in
                       guard case let .observed(detail, _) = part.detail, let offset = detail.offset,
                             let length = part.size else { return false }
                       return length > 0 && offset < size && length <= size - offset
                   }) {
                    let lastIndex = partitions.count - 1
                    let covered = partitions.reduce(UInt64(0)) { $0 + ($1.size ?? 0) }
                    GeometryReader { proxy in
                        ForEach(Array(partitions.enumerated()), id: \.element.id) { index, partition in
                            if let offset = partition.detail.value?.offset, let length = partition.size,
                               offset < size, length <= size - offset {
                                let strip = PartitionStrip.geometry(
                                    index: index, count: partitions.count,
                                    offset: offset, length: length, size: size,
                                    width: proxy.size.width)
                                Button { select(partition.id) } label: {
                                    PartitionStripSegment(
                                        color: partitionColor(partition.content),
                                        selected: partition.id == node.id,
                                        label: strip.labelWidth > 44 ? partition.name : nil,
                                        isLast: index == lastIndex)
                                }
                                .frame(width: strip.width, height: PartitionStrip.height)
                                .clipShape(strip.shape)
                                .contentShape(strip.shape)
                                .offset(x: strip.x)
                                .help(partition.content.map { "\(partition.name) — \($0)" } ?? partition.name)
                            }
                        }
                        // A quiet reserve at the tail shows storage that no
                        // partition claims, without suggesting the region is
                        // selectable or free for use.
                        if covered < size {
                            let tail = PartitionStrip.tailWidth(
                                covered: covered, size: size, width: proxy.size.width)
                            if tail >= 3 {
                                UnevenRoundedRectangle(bottomTrailingRadius: 5, topTrailingRadius: 5)
                                    .fill(.quaternary.opacity(0.6))
                                    .frame(width: tail, height: PartitionStrip.height - 4)
                                    .offset(x: proxy.size.width - tail)
                                    .help(String(localized: "Unallocated Space"))
                            }
                        }
                    }
                    .frame(height: PartitionStrip.height)
                    .accessibilityHidden(true)
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Partition")
                        Text("Offset").gridColumnAlignment(.trailing)
                        Text("Length").gridColumnAlignment(.trailing)
                    }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Divider()
                    ForEach(partitions) { partition in
                        GridRow {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Circle()
                                    .fill(partitionColor(partition.content))
                                    .frame(width: 7, height: 7)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Button(partition.name) { select(partition.id) }
                                        .buttonStyle(.link)
                                        .accessibilityAddTraits(node.id == partition.id ? .isSelected : [])
                                    if let content = partition.content {
                                        Text(content).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Text(partition.detail.value?.offset.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                            Text(partition.size.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                        }
                        .monospacedDigit()
                    }
                }
            }
        }
    }
}

private struct CapacityBar: View {
    let used: UInt64
    let total: UInt64
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(Color.accentColor).frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 8)
            Text(caption).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(caption))
        .accessibilityValue(Text("\(Int(fraction * 100))%"))
    }

    private var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(used) / Double(total)))
    }
}

/// Geometry for a proportional partition strip. Adjacent segments butt
/// seamlessly (each interior edge splits the gap), so the strip reads as one
/// continuous medium carved into regions rather than floating pills.
enum PartitionStrip {
    static let height: CGFloat = 28
    static let corner: CGFloat = 5
    static let gap: CGFloat = 3

    struct Geometry {
        let x: CGFloat
        let width: CGFloat
        let shape: AnyShape
        let labelWidth: CGFloat
    }

    static func geometry(index: Int, count: Int, offset: UInt64, length: UInt64,
                         size: UInt64, width: CGFloat) -> Geometry {
        let scale = Double(width) / Double(size)
        // Expand each segment by half a gap on both sides so visual ink
        // matches the numeric proportions at strip scale.
        let inset = index == 0 ? 0.0 : gap / 2
        let outset = index == count - 1 ? 0.0 : gap / 2
        let rawX = Double(offset) * scale
        let rawWidth = Double(length) * scale
        let x = max(0, rawX - inset)
        let width = max(2, rawWidth + inset + outset)
        let radius: CGFloat = width < corner * 2 ? width / 2 : corner
        let leading = index == 0
        let trailing = index == count - 1
        let shape: AnyShape
        if leading && trailing {
            shape = AnyShape(RoundedRectangle(cornerRadius: radius))
        } else if leading {
            shape = AnyShape(UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: radius))
        } else if trailing {
            shape = AnyShape(UnevenRoundedRectangle(bottomTrailingRadius: radius, topTrailingRadius: radius))
        } else {
            shape = AnyShape(RoundedRectangle(cornerRadius: 1.5))
        }
        return Geometry(x: x, width: width, shape: shape,
                        labelWidth: Double(length) * scale)
    }

    static func tailWidth(covered: UInt64, size: UInt64, width: CGFloat) -> CGFloat {
        guard size > 0, covered <= size else { return 0 }
        let scale = Double(width) / Double(size)
        return Double(size - covered) * scale
    }
}

/// One selectable segment: content-tinted fill, system focus vocabulary for
/// selection (white halo over accent), and an interior label once the pixel
/// width is comfortably wider than the text can ever sit in.
private struct PartitionStripSegment: View {
    let color: Color
    let selected: Bool
    let label: String?
    let isLast: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: isLast ? 0 : 1.5)
                .fill(color.opacity(fillOpacity))
            if selected {
                RoundedRectangle(cornerRadius: isLast ? 0 : 1.5)
                    .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: isLast ? 0 : 1.5)
                            .fill(Color.accentColor.opacity(0.35))
                    )
            }
            if let label {
                Text(label)
                    .font(.caption2)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
        }
        .animation(.easeOut(duration: 0.15), value: selected)
    }

    private var fillOpacity: Double { selected ? 0.55 : 0.35 }
}

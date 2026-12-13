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
                VStack(alignment: .leading, spacing: 10) {
                    ancestry(ancestors.dropLast())
                    header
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
                    // An APFS volume reports its container's size; the container
                    // section shows that once instead of on every volume.
                    if let size = node.size, !isAPFSVolume { field("Capacity", DisplayBytes.readable(size)) }
                    if let scheme = partitionScheme {
                        field("Partition Map", scheme)
                    } else if let format = node.detail.value?.filesystem ?? node.content, !format.isEmpty,
                              format != "Apple_APFS_Container" {
                        field("Format", StorageNames.describe(format) ?? format, help: format)
                    }
                    if let used = node.used { field("Volume Used", DisplayBytes.readable(used)) }
                    if let quota = node.quota { field("Quota", quota == 0 ? String(localized: "None") : DisplayBytes.readable(quota)) }
                    if let reserve = node.reserve { field("Reserve", reserve == 0 ? String(localized: "None") : DisplayBytes.readable(reserve)) }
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
                    if let mediaUUID = node.displayedMediaUUID { field("Media UUID", mediaUUID) }
                    if let volumeUUID = node.distinctVolumeUUID {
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
                            field("Volume Capacity", DisplayBytes.readable(space.total))
                            field("Volume Used", DisplayBytes.readable(space.used))
                            field("Free Space", DisplayBytes.readable(space.free))
                            field("Read At", at.formatted(date: .abbreviated, time: .standard))
                        }
                    }
                }
                if node.kind == .volume, let used = node.used, let quota = node.quota, quota > 0 {
                    CapacityBar(used: used, total: quota,
                                caption: String(localized: "\(DisplayBytes.short(used)) of the \(DisplayBytes.short(quota)) quota used"))
                }
                if let capacity = snapshot.sharedCapacity(for: node) { container(capacity) }
                else if node.kind == .container { volumeList }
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
                        if parent.id != parents.first?.id {
                            Image(systemName: "chevron.forward")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        Button(snapshot.displayName(for: parent)) { select(parent.id) }
                            .buttonStyle(.link)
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

    private var isAPFSVolume: Bool { node.kind == .volume && node.container != nil }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: snapshot.symbol(for: node))
                .font(.system(size: 32))
                .foregroundStyle(.tint)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(snapshot.displayName(for: node))
                    .font(.title.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .textSelection(.enabled)
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if let size = headlineSize {
                Text(DisplayBytes.short(size))
                    .font(.title2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Capacity")
                    .accessibilityValue(DisplayBytes.readable(size))
            }
        }
    }

    /// What the object is, in words: its kind, then the one fact that sets it
    /// apart from its siblings.
    private var summary: String {
        var parts: [String] = []
        let detail = node.detail.value
        switch node.kind {
        case .device:
            if snapshot.isDiskImage(node) {
                parts.append(String(localized: "Disk Image"))
            } else {
                switch snapshot.ancestors(of: node).first?.detail.value?.internalMedia {
                case true?: parts.append(String(localized: "Internal Device"))
                case false?: parts.append(String(localized: "External Device"))
                case nil: parts.append(node.kind.displayName)
                }
                if let transport = detail?.transport { parts.append(transport) }
            }
            if let scheme = partitionScheme { parts.append(scheme) }
        case .partition:
            parts.append(node.kind.displayName)
            if let content = StorageNames.describe(detail?.filesystem ?? node.content),
               content != snapshot.displayName(for: node) { parts.append(content) }
        case .container:
            parts.append(node.kind.displayName)
            let count = containerVolumes(node.disk).count
            if count > 0 { parts.append(String(localized: "\(count) volumes")) }
        case .volume:
            parts.append(isAPFSVolume ? String(localized: "APFS Volume") : node.kind.displayName)
            if !node.roles.isEmpty { parts.append(node.roles.joined(separator: ", ")) }
            if node.locked == true {
                parts.append(String(localized: "Locked"))
            } else if let mounted = detail?.mounted {
                parts.append(mounted ? String(localized: "Mounted") : String(localized: "Unmounted"))
            }
        case .snapshot:
            parts.append(node.kind.displayName)
        }
        // A node named after its role ("APFS Container") needn't repeat it.
        let title = snapshot.displayName(for: node)
        return parts.filter { $0 != title }.joined(separator: ", ")
    }

    private var headlineSize: UInt64? {
        switch node.kind {
        case .device, .partition: node.size
        case .container: snapshot.sharedCapacity(for: node)?.ceiling ?? node.size
        case .volume, .snapshot: isAPFSVolume ? nil : (node.detail.value?.volumeSpace?.total ?? node.size)
        }
    }

    private func containerVolumes(_ container: DiskID) -> [DiskNode] {
        guard let owner = snapshot.nodes[container], owner.kind == .container else { return [] }
        return snapshot.relatedVolumes(for: owner.id)
    }

    /// Partitions that are the selection or hold it, directly or as an APFS
    /// physical store of the selection's container.
    private var selectedPartitions: Set<DiskID> {
        var result = Set(snapshot.ancestors(of: node).map(\.disk))
        let container = node.kind == .container ? node.disk : node.container
        if let container, let stores = snapshot.nodes[container]?.stores { result.formUnion(stores) }
        return result
    }

    private func partitionLabel(_ partition: DiskNode) -> String {
        snapshot.displayName(for: partition)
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

    private func field(_ name: LocalizedStringKey, _ value: String, help: String? = nil) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary)
            Text(value).monospacedDigit().textSelection(.enabled)
                .help(help.flatMap { $0 == value ? nil : $0 } ?? "")
        }
    }

    private func yesNo(_ value: Bool) -> String {
        value ? String(localized: "Yes") : String(localized: "No")
    }

    @ViewBuilder
    private var volumeList: some View {
        let volumes = snapshot.relatedVolumes(for: node.id)
        if !volumes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                Text("Volumes").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(volumes) { volume in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Button { select(volume.id) } label: {
                            Text(volume.name)
                        }
                        .buttonStyle(.link)
                        if volume.name != volume.disk.rawValue {
                            Text(volume.disk.rawValue).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if let used = volume.used {
                            Text("\(DisplayBytes.short(used)) used")
                                .monospacedDigit()
                                .help(DisplayBytes.exact(used))
                        } else {
                            Text("Unavailable").foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func container(_ capacity: SharedCapacity) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("APFS Container").font(.headline).accessibilityAddTraits(.isHeader)
            if let ceiling = capacity.ceiling, let free = capacity.free, ceiling > 0, free <= ceiling {
                Text("\(DisplayBytes.short(ceiling - free)) of \(DisplayBytes.short(ceiling)) used")
                    .font(.callout)
                    .monospacedDigit()
            }
            ContainerUsage(capacity: capacity, volumes: containerVolumes(capacity.container), selected: node.id,
                           name: snapshot.displayName(for:), select: select)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                // The container's own identifier and size are already listed above.
                if node.kind != .container {
                    field("Device Identifier", capacity.container.rawValue)
                    if let ceiling = capacity.ceiling { field("Capacity", DisplayBytes.readable(ceiling)) }
                }
                field("Shared Free Space", capacity.free.map(DisplayBytes.readable) ?? String(localized: "Unavailable"))
                    .accessibilityIdentifier("shared-container-free")
                if let container = snapshot.nodes[capacity.container], !container.stores.isEmpty {
                    field("Physical Stores", container.stores.map(\.rawValue).joined(separator: ", "))
                }
            }
            .padding(.top, 4)
            if node.volumeGroup != nil {
                ForEach(snapshot.relatedVolumes(for: node.id)) { partner in
                    Button { select(partner.id) } label: {
                        Label(partner.name, systemImage: "link")
                    }
                    .help("Select the paired APFS volume")
                }
            }
        }
    }

    @ViewBuilder
    private var partitionMap: some View {
        if let root = snapshot.ancestors(of: node).first, root.kind == .device {
            let layout = PartitionLayout(
                partitions: snapshot.nodes.values.filter { $0.parent == root.disk && $0.kind == .partition },
                deviceBytes: root.size
            )
            if !layout.rows.isEmpty { partitionTable(layout) }
        }
    }

    private func partitionTable(_ layout: PartitionLayout) -> some View {
        let highlighted = selectedPartitions
        return VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Partitions").font(.headline).accessibilityAddTraits(.isHeader)
            if let size = layout.drawableBytes {
                GeometryReader { proxy in
                    ForEach(layout.rows) { partition in
                        if let offset = partition.partitionOffset, let length = partition.size {
                            let width = Double(length) / Double(size) * proxy.size.width
                            let x = Double(offset) / Double(size) * proxy.size.width
                            Button { select(partition.id) } label: {
                                PartitionStripSegment(
                                    color: partitionColor(partition.content),
                                    selected: highlighted.contains(partition.disk),
                                    label: width > 44 ? partitionLabel(partition) : nil,
                                    leading: partition.id == layout.rows.first?.id,
                                    trailing: partition.id == layout.rows.last?.id
                                )
                                .frame(width: width, height: 28)
                                .clipped()
                            }
                            .buttonStyle(.plain)
                            .offset(x: x)
                            .help(StorageNames.describe(partition.content).map { "\(partition.name) — \($0)" } ?? partition.name)
                        }
                    }
                    if let bytes = layout.trailingBytes {
                        let tail = Double(bytes) / Double(size) * proxy.size.width
                        if tail >= 3 {
                            UnevenRoundedRectangle(bottomTrailingRadius: 5, topTrailingRadius: 5)
                                .fill(.quaternary)
                                .frame(width: tail, height: 22)
                                .offset(x: proxy.size.width - tail, y: 3)
                                .help("Beyond the last partition: \(DisplayBytes.exact(bytes))")
                        }
                    }
                }
                .frame(height: 28)
                .accessibilityHidden(true)
            } else {
                Text("Partition layout unavailable. Refresh to check the offsets and lengths.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("Partition")
                    Text("Offset").gridColumnAlignment(.trailing)
                    Text("Length").gridColumnAlignment(.trailing)
                }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Divider()
                ForEach(layout.rows) { partition in
                    GridRow {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: highlighted.contains(partition.disk) ? "checkmark.circle.fill" : "circle.fill")
                                .font(.caption)
                                .foregroundStyle(highlighted.contains(partition.disk) ? Color.primary : partitionColor(partition.content))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Button(partitionLabel(partition)) { select(partition.id) }
                                    .buttonStyle(.link)
                                    .accessibilityAddTraits(node.id == partition.id ? .isSelected : [])
                                if let content = partition.content {
                                    let kind = StorageNames.describe(content) ?? content
                                    Text(kind == partitionLabel(partition) ? partition.disk.rawValue : kind)
                                        .font(.caption).foregroundStyle(.secondary).help(content)
                                }
                            }
                        }
                        VStack(alignment: .trailing, spacing: 2) {
                            if let offset = partition.detail.value?.offset {
                                Text(DisplayBytes.exact(offset))
                                if case let .lastKnown(_, date) = partition.detail {
                                    Text("Last known at \(date.formatted(date: .abbreviated, time: .standard))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                Text("Unavailable")
                            }
                        }
                        Text(partition.size.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                    }
                    .monospacedDigit()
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

private struct PartitionStripSegment: View {
    let color: Color
    let selected: Bool
    let label: String?
    let leading: Bool
    let trailing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: leading ? 5 : 1, bottomLeadingRadius: leading ? 5 : 1,
            bottomTrailingRadius: trailing ? 5 : 1, topTrailingRadius: trailing ? 5 : 1)
        shape.fill(color.opacity(selected ? 0.5 : 0.25))
            .overlay(shape.strokeBorder(selected ? Color.primary : color, lineWidth: selected ? 2 : 1))
            .overlay {
                if let label {
                    Text(label).font(.caption2).lineLimit(1).padding(.horizontal, 5)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
    }
}

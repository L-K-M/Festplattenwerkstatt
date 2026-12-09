import StorageCore
import SwiftUI

struct DiskInspector: View {
    let node: DiskNode
    let snapshot: InventorySnapshot
    let select: (AttachmentID) -> Void
    let loadSnapshots: () async throws -> [VolumeSnapshot]
    @State private var snapshots: [VolumeSnapshot]?
    @State private var loadingSnapshots = false
    @State private var snapshotReadFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(snapshot.ancestors(of: node).map(\.name).joined(separator: " › "))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text(node.name)
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .textSelection(.enabled)
                if snapshot.incomplete {
                    Label("Some disk information is unavailable. Refresh to retry.", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                    field("Device Identifier", node.disk.rawValue)
                    if let size = node.size { field("Capacity", DisplayBytes.exact(size)) }
                    if let content = node.content, !content.isEmpty { field("Format", content) }
                    if let used = node.used { field("Volume Used", DisplayBytes.exact(used)) }
                    if let quota = node.quota { field("Quota", quota == 0 ? String(localized: "None") : DisplayBytes.exact(quota)) }
                    if let reserve = node.reserve { field("Reserve", reserve == 0 ? String(localized: "None") : DisplayBytes.exact(reserve)) }
                    if !node.roles.isEmpty { field("APFS Roles", node.roles.joined(separator: ", ")) }
                    if let detail = node.detail.value {
                        if let filesystem = detail.filesystem { field("File System", filesystem) }
                        if let transport = detail.transport { field("Connection", transport) }
                        if let mount = detail.mountPoint { field("Mount Point", mount) }
                        else if detail.mounted == false { field("Mount State", String(localized: "Unmounted")) }
                        if let location = detail.location { field("Location", location) }
                        if let serial = detail.serial { field("Serial Suffix", String(serial.suffix(8))) }
                        if let ejectable = detail.ejectable { field("Ejectable", yesNo(ejectable)) }
                        if let writable = detail.writable { field("Writable", yesNo(writable)) }
                        if detail.systemImage == true { field("System Image", String(localized: "Yes")) }
                        if let uuid = detail.mediaUUID ?? node.mediaUUID { field("Disk UUID", uuid) }
                        if let uuid = detail.volumeUUID { field("Volume UUID", uuid) }
                    }
                    if node.locked == true { field("Encryption", String(localized: "Locked")) }
                    if let attached = snapshot.images.first(where: { $0.whole == snapshot.ancestors(of: node).first?.disk }) {
                        if !attached.path.hasPrefix("/dev/fd/") { field("Backing File", attached.path) }
                        else { field("Attachment", String(localized: "Opened from a file descriptor")) }
                    }
                    if node.kind == .device {
                        field("SMART Status", node.detail.value?.health ?? String(localized: "Unavailable"))
                    }
                }
                if let capacity = snapshot.sharedCapacity(for: node) { container(capacity) }
                partitionMap
                if node.kind == .volume && node.container != nil { snapshotSection }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("disk-inspector")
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
                    Task {
                        do { snapshots = try await loadSnapshots() }
                        catch { snapshots = nil; snapshotReadFailed = true }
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
        case let value where value?.contains("Microsoft") == true: return .orange
        case let value where value?.contains("HFS") == true: return .green
        case let value where value?.contains("CoreStorage") == true: return .purple
        default: return Color(nsColor: .separatorColor)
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
                let used = ceiling - free
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color(nsColor: .separatorColor))
                        Rectangle().fill(Color.accentColor)
                            .frame(width: proxy.size.width * Double(used) / Double(ceiling))
                    }
                }
                .frame(height: 8)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Used Capacity"))
                .accessibilityValue("\(DisplayBytes.short(used)) / \(DisplayBytes.short(ceiling))")
                HStack {
                    Text("Used \(DisplayBytes.short(used))").foregroundStyle(.secondary)
                    Spacer()
                    Text("Free \(DisplayBytes.short(free))").foregroundStyle(.secondary)
                }
                .font(.caption).monospacedDigit()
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
                   partitions.contains(where: { $0.detail.value?.offset != nil }) {
                    GeometryReader { proxy in
                        ForEach(partitions) { partition in
                            if let offset = partition.detail.value?.offset, let length = partition.size,
                               offset < size, length <= size - offset {
                                let width = Double(length) / Double(size) * proxy.size.width
                                let x = Double(offset) / Double(size) * proxy.size.width
                                Button { select(partition.id) } label: {
                                    Rectangle()
                                        .fill(partition.id == node.id ? Color.accentColor : partitionColor(partition.content))
                                        .overlay(Rectangle().strokeBorder(.primary, lineWidth: partition.id == node.id ? 2 : 0.5))
                                        .frame(width: width, height: 22)
                                }
                                .buttonStyle(.plain)
                                .offset(x: x)
                                .help(partition.content.map { "\(partition.name) — \($0)" } ?? partition.name)
                            }
                        }
                    }
                    .frame(height: 22)
                    .accessibilityHidden(true)
                    let contents = Set(partitions.compactMap(\.content)).sorted()
                    if !contents.isEmpty {
                        HStack(spacing: 14) {
                            ForEach(contents, id: \.self) { content in
                                HStack(spacing: 5) {
                                    Circle().fill(partitionColor(content)).frame(width: 8, height: 8)
                                    Text(content).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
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
                            Button(partition.name) { select(partition.id) }.buttonStyle(.link)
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

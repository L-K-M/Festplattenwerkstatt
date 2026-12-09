import AppKit
import StorageCore
import SwiftUI

struct DiskWindow: View {
    let browser: BrowserStore
    @State private var selection: AttachmentID?
    @State private var lastName: String?
    @State private var expanded: Set<AttachmentID> = []
    @Environment(\.openWindow) private var openWindow

    init(browser: BrowserStore, initialSelection: AttachmentID?) {
        self.browser = browser
        _selection = State(initialValue: initialSelection)
    }

    private var snapshot: InventorySnapshot { browser.snapshot }
    private var selected: DiskNode? { selection.flatMap(snapshot.node) }

    private var children: [DiskID: [DiskNode]] {
        Dictionary(grouping: snapshot.nodes.values.filter { $0.parent != nil }) { $0.parent! }
            .mapValues { $0.sorted { $0.disk < $1.disk } }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                let branches = children
                let classified = Dictionary(grouping: snapshot.roots, by: category(for:))
                ForEach(DiskCategory.allCases) { category in
                    if let nodes = classified[category], !nodes.isEmpty {
                        Section(category.title) {
                            ForEach(nodes) { node in
                                DiskBranch(node: node, children: branches, expanded: $expanded) {
                                    openWindow(value: $0)
                                } displayName: {
                                    snapshot.displayName(for: $0)
                                }
                            }
                        }
                    }
                }
            }
            .accessibilityIdentifier("disk-outline")
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 218, ideal: 285, max: 375)
        } detail: {
            Group {
                if let selected {
                    DiskInspector(node: selected, snapshot: snapshot, select: { selection = $0 },
                                  loadSnapshots: { try await browser.snapshots(for: selected.id) })
                        .id(selected.id)
                } else if selection != nil {
                    ContentUnavailableView("Disk Disconnected", systemImage: "externaldrive.badge.xmark",
                                           description: Text(lastName ?? selection?.disk.rawValue ?? ""))
                } else if snapshot.scanning {
                    ProgressView("Reading disks…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(
                        snapshot.incomplete ? "Inventory Incomplete" : "No Disks",
                        systemImage: "externaldrive",
                        description: Text("Refresh to check for connected media.")
                    )
                    .overlay(alignment: .bottom) {
                        HStack {
                            Button("Open Image…") { openImage { openWindow(value: $0) } }
                            Button("New Disk Image…") { openWindow(id: "new-image") }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle(selected.map(snapshot.displayName) ?? lastName ?? String(localized: "Disks"))
            .navigationSubtitle(selection?.disk.rawValue ?? "")
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL, url.pathExtension.lowercased() == "asif" else { return false }
            openWindow(value: url)
            return true
        }
        .onOpenURL { url in
            guard url.isFileURL, url.pathExtension.lowercased() == "asif" else { return }
            openWindow(value: url)
        }
        .frame(minWidth: 650, minHeight: 420)
        .toolbar {
            ToolbarItemGroup {
                DiskActions(node: selected, browser: browser)
                Button("New Disk Image", systemImage: "plus") { openWindow(id: "new-image") }
                Button("Open Image", systemImage: "folder") { openImage { openWindow(value: $0) } }
                Button("Activity", systemImage: "list.bullet.rectangle") { openWindow(id: "activity") }
                Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                    if let selected { openWindow(value: selected.id) }
                }
                .disabled(selected == nil)
                Button("Refresh", systemImage: "arrow.clockwise") {
                    browser.refresh()
                    requestDetails()
                }
            }
        }
        .onChange(of: snapshot.revision, initial: true) {
            if selection == nil, !snapshot.scanning, let root = snapshot.roots.first(where: { $0.kind == .device }) {
                Task { @MainActor in
                    await Task.yield()
                    if selection == nil, snapshot.node(root.id) != nil { selection = root.id }
                }
            }
            if let selected { lastName = snapshot.displayName(for: selected) }
        }
        .onChange(of: selection, initial: true) {
            guard let selected else { return }
            lastName = snapshot.displayName(for: selected)
            expanded.formUnion(snapshot.ancestors(of: selected).dropLast().map(\.id))
            requestDetails()
        }
    }

    private func category(for node: DiskNode) -> DiskCategory {
        if node.detail.value?.transport == "Disk Image" || snapshot.images.contains(where: { $0.whole == node.disk }) {
            return .images
        }
        switch node.detail.value?.internalMedia {
        case true?: return .internalDevices
        case false?: return .externalDevices
        case nil: return .devices
        }
    }

    private func requestDetails() {
        guard let selected else { return }
        let path = snapshot.ancestors(of: selected)
        let root = path.first ?? selected
        let partitions = children[root.disk, default: []].filter { $0.kind == .partition }
        browser.details(Array(Set(path.map(\.id) + partitions.map(\.id))))
    }
}

private enum DiskCategory: CaseIterable, Identifiable {
    case internalDevices, externalDevices, images, devices

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .internalDevices: "Internal"
        case .externalDevices: "External"
        case .images: "Disk Images"
        case .devices: "Devices"
        }
    }
}

private struct DiskBranch: View {
    let node: DiskNode
    let children: [DiskID: [DiskNode]]
    @Binding var expanded: Set<AttachmentID>
    let openDisk: (AttachmentID) -> Void
    let displayName: (DiskNode) -> String
    var path: Set<DiskID> = []

    var body: some View {
        let branches = children[node.disk, default: []].filter { $0.disk != node.disk && !path.contains($0.disk) }
        Group {
            if branches.isEmpty {
                row
            } else {
                DisclosureGroup(isExpanded: Binding(
                    get: { expanded.contains(node.id) },
                    set: { if $0 { expanded.insert(node.id) } else { expanded.remove(node.id) } }
                )) {
                    ForEach(branches) { child in
                        DiskBranch(node: child, children: children, expanded: $expanded,
                                   openDisk: openDisk, displayName: displayName, path: path.union([node.disk]))
                    }
                } label: { row }
            }
        }
        .tag(node.id)
        .accessibilityIdentifier(node.disk.rawValue)
        .contextMenu { Button("Open in New Window") { openDisk(node.id) } }
    }

    private var row: some View {
        let name = displayName(node)
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(1)
                if let size = node.size, node.kind != .volume {
                    Text(DisplayBytes.short(size)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: node.kind == .device ? "externaldrive" : "internaldrive")
        }
        .help(name)
    }
}

extension DiskKind {
    var displayName: String {
        switch self {
        case .device: String(localized: "Device")
        case .partition: String(localized: "Partition")
        case .container: String(localized: "APFS Container")
        case .volume: String(localized: "Volume")
        case .snapshot: String(localized: "Snapshot")
        }
    }
}

extension InventorySnapshot {
    func symbol(for node: DiskNode) -> String {
        let isInternal = ancestors(of: node).reversed().compactMap { $0.detail.value?.internalMedia }.first == true
        switch node.kind {
        case .device:
            if isDiskImage(node) { return "opticaldiscdrive" }
            return isInternal ? "internaldrive" : "externaldrive"
        case .partition: return "rectangle.split.2x1"
        case .container: return "square.stack.3d.up"
        case .volume:
            if node.locked == true { return "lock.fill" }
            return isInternal ? "internaldrive.fill" : "externaldrive.fill"
        case .snapshot: return "clock.arrow.circlepath"
        }
    }

    func isDiskImage(_ node: DiskNode) -> Bool {
        node.detail.value?.transport == "Disk Image" || images.contains { $0.whole == node.disk }
    }

    func displayName(for node: DiskNode) -> String {
        guard node.kind == .device, node.name == node.disk.rawValue,
              let image = images.first(where: { $0.whole == node.disk }), !image.path.hasPrefix("/dev/fd/") else {
            return node.name
        }
        let filename = URL(fileURLWithPath: image.path).lastPathComponent
        return filename.isEmpty ? node.name : filename
    }
}

enum DisplayBytes {
    static func exact(_ size: UInt64) -> String {
        String(localized: "\(size.formatted()) bytes")
    }

    static func short(_ size: UInt64) -> String {
        guard let value = Int64(exactly: size) else { return exact(size) }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
    }
}

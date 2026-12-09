import AppKit
import StorageCore
import SwiftUI

struct DiskWindow: View {
    let browser: BrowserStore
    @State private var selection: AttachmentID?
    @State private var lastName: String?
    @State private var expanded: Set<AttachmentID> = []
    @State private var search = ""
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

    /// Disks matching the search plus their ancestors; nil means no filtering.
    private var visible: Set<DiskID>? {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return nil }
        var result: Set<DiskID> = []
        for node in snapshot.nodes.values
        where node.name.localizedCaseInsensitiveContains(query)
            || node.disk.rawValue.localizedCaseInsensitiveContains(query) {
            result.insert(node.disk)
            for ancestor in snapshot.ancestors(of: node).dropLast() { result.insert(ancestor.disk) }
        }
        return result
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                if !snapshot.roots.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Filter Disks", text: $search)
                            .textFieldStyle(.plain)
                            .accessibilityIdentifier("disk-filter")
                        if !search.isEmpty {
                            Button { search = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Clear Filter")
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                }
                List(selection: $selection) {
                    let branches = children
                    let classified = Dictionary(grouping: snapshot.roots, by: category(for:))
                    ForEach(DiskCategory.allCases) { category in
                        if let nodes = classified[category]?.filter({ visible?.contains($0.disk) ?? true }), !nodes.isEmpty {
                            Section(category.title) {
                                ForEach(nodes) { node in
                                    DiskBranch(node: node, children: branches, expanded: $expanded,
                                               visible: visible) {
                                        openWindow(value: $0)
                                    }
                                }
                            }
                        }
                    }
                }
                .accessibilityIdentifier("disk-outline")
                .listStyle(.sidebar)
                if let readAt = snapshot.readAt, !snapshot.scanning {
                    Text("Updated \(readAt.formatted(date: .omitted, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.vertical, 4).frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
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
                        description: Text("Refresh to check for connected media. Drag a .asif image onto this window to inspect it.")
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
            .navigationTitle(selected?.name ?? lastName ?? String(localized: "Disks"))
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
            if let selected { lastName = selected.name }
        }
        .onChange(of: selection, initial: true) {
            guard let selected else { return }
            lastName = selected.name
            expanded.formUnion(snapshot.ancestors(of: selected).dropLast().map(\.id))
            requestDetails()
        }
        .onChange(of: search) {
            guard !search.trimmingCharacters(in: .whitespaces).isEmpty, let visible else { return }
            for disk in visible {
                if let node = snapshot.nodes[disk] { expanded.insert(node.id) }
            }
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
    var visible: Set<DiskID>?
    let openDisk: (AttachmentID) -> Void
    var path: Set<DiskID> = []

    var body: some View {
        let branches = children[node.disk, default: []].filter {
            $0.disk != node.disk && !path.contains($0.disk) && (visible?.contains($0.disk) ?? true)
        }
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
                                   visible: visible, openDisk: openDisk, path: path.union([node.disk]))
                    }
                } label: { row }
            }
        }
        .tag(node.id)
        .accessibilityIdentifier(node.disk.rawValue)
        .contextMenu { Button("Open in New Window") { openDisk(node.id) } }
    }

    private var row: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(node.name).lineLimit(1)
                if let size = node.size, node.kind != .volume {
                    Text(DisplayBytes.short(size)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: node.kind == .device ? "externaldrive" : "internaldrive")
        }
        .help(node.name)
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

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
                                DiskBranch(node: node, children: branches, expanded: $expanded,
                                           isImage: category == .images,
                                           compareTargets: snapshot.roots.filter { $0.kind == .device && $0.id != node.id }) {
                                    openWindow(value: $0)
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
    let isImage: Bool
    let compareTargets: [DiskNode]
    let openDisk: (AttachmentID) -> Void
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
                                   isImage: isImage, compareTargets: compareTargets,
                                   openDisk: openDisk, path: path.union([node.disk]))
                    }
                } label: { row }
            }
        }
        .tag(node.id)
        .accessibilityIdentifier(node.disk.rawValue)
        .onTapGesture(count: 2) { openDisk(node.id) }
        .contextMenu {
            Button("Open in New Window") { openDisk(node.id) }
            if node.kind == .device, !compareTargets.isEmpty {
                Menu("Compare with…") {
                    ForEach(compareTargets) { other in
                        Button(other.name) { openDisk(other.id) }
                    }
                }
            }
            Divider()
            Button("Copy Device Identifier") { copyToPasteboard(node.disk.rawValue) }
            Button("Copy Name") { copyToPasteboard(node.name) }
        }
    }

    private var row: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(node.name).lineLimit(1)
                if let caption = caption {
                    Text(caption).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
            }
        } icon: {
            Image(systemName: icon)
        }
        .help(node.name)
    }

    private var icon: String {
        if node.locked == true { return "lock.fill" }
        switch node.kind {
        case .device:
            if isImage { return "opticaldiscdrive" }
            return node.detail.value?.internalMedia == true ? "internaldrive" : "externaldrive"
        case .partition: return "number.square.fill"
        case .container: return "cylinder.split.1x2.fill"
        case .volume:
            return node.detail.value?.mounted == true
                ? "externaldrive.connected.to.line.below.fill"
                : "externaldrive.connected.to.line.below"
        case .snapshot: return "clock.arrow.circlepath"
        }
    }

    private var caption: String? {
        var parts: [String] = []
        if node.kind == .volume {
            if let used = node.used { parts.append(DisplayBytes.short(used)) }
        } else if let size = node.size {
            parts.append(DisplayBytes.short(size))
        }
        if node.kind == .device, let transport = node.detail.value?.transport, !transport.isEmpty {
            parts.append(transport)
        }
        if node.locked == true {
            parts.append(String(localized: "Locked"))
        } else if let mounted = node.detail.value?.mounted {
            parts.append(mounted ? String(localized: "Mounted") : String(localized: "Unmounted"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private func copyToPasteboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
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

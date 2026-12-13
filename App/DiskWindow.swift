import AppKit
import StorageCore
import SwiftUI

struct DiskWindow: View {
    let browser: BrowserStore
    let jobs: JobStore
    @State private var selection: AttachmentID?
    @State private var lastName: String?
    @State private var expanded: Set<AttachmentID> = []
    @State private var collapsedMatches: Set<AttachmentID> = []
    @State private var search = ""
    @State private var renameTarget: DiskNode?
    @FocusState private var filtering: Bool
    @Environment(\.openWindow) private var openWindow

    init(browser: BrowserStore, jobs: JobStore, initialSelection: AttachmentID?) {
        self.browser = browser
        self.jobs = jobs
        _selection = State(initialValue: initialSelection)
    }

    private var snapshot: InventorySnapshot {
        var result = browser.snapshot
        for (job, image) in jobs.attachments {
            guard let name = jobs.targets[job], result.nodes[image.disk]?.id.registryEntry == image.registryID else { continue }
            result.nodes[image.disk]?.name = name
        }
        return result
    }
    private var selected: DiskNode? { selection.flatMap(snapshot.node) }

    private var renameCommand: ImageCommand? {
        guard let selected, selected.kind == .volume, selected.id.registryEntry != nil,
              selected.roles.isEmpty, selected.volumeGroup == nil, selected.locked == false,
              selected.detail.value?.mounted == true, selected.detail.value?.writable == true,
              selected.detail.value?.transport == "Disk Image", selected.detail.value?.systemImage == false,
              jobs.loaded, !jobs.journalUnavailable,
              jobs.capabilities.status(for: .renameVolume, target: .localASIF) == .qualified,
              snapshot.images.contains(where: { $0.isRenameCandidate(selected.disk) }) else { return nil }
        return ImageCommand { renameTarget = selected }
    }

    private var managedSelection: (key: UUID, value: ManagedImage)? {
        guard let selected, let root = snapshot.ancestors(of: selected).first else { return nil }
        return jobs.attachments.first { $0.value.disk == root.disk && $0.value.registryID == root.id.registryEntry }
    }

    private var children: [DiskID: [DiskNode]] {
        Dictionary(grouping: snapshot.nodes.values.filter { $0.parent != nil }) { $0.parent! }
            .mapValues { $0.sorted { $0.disk < $1.disk } }
    }

    private var visible: Set<DiskID>? {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        let snapshot = self.snapshot
        var matches: Set<DiskID> = []
        for node in snapshot.nodes.values
        where snapshot.displayName(for: node).localizedCaseInsensitiveContains(query)
            || node.disk.rawValue.localizedCaseInsensitiveContains(query)
            || [node.detail.value?.mountPoint, node.detail.value?.filesystem, node.detail.value?.transport,
                node.content].contains(where: { $0?.localizedCaseInsensitiveContains(query) == true }) {
            matches.formUnion(snapshot.ancestors(of: node).map(\.disk))
        }
        return matches
    }

    private var sidebar: some View {
        let snapshot = self.snapshot
        let filter = visible
        let branches = children
        let classified = Dictionary(grouping: snapshot.roots, by: category(for:))
        let matches = Set(filter?.compactMap { snapshot.nodes[$0]?.id } ?? [])
        let expansion = filter == nil ? $expanded : Binding(
            get: { matches.subtracting(collapsedMatches) },
            set: { collapsedMatches = matches.subtracting($0) }
        )
        return VStack(spacing: 0) {
            if !snapshot.roots.isEmpty || filter != nil {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Filter Disks", text: $search)
                        .textFieldStyle(.plain)
                        .focused($filtering)
                        .onExitCommand { search = ""; filtering = false }
                        .accessibilityIdentifier("disk-filter")
                        .accessibilityValue(search.isEmpty ? String(localized: "Off") : search)
                    if !search.isEmpty {
                        Button("Clear Filter", systemImage: "xmark.circle.fill") { search = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .help("Clear Filter")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                if let filter {
                    FilterFeedback(count: matchCount(for: filter, in: snapshot),
                                   total: snapshot.roots.count,
                                   query: search,
                                   clear: { search = "" })
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                        .accessibilityIdentifier("filter-feedback")
                }
            }
            if filter?.isEmpty == true {
                ContentUnavailableView.search(text: search)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DiskOutline(snapshot: snapshot, roots: classified, children: branches,
                            visible: filter, expanded: expansion, selection: $selection) { openWindow(value: $0) }
            }
            if let readAt = snapshot.readAt, !snapshot.scanning {
                Text("Updated \(readAt.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
        .navigationSplitViewColumnWidth(min: 218, ideal: 285, max: 375)
    }

    /// Counts *matching devices*, not matched descendants: a query that hits
    /// one volume of a four-partition drive hides the other matches, so the
    /// caption summarizes the trees the reader can still see.
    private func matchCount(for filter: Set<DiskID>, in snapshot: InventorySnapshot) -> Int {
        Set(filter.intersection(snapshot.roots.map(\.disk))).count
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            Group {
                if let selected {
                    DiskInspector(node: selected, snapshot: snapshot,
                                  originalImage: managedSelection.flatMap { jobs.sourceURLs[$0.key] },
                                  select: { selection = $0 },
                                  loadSnapshots: { try await browser.snapshots(for: selected.id) })
                        .id(selected.id)
                        .safeAreaInset(edge: .bottom) {
                            if let managed = managedSelection {
                                ManagedImageControl(jobs: jobs, attachment: managed.key, image: managed.value,
                                                    name: jobs.sourceURLs[managed.key]?.path ?? managed.value.disk.rawValue)
                                    .id(managed.key)
                                    .padding()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.bar)
                            }
                        }
                } else if selection != nil {
                    ContentUnavailableView("Disk Disconnected", systemImage: "externaldrive.badge.xmark",
                                           description: Text(lastName ?? selection?.disk.rawValue ?? ""))
                } else if snapshot.scanning {
                    ProgressView("Reading disks…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(
                        snapshot.incomplete ? "Inventory Incomplete" : "No Disks",
                        systemImage: "externaldrive",
                        description: Text(snapshot.incomplete
                            ? "Refresh to check for connected media."
                            : "Connect a drive or open a disk image.")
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
            let supported = urls.filter { $0.isFileURL && ImageFormat.singleFile(at: $0) != nil }
            guard !supported.isEmpty else { return false }
            for url in supported { openWindow(value: url) }
            return true
        }
        .onOpenURL { url in
            guard url.isFileURL, ImageFormat.singleFile(at: url) != nil else { return }
            openWindow(value: url)
        }
        .frame(minWidth: 650, minHeight: 420)
        .toolbar {
            ToolbarItemGroup {
                DiskActions(node: selected, browser: browser, managed: managedSelection != nil, rename: renameCommand)
                    .help("Show disk actions and their requirements")
                if let selected { DiskCopyMenu(node: selected, snapshot: snapshot) }
                Menu("Add", systemImage: "plus") {
                    Button("New Disk Image…") { openWindow(id: "new-image") }
                        .help("Create a blank disk image")
                    Button("Open Image…") { openImage { openWindow(value: $0) } }
                        .help("Inspect a disk image file")
                }
                .help("Create or open a disk image")
                Button("Activity", systemImage: "list.bullet.rectangle") { openWindow(id: "activity") }
                    .help("Show disk operations")
                Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                    if let selected { openWindow(value: selected.id) }
                }
                .disabled(selected == nil)
                .help("Open the selected disk in its own window")
                Button(action: refresh) {
                    if snapshot.scanning || snapshot.refreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .accessibilityLabel("Refresh")
                .help("Refresh the disk list")
            }
        }
        .sheet(item: $renameTarget) { node in ImageRenameSheet(node: node, jobs: jobs) }
        .focusedSceneValue(\.renameVolume, renameCommand)
        .focusedSceneValue(\.diskWindow, DiskWindowCommands(
            refresh: refresh, find: { filtering = true }, target: selected?.id
        ))
        .task { jobs.start() }
        .task(id: snapshot.readAt) { await jobs.refreshAttachments() }
        .onChange(of: search) { collapsedMatches = [] }
        .onChange(of: detailTargets, initial: true) { browser.details(detailTargets) }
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
            if visible == nil { expanded.formUnion(snapshot.ancestors(of: selected).dropLast().map(\.id)) }
        }
    }

    private func category(for node: DiskNode) -> DiskCategory {
        if snapshot.isDiskImage(node) {
            return .images
        }
        switch node.detail.value?.internalMedia {
        case true?: return .internalDevices
        case false?: return .externalDevices
        case nil: return .devices
        }
    }

    private func refresh() {
        browser.refresh()
        browser.details(detailTargets)
    }

    private var detailTargets: [AttachmentID] {
        guard let selected else { return [] }
        let path = snapshot.ancestors(of: selected)
        let root = path.first ?? selected
        let partitions = children[root.disk, default: []].filter { $0.kind == .partition }
        return path.map(\.id) + partitions.filter { $0.id != selected.id }.map(\.id)
    }
}

enum DiskCategory: CaseIterable, Identifiable {
    case internalDevices, externalDevices, images, devices

    var id: Self { self }

    var title: String {
        switch self {
        case .internalDevices: String(localized: "Internal")
        case .externalDevices: String(localized: "External")
        case .images: String(localized: "Disk Images")
        case .devices: String(localized: "Devices")
        }
    }
}

extension InventorySnapshot {
    func subtitle(for node: DiskNode) -> String? {
        var parts: [String] = []
        if node.kind == .volume || (node.kind == .partition && node.detail.value?.filesystem != nil) {
            if node.locked == true {
                parts.append(String(localized: "Locked"))
            } else if let mounted = node.detail.value?.mounted {
                parts.append(mounted ? String(localized: "Mounted") : String(localized: "Unmounted"))
            }
            if let content = node.detail.value?.filesystem ?? node.content, !content.isEmpty { parts.append(content) }
            if let used = node.used { parts.append(String(localized: "\(DisplayBytes.short(used)) used")) }
        } else {
            if let size = node.size { parts.append(DisplayBytes.short(size)) }
            if node.kind == .device, let port = node.detail.value?.usbPort {
                parts.append(String(format: "0x%08X", port))
            }
            if node.kind == .device, let transport = node.detail.value?.transport, !isDiskImage(node) {
                parts.append(transport)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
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

/// One-line filter state under the field: how many drives still show, an
/// explicit reset, and a note when whole categories were filtered away.
private struct FilterFeedback: View {
    let count: Int
    let total: Int
    let query: String
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .monospacedDigit()
            if total > 0, count < total, !query.isEmpty {
                Text(String(localized: "Non-matching drives are hidden"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !query.isEmpty {
                Button("Reset Filter", action: clear)
                    .font(.caption)
                    .buttonStyle(.link)
                    .foregroundStyle(.secondary)
                    .help("Reset Filter")
                    .accessibilityIdentifier("filter-reset")
            }
        }
        .transition(.opacity)
    }

    private var summary: String {
        guard total > 0 else { return String(localized: "Nothing to filter") }
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "All \(total) drives")
        }
        return count == 1
            ? String(localized: "1 of \(total) drives match")
            : String(localized: "\(count) of \(total) drives match")
    }
}

import AppKit
import StorageCore
import SwiftUI

struct DiskWindow: View {
    let browser: BrowserStore
    let jobs: JobStore
    @State private var selection: AttachmentID?
    /// The selection's last name, kept to describe it after it disconnects.
    @State private var lastKnown: (id: AttachmentID, name: String)?
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var expanded: Set<AttachmentID> = []
    @State private var collapsedMatches: Set<AttachmentID> = []
    @State private var search = ""
    @State private var selectionBeforeFilter: AttachmentID?
    @State private var renameTarget: DiskNode?
    /// The selection's drive while it was connected, to show it after it is
    /// unplugged.
    @State private var lastDrive: RemovedDrive?
    @State private var removedDrive: RemovedDrive?
    /// The disk map's moving parts outlive the inspector, which is rebuilt
    /// for every selection.
    @State private var cutaway = CutawayMotion()
    @AppStorage("fpw.sidebarSort") private var sortOrder: SidebarSort = .name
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

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Rows to show while filtering: every match with its ancestors for
    /// orientation and its descendants, so a matching drive can still be
    /// opened to its volumes.
    private var visible: Set<DiskID>? {
        let query = self.query
        guard !query.isEmpty else { return nil }

        let snapshot = self.snapshot
        var result: Set<DiskID> = []
        var descend: [DiskID] = []
        for node in snapshot.nodes.values
        where snapshot.displayName(for: node).localizedCaseInsensitiveContains(query)
            || node.disk.rawValue.localizedCaseInsensitiveContains(query)
            || [node.detail.value?.mountPoint, node.detail.value?.filesystem, node.detail.value?.transport,
                node.content].contains(where: { $0?.localizedCaseInsensitiveContains(query) == true }) {
            result.formUnion(snapshot.ancestors(of: node).map(\.disk))
            descend.append(node.disk)
        }
        let branches = children
        var visited: Set<DiskID> = []
        while let disk = descend.popLast() {
            guard visited.insert(disk).inserted else { continue }
            for child in branches[disk, default: []] {
                result.insert(child.disk)
                descend.append(child.disk)
            }
        }
        return result
    }

    private var sidebar: some View {
        let snapshot = self.snapshot
        let filter = visible
        let branches = children
        let roots = snapshot.roots
        let shown = roots.filter { filter?.contains($0.disk) != false }
        let classified = Dictionary(grouping: shown, by: category(for:))
            .mapValues { ordered($0, in: snapshot) }
        let matches = Set(filter?.compactMap { snapshot.nodes[$0]?.id } ?? [])
        let expansion = filter == nil ? $expanded : Binding(
            get: { matches.subtracting(collapsedMatches) },
            set: { collapsedMatches = matches.subtracting($0) }
        )
        return VStack(spacing: 0) {
            if !snapshot.roots.isEmpty || !search.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Filter Disks", text: $search)
                        .textFieldStyle(.plain)
                        .focused($filtering)
                        .onExitCommand { search = ""; filtering = false }
                        .accessibilityIdentifier("disk-filter")
                        .accessibilityValue(search.isEmpty ? String(localized: "Off") : search)
                    if !search.isEmpty {
                        Button("Clear Filter", systemImage: "xmark.circle.fill") { search = ""; filtering = true }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .help("Clear Filter")
                    }
                    if filter == nil {
                        Picker("Sort Disks", selection: $sortOrder) {
                            ForEach(SidebarSort.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                        .help("Sort Disks")
                        .accessibilityIdentifier("disk-sort")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                if filter != nil {
                    let count = shown.count
                    Text("Drives shown: \(count) of \(roots.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                        .accessibilityIdentifier("filter-feedback")
                }
            }
            if snapshot.roots.isEmpty && snapshot.scanning {
                ProgressView("Reading disks…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if snapshot.roots.isEmpty && snapshot.incomplete {
                ContentUnavailableView("Inventory Incomplete", systemImage: "externaldrive",
                                       description: Text("Refresh to check for connected media."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filter?.isEmpty == true {
                ContentUnavailableView.search(text: search)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if snapshot.roots.isEmpty {
                // An empty column tells the reader what it is waiting for instead
                // of looking like a broken sidebar.
                ContentUnavailableView("No Drives Yet", systemImage: "externaldrive",
                                       description: Text("Connected drives and disk images appear here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DiskOutline(snapshot: snapshot, roots: classified, children: branches,
                            visible: filter, plates: plates, ghost: removedDrive, expanded: expansion, selection: $selection) {
                    openWindow(value: DiskWindowRequest(target: $0))
                }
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

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
        } detail: {
            Group {
                if let selected {
                    DiskInspector(node: selected, snapshot: snapshot, plates: plates,
                                  originalImage: managedSelection.flatMap { jobs.sourceURLs[$0.key] },
                                  select: { selection = $0 },
                                  loadSnapshots: { try await browser.snapshots(for: selected.id) },
                                  retryDetails: { browser.retryDetail($0) },
                                  cutaway: cutaway)
                        // One inspector per device: moving around inside a
                        // device keeps the disk map, its focus and its motion.
                        .id(snapshot.ancestors(of: selected).first?.id ?? selected.id)
                        .safeAreaInset(edge: .bottom) {
                            if let managed = managedSelection {
                                ManagedImageControl(jobs: jobs, attachment: managed.key, image: managed.value,
                                                    name: jobs.sourceURLs[managed.key]?.path ?? managed.value.disk.rawValue,
                                                    snapshot: snapshot)
                                    .id(managed.key)
                                    .padding()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.bar)
                            }
                        }
                } else if snapshot.scanning {
                    // A window opened on a target before the first scan
                    // finishes is still waiting, not disconnected.
                    ProgressView("Reading disks…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if selection != nil {
                    ContentUnavailableView {
                        Label("Disk Disconnected", systemImage: "externaldrive.badge.xmark")
                    } description: {
                        VStack(spacing: 8) {
                            Text(disconnectedName ?? "")
                            if let removedDrive {
                                if let plate = removedDrive.plate { PlateView(plate: plate, height: 20) }
                                Text("Removed at \(removedDrive.removedAt.formatted(date: .omitted, time: .shortened))")
                            }
                        }
                    }
                } else {
                    ContentUnavailableView {
                        Label(snapshot.incomplete ? "Inventory Incomplete" : "No Disks", systemImage: "externaldrive")
                    } description: {
                        VStack(spacing: 8) {
                            Text(snapshot.incomplete
                                ? "Refresh to check for connected media."
                                : "Connect a drive or open a disk image.")
                            if !snapshot.incomplete {
                                Text("Physical disk erase and repartition are not available in this build.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } actions: {
                        HStack {
                            Button("Open Image…") { openImage { openWindow(value: $0) } }
                            Button("New Disk Image…") { openWindow(id: "new-image") }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle(selected.map(snapshot.displayName) ?? disconnectedName ?? String(localized: "Disks"))
            .navigationSubtitle(subtitle)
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
                DiskActions(node: selected, browser: browser, plates: plates, managed: managedSelection != nil, rename: renameCommand)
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
                    if let selected { openWindow(value: DiskWindowRequest(target: selected.id)) }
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
        .sheet(item: $renameTarget) { node in ImageRenameSheet(node: node, jobs: jobs, snapshot: snapshot) }
        .focusedSceneValue(\.renameVolume, renameCommand)
        .focusedSceneValue(\.diskWindow, DiskWindowCommands(
            refresh: refresh, find: snapshot.roots.isEmpty && search.isEmpty ? nil : find, target: selected?.id,
            printLabels: plates.values.contains { $0.plate != nil } ? printLabels : nil
        ))
        .task { jobs.start() }
        .task(id: snapshot.readAt) { await jobs.refreshAttachments() }
        .onChange(of: search) { collapsedMatches = [] }
        .onChange(of: query.isEmpty) { _, cleared in
            if !cleared {
                selectionBeforeFilter = selection
            } else {
                // Merge only the path the user chose, never the filter's
                // temporary expansion of every matching branch.
                if selection != selectionBeforeFilter, let selected {
                    revealAncestors(of: selected)
                }
                selectionBeforeFilter = nil
            }
        }
        .onChange(of: detailTargets, initial: true) { browser.details(detailTargets) }
        .onChange(of: snapshot.revision, initial: true) {
            if selection == nil, !snapshot.scanning, let root = snapshot.roots.first(where: { $0.kind == .device }) {
                Task { @MainActor in
                    await Task.yield()
                    if selection == nil, snapshot.node(root.id) != nil { selection = root.id }
                }
            }
            if let selected { lastKnown = (selected.id, snapshot.displayName(for: selected)) }
            rememberDrive()
        }
        .onChange(of: selection, initial: true) {
            // Choosing anything else lets a removed drive's row go.
            if removedDrive != nil, selected != nil || selection == nil { removedDrive = nil }
            rememberDrive()
            guard let selected else { return }
            lastKnown = (selected.id, snapshot.displayName(for: selected))
            if query.isEmpty { revealAncestors(of: selected) }
        }
    }

    /// Plates for every physical drive, assigned together so colliding
    /// codes can grow.
    private var plates: [DiskID: PlateState] { snapshot.plates() }

    private var subtitle: String {
        let plate = (selected.flatMap { snapshot.ancestors(of: $0).first }).flatMap { plates[$0.disk]?.plate }
            ?? (selected == nil ? removedDrive?.plate : nil)
        return [selection?.disk.rawValue, plate?.code].compactMap { $0 }.joined(separator: " · ")
    }

    /// Keeps the selection's drive in mind while it is connected, and
    /// leaves its row in the sidebar once it is unplugged.
    private func rememberDrive() {
        if let selected, let root = snapshot.ancestors(of: selected).first, root.kind == .device {
            lastDrive = RemovedDrive(id: root.id, name: snapshot.displayName(for: root), plate: plates[root.disk]?.plate,
                                     identity: root.identity, category: category(for: root), removedAt: Date())
        } else if selected != nil {
            // The selection is not on a whole device yet, as while a new
            // partition waits for its drive: nothing to remember.
            lastDrive = nil
        } else if selected == nil, let ghost = removedDrive,
                  let back = snapshot.returningDrive(identity: ghost.identity, hadPlate: ghost.plate != nil) {
            // The same drive is back, by its serial number: show it again
            // rather than its row from before. A twin that reports the same
            // serial number never stands in for it.
            selection = back.id
        } else if selected == nil, selection != nil, !snapshot.scanning, removedDrive == nil,
                  let drive = lastDrive, snapshot.node(drive.id) == nil {
            removedDrive = RemovedDrive(id: drive.id, name: drive.name, plate: drive.plate, identity: drive.identity,
                                        category: drive.category, removedAt: Date())
        }
    }

    private func printLabels() {
        DriveLabelPrinter.print(snapshot.driveLabels(), window: NSApp.keyWindow)
    }

    private func revealAncestors(of node: DiskNode) {
        expanded.formUnion(snapshot.ancestors(of: node).dropLast().map(\.id))
    }

    /// Orders the devices inside one category. Descendants keep their
    /// physical order; the sidebar reorders whole drives, not anatomy.
    private func ordered(_ nodes: [DiskNode], in snapshot: InventorySnapshot) -> [DiskNode] {
        nodes.sorted { lhs, rhs in
            switch sortOrder {
            case .name:
                let order = snapshot.displayName(for: lhs).localizedStandardCompare(snapshot.displayName(for: rhs))
                return order == .orderedSame ? lhs.disk < rhs.disk : order == .orderedAscending
            case .size:
                let left = lhs.size ?? 0
                let right = rhs.size ?? 0
                return left == right ? lhs.disk < rhs.disk : left > right
            }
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
        // An explicit refresh re-reads the selected targets' details, even
        // when their current facts look up to date; the automatic
        // onChange path keeps using the deduplicated request.
        browser.refreshDetails(detailTargets)
    }

    /// The selection's last known name, or its identifier when the name was
    /// recorded for a different target.
    private var disconnectedName: String? {
        guard let selection else { return nil }
        return lastKnown?.id == selection ? lastKnown?.name : selection.disk.rawValue
    }

    private func find() {
        columns = .all
        Task { @MainActor in
            await Task.yield()
            filtering = true
        }
    }

    private var detailTargets: [AttachmentID] {
        guard let selected else { return [] }
        let path = snapshot.ancestors(of: selected)
        let root = path.first ?? selected
        let partitions = children[root.disk, default: []].filter { $0.kind == .partition }
        return path.map(\.id) + partitions.filter { $0.id != selected.id }.map(\.id)
    }
}

/// Sidebar ordering for whole devices inside a category, persisted per app.
enum SidebarSort: String, CaseIterable, Identifiable {
    case name, size

    var id: Self { self }

    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .size: String(localized: "Size")
        }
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
            if node.kind != .device, displayName(for: node) != node.name { parts.append(node.disk.rawValue) }
            if let size = node.size { parts.append(DisplayBytes.short(size)) }
            if node.kind == .device {
                let transport = isDiskImage(node) ? nil : node.detail.value?.transport
                if let port = node.detail.value?.usbPort {
                    // The connection and its USB location are one part, “USB · 1410”.
                    // The low half of a location is usually zero, and only then
                    // left out, so two ports never read the same. The inspector's
                    // USB Location field has the full value.
                    let hex = String(format: "%08X", port)
                    parts.append((transport ?? "USB") + " · " + (port & 0xFFFF == 0 ? String(hex.prefix(4)) : hex))
                } else if let transport {
                    parts.append(transport)
                }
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
            // A volume inside an attached image is not a physical drive. Keep it
            // in the same family as its whole device so one tree never claims a
            // USB stick it does not have.
            if isInsideDiskImage(node) { return "opticaldiscdrive.fill" }
            return isInternal ? "internaldrive.fill" : "externaldrive.fill"
        case .snapshot: return "clock.arrow.circlepath"
        }
    }

    func isDiskImage(_ node: DiskNode) -> Bool {
        node.detail.value?.transport == "Disk Image" || images.contains { $0.whole == node.disk }
    }

    func isInsideDiskImage(_ node: DiskNode) -> Bool {
        ancestors(of: node).contains { isDiskImage($0) }
    }

    /// The name a person would use. A node without its own name gets its
    /// image file name or its role ("APFS Container", "EFI System Partition");
    /// `subtitle(for:)` then shows the device identifier instead.
    func displayName(for node: DiskNode) -> String {
        guard node.name == node.disk.rawValue else { return node.name }
        switch node.kind {
        case .device:
            guard let image = images.first(where: { $0.whole == node.disk }), !image.path.hasPrefix("/dev/fd/") else {
                return node.name
            }
            let filename = URL(fileURLWithPath: image.path).lastPathComponent
            return filename.isEmpty ? node.name : filename
        case .container:
            return String(localized: "APFS Container")
        case .partition:
            return StorageNames.content(node.content) ?? node.name
        case .volume, .snapshot:
            return node.name
        }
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

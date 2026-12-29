import StorageCore
import SwiftUI

struct DiskActions: View {
    let node: DiskNode?
    let browser: BrowserStore
    let plates: [DiskID: PlateState]
    let managed: Bool
    let rename: ImageCommand?
    @State private var show = false
    @State private var readOptions = false

    var body: some View {
        Button("Disk Actions", systemImage: "ellipsis.circle") { show.toggle() }
            .popover(isPresented: $show) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let node, readOptions {
                            Button("Back") { readOptions = false }
                            StorageLimitsView(node: node, browser: browser)
                        } else if let node {
                            let snapshot = browser.snapshot
                            let drive = snapshot.ancestors(of: node).first
                            HStack(spacing: 8) {
                                Text(snapshot.displayName(for: node)).font(.headline)
                                if let plate = drive.flatMap({ plates[$0.disk]?.plate }) { PlateView(plate: plate) }
                            }
                            if let drive, let twin = snapshot.lookalikes(of: drive).first(where: { !snapshot.distinguishes(drive, from: $0) }) {
                                Label("\(snapshot.nameAndIdentifier(for: twin)) looks the same and nothing verified tells them apart. Unplug one of them before changing either.",
                                      systemImage: "exclamationmark.triangle")
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let rename {
                                Button("Rename APFS Volume…") { show = false; rename.perform() }
                            }
                            if node.kind == .device {
                                Button("Read Format Limits") { readOptions = true }
                            } else if node.kind == .container {
                                Button("Read Resize Limits") { readOptions = true }
                            }
                            let filesystem = node.kind == .volume || (node.kind == .partition && node.detail.value?.filesystem != nil)
                            if filesystem || node.kind == .device || node.kind == .container {
                                Divider()
                                // One disclosure instead of a wall of disabled
                                // buttons; the available actions stay above it.
                                DisclosureGroup("Why isn't more available?") {
                                    if filesystem {
                                        unavailable("Verify Volume", reason: "Verify needs a qualified checker and an identity-safe dispatch path for this volume.")
                                        if managed {
                                            if node.detail.value?.mounted != true {
                                                unavailable("Mount", reason: "Eject the image and choose read-only mounting when you attach it again.")
                                            }
                                        } else if node.detail.value?.mounted == true {
                                            unavailable("Unmount", reason: "Unmount is available for read-only APFS images mounted here. Use Disk Utility for other volumes.")
                                        } else {
                                            unavailable("Mount", reason: "Mount needs a qualified lifecycle path for this volume.")
                                        }
                                        unavailable("Repair Volume", reason: "For startup volumes, run First Aid in macOS Recovery. Other repair paths need target qualification.")
                                        if node.container != nil {
                                            if rename == nil {
                                                unavailable("Rename APFS Volume", reason: "Select a single APFS volume in an unencrypted ASIF mounted writable by macOS. This build and account must support rename.")
                                            }
                                            unavailable("Delete APFS Volume", reason: "APFS changes require fresh identity and postcondition qualification.")
                                        }
                                        unavailable("Erase Volume", reason: "Erase requires a qualified external target and format.")
                                    } else if node.kind == .device {
                                        if !managed {
                                            unavailable("Eject", reason: "Eject needs a qualified lifecycle path for this device.")
                                        }
                                        unavailable("Verify Partition Map", reason: "Partition-map Verify needs a qualified checker and device scope.")
                                        unavailable("Erase Device", reason: "Erase requires a qualified external target and format.")
                                        unavailable("Partition Device", reason: "Partitioning needs a qualified device and format.")
                                    } else if node.kind == .container {
                                        unavailable("Add APFS Volume", reason: "APFS changes require fresh identity and postcondition qualification.")
                                        unavailable("Resize APFS Container", reason: "Resize needs verified bounds, storage alignment and a qualified target.")
                                    }
                                }
                            } else {
                                Text("Select a whole device, APFS container or volume.")
                            }
                        } else {
                            Text("Select a connected device or volume.")
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Fixed width, bounded height: long localized reasons scroll
                // instead of being clipped.
                .frame(width: 370, maxHeight: 480)
            }
            .onChange(of: show) { if !show { readOptions = false } }
            .onChange(of: node?.id) { readOptions = false }
    }

    private func unavailable(_ action: LocalizedStringKey, reason: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Button(action) {}.disabled(true)
            Text(reason).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct ImageRenameSheet: View {
    let node: DiskNode
    let jobs: JobStore
    /// The inventory the preview draws its disk map from.
    var snapshot: InventorySnapshot?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var name = ""
    @State private var plan: ImageRenamePlan?
    @State private var working = false
    @State private var failed = false
    @FocusState private var editing: Bool

    var body: some View {
        // Deep paths and a wrapped error scroll; Cancel and the final action
        // stay reachable at the bottom of a bounded sheet.
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                    Text("Rename APFS Volume").font(.title2.weight(.semibold))
                if let plan {
                    if let snapshot, snapshot.node(node.id) != nil, plan.volume == node.disk,
                       let map = CutawayPreview(target: plan.volume, marking: [plan.volume],
                                                              naming: [plan.volume], snapshot: snapshot) {
                        map.padding(.vertical, 4)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow { Text("Disk Image"); Text(plan.imagePath).textSelection(.enabled) }
                        GridRow { Text("Volume UUID"); Text(plan.volumeUUID).textSelection(.enabled) }
                        GridRow { Text("Mount Point"); Text(plan.mount).textSelection(.enabled) }
                        GridRow { Text("Current Name"); Text(plan.oldName) }
                        GridRow { Text("New Name"); Text(plan.newName).bold() }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Text("This changes the volume inside the original ASIF. It stays mounted. The mount point may change, which can break saved paths.")
                } else {
                    LabeledContent("Current Name", value: node.name)
                    TextField("New Name", text: $name).focused($editing).disabled(working)
                    if !name.isEmpty && !validName {
                        Text("Use a different name of up to 255 bytes. Avoid slashes, colons, control characters and a leading dash or period.")
                            .foregroundStyle(.secondary)
                    }
                }
                if working { ProgressView("Checking the mounted volume…").controlSize(.small) }
                if failed {
                    Text("Refresh Disks and check Activity. Select a writable, unencrypted ASIF with one mounted APFS volume and no volume group.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if let plan {
                        Button("Back") { self.plan = nil; failed = false; editing = true }
                        Button("Rename Volume") { submit(plan) }
                    } else {
                        Button("Review Changes…") { review() }.keyboardShortcut(.defaultAction).disabled(!validName)
                    }
                }
                .disabled(working)
            }
            .padding(24)
        }
        .frame(width: 490, maxHeight: 560)
        .onAppear { editing = true }
        .interactiveDismissDisabled(working)
    }

    private var validName: Bool { ImageRenamePlan.permitsRename(from: node.name, to: name) }

    private func review() {
        guard validName, !working else { return }
        working = true
        failed = false
        let requested = name
        Task {
            defer { working = false }
            do {
                plan = try await ImageRenamePlan(target: node.id, from: node.name, to: requested,
                                                 capability: jobs.capabilities)
            } catch { failed = true }
        }
    }

    private func submit(_ reviewed: ImageRenamePlan) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await jobs.submit(reviewed)
                dismiss()
                openWindow(id: "activity")
            } catch { failed = true; plan = nil }
        }
    }
}

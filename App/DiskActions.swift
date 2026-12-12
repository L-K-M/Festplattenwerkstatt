import StorageCore
import SwiftUI

struct DiskActions: View {
    let node: DiskNode?
    let browser: BrowserStore
    let managed: Bool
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
                            Text(browser.snapshot.displayName(for: node)).font(.headline)
                            if node.kind == .device {
                                Button("Read Format Limits") { readOptions = true }
                            } else if node.kind == .container {
                                Button("Read Resize Limits") { readOptions = true }
                            }
                            let filesystem = node.kind == .volume || (node.kind == .partition && node.detail.value?.filesystem != nil)
                            if filesystem || node.kind == .device || node.kind == .container {
                                Divider()
                                Text("Needs Qualification")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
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
                                    unavailable("Rename APFS Volume", reason: "APFS changes require fresh identity and postcondition qualification.")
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
                .frame(width: 370, height: 360)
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

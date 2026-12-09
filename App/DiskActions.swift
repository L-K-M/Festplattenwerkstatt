import StorageCore
import SwiftUI

struct DiskActions: View {
    let node: DiskNode?
    let browser: BrowserStore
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
                            Text(node.name).font(.headline)
                            // Available now: read-only inspection of limits.
                            if node.kind == .device {
                                Button("Read Format Limits") { readOptions = true }
                            } else if node.kind == .container {
                                Button("Read Resize Limits") { readOptions = true }
                            }
                            switch node.kind {
                            case .volume:
                                gated(["Verify Volume", "Mount", "Unmount", "Repair Volume",
                                       node.container != nil ? "Rename APFS Volume" : nil,
                                       node.container != nil ? "Delete APFS Volume" : nil,
                                       "Erase Volume"],
                                      reason: "These changes need a qualified checker and an identity-safe dispatch path for this volume. For startup volumes, run First Aid in macOS Recovery.")
                            case .device:
                                gated(["Eject", "Verify Partition Map", "Erase Device", "Partition Device"],
                                      reason: "These changes need a qualified lifecycle path and device scope for this media.")
                            case .container:
                                gated(["Add APFS Volume", "Resize APFS Container"],
                                      reason: "APFS changes require fresh identity and postcondition qualification. Resize also needs verified bounds and storage alignment.")
                            case .partition, .snapshot:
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

    /// Gated actions shown as one compact, muted group with a single
    /// scope-specific explanation instead of a reason per action.
    private func gated(_ actions: [LocalizedStringKey?], reason: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("Needs Qualification").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(actions.compactMap { $0 }.enumerated()), id: \.offset) { _, action in
                    Button(action) {}.disabled(true).font(.callout)
                }
            }
            Text(reason).font(.callout).foregroundStyle(.secondary)
        }
    }
}

import AppKit
import StorageCore
import SwiftUI

@MainActor
enum DiskClipboard {
    static func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

/// Copy and reveal actions for a selected disk. A workshop tool should make the
/// device identifier, mount point and backing file easy to paste elsewhere.
struct DiskCopyMenu: View {
    let node: DiskNode
    let snapshot: InventorySnapshot

    var body: some View {
        Menu("Copy", systemImage: "doc.on.doc") {
            Button("Copy Device Identifier") { DiskClipboard.copy(node.disk.rawValue) }
            if let mount = node.detail.value?.mountPoint {
                Button("Copy Mount Point") { DiskClipboard.copy(mount) }
            }
            if let serial = node.detail.value?.serial, !serial.isEmpty {
                Button("Copy Serial Suffix") { DiskClipboard.copy(String(serial.suffix(8))) }
            }
            if let uuid = node.displayedMediaUUID {
                Button("Copy Media UUID") { DiskClipboard.copy(uuid) }
            }
            if let uuid = node.distinctVolumeUUID {
                Button("Copy Volume UUID") { DiskClipboard.copy(uuid) }
            }
            Divider()
            Button("Copy “diskutil info” Command") { DiskClipboard.copy(node.disk.infoCommand) }
                .help(node.disk.infoCommand)
            if let path = backingPath {
                Divider()
                Button("Copy Backing File Path") { DiskClipboard.copy(path) }
                Button("Reveal Backing File in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
        }
    }

    private var backingPath: String? {
        guard let attached = snapshot.images.first(where: { $0.whole == snapshot.ancestors(of: node).first?.disk }),
              !attached.path.hasPrefix("/dev/fd/") else { return nil }
        return attached.path
    }
}

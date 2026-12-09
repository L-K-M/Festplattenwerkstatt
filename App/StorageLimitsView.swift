import StorageCore
import SwiftUI

struct StorageLimitsView: View {
    let node: DiskNode
    let browser: BrowserStore
    @State private var formats: [FilesystemPersonality]?
    @State private var limits: ResizeLimits?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(node.kind == .container ? "APFS Resize Limits" : "File System Limits")
                .font(.headline)
            if let limits {
                LabeledContent("Current Size", value: DisplayBytes.exact(limits.current))
                LabeledContent("Maximum Size", value: DisplayBytes.exact(limits.maximum))
                LabeledContent("Preferred Minimum", value: DisplayBytes.exact(limits.preferredMinimum))
                LabeledContent("Minimum Without Guard", value: DisplayBytes.exact(limits.minimumWithoutGuard))
            } else if let formats {
                ForEach(formats) { format in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(format.name)
                        if let minimum = format.minimum, let maximum = format.maximum, maximum > 0 {
                            Text("\(DisplayBytes.short(minimum)) to \(DisplayBytes.short(maximum))")
                                .foregroundStyle(.secondary)
                            if let size = node.size, format.accommodates(size) == false {
                                Text("This device’s capacity is outside the reported range.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Size limits unavailable").foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                }
            } else if failed {
                Text("Limits are unavailable. Refresh the disk and retry.").foregroundStyle(.secondary)
            } else {
                ProgressView("Reading limits…")
            }
        }
        .monospacedDigit()
        .task(id: node.id) {
            do {
                if node.kind == .container { limits = try await browser.resizeLimits(for: node.id) }
                else { formats = try await browser.formattingOptions() }
            } catch { failed = true }
        }
    }
}

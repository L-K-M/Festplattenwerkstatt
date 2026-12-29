import AppKit
import StorageCore
import SwiftUI
import UniformTypeIdentifiers

struct DiagnosticsExport: View {
    let data: Data
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?
    @State private var saving = false
    @State private var window: NSWindow?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export Diagnostics").font(.title2.weight(.semibold))
            Text("The export contains operation states and tool status codes. Volume names, paths, device identifiers and raw tool output are excluded.")
                .foregroundStyle(.secondary)
            ScrollView {
                Text(String(decoding: data, as: UTF8.self))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(.background.secondary)
            if let issue { Text(issue).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Diagnostics…", action: save).keyboardShortcut(.defaultAction).disabled(saving)
            }
        }
        .padding(20)
        .frame(width: 570).frame(maxHeight: 440)
        .background(WindowReference { window = $0 })
    }

    private func save() {
        guard !saving else { return }
        guard let window else {
            issue = String(localized: "The window is not ready yet. Try again in a moment.")
            return
        }
        issue = nil
        saving = true
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Festplattenwerkstatt-Diagnostics.json"
        panel.allowedContentTypes = [.json]
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else {
                saving = false
                return
            }
            Task {
                let succeeded = await Task.detached {
                    do {
                        try data.write(to: url, options: [.withoutOverwriting])
                        return true
                    } catch { return false }
                }.value
                saving = false
                if succeeded { dismiss() }
                else { issue = String(localized: "The report could not be saved. Choose a new name in a writable folder.") }
            }
        }
    }
}

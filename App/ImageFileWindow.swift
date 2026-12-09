import AppKit
import Foundation
import StorageCore
import SwiftUI

struct ImageFileWindow: View {
    let url: URL
    let jobs: JobStore
    @State private var plan: ImageAttachmentPlan?
    @State private var job: UUID?
    @State private var issue = false
    @State private var observation: ImageFileInspection?
    @State private var failed = false
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(url.lastPathComponent).font(.title2.weight(.semibold))
                .textSelection(.enabled)
            Text(url.path).foregroundStyle(.secondary).textSelection(.enabled)
            if let observation {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                    GridRow {
                        Text("Image Format")
                        Text(observation.metadata.format ?? String(localized: "Unavailable"))
                    }
                    GridRow {
                        Text("Logical Size")
                        Text(observation.metadata.logicalBytes.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                    }
                    GridRow {
                        Text("File Length")
                        Text(DisplayBytes.exact(observation.fileLength))
                    }
                    GridRow {
                        Text("Space on Disk")
                        Text(observation.allocatedBytes.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                    }
                    GridRow {
                        Text("Encryption")
                        if let encrypted = observation.metadata.encrypted {
                            Text(encrypted ? "Encrypted" : "Unencrypted")
                        } else {
                            Text("Unavailable")
                        }
                    }
                }
                .monospacedDigit()
                .textSelection(.enabled)
                if let allocated = observation.allocatedBytes, observation.fileLength > 0,
                   allocated < observation.fileLength {
                    Text("Sparse image: \(DisplayBytes.short(allocated)) allocated of \(DisplayBytes.short(observation.fileLength)) logical.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else if failed {
                Label("The image could not be read. Choose a local ASIF file that you can access.", systemImage: "exclamationmark.circle")
            } else {
                ProgressView("Reading image…")
            }
            Divider()
            if let record { ImageJobSummary(record: record) }
            if issue { Text("Attachment could not be queued. Check the image and Activity journal.").foregroundStyle(.secondary) }
            if let record, record.phase == .completed {
                VerifyImageControl(jobs: jobs, attachment: record.id, name: url.lastPathComponent)
                Button("Eject Image") {}.disabled(true)
                Text("Use system disk tools to eject this image. Eject in Festplattenwerkstatt needs a dispatch path that can distinguish a replacement disk.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Button("Attach Read-Only…") { prepare() }
                    .disabled(!canAttach || observation?.metadata.encrypted != false || isReserved)
            }
            if !canAttach {
                Text("Read-only attachment needs qualification for this macOS build and app signing path.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if observation?.metadata.encrypted == true {
                Text("Encrypted attachment is unavailable for this image.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(22)
        .frame(minWidth: 480, minHeight: 300, alignment: .topLeading)
        .navigationTitle(url.lastPathComponent)
        .toolbar {
            Button("Show in Finder", systemImage: "finder") {
                NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
            }
            .help("Reveal the image file in Finder")
            Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
        }
        .sheet(item: $plan) { plan in
            VStack(alignment: .leading, spacing: 14) {
                Text("Attach Read-Only Image").font(.title2.weight(.semibold))
                Text(plan.source.path).textSelection(.enabled)
                LabeledContent("Logical Size", value: DisplayBytes.exact(plan.logicalBytes))
                Text("The image will appear in Disks. Its volumes will stay unmounted.").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { self.plan = nil }.keyboardShortcut(.cancelAction)
                    Button("Attach Read-Only") {
                        self.plan = nil
                        job = plan.id
                        Task {
                            do { try await jobs.submit(plan) }
                            catch { job = nil; issue = true }
                        }
                    }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 460)
        }
        .task(id: revision) {
            failed = false
            observation = nil
            do { observation = try await ImageFileInspection.read(url) }
            catch { failed = true }
        }
    }
    private var record: JobRecord? { jobs.records.first { $0.id == job } }

    private var isReserved: Bool {
        guard job != nil else { return false }
        guard let record else { return true }
        return switch record.phase {
        case .failed, .cancelled: false
        default: true
        }
    }

    private var canAttach: Bool {
        jobs.capabilities.status(for: .attachReadOnly, target: .localASIF) == .qualified
    }

    private func prepare() {
        guard let observation else { return }
        do {
            plan = try ImageAttachmentPlan.prepare(source: url, inspection: observation, capability: jobs.capabilities)
            issue = false
        } catch { issue = true }
    }

}

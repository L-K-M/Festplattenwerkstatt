import AppKit
import Foundation
import StorageCore
import SwiftUI

struct ImageFileWindow: View {
    let url: URL
    let jobs: JobStore
    @State private var plan: ImageAttachmentPlan?
    @State private var job: UUID?
    @State private var submittingAttachment = false
    @State private var issue = false
    @State private var inspection: InspectionState = .reading
    @State private var revision = 0

    private enum InspectionState {
        case reading, observed(ImageFileInspection), failed

        var observation: ImageFileInspection? {
            if case let .observed(value) = self { return value }
            return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(url.lastPathComponent).font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Text(url.path).foregroundStyle(.secondary).textSelection(.enabled)
                switch inspection {
                case let .observed(observation):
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
                    if let allocated = observation.allocatedBytes, allocated < observation.fileLength {
                        Text("Sparse image uses \(DisplayBytes.short(allocated)) on disk for a file length of \(DisplayBytes.short(observation.fileLength)).")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if !observation.metadata.partitions.isEmpty { partitionTable(observation.metadata.partitions) }
                case .failed:
                    Label("The image could not be read. Choose a local ASIF file that you can access.", systemImage: "exclamationmark.circle")
                    Button("Retry", action: refresh)
                case .reading:
                    ProgressView("Reading image…")
                }
                Divider()
                if let record { ImageJobSummary(record: record) }
                if issue { Text("Attachment could not be queued. Check the image and Activity journal.").foregroundStyle(.secondary) }
                if let record, record.phase == .completed {
                    VerifyImageControl(jobs: jobs, attachment: record.id, name: url.lastPathComponent)
                    Text("This image is attached read-only and its volumes are unmounted. Eject it in Disk Utility before moving or deleting the file.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Button("Attach Read-Only…") { prepare() }
                        .disabled(!canAttach || inspection.observation?.metadata.encrypted != false || isReserved)
                }
                if !canAttach {
                    Text("Read-only attachment needs qualification for this macOS build and app signing path.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if inspection.observation?.metadata.encrypted == true {
                    Text("Encrypted attachment is unavailable for this image.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 480, minHeight: 300)
        .navigationTitle(url.lastPathComponent)
        .toolbar {
            Button("Show in Finder", systemImage: "finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .help("Reveal the image file in Finder")
            Button("Copy Path", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
            Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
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
                        submittingAttachment = true
                        Task {
                            defer { submittingAttachment = false }
                            do {
                                try await jobs.submit(plan)
                                if record == nil { job = nil }
                            } catch {
                                job = nil
                                issue = true
                            }
                        }
                    }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 460)
        }
        .task { jobs.start() }
        .onChange(of: record?.id) { previous, current in
            if previous != nil, current == nil, !submittingAttachment { job = nil }
        }
        .task(id: revision) { [revision] in
            guard !Task.isCancelled, revision == self.revision else { return }
            inspection = .reading
            let result = try? await ImageFileInspection.read(url)
            guard !Task.isCancelled, revision == self.revision else { return }
            inspection = result.map(InspectionState.observed) ?? .failed
        }
    }
    private var record: JobRecord? { jobs.records.first { $0.id == job } }

    private func partitionTable(_ partitions: [ImagePartition]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Volumes").font(.headline).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Name")
                    Text("Format")
                    Text("Logical Size").gridColumnAlignment(.trailing)
                    Text("Used").gridColumnAlignment(.trailing)
                }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                ForEach(Array(partitions.enumerated()), id: \.offset) { _, partition in
                    GridRow {
                        Text(partition.name ?? String(localized: "Unnamed"))
                        Text(partition.content ?? String(localized: "Unavailable"))
                        Text(partition.logicalBytes.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                        Text(partition.usedBytes.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                    }
                    .monospacedDigit()
                }
            }
        }
    }

    private func refresh() {
        inspection = .reading
        revision += 1
    }

    private var isReserved: Bool {
        if submittingAttachment { return true }
        guard let record else { return false }
        return switch record.phase {
        case .failed, .cancelled: false
        default: true
        }
    }

    private var canAttach: Bool {
        jobs.capabilities.status(for: .attachReadOnly, target: .localASIF) == .qualified
    }

    private func prepare() {
        guard let observation = inspection.observation else { return }
        do {
            plan = try ImageAttachmentPlan.prepare(source: url, inspection: observation, capability: jobs.capabilities)
            issue = false
        } catch { issue = true }
    }

}

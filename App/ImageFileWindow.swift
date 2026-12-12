import AppKit
import Foundation
import StorageCore
import SwiftUI

struct ImageCommand {
    let perform: @MainActor () -> Void
}

struct ImageFileWindow: View {
    let url: URL
    let jobs: JobStore
    let browser: BrowserStore
    @Environment(\.openWindow) private var openWindow
    @State private var plan: ImageAttachmentPlan?
    @State private var password = ""
    @State private var unlocking = false
    @State private var passwordFailed = false
    @State private var mountReadOnly = false
    @State private var job: UUID?
    @State private var submittingAttachment = false
    @State private var issue = false
    @State private var inspection: InspectionState = .reading
    @State private var revision = 0
    @State private var window: NSWindow?
    @State private var conversion: ImageCreationPlan?
    @State private var submitted: ImageCreationPlan?
    @State private var submittingConversion = false
    @State private var choosingDestination = false
    @State private var conversionFailed = false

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
                    Label("The image could not be read. Choose a local ASIF or RAW file that you can access.", systemImage: "exclamationmark.circle")
                    if ImageFormat.singleFile(at: url) == .asif,
                       jobs.capabilities.status(for: .openEncryptedImage, target: .localASIF) == .qualified {
                        SecureField("Image Password", text: $password)
                            .onSubmit(inspectEncrypted)
                        HStack {
                            Button("Open Encrypted Image", action: inspectEncrypted)
                                .disabled(unlocking || password.isEmpty)
                            if unlocking { ProgressView().controlSize(.small) }
                        }
                        if passwordFailed { Text("Check the image and password before trying again.") }
                    }
                    Button("Retry", action: refresh).disabled(unlocking)
                case .reading:
                    ProgressView("Reading image…")
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                if issue { Text("Attachment could not be queued. Check the image and Activity journal.").foregroundStyle(.secondary) }
                if let (id, image) = current {
                    HStack {
                        Text(image.disk.rawValue).textSelection(.enabled)
                        if let node = browser.snapshot.nodes[image.disk], node.id.registryEntry == image.registryID {
                            Button("Show in Disks") { openWindow(value: node.id) }.buttonStyle(.link)
                        }
                    }
                    ManagedImageControl(jobs: jobs, attachment: id, image: image, name: url.path)
                        .id(id)
                } else {
                    if let record, record.phase != .completed { ImageJobSummary(record: record) }
                    if canMount {
                        Toggle("Mount APFS Volume Read-Only", isOn: $mountReadOnly)
                            .disabled(!readyToAttach)
                            .help("Mount without opening a Finder window")
                    } else if readyToAttach, inspection.observation?.metadata.partitions.last?.content == "Apple_APFS_Volume" {
                        Text("To mount on attachment, use an unchanged APFS image created here with its creation job still in Activity.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Attach Read-Only…") { prepare() }
                            .disabled(!readyToAttach)
                        if inspection.observation?.metadata.format == ImageFormat.asif.rawValue, inspection.observation?.metadata.encrypted == false {
                            Button("Convert to RAW…", action: chooseDestination)
                                .disabled(!canConvert)
                        }
                    }
                    if let converted, let submitted {
                        HStack {
                            Text(phase(converted.phase, verb: converted.verb))
                            if converted.phase == .completed {
                                Button("Inspect RAW Copy") { openWindow(value: submitted.destination) }
                            }
                            Button("Show Activity") { openWindow(id: "activity") }.buttonStyle(.link)
                        }
                    }
                }
                if jobs.journalUnavailable {
                    Text("Check access to the app’s Activity journal.").foregroundStyle(.secondary)
                } else if !canAttach {
                    Text("Read-only attachment needs qualification for this macOS build and app signing path.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if inspection.observation?.metadata.encrypted == true && !readyToAttach && current == nil && !isReserved && plan == nil && jobs.loaded {
                    Text("Encrypted attachment is unavailable for this image.").font(.callout).foregroundStyle(.secondary)
                } else if inspection.observation != nil, !readyToAttach, !isReserved, current == nil, plan == nil, jobs.loaded {
                    Text("Choose an unencrypted ASIF or RAW image with one APFS volume or an unformatted disk.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
        .frame(minWidth: 480, minHeight: 360)
        .navigationTitle(url.lastPathComponent)
        .toolbar {
            Button("Show in Finder", systemImage: "finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .help("Reveal the image file in Finder")
            Button("Copy Path", systemImage: "doc.on.doc") {
                DiskClipboard.copy(url.path)
            }
            Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
        }
        .sheet(item: $plan, onDismiss: { password = "" }) { plan in
            VStack(alignment: .leading, spacing: 14) {
                Text("Attach Read-Only Image").font(.title2.weight(.semibold))
                Text(plan.source.path).textSelection(.enabled)
                LabeledContent("Logical Size", value: DisplayBytes.exact(plan.logicalBytes))
                if plan.encrypted {
                    SecureField("Image Password", text: $password)
                    if issue { Text("Check the image and password before trying again.") }
                }
                if plan.mountReadOnly, let name = plan.volumeName {
                    LabeledContent("Volume Name", value: name)
                    Text("The volume will mount read-only without opening a Finder window. Unmount it before verifying or ejecting the image.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("The image will appear in Disks. Its volumes will stay unmounted.").foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { self.plan = nil }.keyboardShortcut(.cancelAction)
                    Button("Attach Read-Only") {
                        let input = plan.encrypted ? try? ImagePassphrase(password) : nil
                        guard !plan.encrypted || input != nil else { issue = true; return }
                        password = ""
                        self.plan = nil
                        job = plan.id
                        submittingAttachment = true
                        Task {
                            defer { submittingAttachment = false }
                            do {
                                try await jobs.submit(plan, passphrase: input)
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
        .background(WindowReference { window = $0 })
        .focusedSceneValue(\.convertImage, canConvert ? ImageCommand(perform: chooseDestination) : nil)
        .sheet(item: $conversion) { planned in
            VStack(alignment: .leading, spacing: 14) {
                Text("Convert to RAW").font(.title2.weight(.semibold))
                LabeledContent("Source", value: url.path)
                LabeledContent("Destination", value: planned.destination.path)
                LabeledContent("Logical Size", value: DisplayBytes.exact(planned.logicalBytes))
                Text("A separate RAW copy can use up to the full logical size. The original image stays in place.")
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { conversion = nil }.keyboardShortcut(.cancelAction)
                    Button("Create RAW Copy") {
                        conversion = nil
                        submittingConversion = true
                        submitted = planned
                        Task {
                            defer { submittingConversion = false }
                            do { try await jobs.submit(planned) }
                            catch { submitted = nil; conversionFailed = true }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .textSelection(.enabled)
            .padding(24)
            .frame(width: 510)
        }
        .alert("Couldn’t Prepare RAW Copy", isPresented: $conversionFailed) {
            Button("Done", role: .cancel) {}
        } message: {
            Text("Choose a new .img filename in a writable local folder and check Activity.")
        }
        .focusedSceneValue(\.attachImage, readyToAttach ? ImageCommand(perform: prepare) : nil)
        .task {
            jobs.start()
            browser.start()
            await jobs.refreshAttachments()
        }
        .task(id: browser.snapshot.readAt) { await jobs.refreshAttachments() }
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
            Text("Partitions and Volumes").font(.headline).accessibilityAddTraits(.isHeader)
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

    private func inspectEncrypted() {
        guard !unlocking, case .failed = inspection else { return }
        guard let input = try? ImagePassphrase(password) else { passwordFailed = true; return }
        password = ""
        passwordFailed = false
        unlocking = true
        Task { [revision] in
            defer { unlocking = false }
            let result = try? await ImageFileInspection.read(url, passphrase: input)
            guard revision == self.revision else { return }
            if let result { inspection = .observed(result) }
            else { passwordFailed = true }
        }
    }

    private func refresh() {
        password = ""
        passwordFailed = false
        inspection = .reading
        revision += 1
        Task { await jobs.refreshAttachments() }
    }

    private var current: (UUID, ManagedImage)? {
        guard let identity = inspection.observation?.identity else { return nil }
        return jobs.attachments.first { $0.value.source == identity }
    }

    private var converted: JobRecord? {
        jobs.records.first { $0.id == submitted?.id }
    }

    private var canConvert: Bool {
        readyToAttach && inspection.observation?.metadata.encrypted == false && ImageFormat.singleFile(at: url) == .asif &&
            jobs.capabilities.status(for: .convertImage, target: .localASIF) == .qualified
    }

    private func chooseDestination() {
        guard canConvert, let window, let inspection = inspection.observation else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Convert to RAW")
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + ".img"
        panel.isExtensionHidden = false
        choosingDestination = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let output = panel.url else { choosingDestination = false; return }
            let capability = jobs.capabilities
            let source = url
            Task {
                let plan = await Task.detached {
                    try? ImageCreationPlan.convertToRAW(source: source, inspection: inspection,
                                                       destination: output, capability: capability)
                }.value
                choosingDestination = false
                conversion = plan
                conversionFailed = plan == nil
            }
        }
    }

    private var readyToAttach: Bool {
        guard jobs.loaded, !jobs.journalUnavailable, canAttach, current == nil, !isReserved, plan == nil,
              let observation = inspection.observation else { return false }
        return (try? ImageAttachmentPlan.prepare(source: url, inspection: observation, capability: jobs.capabilities)) != nil
    }

    private var isReserved: Bool {
        if submittingAttachment || submittingConversion || choosingDestination || conversion != nil ||
            converted?.phase.finished == false {
            return true
        }
        guard let record else { return false }
        return switch record.phase {
        case .failed, .cancelled, .completed: false
        default: true
        }
    }

    private var canMount: Bool {
        guard let image = inspection.observation, let format = ImageFormat.singleFile(at: url),
              jobs.capabilities.status(for: .mount, target: format.target) == .qualified,
              jobs.capabilities.status(for: .unmount, target: format.target) == .qualified else { return false }
        return jobs.records.contains { $0.created(image) }
    }

    private var canAttach: Bool {
        jobs.capabilities.status(for: .attachReadOnly, target: ImageFormat.singleFile(at: url)?.target ?? .otherImage) == .qualified
    }

    private func prepare() {
        guard let observation = inspection.observation else { return }
        do {
            guard readyToAttach else { return }
            plan = try ImageAttachmentPlan.prepare(source: url, inspection: observation, capability: jobs.capabilities,
                                                   mountReadOnly: canMount && mountReadOnly)
            issue = false
        } catch { issue = true }
    }

}

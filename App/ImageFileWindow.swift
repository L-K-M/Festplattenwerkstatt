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
    @State private var credentials = NewImagePassword()
    @State private var mapPlan: ImageMapPlan?
    @State private var mapJob: UUID?
    @State private var growing = false
    @State private var growthText = ""
    @State private var requestedGrowth: UInt64?
    @Environment(\.locale) private var locale

    private enum InspectionState {
        case reading, observed(ImageFileInspection), failed

        var observation: ImageFileInspection? {
            if case let .observed(value) = self { return value }
            return nil
        }
    }

    private var inspector: some View {
        imageDetails
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                if issue { Text("Attachment could not be queued. Check the image and Activity journal.").foregroundStyle(.secondary) }
                if let (id, image) = current {
                    HStack {
                        Text(image.disk.rawValue).textSelection(.enabled)
                        if let node = browser.snapshot.nodes[image.disk], node.id.registryEntry == image.registryID {
                            Button("Show in Disks") { openWindow(value: DiskWindowRequest(target: node.id)) }.buttonStyle(.link)
                        }
                    }
                    ManagedImageControl(jobs: jobs, attachment: id, image: image, name: url.path, snapshot: browser.snapshot)
                        .id(id)
                } else {
                    attachmentOptions
                    imageActions
                    latestResults
                }
                eligibility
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
            .help("Copy the image file path")
            Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
            .help("Reread the image file and its attachments")
        }
    }

    private var attachmentPreview: some View {
        inspector
        .sheet(item: $plan, onDismiss: { password = "" }) { plan in
            ScrollView {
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
            }
            .frame(width: 460).frame(maxHeight: 520)
        }
        .background(WindowReference { window = $0 })
        .focusedSceneValue(\.convertImage, canConvert ? ImageCommand(perform: chooseDestination) : nil)
        .focusedSceneValue(\.encryptCopy, available(.encryptCopy) ? ImageCommand(perform: encrypt) : nil)
        .focusedSceneValue(\.repairCopy, available(.repairVolume) ? ImageCommand(perform: repair) : nil)
        .focusedSceneValue(\.resizeCopy, available(.resizeImage) ? ImageCommand(perform: grow) : nil)
        .focusedSceneValue(\.verifyMap, available(.verifyPartitionMap) ? ImageCommand(perform: prepareMap) : nil)
    }

    private var copyOptions: some View {
        attachmentPreview
        .sheet(item: $mapPlan) { plan in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Verify Partition Map").font(.title2.weight(.semibold))
                    Text(plan.image.source.path).textSelection(.enabled)
                    Text("Check both GPT copies and the APFS partition boundaries. This leaves the file system unchecked.")
                    HStack {
                        Spacer()
                        Button("Cancel") { mapPlan = nil }.keyboardShortcut(.cancelAction)
                        Button("Verify Partition Map") {
                            mapPlan = nil
                            mapJob = plan.id
                            Task {
                                do { try await jobs.submit(plan) }
                                catch { issue = true; mapJob = nil }
                            }
                        }.keyboardShortcut(.defaultAction)
                    }
                }.padding(24)
            }.frame(width: 470).frame(maxHeight: 520)
        }
        .sheet(isPresented: $growing, onDismiss: finishGrowth) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Grow ASIF Copy").font(.title2.weight(.semibold))
                    LabeledContent("Current Size", value: DisplayBytes.exact(inspection.observation?.metadata.logicalBytes ?? 0))
                    TextField("New Size", text: $growthText)
                    Text("Enter a larger size in MB, GB, MiB or GiB. The size must be a multiple of 4,096 bytes.")
                        .foregroundStyle(.secondary)
                    if let growth { LabeledContent("Logical Size", value: DisplayBytes.exact(growth)) }
                    HStack {
                        Spacer()
                        Button("Cancel") { growing = false }.keyboardShortcut(.cancelAction)
                        Button("Choose Destination…") {
                            requestedGrowth = growth
                            growing = false
                        }.keyboardShortcut(.defaultAction).disabled(growth == nil)
                    }
                }.padding(24)
            }.frame(width: 470).frame(maxHeight: 520)
        }
    }

    private var copyPreview: some View {
        copyOptions
        .sheet(item: $conversion, onDismiss: { credentials = NewImagePassword() }) { planned in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(copyTitle(planned.verb)).font(.title2.weight(.semibold))
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow { Text("Source"); Text(planned.sourceImage?.source.path ?? url.path).textSelection(.enabled) }
                        GridRow { Text("Destination"); Text(planned.destination.path).textSelection(.enabled) }
                        GridRow { Text("Logical Size"); Text(DisplayBytes.exact(planned.logicalBytes)) }
                        if planned.filesystem == .apfs { GridRow { Text("Volume Name"); Text(planned.volumeName) } }
                        if planned.encrypted { GridRow { Text("Encryption"); Text("AES-256") } }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if planned.verb == .repairVolume {
                        Text("Repair may discard damaged data. Only the RAW copy will change. It needs twice the image size in free space and must pass a separate APFS check before saving.")
                    } else if planned.encrypted {
                        Text("Only the new ASIF copy will be encrypted. The original image will remain unencrypted.")
                        NewImagePasswordFields(credentials: $credentials)
                    } else if planned.verb == .resizeImage {
                        Text("The ASIF copy and its APFS container will grow. The original image stays in place.")
                    } else {
                        Text("A separate RAW copy can use up to the full logical size. The original image stays in place.")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { conversion = nil }.keyboardShortcut(.cancelAction)
                        Button(planned.verb == .convertImage ? String(localized: "Create RAW Copy") : copyTitle(planned.verb)) {
                            let input = planned.encrypted ? credentials.take() : nil
                            guard !planned.encrypted || input != nil else { return }
                            conversion = nil
                            submittingConversion = true
                            submitted = planned
                            Task {
                                defer { submittingConversion = false }
                                do { try await jobs.submit(planned, passphrase: input) }
                                catch { submitted = nil; conversionFailed = true }
                            }
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(24)
            }
            .frame(width: 510).frame(maxHeight: 560)
        }
        .alert("Couldn’t Prepare Copy", isPresented: $conversionFailed) {
            Button("Done", role: .cancel) {}
        } message: {
            Text("Choose a new filename with the suggested extension in a writable local folder and check Activity.")
        }
    }

    var body: some View {
        copyPreview
        .focusedSceneValue(\.attachImage, readyToAttach ? ImageCommand(perform: prepare) : nil)
        .task {
            jobs.start()
            browser.start()
            await jobs.refreshAttachments()
        }
        .task(id: browser.snapshot.readAt) { await jobs.refreshAttachments() }
        .onChange(of: mapTargets, initial: true) { browser.details(mapTargets) }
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
    private var imageDetails: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(url.lastPathComponent).font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Text(url.path).foregroundStyle(.secondary).textSelection(.enabled)
                switch inspection {
                case let .observed(observation):
                    if let logical = observation.metadata.logicalBytes, logical > 0 {
                        ImageFillBar(logical: logical, fileLength: observation.fileLength, allocated: observation.allocatedBytes)
                            .frame(maxWidth: 420)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                        GridRow {
                            Label { Text("Image Format") } icon: { ImageFillBar.swatchSpace }
                            Text(observation.metadata.format ?? String(localized: "Unavailable"))
                        }
                        if let basic = observation.metadata.basicFilesystem {
                            GridRow { Label { Text("File System") } icon: { ImageFillBar.swatchSpace }; Text(basic.rawValue) }
                        }
                        GridRow {
                            Label { Text("Logical Size") } icon: { ImageFillBar.swatch(.logical) }
                            Text(observation.metadata.logicalBytes.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                        }
                        GridRow {
                            Label { Text("File Length") } icon: { ImageFillBar.swatch(.file) }
                            Text(DisplayBytes.exact(observation.fileLength))
                        }
                        GridRow {
                            Label { Text("Space on Disk") } icon: { ImageFillBar.swatch(.disk) }
                            Text(observation.allocatedBytes.map(DisplayBytes.exact) ?? String(localized: "Unavailable"))
                        }
                        GridRow {
                            Label { Text("Encryption") } icon: { ImageFillBar.swatchSpace }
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
                    if ImageFormat.singleFile(at: url) == .asif,
                       jobs.capabilities.status(for: .openEncryptedImage, target: .localASIF) == .qualified {
                        Text("If this image is encrypted, enter its password. Otherwise, check file access and try again.")
                        SecureField("Image Password", text: $password)
                            .onSubmit(inspectEncrypted)
                        HStack {
                            Button("Open Encrypted Image", action: inspectEncrypted)
                                .disabled(unlocking || password.isEmpty)
                            if unlocking { ProgressView().controlSize(.small) }
                        }
                        if passwordFailed { Text("Check the image and password before trying again.") }
                    } else {
                        Label("The image could not be read. Choose a local ASIF or RAW file that you can access.", systemImage: "exclamationmark.circle")
                    }
                    Button("Retry", action: refresh).disabled(unlocking)
                case .reading:
                    ProgressView("Reading image…")
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private var attachmentOptions: some View {
        if let record = self.record, record.phase != .completed { ImageJobSummary(record: record) }
        if inspection.observation?.metadata.basicFilesystem != nil {
            Text("The partition will stay unmounted. Open the image in Disk Utility to mount this file system.")
                .font(.callout).foregroundStyle(.secondary)
        } else if canMount {
            Toggle("Mount APFS Volume Read-Only", isOn: $mountReadOnly)
                .disabled(!readyToAttach)
                .help("Mount without opening a Finder window")
        } else if readyToAttach, let image = inspection.observation,
                  image.metadata.partitions.last?.content == "Apple_APFS_Volume" {
            if mountCapabilityQualified {
                // A checklist, not a prohibition: which single condition failed.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mounting on attach needs both:").font(.callout).foregroundStyle(.secondary)
                    mountCondition("Created here and unchanged since",
                                   met: jobs.records.contains { $0.created(image) })
                    mountCondition("Creation job still in Activity",
                                   met: jobs.records.contains(where: \.isCompletedCreation))
                }
            } else {
                Text("To mount on attachment, use an unchanged APFS image created here with its creation job still in Activity.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func mountCondition(_ text: LocalizedStringKey, met: Bool) -> some View {
        Label(text, systemImage: met ? "checkmark.circle.fill" : "xmark.circle")
            .font(.callout)
            .foregroundStyle(met ? .primary : .secondary)
    }

    private var imageActions: some View {
        HStack {
            Button("Attach Read-Only…") { prepare() }
                .disabled(!readyToAttach)
            if inspection.observation?.metadata.format == ImageFormat.asif.rawValue, inspection.observation?.metadata.encrypted == false {
                Button("Convert to RAW…", action: chooseDestination)
                    .disabled(!canConvert)
            }
            if inspection.observation?.metadata.supportsAPFSCopy == true {
                Menu("Image Actions") {
                    if ImageFormat.singleFile(at: url) == .raw {
                        Button("Verify Partition Map…", action: prepareMap).disabled(!available(.verifyPartitionMap))
                    } else {
                        Button("Grow ASIF Copy…", action: grow).disabled(!available(.resizeImage))
                    }
                    Button("Encrypt Copy…", action: encrypt).disabled(!available(.encryptCopy))
                    Button("Repair APFS Copy…", action: repair).disabled(!available(.repairVolume))
                }.fixedSize()
            }
        }
    }

    @ViewBuilder
    private var latestResults: some View {
        if let mapRecord { ImageJobSummary(record: mapRecord) }
        if let converted, let submitted {
            HStack {
                Text(phase(converted.phase, verb: converted.verb))
                if converted.phase == .completed {
                    Button(submitted.format == .raw ? "Inspect RAW Copy" : "Inspect ASIF Copy") { openWindow(value: submitted.destination) }
                }
                Button("Show Activity") { openWindow(id: "activity") }.buttonStyle(.link)
            }
        }
    }

    @ViewBuilder
    private var eligibility: some View {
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

    /// The attached image's device and partitions not read in detail yet.
    /// Operation previews draw the device from their offsets, which only
    /// the detailed reading carries; what Disk Arbitration reports on
    /// attachment has none.
    private var mapTargets: [AttachmentID] {
        guard let image = current?.1, let device = browser.snapshot.nodes[image.disk],
              device.id.registryEntry == image.registryID else { return [] }
        let partitions = browser.snapshot.nodes.values.filter { $0.parent == device.disk && $0.kind == .partition }
        return ([device] + partitions)
            .filter { if case .observed = $0.detail { false } else { true } }
            .sorted { $0.disk < $1.disk }
            .map(\.id)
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

    private var mapRecord: JobRecord? { jobs.records.first { $0.id == mapJob } }

    private func available(_ verb: StorageVerb) -> Bool {
        guard readyToAttach, let format = ImageFormat.singleFile(at: url),
              inspection.observation?.metadata.supportsAPFSCopy == true else { return false }
        return jobs.capabilities.status(for: verb, target: format.target) == .qualified
    }

    private func prepareMap() {
        guard available(.verifyPartitionMap), let image = inspection.observation else { return }
        mapPlan = try? ImageMapPlan(source: url, inspection: image, capability: jobs.capabilities)
    }

    private var growth: UInt64? {
        guard let original = inspection.observation?.metadata.logicalBytes,
              let (bytes, _) = try? ImageDraft.parse(growthText, defaultUnit: .GiB, locale: locale),
              ImageCreationPlan.permitsGrowth(from: original, to: bytes) else { return nil }
        return bytes
    }

    private func grow() {
        guard available(.resizeImage) else { return }
        requestedGrowth = nil
        growthText = ""
        growing = true
    }

    private func finishGrowth() {
        guard let bytes = requestedGrowth else { return }
        requestedGrowth = nil
        saveCopy(.resizeImage, size: bytes)
    }

    private func copyTitle(_ verb: StorageVerb) -> String {
        switch verb {
        case .encryptCopy: String(localized: "Encrypt Copy")
        case .resizeImage: String(localized: "Grow ASIF Copy")
        case .repairVolume: String(localized: "Repair APFS Copy")
        default: String(localized: "Convert to RAW")
        }
    }

    private func chooseDestination() { saveCopy(.convertImage) }
    private func encrypt() { saveCopy(.encryptCopy) }
    private func repair() { saveCopy(.repairVolume) }

    private func saveCopy(_ operation: StorageVerb, size: UInt64? = nil) {
        guard operation == .convertImage ? canConvert : available(operation),
              let window, let inspection = inspection.observation else { return }
        let panel = NSSavePanel()
        panel.title = copyTitle(operation)
        panel.directoryURL = url.deletingLastPathComponent()
        let suffix = switch operation {
        case .resizeImage: "-larger.asif"
        case .encryptCopy: "-encrypted.asif"
        case .repairVolume: "-repaired.img"
        default: ".img"
        }
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + suffix
        panel.isExtensionHidden = false
        choosingDestination = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let output = panel.url else { choosingDestination = false; return }
            let capability = jobs.capabilities
            let source = url
            Task {
                let plan = await Task.detached {
                    try? ImageCreationPlan.copy(source: source, inspection: inspection, destination: output,
                                                capability: capability, operation: operation, newSize: size)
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
        if growing || mapPlan != nil || mapRecord?.phase.active == true || submittingAttachment || submittingConversion || choosingDestination || conversion != nil ||
            converted?.phase.finished == false {
            return true
        }
        guard let record else { return false }
        return switch record.phase {
        case .failed, .cancelled, .completed: false
        default: true
        }
    }

    private var mountCapabilityQualified: Bool {
        guard let format = ImageFormat.singleFile(at: url) else { return false }
        return jobs.capabilities.status(for: .mount, target: format.target) == .qualified
            && jobs.capabilities.status(for: .unmount, target: format.target) == .qualified
    }

    private var canMount: Bool {
        guard let image = inspection.observation, mountCapabilityQualified else { return false }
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

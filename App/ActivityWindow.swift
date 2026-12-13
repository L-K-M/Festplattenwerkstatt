import StorageCore
import SwiftUI

@MainActor
@Observable
final class JobStore {
    let capabilities: CapabilityContext
    private(set) var records: [JobRecord] = []
    private(set) var attachments: [UUID: ManagedImage] = [:]
    private(set) var loaded = false
    private(set) var sourceURLs: [UUID: URL] = [:]
    private(set) var journalUnavailable = false
    private(set) var canPruneFinished = false
    private(set) var targets: [UUID: String] = [:]
    private var executor: OperationExecutor?
    private var startup: Task<OperationExecutor?, Never>?

    init() {
        capabilities = .localApp()
    }

    var hasStarted: Bool { startup != nil }

    func hasActiveJobs() async -> Bool {
        guard let executor = await startup?.value else { return false }
        return await executor.hasActiveJobs
    }

    func waitForJobs() async {
        guard let executor = await startup?.value else { return }
        for await jobs in await executor.updates() {
            if !jobs.contains(where: { $0.phase.active }) { return }
        }
    }

    func start() {
        guard startup == nil else { return }
        let home = URL.applicationSupportDirectory
        var folder = home.appending(path: "Festplattenwerkstatt")
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["FPW_TEST_JOURNAL_DIRECTORY"] {
            folder = URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        let path = folder.appending(path: "Operations.json")
        let capabilities = capabilities
        let task = Task.detached(priority: .userInitiated) {
            try? OperationExecutor(journal: path, capabilities: capabilities)
        }
        startup = task
        Task {
            guard let executor = await task.value else {
                journalUnavailable = true
                return
            }
            self.executor = executor
            await executor.refreshAttachments()
            Task { await executor.reconcileInterruptions() }
            for await _ in await executor.updates() { await updateActivity(from: executor) }
        }
    }

    private func updateActivity(from executor: OperationExecutor) async {
        let activity = await executor.activity()
        loaded = true
        records = activity.records
        attachments = activity.attachments
        canPruneFinished = activity.canPrune
    }

    func submit(_ plan: ImageCreationPlan, passphrase: ImagePassphrase? = nil) async throws {
        start()
        guard let executor = await startup?.value else { throw JournalError.invalid }
        _ = try await executor.submit(plan, passphrase: passphrase)
        await updateActivity(from: executor)
        if records.contains(where: { $0.id == plan.id }) {
            targets[plan.id] = plan.destination.lastPathComponent
        }
    }

    func submit(_ plan: ImageAttachmentPlan, passphrase: ImagePassphrase? = nil) async throws {
        start()
        guard let executor = await startup?.value else { throw JournalError.invalid }
        _ = try await executor.submit(plan, passphrase: passphrase)
        await updateActivity(from: executor)
        if records.contains(where: { $0.id == plan.id }) {
            targets[plan.id] = plan.source.lastPathComponent
            sourceURLs[plan.id] = plan.source
        }
    }

    func reconcile() async {
        guard let executor = await startup?.value else { return }
        await executor.reconcileInterruptions()
    }

    func refreshAttachments() async {
        guard let executor = await startup?.value else { return }
        await executor.refreshAttachments()
        await updateActivity(from: executor)
    }

    func prepareUnmount(_ attachment: UUID) async throws -> ImageUnmountPlan {
        guard let executor = await startup?.value else { throw ReadError.unavailable }
        return try await executor.prepareUnmount(attachmentJob: attachment)
    }

    func submit(_ plan: ImageUnmountPlan, name: String) async throws {
        guard let executor = await startup?.value else { throw ReadError.unavailable }
        try await executor.submit(plan)
        targets[plan.id] = (name as NSString).lastPathComponent
    }

    func prepareEject(_ attachment: UUID) async throws -> ImageEjectPlan {
        guard let executor = await startup?.value else { throw ReadError.unavailable }
        return try await executor.prepareEject(attachmentJob: attachment)
    }

    func submit(_ plan: ImageEjectPlan, name: String) async throws {
        guard let executor = await startup?.value else { throw JournalError.invalid }
        _ = try await executor.submit(plan)
        targets[plan.id] = (name as NSString).lastPathComponent
    }

    func submit(_ plan: ImageRenamePlan) async throws {
        guard let executor = await startup?.value else { throw JournalError.invalid }
        try await executor.submit(plan)
        targets[plan.id] = plan.oldName
        await updateActivity(from: executor)
    }

    func submit(_ plan: ImageMapPlan) async throws {
        guard let executor = await startup?.value else { throw JournalError.invalid }
        try await executor.submit(plan)
        targets[plan.id] = plan.image.source.lastPathComponent
        await updateActivity(from: executor)
    }

    func prepareVerify(_ attachment: UUID, skipSnapshots: Bool = false) async throws -> ImageVerifyPlan {
        guard let executor = await startup?.value else { throw ReadError.unavailable }
        return try await executor.prepareVerify(attachmentJob: attachment, skipSnapshots: skipSnapshots)
    }

    func submit(_ plan: ImageVerifyPlan, name: String) async throws {
        guard let executor = await startup?.value else { throw JournalError.invalid }
        _ = try await executor.submit(plan)
        targets[plan.id] = (name as NSString).lastPathComponent
    }

    func cancel(_ id: UUID) async {
        if let executor {
            do { try await executor.cancel(id) }
            catch { journalUnavailable = true }
        }
    }

    func pruneFinished() async throws {
        guard let executor else { return }
        let removed = try await executor.pruneFinished()
        for id in removed {
            targets[id] = nil
            sourceURLs[id] = nil
        }
        if !removed.isEmpty { await updateActivity(from: executor) }
    }
}

struct ActivityWindow: View {
    let jobs: JobStore
    private struct Report: Identifiable {
        let id = UUID()
        let data: Data
    }

    @State private var diagnostics: Report?
    @State private var reportFailed = false

    @State private var showingPruneFailure = false
    @State private var query = ""

    private var filtered: [JobRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return jobs.records }
        return jobs.records.filter { record in
            if record.id.uuidString.localizedCaseInsensitiveContains(needle) { return true }
            if record.verb.rawValue.localizedCaseInsensitiveContains(needle) { return true }
            if record.phase.rawValue.localizedCaseInsensitiveContains(needle) { return true }
            if let name = jobs.targets[record.id], name.localizedCaseInsensitiveContains(needle) { return true }
            if let disk = record.observation?.attachedDisk?.rawValue, disk.localizedCaseInsensitiveContains(needle) { return true }
            return false
        }
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filter Jobs", text: $query)
                .textFieldStyle(.plain)
                .labelsHidden()
                .accessibilityIdentifier("activity-filter")
            if !query.isEmpty {
                Button("Clear Filter", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .help("Clear Filter")
                Text(verbatim: "\(filtered.count) / \(jobs.records.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    var body: some View {
        Group {
            if jobs.journalUnavailable {
                ContentUnavailableView("Activity Unavailable", systemImage: "exclamationmark.circle",
                                       description: Text("Check access to the app’s Activity journal."))
            } else if !jobs.loaded {
                ProgressView("Reading Activity…")
            } else if jobs.records.isEmpty {
                ContentUnavailableView("No Activity", systemImage: "list.bullet.rectangle",
                                       description: Text("Disk operations appear here."))
            } else {
                VStack(spacing: 0) {
                    filterBar
                    Divider()
                    if filtered.isEmpty {
                        ContentUnavailableView.search(text: query)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(filtered) { record in
                            DisclosureGroup {
                                ImageJobSummary(record: record)
                                LabeledContent("Job", value: String(record.id.uuidString.prefix(8)))
                                if let code = record.systemError, code != 0 { LabeledContent("System Error", value: String(code)) }
                                if let code = record.toolExit { LabeledContent("Tool Exit Code", value: String(code)) }
                                if let signal = record.toolSignal, signal != 0 {
                                    LabeledContent("Tool Signal", value: String(signal))
                                }
                                if record.toolTimedOut == true { Text("The tool exceeded its expected duration.") }
                                if let discarded = record.toolOutputDiscarded, discarded > 0 {
                                    LabeledContent("Discarded Output", value: DisplayBytes.exact(discarded))
                                }
                                if record.phase == .queued {
                                    Button("Cancel Job") { Task { await jobs.cancel(record.id) } }
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(jobTitle(record.verb))
                                        if let name = jobs.targets[record.id] {
                                            Text(name).lineLimit(1)
                                        } else if let disk = record.observation?.attachedDisk {
                                            Text(disk.rawValue)
                                        }
                                        if record.phase.active {
                                            Text(record.started, style: .relative)
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text(record.started.formatted(date: .abbreviated, time: .standard))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if record.phase.active && record.phase != .queued {
                                        ProgressView().controlSize(.small).accessibilityHidden(true)
                                    }
                                    Text(phase(record.phase, verb: record.verb)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(minWidth: 475, minHeight: 300)
        .toolbar {
            if jobs.records.contains(where: { $0.phase == .unresolved }) {
                Button("Check Interrupted Jobs", systemImage: "arrow.clockwise") {
                    Task { await jobs.reconcile() }
                }
            }
            Button("Clear Finished Jobs", systemImage: "trash") {
                Task {
                    do { try await jobs.pruneFinished() }
                    catch { showingPruneFailure = true }
                }
            }
            .disabled(!jobs.canPruneFinished)
            .help("Remove finished jobs from the Activity journal.")
            Button("Export Diagnostics…", systemImage: "square.and.arrow.up") {
                do {
                    diagnostics = Report(data: try JobDiagnostics.report(records: jobs.records, build: jobs.capabilities.build))
                } catch { reportFailed = true }
            }
            .disabled(jobs.records.isEmpty)
        }
        .sheet(item: $diagnostics) { report in
            DiagnosticsExport(data: report.data)
        }
        .alert("Couldn’t Prepare Diagnostics", isPresented: $reportFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check the jobs in Activity and try again.")
        }
        .alert("Couldn’t Clear Finished Jobs", isPresented: $showingPruneFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check that the Activity journal is writable, then try again.")
        }
        .task { jobs.start() }
    }
}

struct ImageJobSummary: View {
    let record: JobRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(phase(record.phase, verb: record.verb)).font(.headline)
            if let reason = record.result { Text(result(reason)).foregroundStyle(.secondary) }
            if let blocker = record.blockedBy { Text("Waiting for job \(blocker.uuidString.prefix(8))") }
            if let observed = record.observation {
                if let disk = observed.attachedDisk { LabeledContent("Device Identifier", value: disk.rawValue) }
                if observed.published == false { Text("No image was published at the destination.") }
                if let removed = observed.removed {
                    Text(removed ? "Image removal confirmed." : "The disk image is still attached.")
                }
                if let mounted = observed.volumeMounted, record.verb == .unmount || record.phase != .completed {
                    Text(mounted ? "The volume is mounted." : "The volume is unmounted.")
                }
                if let matches = observed.nameMatches, record.phase != .completed {
                    Text(matches ? "The volume has the requested name." : "The observed name differs from the requested name.")
                }
                if observed.mountsUnchanged == true { Text("All checked volumes remain unmounted.") }
                if let bytes = observed.containerBytes { LabeledContent("APFS Container", value: DisplayBytes.exact(bytes)) }
                if let count = observed.partitionCount { LabeledContent("Partitions", value: String(count)) }
                if let bytes = observed.logicalBytes { LabeledContent("Logical Size", value: DisplayBytes.exact(bytes)) }
                if let size = observed.fileLength { LabeledContent("File Length", value: DisplayBytes.exact(UInt64(max(0, size)))) }
                if let size = observed.allocatedBytes { LabeledContent("Space on Disk", value: DisplayBytes.exact(UInt64(max(0, size)))) }
            }
            if record.survivingTool == true {
                Text("The original tool is still running. Check again after it finishes.")
            } else if record.phase == .unresolved {
                Text([.createImage, .createEncryptedImage, .convertImage, .repairVolume, .resizeImage, .encryptCopy].contains(record.verb) ? "Check the destination and its hidden staging folder before retrying." : "Check the disk list for the image before retrying.")
                    .foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
    }

    private func result(_ result: JobResult) -> LocalizedStringKey {
        switch result {
        case .verified:
            switch record.verb {
            case .verifyWithoutSnapshots: "The APFS check passed. Snapshots were skipped."
            case .verifyPartitionMap: "Both GPT copies passed. The file system was not checked."
            case .renameVolume: "Volume renamed and checked. It remains mounted."
            case .repairVolume: "The repaired RAW copy passed a separate APFS check."
            case .resizeImage: "Larger ASIF saved. The image and APFS container sizes match the preview."
            case .createEncryptedImage, .encryptCopy: "Encrypted image saved and checked with your password."
            case .convertImage: "RAW copy saved and inspected."
            case .eject: "Disk image ejected."
            case .attachReadOnly:
                record.observation?.volumeMounted == true ? "Image attached with its APFS volume mounted read-only." : "Image attached read-only with no mounted volumes."
            case .unmount: "Volume unmounted. The disk image is still attached."
            case .verifyAPFSContainer: "The APFS checker reported a clean container."
            default: "Image saved and inspected."
            }
        case .imageAccessFailed: "Check the image and password before trying again."
        case .busy: "The disk image is busy. Close files using it and try again."
        case .destinationChanged:
            record.verb == .renameVolume ? "The original volume could not be confirmed. Refresh Disks and review the change again." : "The destination changed. Choose it again."
        case .destinationExists: "A file already exists there. Choose a different name."
        case .noSpace: "The destination is out of space. Choose another disk."
        case .denied:
            record.verb == .renameVolume ? "macOS denied the rename. Check that you own the mounted image." :
            record.verb == .unmount ? "macOS denied the unmount request. Check the volume in Disks." : "The destination denied access. Choose a writable local folder."
        case .stageFailed: "The private staging folder could not be prepared."
        case .toolFailed: "The image tool did not complete successfully."
        case .outputMismatch: "The observed image did not match the plan."
        case .interrupted: "The app stopped before the result could be verified."
        case .publicationUncertain: "The app could not confirm publication or record the final state."
        case .cancelled: "Job cancelled before dispatch."
        case .attachmentInUse:
            switch record.verb {
            case .convertImage, .repairVolume, .encryptCopy, .resizeImage, .verifyPartitionMap:
                "Eject the source image and check for other open disk images before continuing."
            case .attachReadOnly: "This image is attached. Check Disks before trying again."
            default: "Check that the original read-only image is attached with every volume unmounted."
            }
        case .checkerInconclusive:
            record.verb == .verifyPartitionMap ? "The partition map could not be verified. Check the image layout." : "The APFS checker could not establish a clean result."
        case .blockedByUnresolved: "An unresolved job is holding this disk. Check Activity before retrying."
        }
    }
}

func phase(_ phase: JobPhase, verb: StorageVerb) -> LocalizedStringKey {
    switch phase {
    case .queued: "Queued"
    case .staging: "Preparing"
    case .running:
        switch verb {
        case .renameVolume: "Renaming Volume"
        case .repairVolume: "Repairing Copy"
        case .resizeImage: "Growing Copy"
        case .convertImage: "Converting"
        case .eject: "Ejecting"
        case .unmount: "Unmounting"
        case .attachReadOnly: "Attaching"
        case .verifyAPFSContainer, .verifyWithoutSnapshots, .verifyPartitionMap: "Verifying"
        default: "Creating"
        }
    case .reconciling: "Checking Result"
    case .completed: "Completed"
    case .failed: "Failed"
    case .cancelled: "Cancelled"
    case .unresolved: "Unresolved"
    }
}

private func jobTitle(_ verb: StorageVerb) -> LocalizedStringKey {
    switch verb {
    case .verifyPartitionMap: "Verify Partition Map"
    case .verifyWithoutSnapshots: "Verify Without Snapshots"
    case .resizeImage: "Grow ASIF Copy"
    case .renameVolume: "Rename APFS Volume"
    case .repairVolume: "Repair APFS Copy"
    case .encryptCopy: "Encrypt Copy"
    case .createEncryptedImage: "Create Encrypted Image"
    case .convertImage: "Convert to RAW"
    case .eject: "Eject Disk Image"
    case .unmount: "Unmount Volume"
    case .attachReadOnly: "Attach Read-Only Image"
    case .verifyAPFSContainer: "Verify APFS Container"
    default: "Create Disk Image"
    }
}

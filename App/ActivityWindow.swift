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
    @State private var onlyUnfinished = false

    @State private var query = ""
    @State private var confirmClear = false

    private var visibleRecords: [JobRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return jobs.records.filter { record in
            if onlyUnfinished && record.phase.finished { return false }
            guard !needle.isEmpty else { return true }
            let fields: [String?] = [
                record.id.uuidString, jobs.targets[record.id], record.observation?.attachedDisk?.rawValue,
                record.verb.rawValue, record.phase.rawValue, String(localized: jobTitle(record.verb)),
                String(localized: phase(record.phase, verb: record.verb))
            ]
            return fields.contains { $0?.localizedCaseInsensitiveContains(needle) == true }
        }
    }

    private func filterBar(count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filter Jobs", text: $query)
                .textFieldStyle(.plain)
                .onExitCommand { query = "" }
                .accessibilityIdentifier("activity-filter")
            if !query.isEmpty {
                Button("Clear Filter", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .help("Clear Filter")
                Text(verbatim: "\(count) / \(jobs.records.count)")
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
                let records = visibleRecords
                VStack(spacing: 0) {
                    filterBar(count: records.count)
                    Divider()
                    if !records.isEmpty {
                        let active = records.contains { $0.phase.active && $0.phase != .queued }
                        TimelineView(.periodic(from: .now, by: active ? 1 : 30)) { context in
                            jobList(records, now: context.date)
                        }
                    } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        ContentUnavailableView("No Unfinished Jobs", systemImage: "checkmark.circle",
                                               description: Text("Every recorded job has finished."))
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
                .help("Recheck jobs whose outcome could not be observed.")
            }
            Toggle(isOn: $onlyUnfinished) {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
            .toggleStyle(.button)
            .accessibilityLabel("Unfinished Only")
            .help("Show only unfinished jobs")
            Button("Clear Finished Jobs", systemImage: "trash") { confirmClear = true }
                .disabled(!jobs.canPruneFinished)
                .help("Remove finished jobs from the Activity journal.")
            Button("Export Diagnostics…", systemImage: "square.and.arrow.up") {
                do {
                    diagnostics = Report(data: try JobDiagnostics.report(records: jobs.records, build: jobs.capabilities.build))
                } catch { reportFailed = true }
            }
            .disabled(jobs.records.isEmpty)
            .help("Preview and save a redacted report of every job.")
        }
        .sheet(item: $diagnostics) { report in
            DiagnosticsExport(data: report.data)
        }
        .alert("Couldn’t Prepare Diagnostics", isPresented: $reportFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check the jobs in Activity and try again.")
        }
        .alert("Clear finished jobs from all of Activity?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Finished Jobs", role: .destructive) {
                Task {
                    do { try await jobs.pruneFinished() }
                    catch { showingPruneFailure = true }
                }
            }
        } message: {
            Text("This includes hidden jobs. Removing creation records can prevent mounting those images here. Active and unresolved jobs are kept.")
        }
        .alert("Couldn’t Clear Finished Jobs", isPresented: $showingPruneFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check that the Activity journal is writable, then try again.")
        }
        .task { jobs.start() }
    }

    private func jobList(_ records: [JobRecord], now: Date) -> some View {
        List(records) { record in
            DisclosureGroup {
                ImageJobSummary(record: record)
                LabeledContent("Job", value: String(record.id.uuidString.prefix(8)))
                LabeledContent("Submitted",
                               value: record.started.formatted(date: .abbreviated, time: .standard))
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
                HStack(spacing: 10) {
                    Image(systemName: phaseSymbol(record.phase))
                        .font(.title3)
                        .frame(width: 24)
                        .foregroundStyle(record.phase.active ? Color.accentColor : Color.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(jobTitle(record.verb)).font(.headline)
                        if let name = jobs.targets[record.id] {
                            Text(name).lineLimit(1).foregroundStyle(.secondary)
                        } else if let disk = record.observation?.attachedDisk {
                            Text(disk.rawValue).monospaced().foregroundStyle(.secondary)
                        }
                        timing(record, now: now)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .help(record.started.formatted(date: .abbreviated, time: .standard))
                    }
                    Spacer()
                    if record.phase.active && record.phase != .queued {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                    Text(phase(record.phase, verb: record.verb)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The glyph carries the phase as a shape so the row still reads without
    /// colour; the phase word beside it stays the authority.
    private func phaseSymbol(_ phase: JobPhase) -> String {
        switch phase {
        case .queued: "clock"
        case .staging: "gearshape"
        case .running: "arrow.triangle.2.circlepath"
        case .reconciling: "magnifyingglass"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .cancelled: "slash.circle"
        case .unresolved: "exclamationmark.triangle.fill"
        }
    }

    @ViewBuilder
    private func timing(_ record: JobRecord, now: Date) -> some View {
        // The journal timestamps submission, including any time in the queue.
        switch record.phase {
        case .staging, .running, .reconciling:
            let elapsed = Duration.seconds(max(0, now.timeIntervalSince(record.started)))
            Text("Since submission: \(elapsed.formatted(.time(pattern: .hourMinuteSecond)))")
        case .queued:
            Text(Calendar.current.isDate(record.started, inSameDayAs: now)
                ? record.started.formatted(date: .omitted, time: .standard)
                : record.started.formatted(date: .abbreviated, time: .standard))
        default:
            Text("Submitted: \(RelativeAge(of: record.started).caption(now: now))")
        }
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
        case .invalidName: "The file name is too long. Choose a shorter name."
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

func phase(_ phase: JobPhase, verb: StorageVerb) -> LocalizedStringResource {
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

private func jobTitle(_ verb: StorageVerb) -> LocalizedStringResource {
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

/// Compact "2 min ago"-style ages in minute granularity with graceful
/// fallbacks: under an hour relative, today/yesterday with clock time, and
/// a standard absolute stamp beyond that.
private struct RelativeAge {
    let instant: Date

    init(of instant: Date) {
        self.instant = instant
    }

    func caption(now: Date) -> String {
        let difference = now.timeIntervalSince(instant)
        guard difference >= 0 else {
            return instant.formatted(date: .abbreviated, time: .standard)
        }
        if difference < 60 {
            return String(localized: "Just now")
        }
        if difference < 3_600 {
            let minutes = Int(difference / 60)
            return minutes == 1
                ? String(localized: "1 min ago")
                : String(localized: "\(minutes) min ago")
        }
        if difference < 86_400 {
            let hours = Int(difference / 3_600)
            return hours == 1
                ? String(localized: "1 hr ago")
                : String(localized: "\(hours) hrs ago")
        }
        let calendar = Calendar.current
        if calendar.isDate(instant, inSameDayAs: now) {
            return instant.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(instant, inSameDayAs: yesterday) {
            return String(localized: "Yesterday") + " " + instant.formatted(date: .omitted, time: .shortened)
        }
        return instant.formatted(date: .abbreviated, time: .shortened)
    }
}

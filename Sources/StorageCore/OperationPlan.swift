import Darwin
import Foundation
import OSLog

public struct FileIdentity: Codable, Sendable, Equatable {
    public let device: Int32
    public let inode: UInt64
    public let owner: UInt32

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        owner = info.st_uid
    }
}

public struct ImageCreationPlan: Identifiable, Sendable {
    public let id: UUID
    public let destination: URL
    public let directoryIdentity: FileIdentity
    public let volumeName: String
    public let requestedBytes: UInt64
    public let logicalBytes: UInt64
    public let format: ImageFormat
    public let filesystem: ImageFilesystem
    public let sourceImage: ImageAttachmentPlan?
    public let encrypted: Bool
    public let verb: StorageVerb

    public static func prepare(draft: ImageDraft, destination: URL,
                               capability: CapabilityContext, encrypted: Bool = false) throws -> Self {
        try draft.validateName()
        if encrypted {
            guard draft.filesystem == .apfs,
                  capability.status(for: .createEncryptedImage, target: draft.format.target) == .qualified else {
                throw DraftError.unqualifiedCombination
            }
        }
        guard capability.canCreate(draft.format, filesystem: draft.filesystem) else {
            throw DraftError.unqualifiedCombination
        }
        // The qualified image combination uses a whole number of 512-byte
        // sectors. Formatted images need room for their partition map and APFS.
        guard draft.filesystem.allowsImageSize(draft.alignedBytes) else { throw DraftError.sizeOutOfRange }
        let folder = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        guard destination.isFileURL, folder.isFileURL, !folder.path.utf8.contains(0),
              destination.pathExtension.lowercased() == draft.format.fileExtension,
              !destination.lastPathComponent.utf8.contains(0),
              destination.lastPathComponent.unicodeScalars.count <= ImageDraft.maximumFilenameCharacters else {
            throw DraftError.invalidDestination
        }
        let realDestination = folder.appending(path: destination.lastPathComponent)
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw DraftError.invalidDestination
        }
        return Self(id: UUID(), destination: realDestination, directoryIdentity: FileIdentity(info),
                    volumeName: draft.filesystem == .none ? "" : draft.volumeName, requestedBytes: draft.exactBytes, logicalBytes: draft.alignedBytes,
                    format: draft.format, filesystem: draft.filesystem, sourceImage: nil,
                    encrypted: encrypted, verb: encrypted ? .createEncryptedImage : .createImage)
    }

    public static func convertToRAW(source: URL, inspection: ImageFileInspection, destination: URL,
                                    capability: CapabilityContext) throws -> Self {
        try copy(source: source, inspection: inspection, destination: destination, capability: capability, operation: .convertImage)
    }

    /// All transforms consume a detached read-only input and exclusively
    /// publish a separate output. No in-place or replacement fallback.
    public static func copy(source: URL, inspection: ImageFileInspection, destination: URL,
                            capability: CapabilityContext, operation: StorageVerb, newSize: UInt64? = nil) throws -> Self {
        let input = try ImageAttachmentPlan.prepare(source: source, inspection: inspection, capability: capability)
        guard !input.encrypted,
              capability.status(for: operation, target: input.format.target) == .qualified else {
            throw DraftError.unqualifiedCombination
        }
        let outputFormat: ImageFormat
        let requested = newSize ?? input.logicalBytes
        switch operation {
        case .convertImage where input.format == .asif && newSize == nil:
            outputFormat = .raw
        case .encryptCopy where input.hasAPFS && newSize == nil:
            outputFormat = .asif
        case .resizeImage where input.format == .asif && input.hasAPFS:
            guard Self.permitsGrowth(from: input.logicalBytes, to: requested) else { throw DraftError.sizeOutOfRange }
            outputFormat = .asif
        case .repairVolume where input.hasAPFS && newSize == nil:
            outputFormat = .raw
        default:
            throw DraftError.unqualifiedCombination
        }
        if operation != .convertImage {
            guard inspection.metadata.isStandardAPFS(bytes: input.logicalBytes, name: input.volumeName) else {
                throw DraftError.unqualifiedCombination
            }
        }
        guard destination.isFileURL, destination.pathExtension.lowercased() == outputFormat.fileExtension,
              !destination.path.utf8.contains(0), !destination.lastPathComponent.isEmpty,
              destination.lastPathComponent.unicodeScalars.count <= ImageDraft.maximumFilenameCharacters else {
            throw DraftError.invalidDestination
        }
        let folder = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        let output = folder.appending(path: destination.lastPathComponent)
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw DraftError.invalidDestination }
        let directory = FileIdentity(info)
        guard lstat(output.path, &info) != 0, errno == ENOENT else { throw DraftError.invalidDestination }
        return Self(id: UUID(), destination: output, directoryIdentity: directory,
                    volumeName: input.volumeName ?? "", requestedBytes: requested, logicalBytes: requested,
                    format: outputFormat, filesystem: input.hasAPFS ? .apfs : .none,
                    sourceImage: input, encrypted: operation == .encryptCopy, verb: operation)
    }

    public static func permitsGrowth(from bytes: UInt64, to requested: UInt64) -> Bool {
        bytes >= 128_000_000 && requested > bytes && requested <= UInt64(Int64.max) && requested.isMultiple(of: 4096)
    }

    var resource: Int32 { directoryIdentity.device }
}

public enum JobPhase: String, Codable, Sendable, CaseIterable {
    case queued, staging, running, reconciling, completed, failed, cancelled, unresolved

    public var active: Bool {
        switch self {
        case .queued, .staging, .running, .reconciling: true
        default: false
        }
    }

    /// Terminal and safe to prune. Unresolved records are never finished:
    /// they hold a resource until the outcome is observed.
    public var finished: Bool {
        switch self {
        case .completed, .failed, .cancelled: true
        default: false
        }
    }
}

public enum JobResult: String, Codable, Sendable {
    case imageAccessFailed
    case verified, destinationChanged, destinationExists, noSpace, denied, stageFailed
    case busy, toolFailed, outputMismatch, interrupted, publicationUncertain, cancelled, blockedByUnresolved, attachmentInUse, checkerInconclusive, invalidName
}

public struct JobObservation: Codable, Sendable {
    public var logicalBytes: UInt64?
    public var fileLength: Int64?
    public var allocatedBytes: Int64?
    public var format: ImageFormat?
    public var encrypted: Bool?
    public var published: Bool?
    public var attachedDisk: DiskID?
    public var mountsUnchanged: Bool?
    public var removed: Bool?
    public var volumeMounted: Bool?
    public var checkerPassed: Bool?
    public var containerBytes: UInt64?
    public var partitionCount: Int?
    public var nameMatches: Bool?
    var createdVersion: FileVersion?
}

public struct JobRecord: Identifiable, Codable, Sendable {
    public let id: UUID
    public let verb: StorageVerb
    public let started: Date
    public let requestedBytes: UInt64
    public let plannedBytes: UInt64
    public let directoryIdentity: FileIdentity
    public var phase: JobPhase
    public var blockedBy: UUID?
    public var result: JobResult?
    public var observation: JobObservation?
    public var toolExit: Int32?
    public var toolSignal: Int32?
    public var toolTimedOut: Bool?
    public var toolOutputDiscarded: UInt64?
    var renameRecovery: RenameRecovery?
    var publicationRecovery: PublicationRecovery?
    var stagingRecovery: StagingRecovery?
    var managed: ManagedImage?
    var conversionSource: FileIdentity?
    var hasToolLease: Bool?
    public var survivingTool: Bool?
    public var systemError: Int32?
    var requestedMount: Bool?

    /// A finished creation job published this exact image file, unchanged
    /// since (same device, inode and timestamps). Any other record — including
    /// a creation of a different image — establishes nothing for this file.
    public func created(_ image: ImageFileInspection) -> Bool {
        (verb == .createImage || verb == .createEncryptedImage) && phase == .completed && observation?.published == true
            && observation?.createdVersion == image.version
    }

    var hosts: Set<Int32> {
        var devices: Set<Int32> = [directoryIdentity.device]
        if let conversionSource { devices.insert(conversionSource.device) }
        return devices
    }
}

public enum JournalError: Error {
    case invalid, full, persistenceFailed, unresolved
}

public actor OperationExecutor {
    private let logger = Logger(subsystem: "ch.lkm.Festplattenwerkstatt", category: "Operations")
    private let lock: JournalLock
    private let journal: URL
    private let capabilities: CapabilityContext
    private var records: [UUID: JobRecord]
    private var pending: [PendingOperation] = []
    private var activeReservations: [UUID: PendingOperation] = [:]
    private var reservedAliases: Set<Int32> = []
    private var confirmedGone: Set<UUID> = []
    private var managedImages: [UUID: ManagedImage] = [:]
    private var watchers: [UUID: AsyncStream<[JobRecord]>.Continuation] = [:]

    public init(journal: URL, capabilities: CapabilityContext) throws {
        lock = try JournalLock(folder: journal.deletingLastPathComponent())
        self.journal = journal
        self.capabilities = capabilities
        var all: [JobRecord] = []
        var file = stat()
        if lstat(journal.path, &file) == 0 {
            guard file.st_mode & S_IFMT == S_IFREG, file.st_size <= 512 * 1024, file.st_uid == getuid(), file.st_mode & 0o077 == 0 else {
                throw JournalError.invalid
            }
            all = try JSONDecoder().decode([JobRecord].self, from: Data(contentsOf: journal))
            guard all.count <= 512, Set(all.map(\.id)).count == all.count else { throw JournalError.invalid }
        } else if errno != ENOENT {
            throw JournalError.invalid
        }
        let hadActive = all.contains(where: { $0.phase.active })
        for index in all.indices where all[index].phase.active {
            // Dispatch requires the running record to be saved first. A
            // durable queued or preparing record never reached the tool.
            if all[index].phase == .queued || all[index].phase == .staging {
                all[index].phase = .cancelled
                all[index].result = .cancelled
            } else {
                all[index].phase = .unresolved
                all[index].result = .interrupted
            }
            all[index].blockedBy = nil
        }
        records = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        if hadActive { try Self.persist(all, to: journal) }
    }

    public func refreshAttachments() async {
        let tracked = records.values.filter { $0.verb == .attachReadOnly && $0.phase == .completed && $0.managed != nil }
        guard capabilities.supportsImageJobs, !tracked.isEmpty,
              let rows = try? await ImageAttachmentPlan.attachments() else { return }
        var changed = false
        for record in tracked {
            guard let image = record.managed, records[record.id]?.managed == image else { continue }
            let state = image.presence(in: rows)
            if state == .gone {
                if confirmedGone.insert(record.id).inserted { changed = true }
            } else if confirmedGone.remove(record.id) != nil { changed = true }
            var observed = state == .attached ? image : nil
            if let volume = image.mountedVolume, let row = rows.first(where: { $0.whole == image.disk }),
               row.mounts[volume] == nil {
                observed?.mountedVolume = nil
            }
            if managedImages[record.id] != observed {
                managedImages[record.id] = observed
                changed = true
            }
        }
        if changed { publish() }
    }

    public func reconcileInterruptions() async {
        await refreshAttachments()
        let interrupted = records.values.filter { $0.phase == .unresolved }
        for var record in interrupted {
            if record.hasToolLease == true {
                do {
                    _ = try JobLease(job: record.id, folder: journal.deletingLastPathComponent(), create: false)
                } catch JournalError.unresolved {
                    if record.survivingTool != true {
                        record.survivingTool = true
                        finalize(record)
                    }
                    continue
                } catch { continue }
                if record.survivingTool == true {
                    record.survivingTool = false
                    finalize(record)
                }
            }
            if let staging = record.stagingRecovery, record.hasToolLease == true,
               record.publicationRecovery == nil,
               let rows = try? await ImageAttachmentPlan.attachments(),
               staging.unpublished(job: record.id, directory: record.directoryIdentity, rows: rows),
               records[record.id]?.phase == .unresolved {
                record.phase = .failed
                // An observed nonzero exit is still a tool failure. Only a
                // missing verdict needs the interruption explanation.
                if record.result == nil || record.result == .publicationUncertain {
                    record.result = .interrupted
                }
                record.observation = JobObservation(published: false)
                record.stagingRecovery = nil
                finalize(record)
                continue
            }
            if record.verb == .renameVolume, let recovery = record.renameRecovery {
                let observed = await recovery.observe()
                guard records[record.id]?.phase == .unresolved else { continue }
                // No child can survive this in-process write. Without the
                // original mount, the outcome remains explicitly unknown.
                record.observation = observed
                record.phase = .failed
                record.result = .interrupted
                record.renameRecovery = nil
                finalize(record)
                continue
            }
            if record.verb == .verifyPartitionMap, records[record.id]?.phase == .unresolved {
                // This in-process check cannot leave a writer or a child behind.
                record.phase = .failed
                record.result = .checkerInconclusive
                finalize(record)
                continue
            }
            if record.verb == .attachReadOnly, record.managed == nil {
                // The tool is gone. An image it did attach would show as an
                // alias nobody accounts for, and the job then stays open.
                guard let rows = try? await ImageAttachmentPlan.attachments(),
                      ImageAttachmentPlan.accountsForEveryAlias(rows, managed: managedImages),
                      records[record.id]?.phase == .unresolved else { continue }
                record.phase = .failed
                finalize(record)
                continue
            }
            guard let managed = record.managed else { continue }
            switch record.verb {
            case .verifyAPFSContainer, .verifyWithoutSnapshots:
                guard record.hasToolLease == true, (try? await ImageVerifyPlan(attachment: managed)) != nil else { continue }
                // The mount state is observable even when the verdict was lost.
                record.observation = JobObservation(attachedDisk: managed.disk, mountsUnchanged: true)
                record.result = .checkerInconclusive
            case .unmount:
                guard let state = await ImageUnmountPlan.observe(managed) else { continue }
                record.observation = state
                record.result = .interrupted
            case .eject:
                let state = await ImageEjectPlan.observeRemoval(of: managed)
                guard state != .uncertain else { continue }
                record.observation = JobObservation(attachedDisk: managed.disk, removed: state == .gone)
                record.result = .interrupted
            default: continue
            }
            guard records[record.id]?.phase == .unresolved else { continue }
            record.phase = .failed
            finalize(record)
        }
        await reconcilePublishedImages()
    }

    public func reconcilePublishedImages() async {
        let interrupted = records.values.filter { $0.phase == .unresolved && $0.publicationRecovery != nil }
        for var record in interrupted {
            if record.hasToolLease == true {
                guard (try? JobLease(job: record.id, folder: journal.deletingLastPathComponent(), create: false)) != nil
                else { continue }
            }
            guard record.survivingTool != true, let probe = record.publicationRecovery,
                  let observed = await probe.observe(),
                  records[record.id]?.phase == .unresolved else { continue }
            record.phase = .completed
            record.result = .verified
            record.observation = observed
            record.publicationRecovery = nil
            finalize(record)
        }
    }

    public var hasActiveJobs: Bool { records.values.contains { $0.phase.active } }

    public func updates() -> AsyncStream<[JobRecord]> {
        let token = UUID()
        let (stream, observer) = AsyncStream<[JobRecord]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observer.onTermination = { [weak self] _ in Task { await self?.unsubscribe(token) } }
        watchers[token] = observer
        observer.yield(sorted)
        return stream
    }

    private func unsubscribe(_ token: UUID) { watchers[token] = nil }
    private var sorted: [JobRecord] { records.values.sorted { $0.started > $1.started } }

    private func store(_ record: JobRecord) throws {
        var next = records
        next[record.id] = record
        try Self.persist(Array(next.values), to: journal)
        records = next
        logger.info("Operation \(record.verb.rawValue, privacy: .public) entered \(record.phase.rawValue, privacy: .public)")
        publish()
    }

    private func publish() {
        for watcher in watchers.values { watcher.yield(sorted) }
    }

    private static func persist(_ records: [JobRecord], to url: URL) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_mode & 0o077 == 0, info.st_uid == getuid() else { throw JournalError.invalid }
        let data = try JSONEncoder().encode(records)
        guard data.count <= 512 * 1024 else { throw JournalError.full }
        let temporary = folder.appending(path: UUID().uuidString)
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw JournalError.persistenceFailed }
        defer { close(fd); unlink(temporary.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard rename(temporary.path, url.path) == 0 else { throw JournalError.persistenceFailed }
        let dir = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dir >= 0 else { throw JournalError.persistenceFailed }
        defer { close(dir) }
        guard fsync(dir) == 0 else { throw JournalError.persistenceFailed }
    }

    @discardableResult
    public func submit(_ plan: ImageCreationPlan, passphrase: ImagePassphrase? = nil) throws -> JobRecord {
        if let existing = records[plan.id] { return existing }
        guard plan.encrypted == (passphrase != nil),
              capabilities.status(for: plan.verb, target: plan.sourceImage?.format.target ?? plan.format.target) == .qualified,
              capabilities.canCreate(plan.format, filesystem: plan.filesystem) else {
            throw DraftError.unqualifiedCombination
        }
        return try enqueue(.create(plan, passphrase), requested: plan.requestedBytes, expected: plan.logicalBytes)
    }

    @discardableResult
    public func submit(_ plan: ImageAttachmentPlan, passphrase: ImagePassphrase? = nil) throws -> JobRecord {
        if let existing = records[plan.id] { return existing }
        guard capabilities.supportsImageJobs, plan.encrypted == (passphrase != nil),
              !plan.encrypted || capabilities.status(for: .openEncryptedImage, target: plan.format.target) == .qualified,
              capabilities.status(for: .attachReadOnly, target: plan.format.target) == .qualified else {
            throw DraftError.unqualifiedCombination
        }
        if let basic = plan.basicFilesystem {
            guard capabilities.canCreate(plan.format, filesystem: basic), !plan.mountReadOnly else {
                throw DraftError.unqualifiedCombination
            }
        }
        if plan.mountReadOnly {
            guard plan.hasAPFS, capabilities.status(for: .mount, target: plan.format.target) == .qualified,
                  capabilities.status(for: .unmount, target: plan.format.target) == .qualified,
                  records.values.contains(where: {
                      ($0.verb == .createImage || $0.verb == .createEncryptedImage) && $0.phase == .completed && $0.observation?.published == true
                          && $0.observation?.createdVersion == plan.version
                  }) else { throw ReadError.unavailable }
        }
        return try enqueue(.attach(plan, passphrase), requested: plan.logicalBytes, expected: plan.logicalBytes)
    }

    public func prepareUnmount(attachmentJob: UUID) async throws -> ImageUnmountPlan {
        guard let image = managedImages[attachmentJob], image.mountedVolume != nil,
              capabilities.status(for: .unmount, target: image.format.target) == .qualified else {
            throw ReadError.unavailable
        }
        return try await ImageUnmountPlan(attachment: image, job: attachmentJob)
    }

    @discardableResult
    public func submit(_ plan: ImageUnmountPlan) throws -> JobRecord {
        if let existing = records[plan.id] { return existing }
        guard managedImages[plan.attachmentJob] == plan.attachment,
              capabilities.status(for: .unmount, target: plan.attachment.format.target) == .qualified else {
            throw ReadError.unavailable
        }
        return try enqueue(.unmount(plan), requested: plan.attachment.logicalBytes, expected: plan.attachment.logicalBytes)
    }

    public func prepareEject(attachmentJob: UUID) async throws -> ImageEjectPlan {
        guard capabilities.supportsImageJobs, let attachment = managedImages[attachmentJob],
              attachment.basicFilesystem.map({ capabilities.canCreate(attachment.format, filesystem: $0) }) ?? true,
              capabilities.status(for: .eject, target: attachment.format.target) == .qualified else { throw ReadError.unavailable }
        return try await ImageEjectPlan(attachment: attachment, job: attachmentJob)
    }

    @discardableResult
    public func submit(_ plan: ImageEjectPlan) throws -> JobRecord {
        if let existing = records[plan.id] { return existing }
        guard capabilities.supportsImageJobs, capabilities.status(for: .eject, target: plan.attachment.format.target) == .qualified,
              plan.attachment.basicFilesystem.map({ capabilities.canCreate(plan.attachment.format, filesystem: $0) }) ?? true,
              managedImages[plan.attachmentJob] == plan.attachment else { throw ReadError.unavailable }
        return try enqueue(.eject(plan), requested: plan.attachment.logicalBytes, expected: plan.attachment.logicalBytes)
    }

    @discardableResult
    public func submit(_ plan: ImageRenamePlan) throws -> JobRecord {
        if let record = records[plan.id] { return record }
        guard capabilities.access == .developmentQualification,
              capabilities.status(for: .renameVolume, target: .localASIF) == .qualified else {
            throw DraftError.unqualifiedCombination
        }
        return try enqueue(.rename(plan), requested: plan.binding.bytes, expected: plan.binding.bytes)
    }

    @discardableResult
    public func submit(_ plan: ImageMapPlan) throws -> JobRecord {
        if let record = records[plan.id] { return record }
        guard capabilities.status(for: .verifyPartitionMap, target: plan.image.format.target) == .qualified else {
            throw DraftError.unqualifiedCombination
        }
        return try enqueue(.map(plan), requested: plan.image.logicalBytes, expected: plan.image.logicalBytes)
    }

    public func prepareVerify(attachmentJob: UUID, skipSnapshots: Bool = false) async throws -> ImageVerifyPlan {
        guard records[attachmentJob]?.phase == .completed, capabilities.supportsImageJobs,
              let attachment = managedImages[attachmentJob], attachment.hasAPFS,
              capabilities.status(for: skipSnapshots ? .verifyWithoutSnapshots : .verifyAPFSContainer, target: attachment.format.target) == .qualified else { throw ReadError.unavailable }
        return try await ImageVerifyPlan(attachment: attachment, skipSnapshots: skipSnapshots)
    }

    @discardableResult
    public func submit(_ plan: ImageVerifyPlan) throws -> JobRecord {
        if let existing = records[plan.id] { return existing }
        guard capabilities.status(for: plan.verb, target: plan.attachment.format.target) == .qualified,
              capabilities.supportsImageJobs, managedImages.values.contains(plan.attachment) else {
            throw ReadError.unavailable
        }
        return try enqueue(.verify(plan), requested: plan.attachment.logicalBytes,
                           expected: plan.attachment.logicalBytes)
    }

    private func enqueue(_ operation: PendingOperation, requested: UInt64, expected: UInt64) throws -> JobRecord {
        guard !records.values.contains(where: { record in
            record.phase == .unresolved && !operation.hosts.isDisjoint(with: record.hosts)
        })
        else { throw JournalError.unresolved }
        guard records.count < 512 else { throw JournalError.full }
        let blockers = (Array(activeReservations.values) + pending).filter { operation.conflicts(with: $0) }
        let blocker = blockers.compactMap { records[$0.id] }.min { $0.started < $1.started }?.id
        let record = JobRecord(id: operation.id, verb: operation.verb, started: Date(),
                               requestedBytes: requested, plannedBytes: expected,
                               directoryIdentity: operation.resource, phase: .queued, blockedBy: blocker,
                               conversionSource: operation.conversionSource)
        try store(record)
        pending.append(operation)
        schedule()
        return records[record.id] ?? record
    }

    public func cancel(_ id: UUID) throws {
        guard var record = records[id], record.phase == .queued else { return }
        record.phase = .cancelled
        record.result = .cancelled
        record.blockedBy = nil
        try store(record)
        pending.removeAll { $0.id == id }
        schedule()
    }

    private func isPrunable(_ record: JobRecord) -> Bool {
        guard record.phase.finished, managedImages[record.id] == nil, activeReservations[record.id] == nil else {
            return false
        }
        if record.verb == .attachReadOnly, record.managed != nil { return confirmedGone.contains(record.id) }
        return true
    }

    public func activity() -> (records: [JobRecord], canPrune: Bool, attachments: [UUID: ManagedImage]) {
        (sorted, records.values.contains(where: isPrunable), managedImages)
    }

    /// Drop finished records so the bounded journal cannot fill and start
    /// refusing new work. Unresolved jobs are kept for recovery, and a
    /// completed read-only attachment is kept while its image is still managed
    /// so a scoped Verify can still be prepared from it.
    @discardableResult
    public func pruneFinished() throws -> [UUID] {
        let removable = records.values.filter(isPrunable).map(\.id)
        guard !removable.isEmpty else { return [] }
        var next = records
        for id in removable { next[id] = nil }
        try Self.persist(Array(next.values), to: journal)
        records = next
        for id in removable {
            confirmedGone.remove(id)
            unlink(JobLease.file(for: id, in: journal.deletingLastPathComponent()).path)
        }
        publish()
        return removable
    }

    private func schedule() {
        var earlier: [PendingOperation] = []
        for operation in pending {
            let blocker = activeReservations.values.first { operation.conflicts(with: $0) }
                ?? earlier.first { operation.conflicts(with: $0) }
            if let blocker {
                if var record = records[operation.id], record.blockedBy != blocker.id {
                    record.blockedBy = blocker.id
                    // Recompute waiting information when the previous holder exits.
                    try? store(record)
                }
                earlier.append(operation)
                continue
            }
            activeReservations[operation.id] = operation
            Task {
                switch operation {
                case let .create(plan, secret): await execute(plan, passphrase: secret)
                case let .attach(plan, secret): await executeAttachment(plan, passphrase: secret)
                case let .verify(plan): await executeVerify(plan)
                case let .rename(plan): await executeRename(plan)
                case let .map(plan): await executeMap(plan)
                case let .eject(plan): await executeEject(plan)
                case let .unmount(plan): await executeUnmount(plan)
                }
            }
        }
        pending = earlier
    }

    private func executeUnmount(_ plan: ImageUnmountPlan) async {
        guard var record = records[plan.id] else { return }
        defer { releaseResource(plan.attachment.source.device, after: plan.id) }
        guard record.phase == .queued else { return }
        var dispatched = false
        do {
            guard managedImages[plan.attachmentJob] == plan.attachment else {
                throw TransactionFailure(result: .destinationChanged)
            }
            record.phase = .running
            record.blockedBy = nil
            record.managed = plan.attachment
            try store(record)
            let assertion = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Unmounting a disk image volume")
            defer { ProcessInfo.processInfo.endActivity(assertion) }
            let status = try await plan.dispatch()
            dispatched = true
            record.systemError = status
            record.phase = .reconciling
            try store(record)
            record.observation = await ImageUnmountPlan.observe(plan.attachment)
            let mounted = record.observation?.volumeMounted
            if mounted == false && status == 0 {
                record.phase = .completed
                record.result = .verified
            } else {
                record.phase = record.observation == nil ? .unresolved : .failed
                switch status {
                case EBUSY: record.result = .busy
                case EPERM, EACCES: record.result = .denied
                default: record.result = .outputMismatch
                }
            }
            await refreshAttachments()
        } catch {
            record.phase = dispatched ? .unresolved : .failed
            record.result = (error as? TransactionFailure)?.result ?? .outputMismatch
        }
        finalize(record)
    }

    private func executeEject(_ plan: ImageEjectPlan) async {
        guard var record = records[plan.id] else { return }
        defer { releaseResource(plan.attachment.source.device, after: plan.id) }
        guard record.phase == .queued else { return }
        var dispatched = false
        do {
            guard managedImages[plan.attachmentJob] == plan.attachment else {
                throw TransactionFailure(result: .destinationChanged)
            }
            record.phase = .running
            record.blockedBy = nil
            record.managed = plan.attachment
            try store(record)
            let assertion = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Ejecting a disk image")
            defer { ProcessInfo.processInfo.endActivity(assertion) }
            let status = try await plan.dispatch()
            dispatched = true
            record.systemError = status
            record.phase = .reconciling
            try store(record)
            let state = await ImageEjectPlan.observeRemoval(of: plan.attachment)
            record.observation = JobObservation(attachedDisk: plan.attachment.disk,
                                                removed: state == .uncertain ? nil : state == .gone)
            if state == .gone {
                managedImages[plan.attachmentJob] = nil
                confirmedGone.insert(plan.attachmentJob)
                record.phase = status == 0 ? .completed : .failed
                record.result = status == 0 ? .verified : .outputMismatch
            } else if state == .attached {
                record.phase = .failed
                record.result = status == EBUSY ? .busy : .outputMismatch
            } else {
                record.phase = .unresolved
                record.result = .outputMismatch
            }
        } catch {
            record.phase = dispatched ? .unresolved : .failed
            record.result = (error as? TransactionFailure)?.result ?? .outputMismatch
        }
        finalize(record)
    }

    private func executeRename(_ plan: ImageRenamePlan) async {
        guard var record = records[plan.id] else { return }
        defer { releaseResource(plan.binding.image.device, after: plan.id) }
        guard record.phase == .queued else { return }
        let recovery = RenameRecovery(binding: plan.binding, newName: plan.newName)
        do {
            record.phase = .running
            record.blockedBy = nil
            record.renameRecovery = recovery
            try store(record)
            let status = try await plan.dispatch()
            record.systemError = status
            record.phase = .reconciling
            try? store(record)
            record.observation = await recovery.observe()
            let verified = status == 0 && record.observation?.nameMatches == true
            record.result = verified ? .verified : status == EACCES || status == EPERM ? .denied : .outputMismatch
            record.phase = verified ? .completed : record.observation == nil ? .unresolved : .failed
        } catch {
            record.phase = .failed
            record.result = error is JournalError ? .stageFailed : .destinationChanged
        }
        if record.phase != .unresolved { record.renameRecovery = nil }
        finalize(record)
    }

    private func executeMap(_ plan: ImageMapPlan) async {
        guard var record = records[plan.id] else { return }
        let input = plan.image
        defer { releaseResource(input.identity.device, after: plan.id) }
        guard record.phase == .queued else { return }
        do {
            record.phase = .running
            record.blockedBy = nil
            try store(record)
            let assertion = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Checking a partition map")
            defer { ProcessInfo.processInfo.endActivity(assertion) }
            let fd = try input.openSource()
            defer { close(fd) }
            try ImageAttachmentPlan.requireDetached(input.identity, path: input.source.path,
                                                    rows: await ImageAttachmentPlan.attachments(), managed: managedImages)
            try await plan.check(fd)
            try ImageAttachmentPlan.requireDetached(input.identity, path: input.source.path,
                                                    rows: await ImageAttachmentPlan.attachments(), managed: managedImages)
            try input.validate(fd)
            record.observation = JobObservation(logicalBytes: input.logicalBytes, format: .raw, partitionCount: 1)
            record.phase = .completed
            record.result = .verified
        } catch {
            record.phase = .failed
            record.result = (error as? TransactionFailure)?.result ?? .checkerInconclusive
        }
        finalize(record)
    }

    private func executeVerify(_ plan: ImageVerifyPlan) async {
        guard var record = records[plan.id] else { return }
        defer { releaseResource(plan.attachment.source.device, after: plan.id) }
        guard record.phase == .queued else { return }
        var dispatched = false
        do {
            record.phase = .staging
            record.blockedBy = nil
            try store(record)
            try await plan.validate()
            let lease = try JobLease(job: plan.id, folder: journal.deletingLastPathComponent(), create: true)
            record.hasToolLease = true
            record.managed = plan.attachment
            record.phase = .running
            try store(record)
            #if DEBUG
            if let value = ProcessInfo.processInfo.environment["FPW_TEST_VERIFY_DELAY"],
               let seconds = Int(value), (1...15).contains(seconds) {
                try await Task.sleep(for: .seconds(seconds))
                try await plan.validate()
            }
            #endif
            let fd = try plan.openStore()
            defer { close(fd) }
            let assertion = ProcessInfo.processInfo.beginActivity(options: .userInitiated,
                                                                  reason: "Verifying an APFS container")
            defer { ProcessInfo.processInfo.endActivity(assertion) }
            dispatched = true
            let tool = await plan.run(fd, lease: lease)
            record.toolExit = tool.exitCode
            record.toolSignal = tool.signal
            record.toolTimedOut = tool.timedOut
            record.toolOutputDiscarded = tool.discardedStdout + tool.discardedStderr
            record.phase = .reconciling
            try store(record)
            do {
                try await plan.validate()
                record.observation = JobObservation(attachedDisk: plan.disk, mountsUnchanged: true)
                record.phase = tool.succeeded ? .completed : .failed
                record.result = tool.succeeded ? .verified : .checkerInconclusive
            } catch {
                record.observation = JobObservation(attachedDisk: plan.disk)
                record.phase = .unresolved
                record.result = .outputMismatch
            }
        } catch {
            record.phase = dispatched ? .unresolved : .failed
            record.result = (error as? TransactionFailure)?.result ?? .outputMismatch
        }
        finalize(record)
    }

    private func executeAttachment(_ plan: ImageAttachmentPlan, passphrase: ImagePassphrase?) async {
        guard var record = records[plan.id] else { return }
        defer {
            releaseResource(plan.identity.device, after: plan.id)
        }
        guard record.phase == .queued else { return }
        var dispatched = false
        do {
            record.phase = .staging
            record.blockedBy = nil
            try store(record)
            await refreshAttachments()
            guard !managedImages.values.contains(where: { $0.source == plan.identity }) else {
                throw TransactionFailure(result: .attachmentInUse)
            }
            let fd = try plan.openSource()
            defer { close(fd) }
            if plan.mountReadOnly {
                try ImageAttachmentPlan.requireDetached(plan.identity, path: plan.source.path,
                                                        rows: await ImageAttachmentPlan.attachments(), managed: managedImages)
            }
            let alias: Int32
            do { alias = try await plan.freshAlias(fd, passphrase: passphrase) }
            catch where plan.encrypted { throw TransactionFailure(result: .imageAccessFailed) }
            guard reservedAliases.insert(alias).inserted else { throw ReadError.unavailable }
            defer { reservedAliases.remove(alias) }
            let lease = try JobLease(job: plan.id, folder: journal.deletingLastPathComponent(), create: true)
            record.hasToolLease = true
            record.phase = .running
            record.requestedMount = plan.mountReadOnly
            try store(record)
            try plan.validate(fd)
            let assertion = ProcessInfo.processInfo.beginActivity(options: .userInitiated,
                                                                  reason: "Attaching a disk image")
            defer { ProcessInfo.processInfo.endActivity(assertion) }
            dispatched = true
            let tool = await plan.attach(fd, alias: alias, lease: lease, passphrase: passphrase)
            record.toolExit = tool.exitCode
            record.toolSignal = tool.signal
            record.toolTimedOut = tool.timedOut
            record.toolOutputDiscarded = tool.discardedStdout + tool.discardedStderr
            record.phase = .reconciling
            try store(record)
            if !tool.succeeded, let rows = try? await ImageAttachmentPlan.attachments(),
               ImageAttachmentPlan.attachedNothing(tool, alias: alias, rows: rows) {
                record.phase = .failed
                record.result = .toolFailed
                finalize(record)
                return
            }
            let (observation, attachment) = try await plan.observe(tool, alias: alias)
            record.observation = observation
            record.managed = attachment
            managedImages[plan.id] = attachment
            record.phase = .completed
            record.result = .verified
        } catch let error as TransactionFailure {
            record.observation = error.observation
            record.phase = dispatched || error.unresolved ? .unresolved : .failed
            record.result = error.result
        } catch {
            record.phase = dispatched ? .unresolved : .failed
            record.result = dispatched ? .outputMismatch : .stageFailed
        }
        finalize(record)
    }

    private func execute(_ plan: ImageCreationPlan, passphrase: ImagePassphrase?) async {
        guard var record = records[plan.id] else { return }
        defer {
            releaseResource(plan.resource, after: plan.id)
        }
        guard record.phase == .queued else { return }
        let transaction: ImageCreationTransaction
        var sourceFD: Int32?
        defer { if let sourceFD { close(sourceFD) } }
        do {
            record.phase = .staging
            record.blockedBy = nil
            try store(record)
            if let source = plan.sourceImage {
                await refreshAttachments()
                guard !managedImages.values.contains(where: { $0.source == source.identity }) else {
                    throw TransactionFailure(result: .attachmentInUse)
                }
                sourceFD = try source.openSource()
            }
            transaction = try ImageCreationTransaction(plan: plan)
        } catch {
            record.phase = .failed
            record.result = (error as? TransactionFailure)?.result ?? .stageFailed
            finalize(record)
            return
        }
        defer { transaction.closeDescriptors() }
        let lease: JobLease
        do {
            lease = try JobLease(job: plan.id, folder: journal.deletingLastPathComponent(), create: true)
            record.hasToolLease = true
            record.phase = .running
            record.stagingRecovery = transaction.recovery
            try store(record)
            if let source = plan.sourceImage {
                let rows = try await ImageAttachmentPlan.attachments()
                try ImageAttachmentPlan.requireDetached(source.identity, path: source.source.path, rows: rows,
                                                        managed: managedImages)
            }
            try transaction.validateDispatch()
            if let sourceFD { try plan.sourceImage?.validate(sourceFD) }
        } catch {
            transaction.cleanupEmptyStage()
            record.stagingRecovery = nil
            record.phase = .failed
            record.result = (error as? TransactionFailure)?.result ?? .stageFailed
            finalize(record)
            return
        }
        let assertion = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Creating a disk image"
        )
        defer { ProcessInfo.processInfo.endActivity(assertion) }
        var reply: ToolResult
        if let sourceFD {
            let child: Int32 = sourceFD == 64 ? 65 : 64
            reply = await transaction.convert(alias: child).run(inheriting: sourceFD, as: child, lease: lease, passphrase: passphrase)
        } else {
            reply = await transaction.create().run(lease: lease, passphrase: passphrase)
        }
        var transformed: FileIdentity?
        if reply.succeeded, plan.verb == .resizeImage || plan.verb == .repairVolume {
            do {
                guard let source = plan.sourceImage, let sourceFD else { throw ReadError.unavailable }
                try source.validate(sourceFD)
                let outcome = try await transaction.transform(reply, lease: lease)
                transformed = outcome.identity
                reply = outcome.tool
                record.observation = outcome.observation
            } catch {
                record.phase = .unresolved
                let failure = error as? TransactionFailure
                record.observation = failure?.observation ?? JobObservation(published: false)
                record.result = failure?.result ?? .outputMismatch
                finalize(record)
                return
            }
        }
        record.toolExit = reply.exitCode
        record.toolSignal = reply.signal
        record.toolTimedOut = reply.timedOut
        record.toolOutputDiscarded = reply.discardedStdout + reply.discardedStderr
        record.phase = .reconciling
        do {
            try store(record)
            if let source = plan.sourceImage {
                let rows = try await ImageAttachmentPlan.attachments()
                do {
                    try ImageAttachmentPlan.requireDetached(source.identity, path: source.source.path, rows: rows,
                                                            managed: managedImages)
                } catch {
                    throw TransactionFailure(result: .attachmentInUse, unresolved: true)
                }
            }
            let result = try await transaction.reconcile(reply, passphrase: passphrase, prior: record.observation, observedStage: transformed) { checkpoint in
                if let sourceFD {
                    do { try plan.sourceImage?.validate(sourceFD) }
                    catch { throw TransactionFailure(result: .destinationChanged, unresolved: true) }
                }
                record.stagingRecovery = nil
                record.publicationRecovery = checkpoint
                try store(record)
            }
            record.publicationRecovery = nil
            record.observation = result
            record.phase = .completed
            record.result = .verified
        } catch let failure as TransactionFailure {
            record.observation = failure.observation
            record.phase = failure.unresolved ? .unresolved : .failed
            record.result = failure.result
        } catch {
            record.phase = .unresolved
            record.result = .publicationUncertain
        }
        finalize(record)
    }

    private func releaseResource(_ resource: Int32, after id: UUID) {
        if records[id]?.phase == .unresolved {
            let held = records[id]?.hosts ?? [resource]
            let blocked = records.values.filter { $0.phase == .queued && !$0.hosts.isDisjoint(with: held) }
            for var item in blocked {
                item.phase = .failed
                item.blockedBy = nil
                item.result = .blockedByUnresolved
                finalize(item)
                pending.removeAll { $0.id == item.id }
            }
        }
        activeReservations[id] = nil
        schedule()
        publish()
    }

    private func finalize(_ record: JobRecord) {
        do {
            try store(record)
        } catch {
            var unknown = record
            unknown.phase = .unresolved
            unknown.result = .publicationUncertain
            records[unknown.id] = unknown
            publish()
        }
    }
}

private enum PendingOperation {
    case create(ImageCreationPlan, ImagePassphrase?)
    case attach(ImageAttachmentPlan, ImagePassphrase?)
    case verify(ImageVerifyPlan)
    case rename(ImageRenamePlan)
    case map(ImageMapPlan)
    case eject(ImageEjectPlan)
    case unmount(ImageUnmountPlan)

    var id: UUID {
        switch self {
        case let .create(plan, _): plan.id
        case let .attach(plan, _): plan.id
        case let .verify(plan): plan.id
        case let .rename(plan): plan.id
        case let .map(plan): plan.id
        case let .eject(plan): plan.id
        case let .unmount(plan): plan.id
        }
    }

    var resource: FileIdentity {
        switch self {
        case let .create(plan, _): plan.directoryIdentity
        case let .attach(plan, _): plan.identity
        case let .verify(plan): plan.attachment.source
        case let .rename(plan): plan.binding.image
        case let .map(plan): plan.image.identity
        case let .eject(plan): plan.attachment.source
        case let .unmount(plan): plan.attachment.source
        }
    }

    var conversionSource: FileIdentity? {
        if case let .rename(plan) = self { return plan.binding.root }
        guard case let .create(plan, _) = self else { return nil }
        return plan.sourceImage?.identity
    }

    var hosts: Set<Int32> {
        var devices: Set<Int32> = [resource.device]
        if let conversionSource { devices.insert(conversionSource.device) }
        return devices
    }

    func conflicts(with other: Self) -> Bool {
        guard !hosts.isDisjoint(with: other.hosts) else { return false }
        // Creation reserves the destination filesystem. Read-only attach and
        // Verify can share a host while serializing work on the same source.
        if case .rename = self { return true }
        if case .rename = other { return true }
        if case .create = self { return true }
        if case .create = other { return true }
        return resource == other.resource
    }

    var verb: StorageVerb {
        switch self {
        case let .create(plan, _): plan.verb
        case .attach: .attachReadOnly
        case let .verify(plan): plan.verb
        case .rename: .renameVolume
        case .map: .verifyPartitionMap
        case .eject: .eject
        case .unmount: .unmount
        }
    }
}

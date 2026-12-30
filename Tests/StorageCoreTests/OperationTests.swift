import Foundation
import Testing
@testable import StorageCore

struct OperationTests {
    let capability = CapabilityContext(build: "26A434", access: .developmentQualification)

    private func makeFolder() throws -> URL {
        let path = URL.temporaryDirectory.appending(path: "FPW-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return path
    }

    @Test func destinationReplacementAndExistingFileAreRefused() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let targetDirectory = folder.appending(path: "target")
        try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: false)
        let target = targetDirectory.appending(path: "image.asif")
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: target, capability: capability)
        let sentinel = Data("existing output".utf8)
        try sentinel.write(to: target)
        do {
            let unexpected = try ImageCreationTransaction(plan: plan)
            unexpected.cleanupEmptyStage()
            unexpected.closeDescriptors()
            Issue.record("Existing destination was accepted")
        } catch let error as TransactionFailure {
            #expect(error.result == .destinationExists)
        }
        #expect(try Data(contentsOf: target) == sentinel)

        try FileManager.default.moveItem(at: targetDirectory, to: folder.appending(path: "retired"))
        try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: false)
        do {
            let unexpected = try ImageCreationTransaction(plan: plan)
            unexpected.cleanupEmptyStage()
            unexpected.closeDescriptors()
            Issue.record("Replaced destination directory was accepted")
        } catch let error as TransactionFailure {
            #expect(error.result == .destinationChanged)
        }
    }

    @Test func overlongDestinationNamesAreRejectedBeforeStaging() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let suffix = ".asif"
        let boundary = String(repeating: "a", count: ImageDraft.maximumFilenameCharacters - suffix.unicodeScalars.count) + suffix
        #expect(boundary.unicodeScalars.count == ImageDraft.maximumFilenameCharacters)
        let accepted = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: folder.appending(path: boundary),
                                                     capability: capability)
        #expect(accepted.destination.lastPathComponent.unicodeScalars.count == ImageDraft.maximumFilenameCharacters)
        let tooLong = String(repeating: "a", count: ImageDraft.maximumFilenameCharacters - suffix.unicodeScalars.count + 1) + suffix
        #expect(tooLong.unicodeScalars.count == ImageDraft.maximumFilenameCharacters + 1)
        #expect(throws: DraftError.invalidDestination) {
            try ImageCreationPlan.prepare(draft: ImageDraft(), destination: folder.appending(path: tooLong),
                                          capability: capability)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: tooLong).path))
        let multibyte = String(repeating: "ä", count: 100) + suffix
        let wide = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: folder.appending(path: multibyte),
                                                 capability: capability)
        #expect(wide.destination.lastPathComponent.unicodeScalars.count <= ImageDraft.maximumFilenameCharacters)
        #expect(wide.destination.lastPathComponent.utf8.count > ImageDraft.maximumFilenameCharacters)
    }

    @Test func interruptedJournalIsDisplayedAndNeverDispatched() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = folder.appending(path: "Operations.json")
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: folder.appending(path: "image.asif"),
                                                 capability: capability)
        let record = JobRecord(id: plan.id, verb: .createImage, started: Date(),
                               requestedBytes: plan.requestedBytes, plannedBytes: plan.logicalBytes,
                               directoryIdentity: plan.directoryIdentity, phase: .running)
        let queuedPlan = try ImageCreationPlan.prepare(
            draft: ImageDraft(), destination: folder.appending(path: "queued.asif"), capability: capability
        )
        let queued = JobRecord(id: queuedPlan.id, verb: .createImage, started: Date(),
                               requestedBytes: queuedPlan.requestedBytes, plannedBytes: queuedPlan.logicalBytes,
                               directoryIdentity: queuedPlan.directoryIdentity, phase: .queued, blockedBy: record.id)
        try JSONEncoder().encode([record, queued]).write(to: journal)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        var stream = await executor.updates().makeAsyncIterator()
        let recovered = try #require(await stream.next())
        #expect(recovered.first { $0.id == record.id }?.phase == .unresolved)
        let cancelled = try #require(recovered.first { $0.id == queued.id })
        #expect(cancelled.phase == .cancelled)
        #expect(cancelled.result == .cancelled)
        #expect(cancelled.blockedBy == nil)
        #expect(await !executor.hasActiveJobs)
        let persisted = try JSONDecoder().decode([JobRecord].self, from: Data(contentsOf: journal))
        #expect(persisted.first { $0.id == queued.id }?.phase == .cancelled)
        #expect(persisted.first { $0.id == record.id }?.phase == .unresolved)
        #expect(try await executor.submit(plan).result == .interrupted)
        #expect(try await executor.submit(queuedPlan).result == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: plan.destination.path))
        #expect(!FileManager.default.fileExists(atPath: queuedPlan.destination.path))
        #expect(throws: JournalError.self) {
            _ = try OperationExecutor(journal: journal, capabilities: capability)
        }
    }

    @Test func diagnosticsExcludePrivateRecoveryState() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "private-witness.asif")
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: destination, capability: capability)
        let record = JobRecord(id: plan.id, verb: .createImage, started: Date(),
                               requestedBytes: plan.requestedBytes, plannedBytes: plan.logicalBytes,
                               directoryIdentity: plan.directoryIdentity, phase: .unresolved,
                               publicationRecovery: PublicationRecovery(destination: destination,
                                                                        publishedIdentity: plan.directoryIdentity,
                                                                        logicalBytes: plan.logicalBytes))
        var example = record
        example.observation = JobObservation(attachedDisk: DiskID("disk521"), mountsUnchanged: true, removed: false)
        example.systemError = EBUSY
        let report = String(decoding: try JobDiagnostics.report(records: [example], build: "26A434"), as: UTF8.self)
        #expect(report.contains("removalConfirmed"))
        #expect(report.contains("checkedVolumesStayedUnmounted"))
        #expect(report.contains("systemError"))
        #expect(!report.contains("disk521"))
        #expect(report.contains("createImage"))
        #expect(report.contains("unresolved"))
        #expect(!report.contains("private-witness"))
        #expect(!report.contains(plan.id.uuidString))
        #expect(!report.contains("inode"))
    }

    @Test func aCutShortAttachReleasesItsVolumeOnceNothingIsAttached() async throws {
        guard getuid() != 0 else { return }
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        // Creating anything here is refused before a tool runs.
        let locked = root.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o500])
        let next = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: locked.appending(path: "next.asif"),
                                                 capability: capability)
        // What the app leaves behind when it stops while the tool attaches an image.
        let attach = JobRecord(id: UUID(), verb: .attachReadOnly, started: Date(), requestedBytes: next.requestedBytes,
                               plannedBytes: next.logicalBytes, directoryIdentity: next.directoryIdentity,
                               phase: .reconciling, hasToolLease: true)
        _ = try JobLease(job: attach.id, folder: root, create: true)
        let journal = root.appending(path: "Operations.json")
        try JSONEncoder().encode([attach]).write(to: journal)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        await #expect(throws: JournalError.self) { try await executor.submit(next) }

        await executor.reconcileInterruptions()
        let closed = await executor.activity().records.first { $0.id == attach.id }
        #expect(closed?.phase == .failed)
        #expect(closed?.result == .interrupted)

        let updates = await executor.updates()
        try await executor.submit(next)
        for await batch in updates {
            if let record = batch.first(where: { $0.id == next.id }), !record.phase.active {
                #expect(record.result == .denied)
                break
            }
        }
    }

    @Test func anUnknownDescriptorAttachmentKeepsACutShortAttachOpen() {
        let own = ImageAttachment(path: "/dev/fd/87", entities: [])
        let other = ImageAttachment(path: "/Users/test/other.dmg", entities: [])
        #expect(ImageAttachmentPlan.accountsForEveryAlias([], managed: [:]))
        #expect(ImageAttachmentPlan.accountsForEveryAlias([other], managed: [:]))
        #expect(!ImageAttachmentPlan.accountsForEveryAlias([other, own], managed: [:]))
    }

    @Test func onlyAToolThatEndedWithAnErrorAttachedNothing() {
        func tool(exit: Int32 = 1, signal: Int32 = 0, error: Int32 = 0, timedOut: Bool = false,
                  incomplete: Bool = false) -> ToolResult {
            ToolResult(stdout: Data(), stderr: Data(), discardedStdout: 0, discardedStderr: 0, exitCode: exit,
                       signal: signal, pid: 1, systemError: error, timedOut: timedOut, incompleteOutput: incomplete)
        }
        let attached = [ImageAttachment(path: "/dev/fd/87", entities: [])]
        #expect(ImageAttachmentPlan.attachedNothing(tool(), alias: 87, rows: []))
        #expect(ImageAttachmentPlan.attachedNothing(tool(), alias: 88, rows: attached))
        #expect(!ImageAttachmentPlan.attachedNothing(tool(), alias: 87, rows: attached))
        #expect(!ImageAttachmentPlan.attachedNothing(tool(exit: 0), alias: 87, rows: []))
        // The system may still be attaching the image after these.
        #expect(!ImageAttachmentPlan.attachedNothing(tool(exit: -1, signal: SIGKILL), alias: 87, rows: []))
        #expect(!ImageAttachmentPlan.attachedNothing(tool(exit: -1, error: EIO), alias: 87, rows: []))
        #expect(!ImageAttachmentPlan.attachedNothing(tool(timedOut: true), alias: 87, rows: []))
        #expect(!ImageAttachmentPlan.attachedNothing(tool(incomplete: true), alias: 87, rows: []))
    }

    @Test func pruneFinishedDropsTerminalRecordsAndKeepsUnresolved() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = folder.appending(path: "Operations.json")
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: folder.appending(path: "image.asif"),
                                                 capability: capability)
        func record(_ id: UUID, _ phase: JobPhase) -> JobRecord {
            JobRecord(id: id, verb: .createImage, started: Date(), requestedBytes: plan.requestedBytes,
                      plannedBytes: plan.logicalBytes, directoryIdentity: plan.directoryIdentity, phase: phase)
        }
        let completed = record(UUID(), .completed)
        let failed = record(UUID(), .failed)
        let cancelled = record(UUID(), .cancelled)
        let running = record(UUID(), .running) // becomes unresolved on load
        try JSONEncoder().encode([completed, failed, cancelled, running]).write(to: journal)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        var stream = await executor.updates().makeAsyncIterator()
        #expect(await stream.next()?.count == 4)
        #expect(await executor.activity().canPrune)
        #expect(Set(try await executor.pruneFinished()) == [completed.id, failed.id, cancelled.id])
        let remaining = await stream.next()
        #expect(remaining?.count == 1)
        #expect(remaining?.first?.phase == .unresolved)
        let onDisk = try JSONDecoder().decode([JobRecord].self, from: Data(contentsOf: journal))
        #expect(onDisk.count == 1)
        #expect(onDisk.first?.phase == .unresolved)
        // Pruning with nothing removable is a no-op and keeps the journal intact.
        #expect(await executor.activity().canPrune == false)
        #expect(try await executor.pruneFinished().isEmpty)
        #expect(try JSONDecoder().decode([JobRecord].self, from: Data(contentsOf: journal)).count == 1)
    }

    @Test func failedPruneKeepsRecordsInMemoryAndOnDisk() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = folder.appending(path: "Operations.json")
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: folder.appending(path: "test.asif"),
                                                 capability: capability)
        let record = JobRecord(id: plan.id, verb: .createImage, started: Date(),
                               requestedBytes: plan.requestedBytes, plannedBytes: plan.logicalBytes,
                               directoryIdentity: plan.directoryIdentity, phase: .failed)
        let before = try JSONEncoder().encode([record])
        try before.write(to: journal)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        await #expect(throws: JournalError.self) { try await executor.pruneFinished() }
        #expect(await executor.activity().records.map(\.id) == [record.id])
        #expect(try Data(contentsOf: journal) == before)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(try await executor.pruneFinished() == [record.id])
    }

    @Test func deniedDestinationCanBeRetriedWithoutChangingDraft() async throws {
        guard getuid() != 0 else { return }
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "locked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o500])
        let draft = ImageDraft()
        let output = folder.appending(path: "test.asif")
        let plan = try ImageCreationPlan.prepare(draft: draft, destination: output, capability: capability)
        let executor = try OperationExecutor(journal: root.appending(path: "Operations.json"), capabilities: capability)
        let updates = await executor.updates()
        try await executor.submit(plan)
        for await batch in updates {
            if let record = batch.first, !record.phase.active {
                #expect(record.result == .denied)
                #expect(record.toolExit == nil)
                break
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let retry = try ImageCreationPlan.prepare(draft: draft, destination: output, capability: capability)
        #expect(retry.requestedBytes == plan.requestedBytes)
        let transaction = try ImageCreationTransaction(plan: retry)
        defer { transaction.cleanupEmptyStage(); transaction.closeDescriptors() }
        try transaction.validateDispatch()
    }

    @Test func failedIntentPersistenceStopsBeforeDispatch() async throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = root.appending(path: "journal/Operations.json")
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: root.appending(path: "test.asif"),
                                                 capability: capability)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: journal.deletingLastPathComponent().path)
        await #expect(throws: JournalError.self) { try await executor.submit(plan) }
        #expect(await executor.activity().records.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["journal"])
    }

    @Test func journalPreparationStoppedBeforeAnyToolDispatch() async throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: root.appending(path: "held.asif"),
                                                 capability: capability)
        let journal = root.appending(path: "Operations.json")
        let record = JobRecord(id: plan.id, verb: .createImage, started: Date(), requestedBytes: plan.requestedBytes,
                               plannedBytes: plan.logicalBytes, directoryIdentity: plan.directoryIdentity, phase: .staging)
        try JSONEncoder().encode([record]).write(to: journal)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        #expect(try await executor.submit(plan).phase == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: plan.destination.path))
    }

    @Test func noPublicationRequiresTheOriginalEmptyStageAndMissingDestination() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: root.appending(path: "held.asif"),
                                                 capability: capability)
        let transaction = try ImageCreationTransaction(plan: plan)
        defer { transaction.closeDescriptors() }
        let probe = transaction.recovery
        let stage = probe.stage(for: plan.id)
        func observed(_ rows: [ImageAttachment] = []) -> Bool {
            probe.unpublished(job: plan.id, directory: plan.directoryIdentity, rows: rows)
        }
        #expect(observed())
        let partial = stage.appending(path: "image.asif")
        #expect(!observed([ImageAttachment(path: partial.path, entities: [])]))
        try Data("partial".utf8).write(to: partial)
        #expect(!observed())
        try FileManager.default.moveItem(at: partial, to: plan.destination)
        #expect(!observed())
        try FileManager.default.removeItem(at: plan.destination)
        try FileManager.default.moveItem(at: stage, to: root.appending(path: "old"))
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        #expect(!observed())
    }

    @Test func conversionRefusesAnAttachedSourceByLinkOrUnknownDescriptor() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "original.asif")
        let link = root.appending(path: "alias.asif")
        try Data("witness".utf8).write(to: source)
        try FileManager.default.linkItem(at: source, to: link)
        var info = stat()
        try #require(lstat(source.path, &info) == 0)
        let identity = FileIdentity(info)
        for path in [source.path, link.path, "/dev/fd/87"] {
            let rows = [ImageAttachment(path: path, entities: [])]
            #expect(throws: TransactionFailure.self) {
                try ImageAttachmentPlan.requireDetached(identity, path: source.path, rows: rows, managed: [:])
            }
        }
        try ImageAttachmentPlan.requireDetached(identity, path: source.path, rows: [], managed: [:])
    }

    @Test func distributionAndUnverifiedBuildsCannotCreate() {
        for context in [CapabilityContext(build: "26A434", access: .distributionStandard),
                        CapabilityContext(build: "unverified", access: .developmentQualification)] {
            #expect(context.status(for: .createImage, target: .localASIF) == .untested)
        }
    }
}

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
        let report = String(decoding: try JobDiagnostics.report(records: [record], build: "26A434"), as: UTF8.self)
        #expect(report.contains("createImage"))
        #expect(report.contains("unresolved"))
        #expect(!report.contains("private-witness"))
        #expect(!report.contains(plan.id.uuidString))
        #expect(!report.contains("inode"))
    }

    @Test func distributionAndUnverifiedBuildsCannotCreate() {
        for context in [CapabilityContext(build: "26A434", access: .distributionStandard),
                        CapabilityContext(build: "unverified", access: .developmentQualification)] {
            #expect(context.status(for: .createImage, target: .localASIF) == .untested)
        }
    }
}

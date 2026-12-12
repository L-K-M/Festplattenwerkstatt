import Foundation
import Testing
@testable import StorageCore

struct LiveCreationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FPW_LIVE_IMAGE_DIR"] != nil))
    func createAndReconcileAConfirmedPublication() async throws {
        let scratch = try #require(ProcessInfo.processInfo.environment["FPW_LIVE_IMAGE_DIR"])
        let root = URL(fileURLWithPath: scratch).appending(path: "fpw-live-\(UUID().uuidString)")
        let output = root.appending(path: "images")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let capability = CapabilityContext.current(access: .developmentQualification)
        let path = output.appending(path: "Recovery Fixture.asif")
        var draft = ImageDraft()
        draft.volumeName = "Recovery Fixture"
        let plan = try ImageCreationPlan.prepare(draft: draft, destination: path, capability: capability)
        let executor = try OperationExecutor(journal: root.appending(path: "live/Operations.json"), capabilities: capability)
        var stream = await executor.updates().makeAsyncIterator()
        try await executor.submit(plan)
        let job = try await terminal(id: plan.id, from: &stream)
        #expect(job.phase == .completed)
        #expect(job.observation?.logicalBytes == 50_000_000_000)
        #expect(job.observation?.published == true)
        let inspected = try await ImageFileInspection.read(path)
        #expect(inspected.metadata.logicalBytes == 50_000_000_000)
        #expect(inspected.metadata.encrypted == false)
        #expect(inspected.metadata.partitions.contains { $0.name == draft.volumeName })

        let occupied = root.appending(path: "Occupied.img")
        let witness = Data("existing output".utf8)
        try witness.write(to: occupied)
        #expect(throws: DraftError.invalidDestination) {
            try ImageCreationPlan.convertToRAW(source: path, inspection: inspected, destination: occupied,
                                               capability: capability)
        }
        #expect(try Data(contentsOf: occupied) == witness)
        let recoveredPath = root.appending(path: "recovered/Operations.json")
        try FileManager.default.createDirectory(at: recoveredPath.deletingLastPathComponent(),
                                                withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let interrupted = JobRecord(id: UUID(), verb: .createImage, started: Date(),
                                    requestedBytes: plan.requestedBytes, plannedBytes: plan.logicalBytes,
                                    directoryIdentity: plan.directoryIdentity, phase: .reconciling,
                                    publicationRecovery: PublicationRecovery(destination: path,
                                                                             publishedIdentity: inspected.identity,
                                                                             logicalBytes: plan.logicalBytes))
        try JSONEncoder().encode([interrupted]).write(to: recoveredPath)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: recoveredPath.path)
        let resumed = try OperationExecutor(journal: recoveredPath, capabilities: capability)
        var recovered = await resumed.updates().makeAsyncIterator()
        #expect(await recovered.next()?.first?.phase == .unresolved)
        await resumed.reconcilePublishedImages()
        let verified = try #require(await recovered.next()?.first)
        #expect(verified.phase == .completed)
        #expect(verified.observation?.published == true)
        #expect(verified.publicationRecovery == nil)
        #expect(try await ImageFileInspection.read(path).identity == inspected.identity)

        let stale = try ImageCreationPlan.convertToRAW(source: path, inspection: inspected,
                                                       destination: root.appending(path: "Stale.img"), capability: capability)
        let original = output.appending(path: "Original.asif")
        try FileManager.default.moveItem(at: path, to: original)
        try witness.write(to: path)
        try await executor.submit(stale)
        let rejected = try await terminal(id: stale.id, from: &stream)
        #expect(rejected.phase == .failed && rejected.result == .destinationChanged)
        #expect(rejected.toolExit == nil && !FileManager.default.fileExists(atPath: stale.destination.path))
        try #require(Data(contentsOf: path) == witness)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: original, to: path)
        let attachments = try await ImageAttachmentPlan.attachments()
        let isDetached = !attachments.contains { $0.path.hasPrefix(output.path + "/") }
        let files = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
        #expect(isDetached)
        #expect(files.map(\.lastPathComponent) == [path.lastPathComponent])
        if isDetached, files.map(\.lastPathComponent) == [path.lastPathComponent] {
            try FileManager.default.removeItem(at: root)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FPW_LOW_SPACE_DIR"] != nil))
    func insufficientSpaceNeverDispatchesCreation() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["FPW_LOW_SPACE_DIR"])
        let volume = URL(fileURLWithPath: path, isDirectory: true)
        let details = try volume.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        try #require((details.volumeTotalCapacity ?? .max) <= 32_000_000)
        try #require((details.volumeAvailableCapacity ?? .max) < 32_000_000)
        let folder = volume.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let capability = CapabilityContext.current(access: .developmentQualification)
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: folder.appending(path: "Full.asif"),
                                                 capability: capability)
        let journal = folder.appending(path: "journal/Operations.json")
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        var stream = await executor.updates().makeAsyncIterator()
        try await executor.submit(plan)
        let job = try await terminal(id: plan.id, from: &stream)
        try #require(job.phase == .failed && job.result == .noSpace && job.toolExit == nil)
        try #require(FileManager.default.contentsOfDirectory(atPath: folder.path) == ["journal"])
        try FileManager.default.removeItem(at: folder)
    }

    private func terminal(id: UUID, from stream: inout AsyncStream<[JobRecord]>.Iterator) async throws -> JobRecord {
        while let records = await stream.next() {
            if let record = records.first(where: { $0.id == id && !$0.phase.active }) { return record }
        }
        throw ReadError.unavailable
    }
}

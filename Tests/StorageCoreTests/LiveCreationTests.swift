import Darwin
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

        #expect(job.created(inspected))
        let mount = try ImageAttachmentPlan.prepare(source: path, inspection: inspected,
                                                    capability: capability, mountReadOnly: true)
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

        // A matching path and identical metadata without the original
        // publication version cannot authorize mounting.
        await #expect(throws: ReadError.unavailable) { try await resumed.submit(mount) }
        let stale = try ImageCreationPlan.convertToRAW(source: path, inspection: inspected,
                                                       destination: root.appending(path: "Stale.img"), capability: capability)
        let original = output.appending(path: "Original.asif")
        try FileManager.default.moveItem(at: path, to: original)
        try witness.write(to: path)
        try await executor.submit(mount)
        let refusedMount = try await terminal(id: mount.id, from: &stream)
        #expect(refusedMount.phase == .failed && refusedMount.result == .destinationChanged)
        #expect(refusedMount.toolExit == nil && refusedMount.observation == nil)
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
        if ProcessInfo.processInfo.environment["FPW_LOW_SPACE_DISK"] != nil {
            try await exerciseJournalExhaustion(on: volume, in: folder, journal: journal, executor: executor,
                                                 capability: capability)
        }
        try FileManager.default.removeItem(at: folder)
    }

    // Only the image harness supplies all three values. Check both the
    // mounted filesystem and its virtual backing before filling the small
    // disposable volume. All writes use the pinned file, with a hard byte cap.
    private func exerciseJournalExhaustion(on volume: URL, in folder: URL, journal: URL,
                                            executor: OperationExecutor, capability: CapabilityContext) async throws {
        let env = ProcessInfo.processInfo.environment
        let disk = try #require(env["FPW_LOW_SPACE_DISK"].flatMap(DiskID.init))
        let device = try #require(env["FPW_LOW_SPACE_DEVICE"].flatMap(Int32.init))
        let root = volume.deletingLastPathComponent()
        try #require(root.lastPathComponent.hasPrefix("fpw-space-") && volume.lastPathComponent == "Mounted")
        let detail = try PlistDecoder.detail(await ToolSpec(.diskutil, ["info", "-plist", disk.rawValue]).run().plist())
        try #require(detail.disk == disk && detail.transport == "Disk Image")
        try #require(detail.systemImage == false && detail.internalMedia == false)
        try #require((detail.size ?? .max) <= 32_000_000)
        let rows = try await ImageAttachmentPlan.attachments()
        try #require(rows.filter { $0.whole == disk && $0.path == root.appending(path: "Small.dmg").path }.count == 1)
        let before = try Data(contentsOf: journal)
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: folder.appending(path: "Journal.asif"),
                                                 capability: capability)
        let filler = folder.appending(path: "bounded-filler")
        let fd = Darwin.open(filler.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        defer { close(fd) }
        var info = stat()
        var parent = stat()
        var fs = statfs()
        try #require(fstat(fd, &info) == 0 && fstatfs(fd, &fs) == 0 && lstat(root.path, &parent) == 0)
        try #require(info.st_dev == device && device != parent.st_dev && info.st_nlink == 1)
        try #require(fs.f_bsize > 0 && fs.f_blocks > 0 && fs.f_blocks <= 32_000_000 / UInt64(fs.f_bsize))
        let source = withUnsafeBytes(of: fs.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        try #require(rows.contains { $0.whole == disk && $0.entities.contains { source == "/dev/" + $0.rawValue } })
        let block = [UInt8](repeating: 0xAC, count: 65_536)
        let full = block.withUnsafeBytes { buffer in
            var total = 0
            for length in [buffer.count, 4096, 512, 1] {
                for _ in 0..<512 {
                    guard total + length <= 32_000_000 else { return false }
                    let written = Darwin.write(fd, buffer.baseAddress, length)
                    if written < 0 {
                        guard errno == ENOSPC else { return false }
                        if length == 1 { return true }
                        break
                    }
                    guard written > 0 else { return false }
                    total += written
                }
            }
            return false
        }
        try #require(full)
        do {
            try await executor.submit(plan)
            Issue.record("An exhausted journal accepted an intent")
        } catch {
            if let error = error as? JournalError {
                #expect(error == .persistenceFailed)
            } else {
                let cause = error as NSError
                #expect((cause.domain == NSCocoaErrorDomain && cause.code == NSFileWriteOutOfSpaceError) ||
                        (cause.domain == NSPOSIXErrorDomain && cause.code == Int(ENOSPC)))
            }
        }
        #expect(await executor.activity().records.allSatisfy { $0.id != plan.id })
        #expect(try Data(contentsOf: journal) == before)
        #expect(!FileManager.default.fileExists(atPath: plan.destination.path))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".festplattenwerkstatt-\(plan.id)").path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FPW_WRITE_FAILURE_DIR"] != nil))
    func oversizedRawCreationNeverPublishes() async throws {
        let env = ProcessInfo.processInfo.environment
        let mount = try #require(env["FPW_WRITE_FAILURE_DIR"])
        let volume = URL(fileURLWithPath: mount, isDirectory: true)
        let root = volume.deletingLastPathComponent()
        let disk = try #require(env["FPW_LOW_SPACE_DISK"].flatMap(DiskID.init))
        let device = try #require(env["FPW_LOW_SPACE_DEVICE"].flatMap(Int32.init))
        try #require(root.lastPathComponent.hasPrefix("fpw-space-") && volume.lastPathComponent == "Mounted")
        let detail = try PlistDecoder.detail(await ToolSpec(.diskutil, ["info", "-plist", disk.rawValue]).run().plist())
        try #require(detail.disk == disk && detail.transport == "Disk Image")
        try #require(detail.systemImage == false && detail.internalMedia == false && detail.size == 64 * 1024 * 1024)
        let fd = Darwin.open(mount, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        try #require(fd >= 0)
        defer { close(fd) }
        var info = stat()
        var fs = statfs()
        var outer = stat()
        try #require(fstat(fd, &info) == 0 && fstatfs(fd, &fs) == 0 && lstat(root.path, &outer) == 0)
        try #require(info.st_dev == device && device != outer.st_dev && fs.f_bsize > 0)
        try #require(fs.f_blocks <= 64 * 1024 * 1024 / UInt64(fs.f_bsize))
        try #require(fs.f_bavail > 32_000_000 / UInt64(fs.f_bsize))
        let format = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        try #require(format == "hfs")
        let rows = try await ImageAttachmentPlan.attachments()
        let backing = root.appending(path: "Small.dmg").path
        let attachment = try #require(rows.first { $0.whole == disk && $0.path == backing })
        try #require(Array(attachment.mounts.values) == [mount])

        // The HFS+ volume has room to stage, but cannot hold the requested RAW file.
        let directory = volume.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        var draft = ImageDraft()
        draft.format = .raw
        draft.filesystem = .none
        try draft.applySize(wholeUnits: 128, unit: .MiB, locale: Locale(identifier: "en_US"))
        let capability = CapabilityContext.current(access: .developmentQualification)
        let plan = try ImageCreationPlan.prepare(draft: draft, destination: directory.appending(path: "Full.img"),
                                                 capability: capability)
        try #require(plan.directoryIdentity.device == device)
        let journal = root.appending(path: "\(UUID().uuidString)/Operations.json")
        try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(),
                                                withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let job = try await runUntilTerminal(plan, journal: journal, capability: capability)
        let status = try #require(job.toolExit)
        try #require(status != 0 && job.toolSignal == 0 && job.toolTimedOut == false)
        try #require(job.phase == .unresolved && job.result == .toolFailed)
        try #require(job.observation?.published == false)
        try #require(!FileManager.default.fileExists(atPath: plan.destination.path))
        let resumed = try OperationExecutor(journal: journal, capabilities: capability)
        await resumed.reconcileInterruptions()
        let existing = try await resumed.submit(plan)
        try #require(existing.phase == .failed && existing.result == .toolFailed)
        print("RAW 128 MiB on 64 MiB HFS+ exit=\(status) phase=\(job.phase) recovered=\(existing.phase) published=false")
        try #require(existing.observation?.published == false && existing.toolExit == job.toolExit)
        try #require(!FileManager.default.fileExists(atPath: plan.destination.path))
        let after = try await ImageAttachmentPlan.attachments()
        try #require(after.contains(attachment) && !after.contains { $0.path.hasPrefix(directory.path + "/") })
        try FileManager.default.removeItem(at: journal.deletingLastPathComponent())
    }

    // Release the first writer and its journal lock before simulating relaunch.
    private func runUntilTerminal(_ plan: ImageCreationPlan, journal: URL,
                                  capability: CapabilityContext) async throws -> JobRecord {
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        try await executor.submit(plan)
        let timeout = ContinuousClock.now + .seconds(90)
        while await executor.hasActiveJobs {
            try #require(ContinuousClock.now < timeout)
            try await Task.sleep(for: .milliseconds(25))
        }
        return try #require(await executor.activity().records.first { $0.id == plan.id })
    }

    private func terminal(id: UUID, from stream: inout AsyncStream<[JobRecord]>.Iterator) async throws -> JobRecord {
        while let records = await stream.next() {
            if let record = records.first(where: { $0.id == id && !$0.phase.active }) { return record }
        }
        throw ReadError.unavailable
    }
}

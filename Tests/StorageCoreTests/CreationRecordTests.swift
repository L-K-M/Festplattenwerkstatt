import Darwin
import Foundation
import Testing
@testable import StorageCore

/// Synthetic records only: no journal, no tools, no files on disk.
struct CreationRecordTests {
    private func fakeStat(inode: UInt64, size: Int64 = 16_777_216, mtime: Int = 1) -> stat {
        var info = stat()
        info.st_dev = 1
        info.st_ino = inode
        info.st_uid = 501
        info.st_size = size
        info.st_mtimespec.tv_sec = mtime
        info.st_ctimespec.tv_sec = mtime
        return info
    }

    private func identity(_ inode: UInt64) -> FileIdentity { FileIdentity(fakeStat(inode: inode)) }

    private func version(_ inode: UInt64, size: Int64 = 16_777_216, mtime: Int = 1) -> FileVersion {
        FileVersion(fakeStat(inode: inode, size: size, mtime: mtime))
    }

    private func inspection(_ inode: UInt64, size: Int64 = 16_777_216, mtime: Int = 1) -> ImageFileInspection {
        ImageFileInspection(identity: identity(inode), version: version(inode, size: size, mtime: mtime),
                           metadata: ImageMetadata(format: "ASIF", logicalBytes: 50_000_000_000,
                                                    encrypted: false, partitions: []),
                           fileLength: UInt64(size), allocatedBytes: 13_828_096)
    }

    private func creationRecord(_ created: UInt64, phase: JobPhase = .completed, published: Bool? = true) -> JobRecord {
        JobRecord(id: UUID(), verb: .createImage, started: Date(), requestedBytes: 50_000_000_000,
                  plannedBytes: 50_000_000_000, directoryIdentity: identity(1),
                  phase: phase,
                  observation: JobObservation(published: published, createdVersion: version(created)))
    }

    @Test func noHistoryEstablishesNothing() {
        let records: [JobRecord] = []
        #expect(!records.contains { $0.created(inspection(2)) })
    }

    @Test func unrelatedCreationRecordDoesNotMatchThisImage() {
        // Image A was created here; the current image B came from elsewhere.
        let records = [creationRecord(999)]
        #expect(!records.contains { $0.created(inspection(2)) })
    }

    @Test func matchingCreationRecordMatchesOnlyTheUnchangedFile() {
        let records = [creationRecord(2)]
        #expect(records.contains { $0.created(inspection(2)) })
        // The same file changed since the record: no match.
        #expect(!records.contains { $0.created(inspection(2, size: 17_000_000, mtime: 2)) })
    }

    @Test func unfinishedOrUnpublishedCreationsEstablishNothing() {
        let image = inspection(2)
        #expect(![creationRecord(2, phase: .failed)].contains { $0.created(image) })
        #expect(![creationRecord(2, phase: .running)].contains { $0.created(image) })
        #expect(![creationRecord(2, published: false)].contains { $0.created(image) })
        #expect(![creationRecord(2, published: nil)].contains { $0.created(image) })
        // A different verb with a matching version is not a creation record.
        let other = JobRecord(id: UUID(), verb: .attachReadOnly, started: Date(), requestedBytes: 0,
                              plannedBytes: 0, directoryIdentity: identity(1), phase: .completed,
                              observation: JobObservation(published: true, createdVersion: version(2)))
        #expect(![other].contains { $0.created(image) })
    }

    @Test func mountAndUnmountStayUnqualifiedWithoutTheQualifiedBuildAndPath() {
        // No capability is inferred for an unverified build/signing path.
        for access in [AccessPath.distributionStandard, .distributionAdministrator] {
            let context = CapabilityContext(build: "99Z999", access: access)
            #expect(context.status(for: .mount, target: .localASIF) != .qualified)
            #expect(context.status(for: .unmount, target: .localASIF) != .qualified)
            #expect(context.status(for: .mount, target: .localRAW) != .qualified)
            #expect(context.status(for: .unmount, target: .localRAW) != .qualified)
        }
    }
}

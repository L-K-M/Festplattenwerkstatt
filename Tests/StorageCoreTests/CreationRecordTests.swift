import Foundation
import Testing
@testable import StorageCore

/// Synthetic records only: no journal, no tools, no files on disk.
struct CreationRecordTests {
    private func identity(_ inode: UInt64) -> FileIdentity {
        FileIdentity(device: 1, inode: inode, owner: 501)
    }

    private func version(_ inode: UInt64) -> FileVersion {
        FileVersion(identity: identity(inode), size: 16_777_216,
                    modificationSeconds: 1, modificationNanos: 0, changeSeconds: 1, changeNanos: 0)
    }

    private func inspection(_ inode: UInt64) -> ImageFileInspection {
        ImageFileInspection(identity: identity(inode), version: version(inode),
                           metadata: ImageMetadata(format: "ASIF", logicalBytes: 50_000_000_000,
                                                    encrypted: false, partitions: []),
                           fileLength: 16_777_216, allocatedBytes: 13_828_096)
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
        let changed = inspection(2)
        var mutated = changed
        mutated = ImageFileInspection(identity: changed.identity,
                                      version: FileVersion(identity: changed.version.identity, size: 17_000_000,
                                                         modificationSeconds: 2, modificationNanos: 0,
                                                         changeSeconds: 2, changeNanos: 0),
                                      metadata: changed.metadata, fileLength: 17_000_000,
                                      allocatedBytes: changed.allocatedBytes)
        #expect(!records.contains { $0.created(mutated) })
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

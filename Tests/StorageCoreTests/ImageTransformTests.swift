import Darwin
import Foundation
import Testing
@testable import StorageCore

struct ImageTransformTests {
    @Test func growthIsStrictlyLargerAndNeverRoundsSilently() {
        #expect(ImageCreationPlan.permitsGrowth(from: 50_000_000_000, to: 64 * 1_073_741_824))
        for size in [0, 128_000_000, 256_000_000, 512_000_001, UInt64.max - 4095] as [UInt64] {
            #expect(!ImageCreationPlan.permitsGrowth(from: 256_000_000, to: size))
        }
        #expect(ImageMetadata.storeBytes(256_000_000) == 255_959_040)
        #expect(ImageMetadata.storeBytes(50_000_000_000) == 49_999_962_112)
        #expect(ImageMetadata.storeBytes(0) == 0)
    }

    @Test func stagedAPFSGeometryRejectsAnUnexpectedSiblingOrSize() throws {
        let bytes: UInt64 = 256_000_000
        let rows = ["GUID_partition_scheme", "Apple_APFS", "Apple_APFS_Container", "Apple_APFS_Volume"]
        let part = rows.enumerated().map { index, hint in
            ImagePartition(content: hint, name: index == 3 ? "Test" : nil,
                           logicalBytes: index == 0 ? bytes : 255_959_040, usedBytes: nil)
        }
        func accepts(_ parts: [ImagePartition], encrypted: Bool? = false) -> Bool {
            ImageMetadata(format: "RAW", logicalBytes: bytes, encrypted: encrypted, partitions: parts).supportsAPFSCopy
        }
        #expect(accepts(part))
        #expect(!accepts(part, encrypted: true))
        #expect(!accepts(part, encrypted: nil))
        #expect(!accepts(part + [part[3]]))
        var changed = part
        changed[2] = ImagePartition(content: rows[2], name: nil, logicalBytes: bytes, usedBytes: nil)
        #expect(!accepts(changed))
    }

    @Test func copyCapabilitiesDoNotGrantDiskOrStandardAccountWrites() {
        for build in ["26A434", "26B131"] {
            for verb in [StorageVerb.repairVolume, .resizeImage, .verifyPartitionMap, .verifyWithoutSnapshots] {
                for access in [AccessPath.developmentStandard, .distributionAdministrator, .distributionStandard] {
                    let path = CapabilityContext(build: build, access: access)
                    for target in [TargetType.localRAW, .localASIF, .externalMedia] {
                        #expect(path.status(for: verb, target: target) != .qualified)
                    }
                }
                let admin = CapabilityContext(build: build, access: .developmentQualification)
                #expect(admin.status(for: verb, target: .externalMedia) == .untested)
                #expect(admin.status(for: verb, target: .startupDisk) == .unsupported)
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FPW_LIVE_IMAGE_DIR"] != nil))
    func rawMapCorruptionAndSourceSwapDoNotDispatchRepair() async throws {
        let base = try #require(ProcessInfo.processInfo.environment["FPW_LIVE_IMAGE_DIR"])
        let root = URL(fileURLWithPath: base).appending(path: "fpw-map-\(UUID())")
        let journal = root.appending(path: "Activity/Operations.json")
        let capability = CapabilityContext.current(access: .developmentQualification)
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        var draft = ImageDraft()
        draft.format = .raw
        try draft.applySize(wholeUnits: 256, unit: .MB, locale: .current)
        let source = root.appending(path: "Test.img")
        let destination = root.appending(path: "Output.img")
        let create = try ImageCreationPlan.prepare(draft: draft, destination: source, capability: capability)
        func terminal(_ id: UUID) async throws -> JobRecord {
            for await rows in await executor.updates() {
                if let row = rows.first(where: { $0.id == id && !$0.phase.active }) { return row }
            }
            throw ReadError.unavailable
        }
        try await executor.submit(create)
        let saved = try await terminal(create.id)
        let file = try await ImageFileInspection.read(source)
        try #require(saved.created(file))
        let stale = try ImageCreationPlan.copy(source: source, inspection: file, destination: destination,
                                               capability: capability, operation: .repairVolume)
        let map = try ImageMapPlan(source: source, inspection: file, capability: capability)
        try await executor.submit(map)
        #expect(try await terminal(map.id).result == .verified)
        let fd = open(source.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        try #require(fd >= 0)
        defer { close(fd) }
        var st = stat()
        try #require(fstat(fd, &st) == 0 && FileIdentity(st) == file.identity && st.st_nlink == 1)
        try ImageAttachmentPlan.requireDetached(file.identity, path: source.path,
                                                rows: await ImageAttachmentPlan.attachments(), managed: [:])
        let original = try Data(contentsOf: source, options: .alwaysMapped)
        let length = Int64(file.fileLength)
        for position: Int64 in [450, 510, 512, 528, 1024, length - 16_896, length - 512] {
            let prior = original[Int(position)]
            var byte = prior ^ 1
            try #require(pwrite(fd, &byte, 1, position) == 1)
            #expect(throws: ReadError.self) {
                try GPTVerification.requireSingleAPFS(fd: fd, logicalBytes: file.fileLength)
            }
            byte = prior
            try #require(pwrite(fd, &byte, 1, position) == 1)
        }
        try GPTVerification.requireSingleAPFS(fd: fd, logicalBytes: file.fileLength)
        let moved = root.appending(path: "Original.img")
        try FileManager.default.moveItem(at: source, to: moved)
        let witness = Data("replacement".utf8)
        try witness.write(to: source, options: .withoutOverwriting)
        try await executor.submit(stale)
        let refused = try await terminal(stale.id)
        #expect(refused.result == .destinationChanged)
        #expect(refused.toolExit == nil)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try Data(contentsOf: source) == witness)
        try ImageAttachmentPlan.requireDetached(file.identity, path: moved.path,
                                                rows: await ImageAttachmentPlan.attachments(), managed: [:])
        try #require(try await ImageFileInspection.read(moved).identity == file.identity)
        try FileManager.default.removeItem(at: root)
    }
}

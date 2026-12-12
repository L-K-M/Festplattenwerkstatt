import Darwin
import Foundation
import Testing
@testable import StorageCore

struct ImageRenameTests {
    @Test func interruptedRenameDoesNotRetargetOrDiscloseAReusedDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = folder.appending(path: "Operations.json")
        let witness = folder.appending(path: "private-witness.asif")
        let payload = Data("unrelated replacement".utf8)
        try payload.write(to: witness, options: .withoutOverwriting)
        var info = stat()
        try #require(lstat(witness.path, &info) == 0)
        let identity = FileIdentity(info)
        let binding = RenameBinding(boot: UUID(), volume: try #require(DiskID("disk71s1")),
                                    volumeUUID: UUID().uuidString, containerUUID: UUID().uuidString,
                                    registry: [:], image: identity, path: witness.path, root: identity, bytes: 256_000_000)
        let operation = JobRecord(id: UUID(), verb: .renameVolume, started: Date(), requestedBytes: binding.bytes,
                                  plannedBytes: binding.bytes, directoryIdentity: identity, phase: .running,
                                  renameRecovery: RenameRecovery(binding: binding, newName: "Private Name"))
        let report = try JobDiagnostics.report(records: [operation], build: "26A434")
        let exported = String(decoding: report, as: UTF8.self)
        for privateValue in [witness.path, binding.volume.rawValue, binding.volumeUUID, "Private Name"] {
            #expect(!exported.contains(privateValue))
        }
        try JSONEncoder().encode([operation]).write(to: journal)
        try #require(chmod(journal.path, 0o600) == 0)
        let executor = try OperationExecutor(journal: journal,
                                             capabilities: CapabilityContext(build: "26A434", access: .developmentQualification))
        #expect(await executor.activity().records.first?.phase == .unresolved)
        await executor.reconcileInterruptions()
        await executor.reconcileInterruptions()
        let state = await executor.activity()
        try #require(state.records.count == 1)
        let recovered = state.records[0]
        #expect(recovered.phase == .failed && recovered.result == .interrupted)
        #expect(recovered.observation == nil)
        #expect(recovered.renameRecovery == nil)
        #expect(recovered.systemError == nil)
        #expect(try Data(contentsOf: witness) == payload)
    }

    @Test func renameNeedsANewNameThatCanBeAMountPoint() {
        for name in ["", "Old", "-v", "A/B", "A:B", ".Hidden", "..", "   ", "Path\0", String(repeating: "ä", count: 128)] {
            #expect(!ImageRenamePlan.permitsRename(from: "Old", to: name))
        }
        #expect(ImageRenamePlan.permitsRename(from: "Old", to: "Bücher 2"))
    }

    @Test func onlyOneOrdinaryUserOwnedWritableVolumeCanBeConsidered() throws {
        let volume = try #require(DiskID("disk5s1"))
        let entities = [["dev-entry": "/dev/disk4"], ["dev-entry": "/dev/disk4s1"],
                        ["dev-entry": "/dev/disk5"], ["dev-entry": "/dev/disk5s1", "mount-point": "/Volumes/Test"]]
        let base: [String: Any] = ["image-path": "/example.asif", "image-encrypted": false, "writeable": true,
                                   "image-type": "read/write disk image", "owner-uid": getuid(), "system-entities": entities]
        func candidate(_ row: [String: Any]) throws -> Bool {
            let data = try PropertyListSerialization.data(fromPropertyList: ["images": [row]], format: .binary, options: 0)
            return try PlistDecoder.attachments(data).first?.isRenameCandidate(volume) == true
        }
        if getuid() != 0 { #expect(try candidate(base)) }
        for key in ["image-encrypted", "owner-uid", "image-type", "writeable"] {
            #expect(try !candidate(base.filter { $0.key != key }))
        }
        let invalid: [String: Any] = ["image-encrypted": true, "owner-uid": getuid() + 1, "writeable": false,
                                      "shadow-path": "/shadow", "image-path": "/dev/fd/86",
                                      "system-entities": entities + [["dev-entry": "/dev/disk5s2"]]]
        for (key, value) in invalid {
            var row = base
            row[key] = value
            #expect(try !candidate(row))
        }
    }

    @Test func APFSRoleAndEncryptionEvidenceMustBeExplicit() throws {
        let id = try #require(DiskID("disk5s1"))
        let volume: [String: Any] = ["DeviceIdentifier": id.rawValue, "Roles": [], "FileVault": false,
                                     "Encryption": false, "CryptoMigrationOn": false, "Locked": false]
        func ordinary(_ value: [String: Any]) throws -> Bool {
            let container: [String: Any] = ["ContainerReference": "disk5", "PhysicalStores": [], "Volumes": [value]]
            let data = try PropertyListSerialization.data(fromPropertyList: ["Containers": [container]], format: .binary, options: 0)
            return try PlistDecoder.apfs(data).nodes[id]?.ordinaryUnencryptedAPFS == true
        }
        #expect(try ordinary(volume))
        for key in ["Roles", "FileVault", "Encryption", "CryptoMigrationOn", "Locked"] {
            #expect(try !ordinary(volume.filter { $0.key != key }))
            var changed = volume
            if key == "Roles" { changed[key] = ["Backup"] } else { changed[key] = true }
            #expect(try !ordinary(changed))
        }
    }
}

struct ImageTopologyTests {
    @Test func missingStoresRequireANewCompleteObservation() async throws {
        let container = ["ContainerReference": "disk10"]
        let transient = try PropertyListSerialization.data(fromPropertyList: ["Containers": [container]],
                                                            format: .binary, options: 0)
        let complete = try PropertyListSerialization.data(fromPropertyList: ["Containers": []], format: .binary, options: 0)
        var reads = 0
        let observed = try await PlistDecoder.liveImageTopology {
            reads += 1
            return reads == 1 ? transient : complete
        }
        #expect(observed.nodes.isEmpty && reads == 2)
        reads = 0
        await #expect(throws: ReadError.missingField("PhysicalStores")) {
            try await PlistDecoder.liveImageTopology {
                reads += 1
                return transient
            }
        }
        #expect(reads == 3)
        reads = 0
        await #expect(throws: ReadError.mismatchedIdentity) {
            try await PlistDecoder.liveImageTopology {
                reads += 1
                throw ReadError.mismatchedIdentity
            }
        }
        #expect(reads == 1)
    }
}

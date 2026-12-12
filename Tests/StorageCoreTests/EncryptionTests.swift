import Foundation
import Testing
@testable import StorageCore

struct EncryptionTests {
    @Test func passwordInputRejectsEmptyAndAmbiguousValues() throws {
        for input in ["", "\n", "a\r", "b\0c", String(repeating: "ü", count: 128)] {
            #expect(throws: ReadError.unavailable) { try ImagePassphrase(input) }
        }
        let value = UUID().uuidString
        let key = try ImagePassphrase(value)
        #expect(!String(reflecting: key).contains(value))
        #expect(Mirror(reflecting: key).children.isEmpty)
    }

    @Test func missingOrDifferentEncryptionIsNotAES256() throws {
        for bits in [0, 128, 256] {
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "Encryption Info": ["Is Encrypted": 1, "Encryption Method": "AES-CBC", "Key Size": bits]
            ], format: .binary, options: 0)
            let decoded = try PlistDecoder.image(data)
            #expect(decoded.usesAES256 == (bits == 256))
        }
    }

    @Test func encryptionPolicyCannotFallBackToPlaintext() async throws {
        let folder = URL.temporaryDirectory.appending(path: "fpw-policy-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let capability = CapabilityContext(build: "26A434", access: .developmentQualification)
        let other = CapabilityContext(build: "26A434", access: .developmentStandard)
        let file = folder.appending(path: "private.asif")
        let executor = try OperationExecutor(journal: folder.appending(path: "jobs"), capabilities: capability)
        var draft = ImageDraft()
        let plan = try ImageCreationPlan.prepare(draft: draft, destination: file, capability: capability, encrypted: true)
        #expect(plan.verb == .createEncryptedImage)
        await #expect(throws: DraftError.unqualifiedCombination) { try await executor.submit(plan) }
        let plain = try ImageCreationPlan.prepare(draft: draft, destination: file, capability: capability)
        await #expect(throws: DraftError.unqualifiedCombination) {
            try await executor.submit(plain, passphrase: ImagePassphrase(UUID().uuidString))
        }
        #expect(await executor.activity().records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(throws: DraftError.unqualifiedCombination) {
            try ImageCreationPlan.prepare(draft: draft, destination: file, capability: other, encrypted: true)
        }
        draft.filesystem = .none
        #expect(throws: DraftError.unqualifiedCombination) {
            try ImageCreationPlan.prepare(draft: draft, destination: file, capability: capability, encrypted: true)
        }
    }
}

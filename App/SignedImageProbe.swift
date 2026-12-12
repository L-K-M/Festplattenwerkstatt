#if FPW_QUALIFICATION
import Darwin
import Foundation
import StorageCore

// Built only by the manual signed-path test. No disk identifier or image
// path can be supplied. All media must originate from this run.
@main
enum SignedImageProbe {
    private enum Failure: Error { case mismatch, unavailable }

    static func main() async {
        do {
            try await exercise()
        } catch {
            print("Probe failed: \(error). Preserve the test directory for reconciliation.")
            exit(1)
        }
    }

    private static func exercise() async throws {
        guard CommandLine.arguments.count == 2, getuid() != 0, getuid() == geteuid() else { throw Failure.unavailable }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appending(path: "fpw-signed-\(UUID().uuidString)")
        let capability = CapabilityContext.localApp()
        print("OS \(capability.build) uid \(getuid()) access \(capability.access) directory \(root.path)")
        guard capability.supportsImageJobs else { throw Failure.unavailable }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let executor = try OperationExecutor(journal: root.appending(path: "journal/Operations.json"),
                                             capabilities: capability)
        if capability.status(for: .createEncryptedImage, target: .localASIF) == .qualified {
            try await encryptedImage(root: root, capability: capability, executor: executor)
        }
        let cases: [(ImageFormat, ImageFilesystem, UInt64)] = [
            (.raw, .none, 256), (.raw, .apfs, 256), (.asif, .none, 256),
            (.asif, .apfs, 256), (.asif, .apfs, 50_000)
        ]
        for (format, filesystem, megabytes) in cases {
            var draft = ImageDraft()
            draft.format = format
            draft.filesystem = filesystem
            draft.volumeName = "Werkstatt \(UUID().uuidString.prefix(8))"
            try draft.applySize(wholeUnits: megabytes, unit: .MB, locale: .current)
            let url = root.appending(path: "\(UUID().uuidString).\(format.fileExtension)")
            let create = try ImageCreationPlan.prepare(draft: draft, destination: url, capability: capability)
            try await executor.submit(create)
            let result = try await finish(executor, create.id)
            let inspection = try await ImageFileInspection.read(url)
            guard result.observation?.published == true, inspection.metadata.format == format.rawValue,
                  inspection.metadata.logicalBytes == draft.exactBytes else { throw Failure.mismatch }
            print("Created \(format.rawValue) \(filesystem.rawValue) \(draft.exactBytes)")
            if format == .asif && megabytes == 256 {
                let converted = root.appending(path: "Converted.img")
                let conversion = try ImageCreationPlan.convertToRAW(source: url, inspection: inspection,
                                                                   destination: converted, capability: capability)
                try await executor.submit(conversion)
                let output = try await finish(executor, conversion.id)
                guard output.observation?.published == true, output.observation?.format == .raw,
                      output.observation?.logicalBytes == draft.exactBytes else { throw Failure.mismatch }
                let raw = try await ImageFileInspection.read(converted)
                guard raw.fileLength == draft.exactBytes, raw.metadata.logicalBytes == draft.exactBytes else {
                    throw Failure.mismatch
                }
                try FileManager.default.removeItem(at: converted)
            }
            do {
                let mounted = filesystem == .apfs
                let attach = try ImageAttachmentPlan.prepare(source: url, inspection: inspection, capability: capability,
                                                             mountReadOnly: mounted)
                try await executor.submit(attach)
                let attached = try await finish(executor, attach.id)
                guard attached.observation?.volumeMounted == mounted else { throw Failure.mismatch }
                if mounted {
                    let busy = try await executor.prepareUnmount(attachmentJob: attach.id)
                    let fd = Darwin.open(busy.mountPoint, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw Failure.unavailable }
                    do {
                        defer { close(fd) }
                        try await executor.submit(busy)
                        let rejected = try await finish(executor, busy.id, expected: .busy)
                        guard rejected.observation?.volumeMounted == true else { throw Failure.mismatch }
                    }
                    let staleMount = try await executor.prepareUnmount(attachmentJob: attach.id)
                    let unmount = try await executor.prepareUnmount(attachmentJob: attach.id)
                    try await executor.submit(unmount)
                    let observed = try await finish(executor, unmount.id)
                    guard observed.observation?.volumeMounted == false,
                          try await executor.submit(unmount).phase == .completed else { throw Failure.mismatch }
                    do {
                        try await executor.submit(staleMount)
                        throw Failure.mismatch
                    } catch ReadError.unavailable {}
                }
                let eject = try await executor.prepareEject(attachmentJob: attach.id)
                guard eject.attachment.format == format else { throw Failure.mismatch }
                let stale = try await executor.prepareEject(attachmentJob: attach.id)
                if filesystem == .apfs {
                    let verify = try await executor.prepareVerify(attachmentJob: attach.id)
                    try await executor.submit(verify)
                    guard try await finish(executor, verify.id).observation?.mountsUnchanged == true else {
                        throw Failure.mismatch
                    }
                    let busy = try await executor.prepareEject(attachmentJob: attach.id)
                    guard let store = busy.devices.first(where: {
                        $0.rawValue.hasPrefix(busy.attachment.disk.rawValue + "s")
                    }) else { throw Failure.mismatch }
                    let fd = Darwin.open("/dev/r" + store.rawValue, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard fd >= 0 else { throw Failure.unavailable }
                    do {
                        defer { close(fd) }
                        try await executor.submit(busy)
                        let blocked = try await finish(executor, busy.id, expected: .busy)
                        guard blocked.observation?.removed == false else { throw Failure.mismatch }
                    }
                }
                try await executor.submit(eject)
                guard try await finish(executor, eject.id).observation?.removed == true else { throw Failure.mismatch }
                guard try await executor.submit(eject).phase == .completed else { throw Failure.mismatch }
                // Reattach the same filesystem with identical UUIDs. Refuse the old confirmed plan.
                let next = try ImageAttachmentPlan.prepare(source: url, inspection: try await ImageFileInspection.read(url),
                                                           capability: capability)
                try await executor.submit(next)
                _ = try await finish(executor, next.id)
                do {
                    _ = try await executor.submit(stale)
                    throw Failure.mismatch
                } catch ReadError.unavailable {}
                let replacement = try await executor.prepareEject(attachmentJob: next.id)
                guard replacement.attachment.registryID != stale.attachment.registryID else { throw Failure.mismatch }
                print("Old plan refused. BSD reused: \(replacement.attachment.disk == stale.attachment.disk)")
                try await executor.submit(replacement)
                guard try await finish(executor, replacement.id).observation?.removed == true else { throw Failure.mismatch }
            }
            guard try await ImageFileInspection.read(url).identity == inspection.identity else { throw Failure.mismatch }
            try FileManager.default.removeItem(at: url)
        }
        _ = try await executor.pruneFinished()
        guard await executor.activity().records.isEmpty else { throw Failure.mismatch }
        try FileManager.default.removeItem(at: root)
        print("All observations matched. Cleanup confirmed.")
    }

    private static func encryptedImage(root: URL, capability: CapabilityContext, executor: OperationExecutor) async throws {
        var draft = ImageDraft()
        try draft.applySize(wholeUnits: 256, unit: .MB, locale: .current)
        draft.volumeName = "Private Test"
        let source = root.appending(path: "Private.asif")
        let creation = try ImageCreationPlan.prepare(draft: draft, destination: source, capability: capability, encrypted: true)
        let value = UUID().uuidString
        let key = try ImagePassphrase(value)
        let wrong = try ImagePassphrase(UUID().uuidString)
        try await executor.submit(creation, passphrase: key)
        let saved = try await finish(executor, creation.id)
        guard saved.observation?.encrypted == true, saved.observation?.published == true,
              (try? await ImageFileInspection.read(source, passphrase: wrong)) == nil else { throw Failure.mismatch }
        let inspection = try await ImageFileInspection.read(source, passphrase: key)
        guard saved.created(inspection), inspection.metadata.encrypted == true,
              inspection.metadata.encryptionKeyBits == 256 else { throw Failure.mismatch }
        let rejected = try ImageAttachmentPlan.prepare(source: source, inspection: inspection, capability: capability)
        try await executor.submit(rejected, passphrase: wrong)
        let refusal = try await finish(executor, rejected.id, expected: .imageAccessFailed)
        guard refusal.phase == .failed, refusal.toolExit == nil else { throw Failure.mismatch }
        let attach = try ImageAttachmentPlan.prepare(source: source, inspection: inspection, capability: capability,
                                                     mountReadOnly: true)
        try await executor.submit(attach, passphrase: key)
        let mounted = try await finish(executor, attach.id)
        guard mounted.observation?.encrypted == true, mounted.observation?.volumeMounted == true else { throw Failure.mismatch }
        let unmount = try await executor.prepareUnmount(attachmentJob: attach.id)
        try await executor.submit(unmount)
        _ = try await finish(executor, unmount.id)
        let verify = try await executor.prepareVerify(attachmentJob: attach.id)
        try await executor.submit(verify)
        _ = try await finish(executor, verify.id)
        let eject = try await executor.prepareEject(attachmentJob: attach.id)
        try await executor.submit(eject)
        let gone = try await finish(executor, eject.id)
        let journal = try Data(contentsOf: root.appending(path: "journal/Operations.json"))
        let export = try JobDiagnostics.report(records: await executor.activity().records, build: capability.build)
        guard gone.observation?.removed == true, journal.range(of: Data(value.utf8)) == nil,
              export.range(of: Data(value.utf8)) == nil,
              try await ImageFileInspection.read(source, passphrase: key).identity == inspection.identity else {
            throw Failure.mismatch
        }
        try FileManager.default.removeItem(at: source)
        print("Encrypted ASIF, wrong input, read-only mount, Verify, removal and redaction matched")
    }

    private static func finish(_ executor: OperationExecutor, _ id: UUID, expected: JobResult = .verified) async throws -> JobRecord {
        for await records in await executor.updates() {
            guard let job = records.first(where: { $0.id == id }), !job.phase.active else { continue }
            print("\(job.verb) \(job.phase) \(String(describing: job.result)) errno \(job.systemError ?? 0)")
            guard job.result == expected else { throw Failure.mismatch }
            return job
        }
        throw Failure.unavailable
    }
}
#endif

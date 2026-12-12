#if FPW_QUALIFICATION
import Darwin
import Foundation
import IOKit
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
        if capability.status(for: .renameVolume, target: .localASIF) == .qualified {
            try await renameImage(root: root, capability: capability, executor: executor)
        }
        if capability.status(for: .createEncryptedImage, target: .localASIF) == .qualified {
            try await encryptedImage(root: root, capability: capability, executor: executor)
        }
        var cases: [(ImageFormat, ImageFilesystem, UInt64)] = [
            (.raw, .none, 256), (.raw, .apfs, 256), (.asif, .none, 256),
            (.asif, .apfs, 256), (.asif, .apfs, 50_000)
        ]
        if capability.canCreate(.raw, filesystem: .fat) {
            cases += [(.raw, .fat, 256), (.raw, .exfat, 256), (.raw, .fat, 50_000), (.raw, .exfat, 50_000)]
        }
        for (format, filesystem, megabytes) in cases {
            var draft = ImageDraft()
            draft.format = format
            draft.filesystem = filesystem
            draft.volumeName = filesystem.isBasicData ? "TRIAL" : "Werkstatt \(UUID().uuidString.prefix(8))"
            try draft.applySize(wholeUnits: megabytes, unit: .MB, locale: .current)
            let url = root.appending(path: "\(UUID().uuidString).\(format.fileExtension)")
            let create = try ImageCreationPlan.prepare(draft: draft, destination: url, capability: capability)
            try await executor.submit(create)
            let result = try await finish(executor, create.id)
            let inspection = try await ImageFileInspection.read(url)
            guard result.observation?.published == true, inspection.metadata.format == format.rawValue,
                  inspection.metadata.logicalBytes == draft.exactBytes else { throw Failure.mismatch }
            if filesystem.isBasicData {
                guard inspection.metadata.basicFilesystem == filesystem else { throw Failure.mismatch }
            }
            print("Created \(format.rawValue) \(filesystem.rawValue) \(draft.exactBytes)")
            if filesystem == .apfs, megabytes == 256, capability.status(for: .repairVolume, target: format.target) == .qualified {
                try await copies(root: root, source: url, inspection: inspection, capability: capability, executor: executor)
            }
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
                    if capability.status(for: .verifyWithoutSnapshots, target: format.target) == .qualified {
                        let partial = try await executor.prepareVerify(attachmentJob: attach.id, skipSnapshots: true)
                        guard partial.skipSnapshots else { throw Failure.mismatch }
                        try await executor.submit(partial)
                        let result = try await finish(executor, partial.id)
                        guard result.verb == .verifyWithoutSnapshots, result.observation?.mountsUnchanged == true else {
                            throw Failure.mismatch
                        }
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

    // The harness mounts only a disposable image made in this run. The
    // production rename operation takes an existing mount and never mounts,
    // unmounts or ejects anything itself.
    private static func renameImage(root: URL, capability: CapabilityContext, executor: OperationExecutor) async throws {
        var draft = ImageDraft()
        try draft.applySize(wholeUnits: 256, unit: .MB, locale: .current)
        let tag = String(UUID().uuidString.prefix(8))
        draft.volumeName = "FPW-\(tag)"
        let name = "Bücher \(tag)"
        let file = root.appending(path: "Label.asif")
        let create = try ImageCreationPlan.prepare(draft: draft, destination: file, capability: capability)
        try await executor.submit(create)
        _ = try await finish(executor, create.id)
        let original = try await ImageFileInspection.read(file)
        func rows() async throws -> [ImageAttachment] {
            try PlistDecoder.attachments(await ToolSpec(.hdiutil, ["info", "-plist"]).run().plist())
                .filter { $0.path == file.path }
        }
        func registry(_ disk: DiskID) throws -> UInt64 {
            let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, disk.rawValue))
            guard entry != 0 else { throw Failure.mismatch }
            defer { IOObjectRelease(entry) }
            var value: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &value) == KERN_SUCCESS else { throw Failure.mismatch }
            return value
        }
        var stale: ImageRenamePlan?
        for pass in 1...2 {
            guard try await rows().isEmpty, try await ImageFileInspection.read(file).identity == original.identity else {
                throw Failure.mismatch
            }
            let reply = await ToolSpec(.diskutil, ["image", "--plist", "--stdinpassphrase", "attach",
                                                   "--mountPolicy", "forceMount", file.path], interruptible: false).run()
            var mounted: ImageAttachment?
            for _ in 0..<12 {
                let current = try await rows()
                if current.count == 1, let row = current.first, let volume = row.entities.last,
                   row.isRenameCandidate(volume) {
                    mounted = row
                    break
                }
                try await Task.sleep(for: .milliseconds(150))
            }
            print("Rename mount pass \(pass), exit \(reply.exitCode), identified \(mounted != nil)")
            guard reply.succeeded, let row = mounted, let disk = row.whole,
                  let volume = row.entities.last, row.isRenameCandidate(volume),
                  try await rows() == [row] else { throw Failure.mismatch }
            let target = AttachmentID(disk: volume, registryEntry: try registry(volume))
            let whole = try registry(disk)
            var accepted = false
            do {
                let plan = try await ImageRenamePlan(target: target, from: draft.volumeName, to: name, capability: capability)
                if let stale {
                    try await executor.submit(stale)
                    let refused = try await finish(executor, stale.id, expected: .destinationChanged)
                    guard refused.systemError == nil else { throw Failure.mismatch }
                    try await executor.submit(plan)
                    let renamed = try await finish(executor, plan.id)
                    guard renamed.observation?.nameMatches == true, renamed.observation?.volumeMounted == true else {
                        throw Failure.mismatch
                    }
                } else {
                    stale = plan
                }
                accepted = true
            } catch {
                print("Rename pass \(pass) failed: \(error)")
            }
            let info = try PlistDecoder.detail(await ToolSpec(.diskutil, ["info", "-plist", disk.rawValue]).run().plist())
            var st = stat()
            guard info.disk == disk, info.size == draft.exactBytes, info.transport == "Disk Image",
                  info.internalMedia == false, info.systemImage == false, info.writable == true,
                  lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
                  st.st_ino == original.identity.inode, st.st_dev == original.identity.device, st.st_uid == getuid(),
                  let observed = try await rows().first, observed.entities == row.entities,
                  observed.isRenameCandidate(volume), try await rows() == [observed],
                  try registry(volume) == target.registryEntry, try registry(disk) == whole else { throw Failure.mismatch }
            let eject = await ToolSpec(.diskutil, ["eject", disk.rawValue], interruptible: false).run()
            // The command may finish before the last registry entry or
            // attachment row disappears. Observe only, never repeat eject.
            var gone = false
            for _ in 0..<20 {
                if try await rows().isEmpty, (try? registry(disk)) != whole,
                   (try? registry(volume)) != target.registryEntry {
                    gone = true
                    break
                }
                try await Task.sleep(for: .milliseconds(150))
            }
            guard eject.succeeded, gone else { throw Failure.mismatch }
            let detached = try await ImageFileInspection.read(file)
            guard accepted, detached.identity == original.identity,
                  detached.metadata.partitions.last?.name == (pass == 1 ? draft.volumeName : name) else { throw Failure.mismatch }
        }
        try FileManager.default.removeItem(at: file)
        print("Stale preview refused and new APFS name verified after ejection.")
    }

    private static func copies(root: URL, source: URL, inspection: ImageFileInspection, capability: CapabilityContext,
                               executor: OperationExecutor) async throws {
        let format = ImageFormat.singleFile(at: source)
        let encrypted = root.appending(path: "Encrypted-Copy.asif")
        let secret = try ImagePassphrase(UUID().uuidString)
        let encrypt = try ImageCreationPlan.copy(source: source, inspection: inspection, destination: encrypted,
                                                 capability: capability, operation: .encryptCopy)
        try await executor.submit(encrypt, passphrase: secret)
        let receipt = try await finish(executor, encrypt.id)
        guard receipt.observation?.encrypted == true, receipt.observation?.published == true,
              (try? await ImageFileInspection.read(encrypted)) == nil else { throw Failure.mismatch }
        let opened = try await ImageFileInspection.read(encrypted, passphrase: secret)
        guard opened.metadata.logicalBytes == inspection.metadata.logicalBytes,
              opened.metadata.partitions.last?.name == inspection.metadata.partitions.last?.name,
              opened.metadata.encryptionKeyBits == 256, opened.identity != inspection.identity else { throw Failure.mismatch }
        try FileManager.default.removeItem(at: encrypted)
        let operations: [StorageVerb] = format == .asif ? [.resizeImage, .repairVolume] : [.repairVolume]
        for operation in operations {
            let resize = operation == .resizeImage
            let output = root.appending(path: resize ? "Larger.asif" : "Repaired.img")
            let plan = try ImageCreationPlan.copy(source: source, inspection: inspection, destination: output,
                                                  capability: capability, operation: operation,
                                                  newSize: resize ? 512_000_000 : nil)
            try await executor.submit(plan)
            let record = try await finish(executor, plan.id)
            let result = try await ImageFileInspection.read(output)
            guard record.observation?.published == true,
                  result.metadata.logicalBytes == plan.logicalBytes, result.metadata.supportsAPFSCopy,
                  result.identity != inspection.identity, result.metadata.partitions.last?.name == plan.volumeName,
                  record.observation?.containerBytes == plan.logicalBytes - 40_960 else { throw Failure.mismatch }
            if !resize {
                guard record.observation?.checkerPassed == true else { throw Failure.mismatch }
                let map = try ImageMapPlan(source: output, inspection: result, capability: capability)
                try await executor.submit(map)
                let verified = try await finish(executor, map.id)
                guard verified.observation?.partitionCount == 1 else { throw Failure.mismatch }
            }
            let unchanged = try await ImageFileInspection.read(source)
            guard unchanged.metadata.logicalBytes == inspection.metadata.logicalBytes, unchanged.identity == inspection.identity,
                  try await ImageFileInspection.read(output).identity == result.identity else { throw Failure.mismatch }
            try FileManager.default.removeItem(at: output)
        }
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

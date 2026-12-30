import Darwin
import Foundation

public struct ImageAttachmentPlan: Identifiable, Sendable {
    public let id: UUID
    public let source: URL
    public let identity: FileIdentity
    public let logicalBytes: UInt64
    public let format: ImageFormat
    let version: FileVersion
    let hasAPFS: Bool
    let basicFilesystem: ImageFilesystem?
    public let mountReadOnly: Bool
    public let encrypted: Bool
    public let volumeName: String?

    public static func prepare(source: URL, inspection: ImageFileInspection,
                               capability: CapabilityContext, mountReadOnly: Bool = false) throws -> Self {
        guard capability.supportsImageJobs,
              let format = ImageFormat.singleFile(at: source),
              capability.status(for: .attachReadOnly, target: format.target) == .qualified,
              source.isFileURL, !source.path.utf8.contains(0),
              inspection.metadata.format == format.rawValue, inspection.metadata.encrypted == false ||
                  (inspection.metadata.usesAES256 && capability.status(for: .openEncryptedImage, target: format.target) == .qualified),
              let bytes = inspection.metadata.logicalBytes, bytes > 0, bytes.isMultiple(of: 512),
              format != .raw || inspection.fileLength == bytes else { throw DraftError.unqualifiedCombination }
        let hasAPFS = inspection.metadata.matches(filesystem: .apfs, volumeName: inspection.metadata.partitions.last?.name)
        let basic = inspection.metadata.basicFilesystem
        if let basic {
            guard basic.isBasicData, capability.canCreate(format, filesystem: basic), basic.allowsImageSize(bytes),
                  inspection.metadata.matches(filesystem: basic, volumeName: inspection.metadata.partitions.last?.name) else {
                throw DraftError.unqualifiedCombination
            }
        }
        guard (hasAPFS || inspection.metadata.encrypted == false),
              hasAPFS || basic != nil || inspection.metadata.matches(filesystem: .none, volumeName: nil) else {
            throw DraftError.unqualifiedCombination
        }
        if mountReadOnly {
            guard hasAPFS, inspection.identity.owner == getuid(),
                  capability.status(for: .mount, target: format.target) == .qualified,
                  capability.status(for: .unmount, target: format.target) == .qualified else {
                throw DraftError.unqualifiedCombination
            }
        }
        return Self(id: UUID(), source: source, identity: inspection.identity, logicalBytes: bytes,
                    format: format, version: inspection.version, hasAPFS: hasAPFS, basicFilesystem: basic, mountReadOnly: mountReadOnly,
                    encrypted: inspection.metadata.encrypted == true,
                    volumeName: hasAPFS || basic != nil ? inspection.metadata.partitions.last?.name : nil)
    }

    func openSource() throws -> Int32 {
        let fd = Darwin.open(source.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw TransactionFailure(result: .denied) }
        do {
            try validate(fd)
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    func validate(_ fd: Int32) throws {
        var info = stat()
        var current = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              FileVersion(info) == version, lstat(source.path, &current) == 0,
              current.st_mode & S_IFMT == S_IFREG, FileVersion(current) == version else {
            throw TransactionFailure(result: .destinationChanged)
        }
        var fs = statfs()
        guard fstatfs(fd, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0 else {
            throw TransactionFailure(result: .denied)
        }
    }

    // A descriptor alias belongs to the tool that attached the image.
    // Looking it up in this process could identify an unrelated file.
    static func requireDetached(_ identity: FileIdentity, path: String, rows: [ImageAttachment],
                                managed: [UUID: ManagedImage]) throws {
        for row in rows {
            if row.path.hasPrefix("/dev/fd/") {
                guard let owner = managed.values.first(where: { $0.alias == row.path }),
                      owner.presence(in: rows) == .attached, owner.source != identity else {
                    throw TransactionFailure(result: .attachmentInUse)
                }
            } else {
                var info = stat()
                guard row.path != path, !row.path.utf8.contains(0), stat(row.path, &info) == 0,
                      FileIdentity(info) != identity else { throw TransactionFailure(result: .attachmentInUse) }
            }
        }
    }

    /// Images are attached through a descriptor alias. While every alias in
    /// use belongs to a known attachment, nothing is left of a job that was cut
    /// short before it could record what it attached.
    static func accountsForEveryAlias(_ rows: [ImageAttachment], managed: [UUID: ManagedImage]) -> Bool {
        rows.allSatisfy { row in
            !row.path.hasPrefix("/dev/fd/")
                || managed.values.contains { $0.alias == row.path && $0.presence(in: rows) == .attached }
        }
    }

    /// The tool ended on its own with an error, and no image is attached under
    /// its alias. If it was killed or ran past its deadline, or if its output is
    /// still held open, the system may still be attaching the image.
    static func attachedNothing(_ tool: ToolResult, alias: Int32, rows: [ImageAttachment]) -> Bool {
        tool.exitCode > 0 && tool.signal == 0 && tool.systemError == 0 && !tool.timedOut && !tool.incompleteOutput
            && !rows.contains { $0.path == "/dev/fd/\(alias)" }
    }

    func freshAlias(_ fd: Int32, passphrase: ImagePassphrase? = nil) async throws -> Int32 {
        let images = try await Self.attachments()
        // The pathname is visible in hdiutil after attachment. Avoid any alias
        // already in use and corroborate the tool reply with the new device.
        let child = (64...255).shuffled().first { candidate in
            candidate != Int(fd) && !images.contains { $0.path == "/dev/fd/\(candidate)" }
        }
        guard let child else { throw ReadError.unavailable }
        let result = try await ImageFileInspection.metadata(from: fd, alias: Int32(child), passphrase: passphrase)
        guard result.format == format.rawValue, result.logicalBytes == logicalBytes,
              result.encrypted == encrypted, !encrypted || result.usesAES256,
              result.matches(filesystem: basicFilesystem ?? (hasAPFS ? .apfs : .none), volumeName: volumeName) else { throw ReadError.mismatchedIdentity }
        return Int32(child)
    }

    static func attachments() async throws -> [ImageAttachment] {
        try PlistDecoder.attachments(await ToolSpec(.hdiutil, ["info", "-plist"]).run().plist())
    }

    func attach(_ fd: Int32, alias: Int32, lease: JobLease, passphrase: ImagePassphrase? = nil) async -> ToolResult {
        let policy = mountReadOnly ? ["--nobrowse", "--mountPolicy", "forceMount"] : ["--mountPolicy", "noMount"]
        return await ToolSpec(.diskutil, ["image", "--plist", "--stdinpassphrase", "attach",
                                         "--readOnly"] + policy + ["/dev/fd/\(alias)"],
                       milliseconds: 30_000, interruptible: false).run(inheriting: fd, as: alias, lease: lease, passphrase: passphrase)
    }

    func observe(_ tool: ToolResult, alias: Int32) async throws -> (JobObservation, ManagedImage) {
        let rows = try await Self.attachments().filter { $0.path == "/dev/fd/\(alias)" }
        var observation = JobObservation()
        guard let attached = rows.first, rows.count == 1, let whole = attached.whole else {
            throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true)
        }
        let detail = try PlistDecoder.detail(await ToolSpec(.diskutil, ["info", "-plist", whole.rawValue]).run().plist())
        observation.logicalBytes = detail.size
        observation.attachedDisk = detail.disk
        observation.volumeMounted = !attached.mounts.isEmpty
        let typed = try? PlistDecoder.attachedDevices(tool.plist())
        guard tool.succeeded, detail.disk == whole, detail.size == logicalBytes, detail.transport == "Disk Image",
              detail.mountPoint == nil, detail.mounted != true, Set(attached.entities).count == attached.entities.count,
              detail.writable == false, detail.systemImage == false, detail.internalMedia == false,
              attached.mounts.count == (mountReadOnly ? 1 : 0), attached.mounts[whole] == nil,
              Set(typed ?? []) == Set(attached.entities) else {
            throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true)
        }
        guard let registry = MediaRegistry.registryID(for: whole) else {
            throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true)
        }
        if basicFilesystem != nil, attached.entities.count != 2 { throw ReadError.mismatchedIdentity }
        for disk in attached.entities where disk != whole {
            let volume = try PlistDecoder.detail(await ToolSpec(.diskutil, ["info", "-plist", disk.rawValue]).run().plist())
            if let basicFilesystem {
                guard disk.rawValue == whole.rawValue + "s1", basicFilesystem.acceptsMountedType(volume.filesystem),
                      volume.name == volumeName, volume.size == ImageMetadata.storeBytes(logicalBytes) else {
                    throw ReadError.mismatchedIdentity
                }
            }
            guard volume.disk == disk, volume.mountPoint == attached.mounts[disk],
                  (volume.mounted == true) == (attached.mounts[disk] != nil),
                  attached.mounts[disk] == nil || volume.name == volumeName,
                  volume.writable == false, volume.transport == "Disk Image",
                  volume.systemImage == false, volume.internalMedia == false else {
                throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true)
            }
        }
        observation.format = format
        observation.encrypted = encrypted
        guard MediaRegistry.registryID(for: whole) == registry,
              try await Self.attachments().contains(attached) else {
            throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true)
        }
        let managed = try ManagedImage(source: identity, attachment: attached, logicalBytes: logicalBytes,
                                       hasAPFS: hasAPFS, format: format, basicFilesystem: basicFilesystem)
        guard managed.registryID == registry else { throw ReadError.mismatchedIdentity }
        if mountReadOnly {
            _ = try await ImageUnmountPlan(attachment: managed, job: id)
        }
        return (observation, managed)
    }
}

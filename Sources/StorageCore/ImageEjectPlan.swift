import Darwin
import Foundation
import ToolProcess

/// An attachment is valid for one boot and one set of IOMedia instances.
/// The filename and BSD identifiers alone cannot re-establish ownership.
public struct ManagedImage: Codable, Sendable, Equatable {
    public let source: FileIdentity
    public let disk: DiskID
    public let registryID: UInt64
    public let logicalBytes: UInt64
    public let hasAPFS: Bool
    public internal(set) var mountedVolume: DiskID?
    // Attachments journaled before RAW support were exclusively ASIF.
    let basicFilesystem: ImageFilesystem?
    private let imageFormat: ImageFormat?
    public var format: ImageFormat { imageFormat ?? .asif }
    let alias: String
    let boot: UUID
    let registry: [DiskID: UInt64]
    var entities: Set<DiskID> { Set(registry.keys) }

    init(source: FileIdentity, attachment: ImageAttachment, logicalBytes: UInt64, hasAPFS: Bool, format: ImageFormat,
         basicFilesystem: ImageFilesystem? = nil) throws {
        guard let disk = attachment.whole, let boot = Self.bootSession,
              attachment.path.wholeMatch(of: /\/dev\/fd\/[0-9]{2,3}/) != nil else {
            throw ReadError.mismatchedIdentity
        }
        var entries: [DiskID: UInt64] = [:]
        for id in attachment.entities {
            guard let entry = MediaRegistry.registryID(for: id), entries.updateValue(entry, forKey: id) == nil else {
                throw ReadError.mismatchedIdentity
            }
        }
        guard let whole = entries[disk] else { throw ReadError.mismatchedIdentity }
        self.source = source
        self.disk = disk
        self.boot = boot
        self.registry = entries
        self.registryID = whole
        self.alias = attachment.path
        self.logicalBytes = logicalBytes
        self.hasAPFS = hasAPFS
        self.basicFilesystem = basicFilesystem
        self.imageFormat = format
        self.mountedVolume = attachment.mounts.keys.first
    }

    private static var bootSession: UUID? {
        var value = [CChar](repeating: 0, count: 64)
        var size = value.count
        guard sysctlbyname("kern.bootsessionuuid", &value, &size, nil, 0) == 0 else { return nil }
        return UUID(uuidString: String(decoding: value.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
    }

    var matchesRegistry: Bool {
        boot == Self.bootSession && registry[disk] == registryID &&
            alias.wholeMatch(of: /\/dev\/fd\/[0-9]{2,3}/) != nil &&
            registry.allSatisfy { MediaRegistry.registryID(for: $0.key) == $0.value }
    }

    func presence(in attachments: [ImageAttachment]) -> Presence {
        guard let current = Self.bootSession else { return .uncertain }
        if current != boot { return .gone }
        let rows = attachments.filter { $0.path == alias || $0.whole == disk }
        if rows.count == 1, let row = rows.first, row.whole == disk, row.path == alias,
           Set(row.entities) == entities, row.entities.count == entities.count, matchesRegistry {
            return .attached
        }
        if !attachments.contains(where: { $0.path == alias && $0.whole == disk }),
           MediaRegistry.registryID(for: disk) != registryID { return .gone }
        return .uncertain
    }

    enum Presence { case attached, gone, uncertain }
}

public struct ImageEjectPlan: Sendable, Identifiable {
    public let id = UUID()
    public let attachment: ManagedImage
    public let attachmentJob: UUID
    public var devices: [DiskID] { attachment.entities.sorted() }
    private let apfs: ImageVerifyPlan?

    init(attachment: ManagedImage, job: UUID) async throws {
        self.attachment = attachment
        self.attachmentJob = job
        apfs = attachment.hasAPFS ? try await ImageVerifyPlan(attachment: attachment) : nil
        try await validateDevice()
    }

    private func validateDevice() async throws {
        let rows = try await ImageAttachmentPlan.attachments()
        if let basic = attachment.basicFilesystem {
            guard attachment.format == .raw, !attachment.hasAPFS, devices.count == 2,
                  let partition = devices.first(where: { $0.rawValue == attachment.disk.rawValue + "s1" }),
                  rows.first(where: { $0.whole == attachment.disk })?.mounts.isEmpty == true else {
                throw TransactionFailure(result: .destinationChanged)
            }
            let result = await ToolSpec(.diskutil, ["info", "-plist", partition.rawValue]).run()
            let part = try PlistDecoder.detail(result.plist())
            guard part.disk == partition, basic.acceptsMountedType(part.filesystem), part.systemImage == false,
                  part.internalMedia == false, part.transport == "Disk Image", part.writable == false,
                  part.mounted != true, part.mountPoint == nil, part.size == ImageMetadata.storeBytes(attachment.logicalBytes)
            else { throw TransactionFailure(result: .attachmentInUse) }
        }
        guard attachment.presence(in: rows) == .attached,
              apfs != nil || attachment.basicFilesystem != nil || devices == [attachment.disk] else {
            throw TransactionFailure(result: .destinationChanged)
        }
        let disk = attachment.disk
        let data = try await ToolSpec(.diskutil, ["info", "-plist", disk.rawValue]).run().plist()
        let info = try PlistDecoder.detail(data)
        guard info.disk == disk, info.systemImage == false, info.transport == "Disk Image",
              info.writable == false, info.internalMedia == false, info.ejectable == true,
              info.mountPoint == nil, info.mounted != true, info.size == attachment.logicalBytes,
              attachment.matchesRegistry else { throw TransactionFailure(result: .attachmentInUse) }
    }

    func dispatch() async throws -> Int32 {
        try await apfs?.validate()
        try await validateDevice()
        let path = "/dev/" + attachment.disk.rawValue
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw TransactionFailure(result: errno == EBUSY ? .busy : .denied) }
        defer { close(fd) }
        var held = stat()
        var named = stat()
        guard fstat(fd, &held) == 0, lstat(path, &named) == 0, held.st_mode & S_IFMT == S_IFBLK,
              named.st_mode & S_IFMT == S_IFBLK, held.st_ino == named.st_ino, held.st_rdev == named.st_rdev,
              attachment.matchesRegistry else { throw TransactionFailure(result: .destinationChanged) }
        // No path lookup after the last identity check. No force option or retry.
        return fpw_eject_readonly_image(fd, attachment.logicalBytes)
    }

    static func observeRemoval(of attachment: ManagedImage) async -> ManagedImage.Presence {
        for attempt in 0..<6 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(150)) }
            guard let rows = try? await ImageAttachmentPlan.attachments() else { return .uncertain }
            let state = attachment.presence(in: rows)
            if state == .gone {
                guard let data = try? await ToolSpec(.diskutil, ["list", "-plist"]).run().plist(),
                      let list = try? PlistDecoder.list(data),
                      list[attachment.disk] == nil, !rows.contains(where: { $0.path == attachment.alias }),
                      attachment.entities.allSatisfy({ MediaRegistry.registryID(for: $0) != attachment.registry[$0] })
                else { return .uncertain }
                return .gone
            }
            if attempt == 5 { return state }
        }
        return .uncertain
    }
}

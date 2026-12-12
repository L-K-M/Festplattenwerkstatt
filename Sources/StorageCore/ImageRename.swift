import Darwin
import Foundation
import ToolProcess

/// This operation never attaches an image. The target is one specific,
/// already mounted APFS filesystem. A pathname alone grants no authority.
public struct ImageRenamePlan: Identifiable, Sendable {
    public let id = UUID()
    public let oldName: String
    public let newName: String
    public let mount: String
    public var volume: DiskID { binding.volume }
    public var imagePath: String { binding.path }
    public var volumeUUID: String { binding.volumeUUID }
    let binding: RenameBinding
    private let root: RenameRoot

    public static func permitsRename(from old: String, to name: String) -> Bool {
        var draft = ImageDraft()
        draft.volumeName = name
        return !old.isEmpty && old != name && draft.validVolumeName && !name.contains(":")
            && name != "." && name != ".." && !name.hasPrefix(".")
    }

    public init(target: AttachmentID, from old: String, to name: String, capability: CapabilityContext) async throws {
        guard capability.status(for: .renameVolume, target: .localASIF) == .qualified,
              capability.access == .developmentQualification, let entry = target.registryEntry,
              Self.permitsRename(from: old, to: name) else { throw ReadError.unavailable }
        let live = try await RenameBinding.read(target.disk, entry: entry)
        guard live.name == old else { throw ReadError.mismatchedIdentity }
        let held = try RenameRoot(mount: live.mount, binding: live.binding)
        self.root = held
        self.binding = live.binding
        self.mount = live.mount
        self.oldName = old
        self.newName = name
    }

    func dispatch() async throws -> Int32 {
        let live = try await binding.current()
        guard live.name == oldName, live.mount == mount else { throw ReadError.mismatchedIdentity }
        return try root.rename(binding: binding, mount: mount, oldName: oldName, newName: newName)
    }
}

// Holding the mount with O_EVTONLY allows a user to eject during preview.
// At dispatch, compare a fresh ordinary directory handle against that exact
// mount before the sole write. A forced removal can invalidate the handle
// but cannot redirect the syscall to a new owner of the BSD name.
private final class RenameRoot: Sendable {
    let fd: Int32

    init(mount: String, binding: RenameBinding) throws {
        let held = Darwin.open(mount, O_EVTONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        var info = stat()
        guard held >= 0, fstat(held, &info) == 0, FileIdentity(info) == binding.root, binding.matchesRegistry,
              fpw_check_image_mount(held, mount, "/dev/" + binding.volume.rawValue) == 0 else {
            if held >= 0 { close(held) }
            throw ReadError.mismatchedIdentity
        }
        fd = held
    }

    deinit { close(fd) }

    func rename(binding: RenameBinding, mount: String, oldName: String, newName: String) throws -> Int32 {
        let live = Darwin.open(mount, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard live >= 0 else { throw ReadError.mismatchedIdentity }
        defer { close(live) }
        var first = stat(), second = stat(), file = stat()
        guard fstat(fd, &first) == 0, fstat(live, &second) == 0,
              FileIdentity(first) == binding.root, FileIdentity(second) == binding.root,
              lstat(binding.path, &file) == 0, FileIdentity(file) == binding.image, file.st_nlink == 1,
              binding.matchesRegistry else { throw ReadError.mismatchedIdentity }
        return fpw_rename_image_volume(live, mount, "/dev/" + binding.volume.rawValue, oldName, newName)
    }
}

struct RenameBinding: Codable, Equatable, Sendable {
    let boot: UUID
    let volume: DiskID
    let volumeUUID: String
    let containerUUID: String
    let registry: [DiskID: UInt64]
    let image: FileIdentity
    let path: String
    let root: FileIdentity
    let bytes: UInt64

    var matchesRegistry: Bool {
        boot == ManagedImage.bootSession && registry.count == 4 &&
            registry.allSatisfy { MediaRegistry.registryID(for: $0.key) == $0.value }
    }

    func current() async throws -> (name: String, mount: String) {
        guard matchesRegistry, let entry = registry[volume] else { throw ReadError.mismatchedIdentity }
        let live = try await Self.read(volume, entry: entry)
        guard live.binding == self else { throw ReadError.mismatchedIdentity }
        return (live.name, live.mount)
    }

    static func read(_ volume: DiskID, entry: UInt64) async throws -> (binding: Self, name: String, mount: String) {
        guard let boot = ManagedImage.bootSession, MediaRegistry.registryID(for: volume) == entry else {
            throw ReadError.mismatchedIdentity
        }
        let rows = try await ImageAttachmentPlan.attachments()
        let matches = rows.filter { $0.entities.contains(volume) }
        guard matches.count == 1, let row = matches.first, row.isRenameCandidate(volume),
              let whole = row.whole, let mount = row.mounts[volume], MountedRoot.isDefaultPath(mount),
              rows.filter({ $0.path == row.path }).count == 1 else { throw ReadError.unavailable }
        var registry: [DiskID: UInt64] = [:]
        for disk in row.entities {
            guard let id = MediaRegistry.registryID(for: disk), registry.updateValue(id, forKey: disk) == nil else {
                throw ReadError.mismatchedIdentity
            }
        }
        let topology = try await PlistDecoder.liveImageTopology()
        let groups = try PlistDecoder.volumeGroups(await ToolSpec(.diskutil, ["apfs", "listVolumeGroups", "-plist"]).run().plist())
        let list = try PlistDecoder.list(await ToolSpec(.diskutil, ["list", "-plist"]).run().plist())
        guard registry[volume] == entry, let member = topology.nodes[volume], member.ordinaryUnencryptedAPFS,
              let uuid = member.mediaUUID, UUID(uuidString: uuid) != nil, groups[volume] == nil,
              let container = member.container, let node = topology.nodes[container],
              let containerUUID = node.mediaUUID, UUID(uuidString: containerUUID) != nil,
              node.stores.count == 1, let store = node.stores.first,
              topology.nodes.values.filter({ $0.container == container && $0.kind == .volume }).count == 1,
              list.values.filter({ $0.parent == whole && $0.kind == .partition }).map(\.disk) == [store],
              Set(row.entities) == [whole, store, container, volume] else { throw ReadError.mismatchedIdentity }
        var bytes: UInt64?
        for disk in row.entities {
            let data = try await ToolSpec(.diskutil, ["info", "-plist", disk.rawValue]).run().plist()
            let info = try PlistDecoder.detail(data)
            guard info.disk == disk, info.internalMedia == false, info.systemImage == false,
                  info.transport == "Disk Image", info.writable == true,
                  (info.mounted == true) == (disk == volume), info.mountPoint == row.mounts[disk] else {
                throw ReadError.mismatchedIdentity
            }
            if disk == whole { bytes = info.size }
            if disk == volume {
                let properties = try PlistDecoder.dictionary(data)
                guard info.name == member.name, info.volumeUUID == uuid, info.filesystem == "APFS",
                      PlistDecoder.flag("APFSSnapshot", properties) == false, properties["APFSVolumeGroupID"] == nil,
                      PlistDecoder.flag("Encryption", properties) == false,
                      PlistDecoder.flag("FileVault", properties) == false else { throw ReadError.mismatchedIdentity }
            }
        }
        let file = Darwin.open(row.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { throw ReadError.unavailable }
        defer { close(file) }
        var st = stat(), held = stat(), named = stat(), fs = statfs()
        guard fstat(file, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, st.st_uid == getuid(),
              fstatfs(file, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0, let bytes,
              node.size == ImageMetadata.storeBytes(bytes) else { throw ReadError.mismatchedIdentity }
        let metadata = try await ImageFileInspection.metadata(from: file)
        guard metadata.format == ImageFormat.asif.rawValue, metadata.encrypted == false,
              metadata.isStandardAPFS(bytes: bytes, name: member.name),
              try await ImageAttachmentPlan.attachments().filter({ $0.entities.contains(volume) || $0.path == row.path }) == [row],
              lstat(row.path, &named) == 0, FileIdentity(named) == FileIdentity(st),
              lstat(mount, &held) == 0, held.st_mode & S_IFMT == S_IFDIR, held.st_dev != st.st_dev else {
            throw ReadError.mismatchedIdentity
        }
        let binding = Self(boot: boot, volume: volume, volumeUUID: uuid, containerUUID: containerUUID,
                           registry: registry, image: FileIdentity(st), path: row.path, root: FileIdentity(held), bytes: bytes)
        guard binding.matchesRegistry else { throw ReadError.mismatchedIdentity }
        return (binding, member.name, mount)
    }
}

struct RenameRecovery: Codable, Sendable {
    let binding: RenameBinding
    let newName: String

    func observe() async -> JobObservation? {
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(200)) }
            if let live = try? await binding.current(), live.name == newName || attempt == 3 {
                return JobObservation(attachedDisk: binding.volume, volumeMounted: true, nameMatches: live.name == newName)
            }
            if !binding.matchesRegistry { break }
        }
        return nil
    }
}

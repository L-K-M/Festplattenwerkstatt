import Darwin
import Foundation

// The dispatch record precedes the tool. An empty, unchanged private
// directory and an absent destination let us rule out publication without
// ever resuming a write or removing anything on behalf of the user.
struct StagingRecovery: Codable, Sendable {
    let destination: URL
    let stageIdentity: FileIdentity

    func stage(for job: UUID) -> URL {
        destination.deletingLastPathComponent().appending(path: ".festplattenwerkstatt-\(job.uuidString)",
                                                          directoryHint: .isDirectory)
    }

    func unpublished(job: UUID, directory: FileIdentity, rows: [ImageAttachment]) -> Bool {
        let folder = destination.deletingLastPathComponent()
        let stage = stage(for: job)
        var info = stat()
        guard destination.isFileURL, !destination.path.utf8.contains(0),
              lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, FileIdentity(info) == directory,
              lstat(stage.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              FileIdentity(info) == stageIdentity, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              (try? FileManager.default.contentsOfDirectory(atPath: stage.path))?.isEmpty == true,
              !rows.contains(where: { $0.path.hasPrefix(stage.path + "/") || $0.path == destination.path }),
              lstat(destination.path, &info) == -1, errno == ENOENT,
              lstat(stage.path, &info) == 0, FileIdentity(info) == stageIdentity else { return false }
        return true
    }
}

// Kept only in the private journal while publication is unresolved.
// Diagnostics exports use a separate allowlist of fields.
struct PublicationRecovery: Codable, Sendable {
    let destination: URL
    let publishedIdentity: FileIdentity
    let logicalBytes: UInt64

    var format: ImageFormat?
    var filesystem: ImageFilesystem?
    var volumeName: String?
    var encrypted: Bool?

    func observe() async -> JobObservation? {
        // Never guess or replay a passphrase after relaunch.
        guard encrypted != true, let file = try? await ImageFileInspection.read(destination),
              file.identity == publishedIdentity, file.metadata.format == (format ?? .asif).rawValue,
              filesystem.map({ file.metadata.matches(filesystem: $0, volumeName: volumeName) }) ?? true,
              file.metadata.encrypted == false, file.metadata.logicalBytes == logicalBytes else { return nil }
        let attached = try? await ImageAttachmentPlan.attachments()
        guard let attached, !attached.contains(where: { $0.path == destination.path }) else { return nil }
        return JobObservation(logicalBytes: logicalBytes, fileLength: Int64(exactly: file.fileLength),
                              allocatedBytes: file.allocatedBytes.flatMap(Int64.init(exactly:)),
                              format: format ?? .asif, encrypted: false, published: true)
    }
}

extension ImageMetadata {
    func matches(filesystem: ImageFilesystem, volumeName: String?) -> Bool {
        switch filesystem {
        case .apfs:
            guard let volumeName, !volumeName.isEmpty else { return false }
            return partitions.map(\.content) == ["GUID_partition_scheme", "Apple_APFS",
                                                 "Apple_APFS_Container", "Apple_APFS_Volume"]
                && partitions.last?.name == volumeName
        case .none:
            return partitions.count == 1 && partitions[0].content == "" && partitions[0].name == nil
                && partitions[0].logicalBytes == logicalBytes
        case .exfat, .fat:
            return basicFilesystem == filesystem && volumeName != nil && partitions.last?.name == volumeName
        }
    }
}

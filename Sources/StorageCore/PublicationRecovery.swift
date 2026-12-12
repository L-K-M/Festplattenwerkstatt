import Foundation

// Kept only in the private journal while publication is unresolved.
// Diagnostics exports use a separate allowlist of fields.
struct PublicationRecovery: Codable, Sendable {
    let destination: URL
    let publishedIdentity: FileIdentity
    let logicalBytes: UInt64

    var format: ImageFormat?
    var filesystem: ImageFilesystem?
    var volumeName: String?

    func observe() async -> JobObservation? {
        guard let file = try? await ImageFileInspection.read(destination),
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
            return false
        }
    }
}

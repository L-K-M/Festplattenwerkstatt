import Foundation

// Kept only in the private journal while publication is unresolved.
// Diagnostics exports use a separate allowlist of fields.
struct PublicationRecovery: Codable, Sendable {
    let destination: URL
    let publishedIdentity: FileIdentity
    let logicalBytes: UInt64

    func observe() async -> JobObservation? {
        guard let file = try? await ImageFileInspection.read(destination),
              file.identity == publishedIdentity, file.metadata.format == ImageFormat.asif.rawValue,
              file.metadata.encrypted == false, file.metadata.logicalBytes == logicalBytes else { return nil }
        let attached = try? await ImageAttachmentPlan.attachments()
        guard let attached, !attached.contains(where: { $0.path == destination.path }) else { return nil }
        return JobObservation(logicalBytes: logicalBytes, fileLength: Int64(exactly: file.fileLength),
                              allocatedBytes: file.allocatedBytes.flatMap(Int64.init(exactly:)),
                              format: .asif, encrypted: false, published: true)
    }
}

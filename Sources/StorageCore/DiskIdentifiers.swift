import Foundation

extension DiskNode {
    /// Keep the inspector and its copy menu on the same observation.
    public var displayedMediaUUID: String? {
        if let value = detail.value?.mediaUUID, !value.isEmpty { return value }
        return mediaUUID.flatMap { $0.isEmpty ? nil : $0 }
    }

    public var distinctVolumeUUID: String? {
        guard let value = detail.value?.volumeUUID, !value.isEmpty,
              value.caseInsensitiveCompare(displayedMediaUUID ?? "") != .orderedSame else { return nil }
        return value
    }
}

extension DiskID {
    /// DiskID accepts only the BSD disk grammar, including when decoded.
    public var infoCommand: String { "\(SystemTool.diskutil.rawValue) info \(rawValue)" }
}

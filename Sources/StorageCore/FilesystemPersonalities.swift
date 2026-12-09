import Foundation

public struct FilesystemPersonality: Identifiable, Sendable {
    public var id: String { personality }
    public let personality: String
    public let name: String
    public let minimum: UInt64?
    public let maximum: UInt64?
    public let requiresWholeDisk: Bool?
    public let supportsResize: Bool?

    public func accommodates(_ bytes: UInt64) -> Bool? {
        guard let minimum, let maximum, minimum <= maximum else { return nil }
        return bytes > 0 && (minimum...maximum).contains(bytes)
    }
}

public struct ResizeLimits: Sendable {
    public let current: UInt64
    public let maximum: UInt64
    public let minimumWithoutGuard: UInt64
    public let preferredMinimum: UInt64

    public func safeMinimum(alignment: UInt64) -> UInt64? {
        guard alignment > 0 else { return nil }
        let bound = max(minimumWithoutGuard, preferredMinimum)
        let padding = (alignment - bound % alignment) % alignment
        let (aligned, overflow) = bound.addingReportingOverflow(padding)
        return !overflow && aligned <= maximum ? aligned : nil
    }

    public func permits(_ bytes: UInt64, alignment: UInt64) -> Bool {
        guard let minimum = safeMinimum(alignment: alignment) else { return false }
        return (minimum...maximum).contains(bytes) && bytes % alignment == 0
    }
}

extension PlistDecoder {
    public static func filesystems(_ data: Data) throws -> [FilesystemPersonality] {
        guard let rows = try root(data) as? [Dict], rows.count <= 1_024 else { throw ReadError.malformed }
        var names: Set<String> = []
        return try rows.map { row in
            guard let id = row["Personality"] as? String, !id.isEmpty, names.insert(id).inserted else {
                throw ReadError.missingField("Personality")
            }
            return FilesystemPersonality(personality: id, name: row["UserVisibleName"] as? String ?? id,
                                         minimum: bytes("MinimumSize", row), maximum: bytes("MaximumSize", row),
                                         requiresWholeDisk: flag("RequiresWholeDiskFormat", row),
                                         supportsResize: flag("SupportsResize", row))
        }
    }

    public static func resizeLimits(_ data: Data) throws -> ResizeLimits {
        let row = try dictionary(data)
        func required(_ field: String) throws -> UInt64 {
            guard let value = bytes(field, row) else { throw ReadError.missingField(field) }
            return value
        }
        let result = try ResizeLimits(current: required("CurrentSize"), maximum: required("MaximumSize"),
                                      minimumWithoutGuard: required("MinimumSizeNoGuard"),
                                      preferredMinimum: required("MinimumSizePreferred"))
        guard result.minimumWithoutGuard <= result.current, result.preferredMinimum <= result.current,
              result.current <= result.maximum else { throw ReadError.malformed }
        return result
    }
}

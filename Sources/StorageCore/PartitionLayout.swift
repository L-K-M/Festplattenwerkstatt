/// The table stays available during discovery. Only draw the strip when
/// the complete set of observed extents fits the device without overlap.
public struct PartitionLayout: Sendable {
    public let rows: [DiskNode]
    public let drawableBytes: UInt64?
    public private(set) var trailingBytes: UInt64?

    public init(partitions: [DiskNode], deviceBytes: UInt64?) {
        rows = partitions.sorted { lhs, rhs in
            switch (lhs.partitionOffset, rhs.partitionOffset) {
            case let (a?, b?) where a != b: return a < b
            case (nil, _?): return false
            case (_?, nil): return true
            default: return lhs.disk < rhs.disk
            }
        }
        guard let size = deviceBytes, size > 0, !rows.isEmpty else {
            drawableBytes = nil
            return
        }
        var end: UInt64 = 0
        for row in rows {
            guard let start = row.partitionOffset, start >= end, start < size,
                  let length = row.size, length > 0, length <= size - start else {
                drawableBytes = nil
                return
            }
            end = start + length
        }
        drawableBytes = size
        trailingBytes = size - end
    }
}

extension DiskNode {
    public var partitionOffset: UInt64? {
        guard kind == .partition, case let .observed(value, _) = detail else { return nil }
        return value.offset
    }
}

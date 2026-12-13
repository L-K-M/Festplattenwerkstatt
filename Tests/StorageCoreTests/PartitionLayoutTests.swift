import Foundation
import Testing
@testable import StorageCore

struct PartitionLayoutTests {
    private func part(_ index: Int, _ start: UInt64?, _ size: UInt64?, stale: Bool = false) -> DiskNode {
        let disk = DiskID("disk7s\(index)")!
        var node = DiskNode(id: AttachmentID(disk: disk), kind: .partition)
        var detail = DiskDetail(disk: disk)
        detail.offset = start
        node.detail = stale ? .lastKnown(detail, Date()) : .observed(detail, Date())
        node.size = size
        return node
    }

    @Test func physicalOrderAllowsGapsAndTouchingExtents() {
        let a = part(2, 5, 10)
        let b = part(1, 15, 15)
        let layout = PartitionLayout(partitions: [b, a], deviceBytes: 30)
        #expect(layout.drawableBytes == 30)
        #expect(layout.trailingBytes == 0)
        let gaps = PartitionLayout(partitions: [part(3, 21, 4), a], deviceBytes: 30)
        #expect(gaps.trailingBytes == 5)
        #expect(layout.rows.map(\.id) == [a.id, b.id])
    }

    @Test func incompleteOverlappingAndOverflowingLayoutsRetainRowsOnly() {
        let a = part(1, 5, 10)
        for b in [part(2, 14, 10), part(2, 5, 2), part(2, nil, 4), part(2, 20, nil),
                  part(2, 20, 0), part(2, 20, 5, stale: true), part(2, .max - 1, 2)] {
            let layout = PartitionLayout(partitions: [b, a], deviceBytes: .max)
            #expect(layout.drawableBytes == nil)
            #expect(layout.trailingBytes == nil)
            #expect(layout.rows.count == 2)
        }
        #expect(part(1, 10, 5, stale: true).partitionOffset == nil)
        #expect(PartitionLayout(partitions: [a], deviceBytes: nil).drawableBytes == nil)
        #expect(PartitionLayout(partitions: [a], deviceBytes: 14).drawableBytes == nil)
    }
}

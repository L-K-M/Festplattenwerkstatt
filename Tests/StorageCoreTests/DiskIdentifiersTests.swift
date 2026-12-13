import Foundation
import Testing
@testable import StorageCore

struct DiskIdentifiersTests {
    @Test func displayAndCopyPreferDetailThenBulkAndOmitDuplicateUUIDs() {
        let disk = DiskID("disk9s1")!
        var node = DiskNode(id: AttachmentID(disk: disk), kind: .partition)
        #expect(node.displayedMediaUUID == nil)
        #expect(node.distinctVolumeUUID == nil)
        node.mediaUUID = "bulk"
        #expect(node.displayedMediaUUID == "bulk")
        var detail = DiskDetail(disk: disk)
        detail.mediaUUID = "detail"
        detail.volumeUUID = "volume"
        node.detail = .observed(detail, Date())
        #expect(node.displayedMediaUUID == "detail")
        #expect(node.distinctVolumeUUID == "volume")
        detail.mediaUUID = ""
        detail.volumeUUID = "BULK"
        node.detail = .lastKnown(detail, Date())
        #expect(node.displayedMediaUUID == "bulk")
        #expect(node.distinctVolumeUUID == nil)
    }

    @Test func commandUsesOnlyValidatedBSDIdentifier() {
        #expect(DiskID("disk10s2s1")?.infoCommand == "/usr/sbin/diskutil info disk10s2s1")
        #expect(DiskID("disk10s2s1 other") == nil)
        #expect(DiskID("disk10\n") == nil)
    }
}

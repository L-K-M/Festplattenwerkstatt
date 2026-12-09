import Foundation
import Testing
@testable import StorageCore

struct DraftTests {
    @Test func exactSizeSurvivesUnitAndFormatChanges() throws {
        var draft = ImageDraft()
        let german = Locale(identifier: "de_DE")
        draft.sizeText = "50 GB"
        try draft.changeUnit(.GiB, locale: german)
        #expect(draft.sizeText.contains(","))
        draft.format = .raw
        draft.format = .asif
        draft.volumeName = "Sicherungsmedium"
        try draft.changeUnit(.GB, locale: german)
        #expect(draft.exactBytes == 50_000_000_000)
        #expect(draft.alignedBytes == 50_000_000_000)
        #expect(draft.sizeText == "50")
    }

    @Test func fractionalBytesAreRejectedAndAlignmentIsExplicit() throws {
        let english = Locale(identifier: "en_US")
        let exact = try ImageDraft.parse("1.234567 MB", defaultUnit: .GB, locale: english)
        #expect(exact.0 == 1_234_567)
        #expect(throws: DraftError.fractionalByte) {
            try ImageDraft.parse("50000.00000000001 MB", defaultUnit: .GB, locale: english)
        }
        #expect(throws: DraftError.invalidSize) {
            try ImageDraft.parse("12.", defaultUnit: .GB, locale: english)
        }
        var draft = ImageDraft()
        draft.sizeText = "1.234567 MB"
        try draft.commitSize(locale: english)
        #expect(draft.alignedBytes == 1_234_432)
    }
}

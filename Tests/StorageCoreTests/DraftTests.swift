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

    @Test func displayedSizesCanBePastedIntoAnotherDraft() throws {
        for identifier in ["en_US", "de_DE", "ar_EG"] {
            let locale = Locale(identifier: identifier)
            for unit in ImageUnit.allCases {
                for bytes: UInt64 in [1, 128_000_001, 50_000_000_000, .max] {
                    let text = unit.display(bytes, locale: locale)
                    let parsed = try ImageDraft.parse(text, defaultUnit: unit, locale: locale)
                    #expect(parsed.0 == bytes)
                }
            }
        }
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

    @Test func presetSelectsExactBytesWhenDigitsMatchPreviousUnit() throws {
        let english = Locale(identifier: "en_US")
        var draft = ImageDraft()
        // 50 GiB displays as "50"; the 50 GB preset must still select GB bytes.
        try draft.applySize(wholeUnits: 50, unit: .GiB, locale: english)
        #expect(draft.exactBytes == 53_687_091_200)
        #expect(draft.sizeText == "50")
        try draft.applySize(wholeUnits: 50, unit: .GB, locale: english)
        #expect(draft.unit == .GB)
        #expect(draft.exactBytes == 50_000_000_000)
        #expect(draft.sizeText == "50")
        // 1 GiB followed by 1 GB, and the 700 MB media preset.
        try draft.applySize(wholeUnits: 1, unit: .GiB, locale: english)
        try draft.applySize(wholeUnits: 1, unit: .GB, locale: english)
        #expect(draft.exactBytes == 1_000_000_000)
        try draft.applySize(wholeUnits: 700, unit: .MB, locale: english)
        #expect(draft.exactBytes == 700_000_000)
        #expect(draft.alignedBytes == 699_999_744)
    }

    @Test func sameDigitsInANewUnitCommitInsteadOfBeingIgnored() throws {
        let english = Locale(identifier: "en_US")
        var draft = ImageDraft()
        try draft.applySize(wholeUnits: 50, unit: .GiB, locale: english)
        draft.unit = .GB
        draft.sizeText = "50"
        try draft.commitSize(locale: english)
        #expect(draft.exactBytes == 50_000_000_000)
    }

    @Test func applySizeRejectsZeroAndOverflow() {
        let english = Locale(identifier: "en_US")
        var draft = ImageDraft()
        #expect(throws: DraftError.sizeOutOfRange) {
            try draft.applySize(wholeUnits: 0, unit: .GB, locale: english)
        }
        #expect(throws: DraftError.sizeOutOfRange) {
            try draft.applySize(wholeUnits: UInt64.max, unit: .GB, locale: english)
        }
        #expect(draft.exactBytes == 50_000_000_000)
    }
}

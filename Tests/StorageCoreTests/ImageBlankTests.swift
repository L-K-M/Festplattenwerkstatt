import Foundation
import Testing
@testable import StorageCore

@Suite struct ImageBlankTests {
    private let whole = BlankScale.minimum...BlankScale.maximum

    @Test func theScaleIsLogarithmicAndClamped() {
        #expect(BlankScale.position(of: BlankScale.minimum) == 0)
        #expect(abs(BlankScale.position(of: BlankScale.maximum) - 1) < 1e-12)
        #expect(BlankScale.position(of: 1) == 0)
        #expect(BlankScale.position(of: 10_000_000_000_000) == 1)
        // Equal ratios are equal distances.
        let a = BlankScale.position(of: 1_000_000_000) - BlankScale.position(of: 100_000_000_000 / 100)
        let b = BlankScale.position(of: 100_000_000_000) - BlankScale.position(of: 10_000_000_000)
        #expect(abs(a) < 1e-12)
        #expect(abs(b - (BlankScale.position(of: 10_000_000_000) - BlankScale.position(of: 1_000_000_000))) < 1e-12)
        for bytes in BlankScale.detents {
            let back = BlankScale.bytes(at: BlankScale.position(of: bytes))
            #expect(abs(back - Double(bytes)) / Double(bytes) < 1e-9)
        }
    }

    @Test func draggedSizesAreRoundAndWhole() {
        let decimal = BlankScale.rounded(37_412_345_678, binary: false, in: whole)
        #expect(decimal.bytes == 37_400_000_000 && decimal.unit == .GB)
        let small = BlankScale.rounded(712_345_678, binary: false, in: whole)
        #expect(small.bytes == 712_000_000 && small.unit == .MB)
        let large = BlankScale.rounded(1_234_567_890_123, binary: false, in: whole)
        #expect(large.bytes == 1_230_000_000_000 && large.unit == .GB)
        let mebi = BlankScale.rounded(700_000_000, binary: true, in: whole)
        #expect(mebi.unit == .MiB && mebi.bytes == 668 * 1_048_576)
        let gibi = BlankScale.rounded(3.3 * 1_073_741_824, binary: true, in: whole)
        #expect(gibi.unit == .GiB && gibi.bytes == 3 * 1_073_741_824 + 536_870_912)
        let big = BlankScale.rounded(37.4 * 1_073_741_824, binary: true, in: whole)
        #expect(big.unit == .GiB && big.bytes == 37 * 1_073_741_824)
        // Rounding never leaves the allowed range.
        let fat = BlankScale.range(for: .fat)
        #expect(BlankScale.rounded(1e15, binary: true, in: fat).bytes <= fat.upperBound)
        #expect(BlankScale.rounded(1, binary: true, in: fat).bytes >= fat.lowerBound)
        #expect(BlankScale.rounded(1e15, binary: false, in: whole).bytes == BlankScale.maximum)
        #expect(BlankScale.rounded(.nan, binary: true, in: whole).bytes >= BlankScale.minimum)
        #expect(BlankScale.rounded(.infinity, binary: false, in: whole).bytes == BlankScale.maximum)
    }

    @Test func detentsSnapWithinTheZoneAndStepInOrder() {
        let length = 260.0
        let fifty = BlankScale.position(of: 50_000_000_000)
        #expect(BlankScale.detent(near: fifty + 3 / length, length: length, binary: false, in: whole) == 50_000_000_000)
        #expect(BlankScale.detent(near: fifty + 6 / length, length: length, binary: false, in: whole) == nil)
        // 8 GB and 10 GB are close; the nearer one wins.
        let eight = BlankScale.position(of: 8_000_000_000)
        #expect(BlankScale.detent(near: eight + 1 / length, length: length, binary: false, in: whole) == 8_000_000_000)
        #expect(BlankScale.step(from: 50_000_000_000, up: true, binary: false, in: whole) == 100_000_000_000)
        #expect(BlankScale.step(from: 50_000_000_000, up: false, binary: false, in: whole) == 25_000_000_000)
        #expect(BlankScale.step(from: 37_000_000_000, up: false, binary: false, in: whole) == 25_000_000_000)
        #expect(BlankScale.step(from: BlankScale.maximum, up: true, binary: false, in: whole) == nil)
        #expect(BlankScale.step(from: 600_000_000, up: false, binary: false, in: whole) == BlankScale.minimum)
        // ExFAT and MS-DOS stop at 256 MB and 50 GB.
        let fat = BlankScale.range(for: .exfat)
        #expect(BlankScale.step(from: 50_000_000_000, up: true, binary: false, in: fat) == nil)
        #expect(BlankScale.step(from: 700_000_000, up: false, binary: false, in: fat) == 256_000_000)
        #expect(BlankScale.detent(near: BlankScale.position(of: 100_000_000_000), length: length, binary: false, in: fat) == nil)
    }

    @Test func binaryDraftsSnapAndStepInBinaryUnits() {
        let mebi: UInt64 = 1_048_576, gibi: UInt64 = 1_073_741_824
        let detents = BlankScale.detents(binary: true)
        #expect(detents.count == BlankScale.detents.count)
        #expect(detents.first == 700 * mebi && detents.contains(8 * gibi) && detents.last == 2048 * gibi)
        let length = 260.0
        let eight = BlankScale.position(of: 8 * gibi)
        #expect(BlankScale.detent(near: eight + 1 / length, length: length, binary: true, in: whole) == 8 * gibi)
        #expect(BlankScale.step(from: 50 * gibi, up: true, binary: true, in: whole) == 100 * gibi)
        #expect(BlankScale.step(from: 700 * mebi, up: false, binary: true, in: whole) == 123 * mebi)
        #expect(BlankScale.step(from: 2048 * gibi, up: true, binary: true, in: whole) == 3725 * gibi)
        // The ends of a narrower range are rounded inside it.
        let fat = BlankScale.range(for: .exfat)
        #expect(BlankScale.step(from: 25 * gibi, up: true, binary: true, in: fat) == 46 * gibi)
        #expect(BlankScale.step(from: 700 * mebi, up: false, binary: true, in: fat) == 245 * mebi)
        // Decimal ends stay as they are.
        #expect(BlankScale.step(from: 2_000_000_000_000, up: true, binary: false, in: whole) == BlankScale.maximum)
        #expect(BlankScale.unit(for: 700 * mebi, binary: true) == .MiB)
        #expect(BlankScale.unit(for: gibi, binary: true) == .GiB)
        #expect(BlankScale.unit(for: 700_000_000, binary: false) == .MB)
        #expect(BlankScale.unit(for: 1_000_000_000, binary: false) == .GB)
    }

    @Test func onlyTheRecordedStartingLengthIsStated() {
        #expect(ImageFootprint.recordedStartingLength(format: .asif, filesystem: .apfs, encrypted: false,
                                                      logicalBytes: 50_000_000_000, build: "26A434") == 16_777_216)
        #expect(ImageFootprint.recordedStartingLength(format: .asif, filesystem: .apfs, encrypted: false,
                                                      logicalBytes: 25_000_000_000, build: "26A434") == nil)
        #expect(ImageFootprint.recordedStartingLength(format: .asif, filesystem: .apfs, encrypted: true,
                                                      logicalBytes: 50_000_000_000, build: "26A434") == 16_793_600)
        #expect(ImageFootprint.recordedStartingLength(format: .asif, filesystem: .apfs, encrypted: true,
                                                      logicalBytes: 25_000_000_000, build: "26A434") == nil)
        #expect(ImageFootprint.recordedStartingLength(format: .raw, filesystem: .apfs, encrypted: false,
                                                      logicalBytes: 50_000_000_000, build: "26A434") == nil)
        #expect(ImageFootprint.recordedStartingLength(format: .asif, filesystem: .apfs, encrypted: false,
                                                      logicalBytes: 50_000_000_000, build: "26B131") == nil)
    }

    @Test func applyingExactBytesSurvivesLaterEdits() throws {
        let locale = Locale(identifier: "en_US")
        var draft = ImageDraft(unit: .GB)
        try draft.applySize(bytes: 37_400_000_000, unit: .GB, locale: locale)
        #expect(draft.sizeText == "37.4" && draft.exactBytes == 37_400_000_000)
        try draft.commitSize(locale: locale)
        #expect(draft.exactBytes == 37_400_000_000)
        try draft.changeUnit(.MB, locale: locale)
        #expect(draft.sizeText == "37400" && draft.exactBytes == 37_400_000_000)
        try draft.applySize(bytes: 700 * 1_048_576, unit: .MiB, locale: locale)
        #expect(draft.sizeText == "700" && draft.unit == .MiB)
        #expect(throws: DraftError.self) { try draft.applySize(bytes: 0, unit: .GB, locale: locale) }
    }
}
